import Foundation

public struct AccountCopy: Codable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var badge: String
    public var isDefault: Bool
    public var dataDir: String
    public var cliConfigDir: String?
    public var layoutFrom: String?
    public var layoutAuto: Bool
    /// Folder holding this copy's `local_*.json` records. When nil it is discovered; see `resolveSessionsDir`.
    public var sessionsDir: String?
    /// The account's colour, one of `BadgeColor`'s names. When nil, `BadgeColor.resolve(for:)` picks a stable one.
    public var color: String?
    /// True when this account was set up without the main account's skills: the command's `ensure-cli` run then
    /// leaves its `skills` folder alone instead of linking every skill again.
    public var keepsOwnSkills: Bool?

    public init(
        id: String,
        label: String,
        badge: String,
        isDefault: Bool,
        dataDir: String,
        cliConfigDir: String? = nil,
        layoutFrom: String? = nil,
        layoutAuto: Bool = false,
        sessionsDir: String? = nil,
        color: String? = nil,
        keepsOwnSkills: Bool? = nil
    ) {
        self.id = id
        self.label = label
        self.badge = badge
        self.isDefault = isDefault
        self.dataDir = dataDir
        self.cliConfigDir = cliConfigDir
        self.layoutFrom = layoutFrom
        self.layoutAuto = layoutAuto
        self.sessionsDir = sessionsDir
        self.color = color
        self.keepsOwnSkills = keepsOwnSkills
    }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var accounts: [AccountCopy]
    public var enginePath: String?

    public init(accounts: [AccountCopy], enginePath: String? = nil) {
        self.accounts = accounts
        self.enginePath = enginePath
    }
}

public func loadConfig(at url: URL) throws -> AppConfig {
    let data = try Data(contentsOf: url)
    return try JSONDecoder().decode(AppConfig.self, from: data)
}

public func saveConfig(_ config: AppConfig, to url: URL) throws {
    try writeJSONAtomically(config, to: url)
}

/// Encodes first, then writes atomically, so a failed encode never touches an existing file.
func writeJSONAtomically<T: Encodable>(_ value: T, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try data.write(to: url, options: .atomic)
}

private struct LegacyCopies: Decodable {
    struct Entry: Decodable {
        var name: String
        var `default`: Bool?
        var data: String
        var sessionsDir: String?
        var layoutFrom: String?
        var layoutAuto: Bool?
    }
    var copies: [Entry]
}

/// Reads the old `copies.json` and converts it. `~` is expanded using `home` in both `data` and `sessionsDir`.
///
/// The old list has no command line folder, so it is filled in from the old setup: see `linkExistingCommandFolders`.
public func importLegacyCopies(from copiesJSON: URL, home: URL = Paths.home) throws -> AppConfig {
    let data = try Data(contentsOf: copiesJSON)
    let legacy = try JSONDecoder().decode(LegacyCopies.self, from: data)
    let accounts = legacy.copies.map { entry in
        AccountCopy(
            id: entry.name.lowercased(),
            label: entry.name,
            badge: entry.name.first.map { String($0).uppercased() } ?? "",
            isDefault: entry.default ?? false,
            dataDir: Paths.expandTilde(entry.data, home: home),
            cliConfigDir: nil,
            layoutFrom: entry.layoutFrom,
            layoutAuto: entry.layoutAuto ?? false,
            sessionsDir: entry.sessionsDir.map { Paths.expandTilde($0, home: home) }
        )
    }
    return AppConfig(accounts: linkExistingCommandFolders(accounts, home: home))
}

/// The old scripts kept the terminal side apart from `copies.json`: a folder `~/.claude-account<N>` opened by a
/// hand-written `alias claude<N>` in `~/.zshrc`, numbered from 2 like the extra accounts in the list. An account
/// gets that folder only when both exist, so its command is one the terminal really has. Reads only.
private func linkExistingCommandFolders(_ accounts: [AccountCopy], home: URL) -> [AccountCopy] {
    guard let data = FileManager.default.contents(atPath: home.appendingPathComponent(".zshrc").path) else { return accounts }
    let defined = Set(findHandWrittenClaudeAliases(in: String(decoding: data, as: UTF8.self)).map(\.name))
    var number = 1
    return accounts.map { account in
        guard !account.isDefault else { return account }
        number += 1
        let folder = home.appendingPathComponent(".claude-account\(number)", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard defined.contains("claude\(number)"),
              FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return account }
        var linked = account
        linked.cliConfigDir = folder.path
        return linked
    }
}

/// The folder with this copy's session records, or nil when the copy is not signed in yet.
///
/// An explicit `sessionsDir` wins (`~` expanded). Otherwise the folders `<dataDir>/claude-code-sessions/<accountId>/<orgId>`
/// are looked at: one folder is used as is, and when there are several the one holding the most recently
/// modified `local_*.json` wins (a folder with no records ranks last, and is only chosen when all are empty).
public func resolveSessionsDir(for copy: AccountCopy, home: URL = Paths.home) -> URL? {
    if let explicit = copy.sessionsDir, !explicit.isEmpty {
        return URL(fileURLWithPath: Paths.expandTilde(explicit, home: home), isDirectory: true)
    }
    let fm = FileManager.default
    let base = URL(fileURLWithPath: Paths.expandTilde(copy.dataDir, home: home), isDirectory: true)
        .appendingPathComponent("claude-code-sessions", isDirectory: true)

    // Children are built from the names, so paths keep the caller's prefix (no /private resolution).
    func subfolders(of dir: URL) -> [URL] {
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted()
        return names
            .map { dir.appendingPathComponent($0, isDirectory: true) }
            .filter {
                var isDirectory: ObjCBool = false
                return fm.fileExists(atPath: $0.path, isDirectory: &isDirectory) && isDirectory.boolValue
            }
    }

    let candidates = subfolders(of: base).flatMap { subfolders(of: $0) }
    if candidates.count <= 1 { return candidates.first }

    func newestRecord(in dir: URL) -> Date {
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return names
            .filter { $0.hasPrefix("local_") && $0.hasSuffix(".json") }
            .compactMap { try? fm.attributesOfItem(atPath: dir.appendingPathComponent($0).path)[.modificationDate] as? Date }
            .max() ?? .distantPast
    }

    return candidates.max { newestRecord(in: $0) < newestRecord(in: $1) }
}
