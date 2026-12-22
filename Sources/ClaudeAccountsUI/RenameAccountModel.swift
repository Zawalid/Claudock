import Foundation
import Observation
import ClaudeAccountsCore

/// The Name and badge dialog: changes an account's name, badge and colour, then rebuilds its launcher (the launcher
/// carries all three). The account list is changed through the engine's `updateAccountDetails`, which backs it up
/// first; the launcher is built before the list changes, so a failed build changes nothing.
@MainActor
@Observable
public final class RenameAccountModel {
    public let original: AccountCopy
    public var label: String { didSet { error = nil } }
    public var badge: String { didSet { error = nil } }
    public var color: BadgeColor { didSet { error = nil } }
    public private(set) var isSaving = false
    public private(set) var error: String?
    /// Set once the change is saved; the caller closes the dialog.
    public private(set) var savedMessage: String?

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let otherLabels: [String]
    /// The account as it is stored after the save, so the save can be taken back.
    @ObservationIgnored private var savedAccount: AccountCopy?
    @ObservationIgnored public var afterChange: (@MainActor () async -> Void)?

    public init(account: AccountCopy, others: [AccountCopy], dependencies: AppDependencies) {
        original = account
        label = account.label
        badge = account.badge
        color = BadgeColor.resolve(for: account)
        otherLabels = others.map(\.label)
        self.dependencies = dependencies
    }

    public var nameIsLocked: Bool { original.isDefault }
    public var lockedNameReason: String? {
        nameIsLocked ? "The main account keeps its name: the other accounts read it by that name." : nil
    }

    /// Why the form cannot be saved, or nil.
    public var validationMessage: String? {
        guard let clean = try? LauncherNaming.sanitizedLabel(label) else { return "Enter a name for the account." }
        if otherLabels.contains(where: { $0.lowercased() == clean.lowercased() }) { return "An account called \(clean) already exists." }
        if !isValidBadge(badge) { return "The badge is 1 to 3 letters or digits." }
        return nil
    }

    public var hasChange: Bool {
        label != original.label || badge.uppercased() != original.badge || color != BadgeColor.resolve(for: original)
    }

    public var saveDisabledReason: String? {
        if let message = validationMessage { return message }
        if !hasChange { return "Nothing has changed." }
        if let busy = dependencies.writeGate.busyReason { return busy }
        return nil
    }

    public func save() async {
        guard !isSaving, saveDisabledReason == nil else { return }
        isSaving = true
        error = nil
        let account = original
        let (label, badge, color) = (label, badge, color)
        let context = dependencies.context
        let builder = dependencies.launcherBuilder
        let folder = dependencies.launcherLocator.applicationsFolder
        var outcome = Outcome.failed("")
        let refused = await dependencies.writeGate.perform("Changing the name or badge of \(account.label)") {
            outcome = await Self.perform(account, label: label, badge: badge, color: color, context: context, builder: builder, folder: folder)
        }
        isSaving = false
        if let refused {
            error = refused
            return
        }
        switch outcome {
        case .saved(let message):
            savedMessage = message
            var current = account
            current.label = (try? LauncherNaming.sanitizedLabel(label)) ?? label
            current.badge = badge.uppercased()
            current.color = color.rawValue
            savedAccount = current
            await afterChange?()
        case .failed(let message):
            error = message
        }
    }

    /// Whether the save can still be taken back.
    public var canUndo: Bool { savedAccount != nil }

    /// Puts the name, badge and colour back as they were, with the same safeguards as the save (the account must
    /// be closed, the launcher is built first). Returns what to tell the user.
    public func undoSave() async -> String {
        guard let current = savedAccount else { return "Nothing to undo." }
        let (label, badge, color) = (original.label, original.badge, BadgeColor.resolve(for: original))
        let context = dependencies.context
        let builder = dependencies.launcherBuilder
        let folder = dependencies.launcherLocator.applicationsFolder
        var outcome = Outcome.failed("")
        let refused = await dependencies.writeGate.perform("Undoing the name change of \(current.label)") {
            outcome = await Self.perform(current, label: label, badge: badge, color: color, context: context, builder: builder, folder: folder)
        }
        if let refused { return refused }
        switch outcome {
        case .saved:
            savedAccount = nil
            await afterChange?()
            return "Put the name back to \(label)."
        case .failed(let message):
            return message
        }
    }

    enum Outcome: Sendable {
        case saved(String)
        case failed(String)
    }

    @concurrent
    nonisolated static func perform(
        _ account: AccountCopy, label: String, badge: String, color: BadgeColor, context: RunnerContext,
        builder: LauncherBuilding, folder: URL
    ) async -> Outcome {
        // Fails closed: a process list that cannot be read counts as running.
        if !account.isDefault, RunningCopies(lister: context.lister).isRunning(account) {
            return .failed("Quit \(account.label) first: its launcher cannot be replaced while it is open (or while its state cannot be read).")
        }
        var updated = account
        guard let clean = try? LauncherNaming.sanitizedLabel(label) else { return .failed("Enter a name for the account.") }
        updated.label = clean
        updated.badge = badge.uppercased()
        updated.color = color.rawValue
        // Checked before the launcher is built: building replaces whatever bundle already has that name.
        if let all = try? loadAccounts(context),
           all.contains(where: { $0.id != account.id && $0.label.caseInsensitiveCompare(clean) == .orderedSame }) {
            return .failed("Another account is already called \(clean). Nothing was changed.")
        }

        var built: URL?
        if !account.isDefault {
            do {
                built = try builder.build(updated, folder)
            } catch {
                return .failed("The launcher could not be rebuilt: \(error.localizedDescription) Nothing was changed.")
            }
        }
        do {
            try updateAccountDetails(id: account.id, label: clean, badge: badge, color: color, context: context)
        } catch {
            // The launcher was made for a name the list does not have: take a new one back out.
            if let built, let oldName = try? LauncherNaming.bundleName(label: account.label),
               !sameBundle(built, folder.appendingPathComponent(oldName, isDirectory: true)) {
                try? context.remover(built)
            }
            return .failed(error.localizedDescription + " Nothing was changed in the account list.")
        }
        var message = "Saved \(clean)."
        if !account.isDefault {
            let oldName = try? LauncherNaming.bundleName(label: account.label)
            if let oldName, let built {
                let old = folder.appendingPathComponent(oldName, isDirectory: true)
                if !sameBundle(built, old), FileManager.default.fileExists(atPath: old.path) {
                    do {
                        try context.remover(old)
                        message += " The old launcher is in the Trash."
                    } catch {
                        message += " The old launcher \(oldName) could not be moved to the Trash: \(error.localizedDescription)"
                    }
                }
            }
            message += " The launcher was rebuilt."
        }
        return .saved(message)
    }

    /// Whether two paths are one bundle on disk. On a volume that ignores capitals, "work" and "Work" are one, so
    /// moving the "old" one to the Trash would take the new one with it.
    private nonisolated static func sameBundle(_ a: URL, _ b: URL) -> Bool {
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        if let x = try? a.resourceValues(forKeys: key).fileResourceIdentifier,
           let y = try? b.resourceValues(forKeys: key).fileResourceIdentifier {
            return x.isEqual(y)
        }
        return a.lastPathComponent.caseInsensitiveCompare(b.lastPathComponent) == .orderedSame
    }
}
