import AppKit
import Foundation
import ServiceManagement
import UniformTypeIdentifiers
import ClaudeAccountsCore

/// What the shell file holds for this app, read only.
struct ShellProfileState: Equatable {
    var path: String
    /// Accounts that get a command, by command name.
    var wanted: [String]
    /// The ones this app's own lines define now.
    var present: [String]
    /// The lines that adding would write.
    var preview: String
    /// Aliases someone wrote by hand, which the app's lines would override.
    var handWritten: [String]
    var problem: String?

    /// The app's lines are in the file, whatever they say.
    var hasBlock = false
    /// They say what adding would write today.
    var isCurrent = false

    var isComplete: Bool { !wanted.isEmpty && isCurrent }
    var hasAny: Bool { hasBlock }
}

extension AppModel {
    // MARK: Read only and the default account

    /// Applies the settings the rest of the app depends on.
    func applySettings() {
        let settings = workspace.settings
        let fallback = accounts.contains { $0.id == settings.defaultAccount } ? settings.defaultAccount : nil
        if writeGate.pausedByUser != settings.readOnly { writeGate.pausedByUser = settings.readOnly }
        if workspace.sessions.fallbackAccount != fallback { workspace.sessions.fallbackAccount = fallback }
    }

    /// The page to show when the window opens. `last` is the one remembered from the previous run.
    func startPage(last: String) -> Selection? {
        let openAt = workspace.settings.openAt
        return Selection(storageValue: openAt == "last" ? last : openAt)
    }

    func applyStoredTheme() { workspace.settings.applyTheme() }

    // MARK: Start at login

    var startsAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setStartsAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            notify("macOS did not change it: \(error.localizedDescription)")
        }
        if SMAppService.mainApp.status == .requiresApproval {
            notify("Allow it in System Settings, under General, Login Items.")
        }
    }

    // MARK: Terminal commands

    func shellProfile() -> ShellProfileState {
        let url = dependencies.zshrc
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let wanted = accounts.compactMap { aliasName(for: $0) }
        // Only the lines between the app's markers count: an alias written by hand is not the app's to report or remove.
        let block = managedBlockRange(in: text).map { range in
            text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                .filter { range.contains($0.offset + 1) }
                .map { $0.element.hasSuffix("\r") ? String($0.element.dropLast()) : String($0.element) }
        }
        var state = ShellProfileState(
            path: (url.path as NSString).abbreviatingWithTildeInPath, wanted: wanted,
            present: wanted.filter { name in block?.contains { $0.hasPrefix("alias \(name)=") } == true }, preview: "",
            handWritten: findHandWrittenClaudeAliases(in: text).map(\.name)
        )
        state.hasBlock = block != nil
        do {
            state.preview = try previewAliasBlock(accounts: accounts, enginePath: dependencies.enginePath, home: dependencies.context.home)
            state.isCurrent = block.map { $0.joined(separator: "\n") + "\n" == state.preview } ?? false
        } catch {
            state.problem = error.localizedDescription
        }
        return state
    }

    /// Writes or removes this app's lines in the shell file, after the person confirmed. The file is backed up first.
    func writeShellProfile(add: Bool) async {
        let accounts = accounts
        let engine = dependencies.enginePath
        let zshrc = dependencies.zshrc
        let backups = dependencies.zshrcBackupDir
        let home = dependencies.context.home
        var text = ""
        let refused = await writeGate.perform(add ? "Adding the Terminal commands" : "Removing the Terminal commands") {
            do {
                let changed = add
                    ? try applyAliasBlock(accounts: accounts, enginePath: engine, zshrc: zshrc, backupDir: backups, home: home)
                    : try removeAliasBlock(zshrc: zshrc, backupDir: backups, home: home)
                if !changed { text = "The file already is that way. Nothing was changed." }
                else { text = add ? "Added. New Terminal windows find the commands. The file was backed up first." : "Removed. The file was backed up first." }
            } catch {
                text = error.localizedDescription
            }
        }
        notify(refused ?? text)
        settingsRevision += 1
    }

    // MARK: Files and export

    var appFolderPath: String { dependencies.context.supportDir.path }
    var changeBackupsPath: String { dependencies.context.backupsRoot.path }
    var enginePathText: String { dependencies.enginePath }

    /// The settings of this app as JSON. Accounts, conversations and sign-ins are not in it.
    func exportedSettings() -> Data {
        let settings = workspace.settings
        let values: [String: Any] = [
            "theme": settings.theme.rawValue, "showCounts": settings.showCounts, "openAt": settings.openAt,
            "defaultAccount": settings.defaultAccount, "readOnly": settings.readOnly, "startAtLogin": startsAtLogin,
        ]
        return (try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "claude-accounts-settings.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try exportedSettings().write(to: url, options: .atomic)
            notify("Saved the settings to \(url.lastPathComponent)")
        } catch {
            notify("Could not save the file: \(error.localizedDescription)")
        }
    }
}
