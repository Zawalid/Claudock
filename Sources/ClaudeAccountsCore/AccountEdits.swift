import Foundation

/// The colours an account can have, with the values the launcher badge is drawn in. The interface shows the same
/// five (a light and a dark variant of each); the launcher icon uses the dark one.
public enum BadgeColor: String, CaseIterable, Sendable {
    case cobalt, jade, violet, rose, graphite

    public var rgb: (red: Double, green: Double, blue: Double) {
        func channels(_ hex: Int) -> (red: Double, green: Double, blue: Double) {
            (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
        }
        switch self {
        case .cobalt: return channels(0x5786F2)
        case .jade: return channels(0x24AB86)
        case .violet: return channels(0x9D74EA)
        case .rose: return channels(0xE2648C)
        case .graphite: return channels(0x7F8796)
        }
    }

    /// The colour of an account: the one in the account list when it names a known colour; otherwise cobalt for the
    /// main account and a stable pick (FNV-1a of the id, so it survives a relaunch) from the other four.
    public static func resolve(for account: AccountCopy) -> BadgeColor {
        if let name = account.color, let chosen = BadgeColor(rawValue: name) { return chosen }
        if account.isDefault { return .cobalt }
        let others: [BadgeColor] = [.jade, .violet, .rose, .graphite]
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in account.id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return others[Int(hash % UInt64(others.count))]
    }
}

public struct AccountEditError: Error, LocalizedError, Equatable {
    public var message: String
    public var errorDescription: String? { message }
}

/// Changes the account list. The file is read again, the change is applied, and the old file is copied into
/// `<support>/config-backups` first; nothing is written when the change throws or the backup fails.
public func editConfig(context: RunnerContext, now: Date = Date(), _ change: (inout AppConfig) throws -> Void) throws {
    var config: AppConfig
    do {
        config = try loadConfig(at: context.configURL)
    } catch {
        throw AccountEditError(message: "The account list could not be read: \(error.localizedDescription)")
    }
    try change(&config)

    let backups = context.supportDir.appendingPathComponent("config-backups", isDirectory: true)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let stamp = formatter.string(from: now)
    do {
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        var attempt = 1
        while true {
            let name = attempt == 1 ? "\(stamp)-config.json" : "\(stamp)-\(attempt)-config.json"
            do {
                try Data(contentsOf: context.configURL).write(to: backups.appendingPathComponent(name), options: .withoutOverwriting)
                break
            } catch let error as CocoaError where error.code == .fileWriteFileExists && attempt < 100 {
                attempt += 1
            }
        }
    } catch {
        throw AccountEditError(message: "The account list could not be backed up, so nothing was changed: \(error.localizedDescription)")
    }
    try saveConfig(config, to: context.configURL)
}

/// Changes one account in the account list (see `editConfig`). Returns the account as it is now.
@discardableResult
public func editAccount(
    id: String, context: RunnerContext, now: Date = Date(), _ change: (inout AccountCopy, [AccountCopy]) throws -> Void
) throws -> AccountCopy {
    var result: AccountCopy?
    try editConfig(context: context, now: now) { config in
        guard let index = config.accounts.firstIndex(where: { $0.id == id }) else {
            throw AccountEditError(message: "No account named \(id) is in the account list.")
        }
        var account = config.accounts[index]
        try change(&account, config.accounts)
        config.accounts[index] = account
        result = account
    }
    return result!
}

/// Gives an account a colour (a `BadgeColor` name). The launcher shows it the next time it is rebuilt.
@discardableResult
public func setAccountColor(id: String, to color: BadgeColor, context: RunnerContext, now: Date = Date()) throws -> AccountCopy {
    try editAccount(id: id, context: context, now: now) { account, _ in account.color = color.rawValue }
}

/// 1 to 3 ASCII letters or digits, the rule of the old add-account script.
public func isValidBadge(_ badge: String) -> Bool {
    (1...3).contains(badge.count) && badge.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
}

/// Renames an account and changes its badge and colour. The id and the data folder stay as they are. Another account
/// that reads its sidebar layout from this one by label keeps doing so. The launcher is rebuilt by the caller.
/// Throws when the name is empty or already used, or the badge is not 1 to 3 letters or digits.
@discardableResult
public func updateAccountDetails(
    id: String, label: String, badge: String, color: BadgeColor, context: RunnerContext, now: Date = Date()
) throws -> AccountCopy {
    let clean: String
    do {
        clean = try LauncherNaming.sanitizedLabel(label)
    } catch {
        throw AccountEditError(message: "Enter a name for the account.")
    }
    guard isValidBadge(badge) else { throw AccountEditError(message: "The badge is 1 to 3 letters or digits.") }
    var result: AccountCopy?
    try editConfig(context: context, now: now) { config in
        guard let index = config.accounts.firstIndex(where: { $0.id == id }) else {
            throw AccountEditError(message: "No account named \(id) is in the account list.")
        }
        if config.accounts.contains(where: { $0.id != id && $0.label.lowercased() == clean.lowercased() }) {
            throw AccountEditError(message: "An account called \(clean) already exists.")
        }
        let old = config.accounts[index]
        if old.isDefault && old.label != clean {
            throw AccountEditError(message: "The main account keeps its name: the other accounts read it by that name.")
        }
        var updated = old
        updated.label = clean
        updated.badge = badge.uppercased()
        updated.color = color.rawValue
        config.accounts[index] = updated
        if old.label.lowercased() != clean.lowercased() {
            for other in config.accounts.indices {
                if let from = config.accounts[other].layoutFrom, from.lowercased() == old.label.lowercased() {
                    config.accounts[other].layoutFrom = clean
                }
            }
        }
        result = updated
    }
    return result!
}

/// Whether the sidebar sections (and pins) of the main account are copied into another account.
public enum SidebarSectionsMode: String, CaseIterable, Sendable {
    /// Copied on every sync (`layoutFrom` set, `layoutAuto` on).
    case always
    /// Copied only when the run asks for it (`layoutFrom` set, `layoutAuto` off).
    case ask
    /// Never copied (no `layoutFrom`).
    case never

    public init(for account: AccountCopy) {
        if account.layoutFrom == nil || account.layoutFrom?.isEmpty == true {
            self = .never
        } else {
            self = account.layoutAuto ? .always : .ask
        }
    }
}

/// Sets how an account gets the main account's sidebar sections. The source is the main account, by label. The main
/// account itself has no source, so it is refused.
@discardableResult
public func setSidebarSections(
    id: String, to mode: SidebarSectionsMode, context: RunnerContext, now: Date = Date()
) throws -> AccountCopy {
    try editAccount(id: id, context: context, now: now) { account, all in
        if account.isDefault {
            throw AccountEditError(message: "The main account is where the sections come from, so it has nothing to copy.")
        }
        switch mode {
        case .never:
            account.layoutFrom = nil
            account.layoutAuto = false
        case .always, .ask:
            guard let main = all.first(where: { $0.isDefault }) else {
                throw AccountEditError(message: "There is no main account to copy sections from.")
            }
            if account.layoutFrom?.isEmpty != false { account.layoutFrom = main.label }
            account.layoutAuto = mode == .always
        }
    }
}
