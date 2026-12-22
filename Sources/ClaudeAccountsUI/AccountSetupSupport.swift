import AppKit
import Foundation
import ClaudeAccountsCore

// Pieces shared by the add, remove and backup flows: the launcher builder, the bundled helper tools, the folder
// chooser, the app's own settings file, and a line diff for showing shell file changes.

/// Builds the launcher app of a new account into a folder and returns the bundle.
public struct LauncherBuilding: Sendable {
    public var build: @Sendable (_ account: AccountCopy, _ folder: URL) throws -> URL

    public init(build: @escaping @Sendable (AccountCopy, URL) throws -> URL) {
        self.build = build
    }

    /// The engine's `buildLauncher`, with the launcher template shipped with the app and Claude in `/Applications`.
    /// The launcher calls `engine` when given (the stable `~/.local/bin/claude-accounts` link when installed, see
    /// `AppDependencies.enginePath`), else the `claude-accounts` shipped with the app. An existing bundle it
    /// replaces goes through `remover`.
    public static func live(remover: @escaping @Sendable (URL) throws -> Void, engine preferred: URL? = nil) -> LauncherBuilding {
        LauncherBuilding { account, folder in
            guard let template = HelperTools.launcherTemplate else {
                throw LauncherError.templateMissing("ClaudeLauncher next to the app")
            }
            guard let engine = preferred ?? HelperTools.engine else {
                throw LauncherError.templateMissing("claude-accounts next to the app")
            }
            return try buildLauncher(
                for: account, templateBinary: template, engine: engine,
                claudeApp: URL(fileURLWithPath: LauncherNaming.defaultClaudeAppPath, isDirectory: true),
                into: folder, remover: remover
            )
        }
    }
}

/// The executables the app ships with: `Contents/Helpers/<name>` or `Contents/Resources/<name>` in the app bundle
/// (`scripts/bundle.sh` puts the tool in Helpers and the launcher template in Resources), or next to the app's own
/// executable when it runs from a build folder.
public enum HelperTools {
    public static var launcherTemplate: URL? { find("ClaudeLauncher") }
    public static var engine: URL? { find("claude-accounts") }

    /// The running app bundle, or nil when the app runs from a build folder.
    public static var appBundle: URL? {
        Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleURL : nil
    }

    static func find(_ name: String) -> URL? {
        var candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/\(name)"),
        ]
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent(name))
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

/// The open panel for picking a folder.
@MainActor
public enum FolderChooser {
    public static func choose(prompt: String, startingAt start: URL?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = prompt
        panel.directoryURL = start
        let response = await panel.begin()
        return response == .OK ? panel.url : nil
    }
}

/// What the app remembers between launches, in its own support folder.
public struct AppSettings: Codable, Equatable, Sendable {
    public var snapshotDestination: String?
    public var transcriptsDestination: String?
    public var transcriptsEnabled: Bool
    /// When the last transcripts copy finished (transcript backups keep no manifest of their own).
    public var lastTranscriptBackup: Date?
    /// What backups leave out. Missing means nothing is left out, so new accounts and kinds are backed up.
    public var backupLeavesOutAccounts: [String]?
    public var backupLeavesOutKinds: [String]?
    /// Back up once a day while the app is open. Missing means off.
    public var automaticBackups: Bool?
    /// How many snapshots an automatic backup leaves. Missing means 14.
    public var keepBackups: Int?

    public init(
        snapshotDestination: String? = nil, transcriptsDestination: String? = nil,
        transcriptsEnabled: Bool = false, lastTranscriptBackup: Date? = nil
    ) {
        self.snapshotDestination = snapshotDestination
        self.transcriptsDestination = transcriptsDestination
        self.transcriptsEnabled = transcriptsEnabled
        self.lastTranscriptBackup = lastTranscriptBackup
    }

    /// The file's settings, or the defaults when it is missing or unreadable.
    public static func load(from url: URL) -> AppSettings {
        guard let data = try? Data(contentsOf: url) else { return AppSettings() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

/// One line of a shown change.
public struct DiffLine: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case added
        case removed
        case same
    }

    public var kind: Kind
    public var text: String
    /// Position in the diff, for lists.
    public var id: Int

    public init(kind: Kind, text: String, id: Int) {
        self.kind = kind
        self.text = text
        self.id = id
    }

    /// `+ text`, `- text` or `  text`.
    public var marked: String {
        switch kind {
        case .added: "+ " + text
        case .removed: "- " + text
        case .same: "  " + text
        }
    }
}

enum LineDiff {
    /// The lines of `old` and `new` in order, marked by a longest common subsequence.
    static func diff(old: [String], new: [String]) -> [DiffLine] {
        let n = old.count
        let m = new.count
        var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = old[i] == new[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var result: [DiffLine] = []
        var i = 0
        var j = 0
        func add(_ kind: DiffLine.Kind, _ text: String) {
            result.append(DiffLine(kind: kind, text: text, id: result.count))
        }
        while i < n || j < m {
            if i < n, j < m, old[i] == new[j] {
                add(.same, old[i]); i += 1; j += 1
            } else if j < m, i == n || table[i][j + 1] >= table[i + 1][j] {
                add(.added, new[j]); j += 1
            } else {
                add(.removed, old[i]); i += 1
            }
        }
        return result
    }
}

/// The managed alias block as it is in the shell file now and as it would be written.
struct AliasChange: Equatable, Sendable {
    /// The block now in the file, markers included; empty when there is none.
    var current: [String]
    /// The block `applyAliasBlock` would write; empty when no account gets an alias.
    var proposed: [String]
    /// Why the current block could not be read (the file is unreadable or its markers are damaged).
    var problem: String?
    /// Alias and function names the shell file defines outside the managed block.
    var outsideNames: Set<String> = []

    var diff: [DiffLine] { LineDiff.diff(old: current, new: proposed) }
    var changes: Bool { current != proposed }

    /// Names the new block would define that the file already defines outside it, sorted. The later
    /// definition wins in the shell, so these would quietly change meaning.
    var conflicts: [String] {
        proposed.compactMap(ShellFile.definedName(in:)).filter(outsideNames.contains).sorted()
    }

    /// Reads the shell file (through a symlink) and works out the change. Writes nothing.
    static func compute(accounts: [AccountCopy], enginePath: String, zshrc: URL, home: URL) -> AliasChange {
        var proposed: [String] = []
        var problem: String?
        do {
            let block = try previewAliasBlock(accounts: accounts, enginePath: enginePath, home: home)
            proposed = block.isEmpty ? [] : block.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
        } catch {
            problem = error.localizedDescription
        }
        let file = ShellFile.read(zshrc)
        return AliasChange(
            current: file.block, proposed: proposed, problem: problem ?? file.problem, outsideNames: file.outsideNames
        )
    }
}

/// The shell file as the alias step sees it: the managed block and the names defined around it. Read only.
struct ShellFile: Sendable {
    /// The managed block, markers included; empty when there is none.
    var block: [String] = []
    /// Alias and function names defined outside the block.
    var outsideNames: Set<String> = []
    var problem: String?

    /// A missing file is an empty one. Damaged markers leave `block` empty and set `problem`; every line then
    /// counts as outside.
    static func read(_ zshrc: URL) -> ShellFile {
        let data: Data
        do {
            data = try Data(contentsOf: zshrc.resolvingSymlinksInPath())
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ShellFile()
        } catch {
            return ShellFile(problem: "cannot read \(zshrc.path): \(error.localizedDescription)")
        }
        let lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasSuffix("\r") ? String($0.dropLast()) : String($0) }
        let starts = lines.indices.filter { lines[$0] == aliasBlockStartMarker }
        let ends = lines.indices.filter { lines[$0] == aliasBlockEndMarker }
        if starts.isEmpty, ends.isEmpty {
            return ShellFile(outsideNames: Set(lines.compactMap(definedName(in:))))
        }
        guard starts.count == 1, ends.count == 1, let first = starts.first, let last = ends.first, first < last else {
            return ShellFile(
                outsideNames: Set(lines.compactMap(definedName(in:))),
                problem: "the claude-accounts block in \(zshrc.path) is damaged, so it cannot be changed"
            )
        }
        let outside = lines[..<first] + lines[(last + 1)...]
        return ShellFile(block: Array(lines[first...last]), outsideNames: Set(outside.compactMap(definedName(in:))))
    }

    /// The name a line defines: `alias NAME=...`, `NAME() ...` or `function NAME ...`. Nil for other lines.
    static func definedName(in line: String) -> String? {
        var rest = Substring(line).drop { $0 == " " || $0 == "\t" }
        if rest.hasPrefix("alias"), let next = rest.dropFirst(5).first, next == " " || next == "\t" {
            rest = rest.dropFirst(5).drop { $0 == " " || $0 == "\t" }
            let name = rest.prefix(while: isNameCharacter)
            return !name.isEmpty && rest.dropFirst(name.count).first == "=" ? String(name) : nil
        }
        if rest.hasPrefix("function"), let next = rest.dropFirst(8).first, next == " " || next == "\t" {
            let name = rest.dropFirst(8).drop { $0 == " " || $0 == "\t" }.prefix(while: isNameCharacter)
            return name.isEmpty ? nil : String(name)
        }
        let name = rest.prefix(while: isNameCharacter)
        guard !name.isEmpty else { return nil }
        return rest.dropFirst(name.count).drop { $0 == " " || $0 == "\t" }.hasPrefix("()") ? String(name) : nil
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "_" || character == "-" || character == ".")
    }
}

/// The account list could not be copied aside, so it is not rewritten.
struct ConfigBackupFailed: LocalizedError {
    var folder: String
    var reason: String
    var errorDescription: String? {
        "The account list could not be backed up to \(folder), so nothing was changed: \(reason)"
    }
}

/// Copies `config.json` as it is now into `dir` as `<yyyyMMdd-HHmmss>-config.json` (with `-2`, `-3`, ... when
/// that name is taken), before the caller rewrites it. Returns nil when there is no file yet. Throws
/// `ConfigBackupFailed` when the copy cannot be made, and then nothing may be written.
func backUpConfig(_ config: URL, into dir: URL, now: Date) throws -> URL? {
    guard exists(config) else { return nil }
    do {
        let data = try Data(contentsOf: config)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        var attempt = 1
        while true {
            let name = attempt == 1 ? "\(stamp)-config.json" : "\(stamp)-\(attempt)-config.json"
            let target = dir.appendingPathComponent(name)
            do {
                try data.write(to: target, options: .withoutOverwriting)
                return target
            } catch let error as CocoaError where error.code == .fileWriteFileExists && attempt < 100 {
                attempt += 1
            }
        }
    } catch {
        throw ConfigBackupFailed(folder: dir.path, reason: error.localizedDescription)
    }
}

/// `n` with a singular or plural noun.
func counted(_ n: Int, _ noun: String) -> String {
    "\(n) \(noun)\(n == 1 ? "" : "s")"
}
