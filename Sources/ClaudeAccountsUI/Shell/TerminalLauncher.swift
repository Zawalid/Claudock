import AppKit
import Foundation

/// Opens Terminal on a command: the Terminal button of an account, Resume, and New session.
///
/// The command goes into a small `.command` file in the temporary folder, which Terminal runs. That needs no
/// permission prompt (no automation of Terminal) and nothing is written outside the temporary folder. The shell is a
/// login shell so the account commands in `~/.local/bin` and the profile are found, and it stays open after the command ends.
enum TerminalLauncher {
    enum Failure: Error, Equatable {
        case emptyCommand
        case multiLineCommand
        case terminalNotFound
    }

    /// The text of the file, or nil when `command` cannot be run safely as one line.
    static func script(command: String, directory: String?) -> String? {
        let line = command.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.contains("\n"), !line.contains("\r") else { return nil }
        var lines = ["#!/bin/zsh -il"]
        if let directory, !directory.trimmingCharacters(in: .whitespaces).isEmpty {
            let path = (directory as NSString).expandingTildeInPath
            lines.append("cd \(quote(path)) || exit 1")
        }
        lines.append(line)
        lines.append("exec \"$SHELL\" -l")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Single quotes around `text`, safe for any characters in it.
    static func quote(_ text: String) -> String {
        // Byte for byte: by default a quote with an accent glued to it is not counted as a quote.
        "'" + text.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'"
    }

    /// `text` as one word on one line of the script, whatever it holds: a command is a single line.
    static func quoteLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return quote(text) }
        var escaped = text
        for (from, to) in [("\\", "\\\\"), ("'", "\\'"), ("\r\n", "\\n"), ("\n", "\\n"), ("\r", "\\n")] {
            escaped = escaped.replacingOccurrences(of: from, with: to, options: .literal)
        }
        return "$'" + escaped + "'"
    }

    /// Writes the file into `folder` and returns its URL. The file is private to the user and can be run.
    static func write(command: String, directory: String?, into folder: URL) throws -> URL {
        guard let text = script(command: command, directory: directory) else {
            throw command.trimmingCharacters(in: .whitespaces).isEmpty ? Failure.emptyCommand : Failure.multiLineCommand
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(UUID().uuidString + ".command")
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    /// Whether the shell file defines `name` as an alias.
    static func defines(_ name: String, in profile: String) -> Bool {
        profile.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("alias \(name)=") }
    }

    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeAccountsTerminal", isDirectory: true)
    }

    @MainActor
    static func launch(command: String, directory: String?) throws {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw Failure.terminalNotFound
        }
        let file = try write(command: command, directory: directory, into: folder)
        NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        // Terminal has read the file by then.
        Task {
            try? await Task.sleep(for: .seconds(60))
            try? FileManager.default.removeItem(at: file)
        }
    }
}

extension AppModel {
    /// What runs in Terminal for an account: its command when the shell file defines it, and otherwise the line that
    /// command would run, so a button never runs a name the shell does not know. Empty when the account has none.
    func shellCommand(for id: String) -> String {
        let command = command(for: id)
        guard !command.isEmpty, let account = account(id: id), !account.isDefault,
              let dir = account.cliConfigDir, !dir.isEmpty else { return command }
        let profile = (try? String(contentsOf: dependencies.zshrc, encoding: .utf8)) ?? ""
        if TerminalLauncher.defines(command, in: profile) { return command }
        return "\(TerminalLauncher.quote(dependencies.enginePath)) ensure-cli \(TerminalLauncher.quote(account.id)) --quiet; "
            + "CLAUDE_CONFIG_DIR=\(TerminalLauncher.quote(resolvedPath(dir))) claude"
    }

    /// Opens Terminal and runs `command`, in `directory` when given; the toast says `named` when given.
    func openInTerminal(command: String, directory: String? = nil, named: String? = nil) {
        guard !command.trimmingCharacters(in: .whitespaces).isEmpty else {
            notify("That account has no Terminal command, so nothing was opened.")
            return
        }
        do {
            try TerminalLauncher.launch(command: command, directory: directory)
            notify("Opened Terminal with \(named ?? command)")
        } catch TerminalLauncher.Failure.terminalNotFound {
            copyToPasteboard(command, said: "Terminal was not found. Copied \(command) instead.")
        } catch {
            notify("Could not open Terminal. Copy the command and paste it instead.")
        }
    }
}
