import Foundation

// Plugins, marketplaces and MCP servers, read from each account's Claude Code folder:
//   <cli>/plugins/installed_plugins.json       what is installed, and where
//   <cli>/plugins/known_marketplaces.json      the marketplaces added, and where each was cloned
//   <cli>/settings.json                        `enabledPlugins`: which installed plugins are switched on
//   <cli>/.claude.json (and ~/.claude.json)    `mcpServers`: the servers added by the owner
// Reading changes nothing and never loads a secret: for a server only the names of its environment variables are
// kept, never their values, and headers are ignored. The one write here is the on/off switch of a plugin.

// MARK: - Types

/// A server as written in a configuration file.
public struct McpServerInfo: Equatable, Sendable {
    public var name: String
    /// "stdio", "http" or "sse".
    public var transport: String
    public var command: String?
    public var args: [String]
    public var url: String?
    /// The names of the environment variables, never their values.
    public var envKeys: [String]
    /// The entry sends headers, which may hold keys: they are never read.
    public var hasHeaders: Bool

    public init(name: String, transport: String, command: String? = nil, args: [String] = [], url: String? = nil, envKeys: [String] = [], hasHeaders: Bool = false) {
        self.name = name; self.transport = transport; self.command = command; self.args = args; self.url = url; self.envKeys = envKeys
        self.hasHeaders = hasHeaders
    }
}

public struct InstalledPluginInfo: Equatable, Sendable {
    /// `name@marketplace`.
    public var id: String
    public var name: String
    public var marketplace: String
    public var version: String
    public var installPath: String
    /// Switched on in this account's `settings.json`.
    public var enabled: Bool
    /// When this account installed it, when the list says so.
    public var installed: Date?

    public init(id: String, name: String, marketplace: String, version: String, installPath: String, enabled: Bool, installed: Date? = nil) {
        self.id = id; self.name = name; self.marketplace = marketplace; self.version = version; self.installPath = installPath; self.enabled = enabled
        self.installed = installed
    }
}

public struct KnownMarketplaceInfo: Equatable, Sendable {
    public var name: String
    /// "owner/repo", a git address or a folder, as the owner added it.
    public var source: String
    public var lastUpdated: Date?
    /// Where the marketplace was cloned, when it is on disk.
    public var location: String?
    /// The branch or tag it was added at, when it was not the default one.
    public var ref: String?

    public init(name: String, source: String, lastUpdated: Date? = nil, location: String? = nil, ref: String? = nil) {
        self.name = name; self.source = source; self.lastUpdated = lastUpdated; self.location = location; self.ref = ref
    }
}

/// A plugin a marketplace lists.
public struct ListedPluginInfo: Equatable, Sendable {
    public var name: String
    public var marketplace: String
    public var description: String
    public var version: String
    public var author: String
    /// The folder of the plugin when the marketplace holds it itself, for counting its parts.
    public var folder: String?

    public init(name: String, marketplace: String, description: String = "", version: String = "", author: String = "", folder: String? = nil) {
        self.name = name; self.marketplace = marketplace; self.description = description; self.version = version; self.author = author; self.folder = folder
    }
}

/// What is inside a plugin's folder.
public struct PluginContents: Equatable, Sendable {
    public var name: String
    public var description: String
    public var version: String
    public var author: String
    public var skills: [String]
    public var agents: [String]
    public var commands: [String]
    public var servers: [McpServerInfo]
    /// It brings something that works without being called (a hook, an output style, a language server), so the
    /// conversations cannot say whether it is used.
    public var runsByItself: Bool

    public init(name: String = "", description: String = "", version: String = "", author: String = "", skills: [String] = [], agents: [String] = [], commands: [String] = [], servers: [McpServerInfo] = [], runsByItself: Bool = false) {
        self.name = name; self.description = description; self.version = version; self.author = author
        self.skills = skills; self.agents = agents; self.commands = commands; self.servers = servers
        self.runsByItself = runsByItself
    }

    public var isEmpty: Bool { skills.isEmpty && agents.isEmpty && commands.isEmpty && servers.isEmpty }
}

public struct AccountPlugins: Equatable, Sendable {
    public var installed: [InstalledPluginInfo]
    public var marketplaces: [KnownMarketplaceInfo]
    /// The servers the owner added to this account (user scope).
    public var servers: [McpServerInfo]
    /// `settings.json` was there and could not be read as JSON; switching a plugin is refused.
    public var settingsUnreadable: Bool
    public var settingsPath: String?

    public init(installed: [InstalledPluginInfo] = [], marketplaces: [KnownMarketplaceInfo] = [], servers: [McpServerInfo] = [], settingsUnreadable: Bool = false, settingsPath: String? = nil) {
        self.installed = installed; self.marketplaces = marketplaces; self.servers = servers
        self.settingsUnreadable = settingsUnreadable; self.settingsPath = settingsPath
    }
}

// MARK: - Reading

private func jsonObject(at url: URL, limit: Int = 20_000_000) -> [String: Any]? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
          (attributes[.size] as? Int ?? 0) <= limit,
          let data = FileManager.default.contents(atPath: url.path)
    else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

private func cliFolder(of account: AccountCopy, home: URL) -> URL? {
    if let dir = account.cliConfigDir, !dir.isEmpty { return URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true) }
    return account.isDefault ? home.appendingPathComponent(".claude", isDirectory: true) : nil
}

private func isoDate(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
}

private func authorName(_ value: Any?) -> String {
    if let name = value as? String { return name }
    return ((value as? [String: Any])?["name"] as? String) ?? ""
}

/// One server entry. Anything that is not an object is skipped.
func parseMcpServers(_ value: Any?) -> [McpServerInfo] {
    guard let servers = value as? [String: Any] else { return [] }
    return servers.keys.sorted().compactMap { name in
        guard let entry = servers[name] as? [String: Any] else { return nil }
        let url = entry["url"] as? String
        let declared = (entry["type"] as? String)?.lowercased()
        let transport = declared ?? (url != nil ? "http" : "stdio")
        let env = (entry["env"] as? [String: Any]).map { Array($0.keys).sorted() } ?? []
        return McpServerInfo(
            name: name, transport: transport, command: entry["command"] as? String,
            args: (entry["args"] as? [Any])?.compactMap { $0 as? String } ?? [], url: url, envKeys: env,
            hasHeaders: !((entry["headers"] as? [String: Any])?.isEmpty ?? true)
        )
    }
}

/// The servers of `.mcp.json` files: `{"mcpServers": {...}}`, or the map itself at the top (plugins write both).
func parseMcpFile(at url: URL) -> [McpServerInfo] {
    guard let object = jsonObject(at: url, limit: 1_000_000) else { return [] }
    if let servers = object["mcpServers"] { return parseMcpServers(servers) }
    return parseMcpServers(object)
}

/// The servers added to an account by its owner. Both files Claude Code may keep them in are read, the one in the
/// account's own folder first.
public func readUserMcpServers(for account: AccountCopy, home: URL) -> [McpServerInfo] {
    var files: [URL] = []
    if let folder = cliFolder(of: account, home: home) { files.append(folder.appendingPathComponent(".claude.json")) }
    if account.isDefault { files.append(home.appendingPathComponent(".claude.json")) }
    var seen = Set<String>()
    var result: [McpServerInfo] = []
    for file in files {
        guard let object = jsonObject(at: file) else { continue }
        for server in parseMcpServers(object["mcpServers"]) where seen.insert(server.name).inserted { result.append(server) }
    }
    return result.sorted { $0.name < $1.name }
}

public func readAccountPlugins(for account: AccountCopy, home: URL) -> AccountPlugins {
    var result = AccountPlugins(installed: [], marketplaces: [], servers: readUserMcpServers(for: account, home: home), settingsUnreadable: false, settingsPath: nil)
    guard let folder = cliFolder(of: account, home: home) else { return result }
    let settingsURL = folder.appendingPathComponent("settings.json")
    var enabled: [String: Bool] = [:]
    if FileManager.default.fileExists(atPath: settingsURL.path) {
        result.settingsPath = settingsURL.path
        if let settings = jsonObject(at: settingsURL, limit: 5_000_000) {
            enabled = (settings["enabledPlugins"] as? [String: Any])?.compactMapValues { $0 as? Bool } ?? [:]
        } else {
            result.settingsUnreadable = true
        }
    }

    let plugins = folder.appendingPathComponent("plugins", isDirectory: true)
    if let object = jsonObject(at: plugins.appendingPathComponent("installed_plugins.json"), limit: 5_000_000),
       let map = object["plugins"] as? [String: Any] {
        for id in map.keys.sorted() {
            let entries: [[String: Any]]
            if let list = map[id] as? [[String: Any]] { entries = list } else if let one = map[id] as? [String: Any] { entries = [one] } else { continue }
            guard let entry = entries.first(where: { ($0["scope"] as? String) == "user" }) ?? entries.first else { continue }
            let parts = id.split(separator: "@", maxSplits: 1).map(String.init)
            result.installed.append(InstalledPluginInfo(
                id: id, name: parts[0], marketplace: parts.count > 1 ? parts[1] : "",
                version: (entry["version"] as? String) ?? "", installPath: (entry["installPath"] as? String) ?? "",
                enabled: enabled[id] == true, installed: isoDate(entry["installedAt"])
            ))
        }
    }

    if let object = jsonObject(at: plugins.appendingPathComponent("known_marketplaces.json"), limit: 2_000_000) {
        for name in object.keys.sorted() {
            guard let entry = object[name] as? [String: Any] else { continue }
            let source = entry["source"] as? [String: Any]
            let address = (source?["repo"] as? String) ?? (source?["url"] as? String) ?? (source?["path"] as? String) ?? ""
            var location = entry["installLocation"] as? String
            if location == nil {
                let guess = plugins.appendingPathComponent("marketplaces/\(name)").path
                if FileManager.default.fileExists(atPath: guess) { location = guess }
            }
            result.marketplaces.append(KnownMarketplaceInfo(
                name: name, source: address, lastUpdated: isoDate(entry["lastUpdated"]), location: location, ref: source?["ref"] as? String
            ))
        }
    }
    return result
}

/// The plugins a marketplace lists, from its cloned `.claude-plugin/marketplace.json`. At most 500.
public func readMarketplaceListing(_ marketplace: KnownMarketplaceInfo) -> [ListedPluginInfo] {
    guard let location = marketplace.location else { return [] }
    let root = URL(fileURLWithPath: location, isDirectory: true)
    guard let object = jsonObject(at: root.appendingPathComponent(".claude-plugin/marketplace.json"), limit: 5_000_000),
          let list = object["plugins"] as? [[String: Any]]
    else { return [] }
    return list.prefix(500).compactMap { entry in
        guard let name = entry["name"] as? String, !name.isEmpty else { return nil }
        var folder: String?
        if let source = entry["source"] as? String, source.hasPrefix("./") {
            folder = root.appendingPathComponent(String(source.dropFirst(2))).path
        }
        return ListedPluginInfo(
            name: name, marketplace: marketplace.name, description: (entry["description"] as? String) ?? "",
            version: (entry["version"] as? String) ?? "", author: authorName(entry["author"]) .isEmpty ? authorName(object["owner"]) : authorName(entry["author"]),
            folder: folder
        )
    }
}

/// What a plugin folder holds: its manifest, and the skills, agents, commands and servers it brings.
public func readPluginContents(at path: String) -> PluginContents {
    let root = URL(fileURLWithPath: path, isDirectory: true)
    let fm = FileManager.default
    let manifest = jsonObject(at: root.appendingPathComponent(".claude-plugin/plugin.json"), limit: 1_000_000) ?? [:]
    func names(_ folder: String, folders: Bool) -> [String] {
        let url = root.appendingPathComponent(folder, isDirectory: true)
        let entries = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        if folders { return entries.filter { fm.fileExists(atPath: url.appendingPathComponent($0).appendingPathComponent("SKILL.md").path) } }
        return entries.filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }
    }
    var servers = parseMcpServers(manifest["mcpServers"])
    for server in parseMcpFile(at: root.appendingPathComponent(".mcp.json")) where !servers.contains(where: { $0.name == server.name }) {
        servers.append(server)
    }
    return PluginContents(
        name: (manifest["name"] as? String) ?? root.lastPathComponent, description: (manifest["description"] as? String) ?? "",
        version: (manifest["version"] as? String) ?? "", author: authorName(manifest["author"]),
        skills: names("skills", folders: true), agents: names("agents", folders: false), commands: names("commands", folders: false),
        servers: servers.sorted { $0.name < $1.name },
        runsByItself: ["hooks", "outputStyles", "lspServers"].contains { manifest[$0] != nil }
            || ["hooks/hooks.json", "output-styles", ".lsp.json", "themes", "monitors"].contains { fm.fileExists(atPath: root.appendingPathComponent($0).path) }
    )
}

// MARK: - Writing

/// Switches an installed plugin on or off in the account's `settings.json`, changing nothing else in it.
@discardableResult
public func setPluginEnabled(_ id: String, enabled: Bool, in account: AccountCopy, backup: BackupSession, home: URL) throws -> LibraryWriteResult {
    guard !id.isEmpty, id.count < 200, !id.contains("\n") else { throw LibraryError.invalidName(id) }
    return try setSetting(id, to: enabled, in: "enabledPlugins", of: account, backup: backup, home: home)
}

/// The skills of an account that `skillOverrides` in its `settings.json` switches off, by folder name.
public func readSkillsOff(for account: AccountCopy, home: URL) -> Set<String> {
    guard let folder = cliFolder(of: account, home: home),
          let settings = jsonObject(at: folder.appendingPathComponent("settings.json"), limit: 5_000_000),
          let map = settings["skillOverrides"] as? [String: Any]
    else { return [] }
    return Set(map.compactMap { $0.value as? String == "off" ? $0.key : nil })
}

/// Switches one of the account's own skills off, or back on, through `skillOverrides`. The skill's files stay where
/// they are. Skills that come with a plugin are not affected by this setting; their plugin is what switches them.
@discardableResult
public func setSkillEnabled(_ name: String, enabled: Bool, in account: AccountCopy, backup: BackupSession, home: URL) throws -> LibraryWriteResult {
    guard !name.isEmpty, name.count < 200, !name.contains("\n"), !name.contains("/") else { throw LibraryError.invalidName(name) }
    // Claude Code takes a skill that is not listed as on, so switching it on removes the line.
    return try setSetting(name, to: enabled ? nil : "off", in: "skillOverrides", of: account, backup: backup, home: home)
}

/// Sets or removes one entry of one object in the account's `settings.json`.
private func setSetting(_ name: String, to value: Any?, in section: String, of account: AccountCopy, backup: BackupSession, home: URL) throws -> LibraryWriteResult {
    try editSettings(of: account, backup: backup, home: home) { settings in
        var map: [String: Any] = [:]
        if let current = settings[section] {
            guard let object = current as? [String: Any] else { throw LibraryError.notAFile("\(section) in settings.json") }
            map = object
        }
        // Nothing to remove: the file is left as it is.
        if value == nil, map[name] == nil { return false }
        map[name] = value
        settings[section] = map.isEmpty ? nil : map
        return true
    }
}

// MARK: - How long conversations are kept

/// How long Claude Code keeps an account's conversations from Terminal: `cleanupPeriodDays` in its `settings.json`.
/// The Claude app's own conversations are not deleted by it.
public enum Retention: Equatable, Sendable {
    /// Nothing is written, so Claude Code's own 30 days apply.
    case standard
    case days(Int)
    /// Written, but not a whole number of at least 1, which Claude Code does not accept.
    case notValid
    /// `settings.json` is there and cannot be read as JSON.
    case unreadable

    public static let standardDays = 30

    /// The number of days that applies, when one can be told.
    public var effectiveDays: Int? {
        switch self {
        case .standard: Self.standardDays
        case .days(let days): days
        case .notValid, .unreadable: nil
        }
    }
}

private let retentionKey = "cleanupPeriodDays"

/// Nil when the account has no Claude Code folder.
public func readRetention(for account: AccountCopy, home: URL) -> Retention? {
    guard let folder = cliFolder(of: account, home: home) else { return nil }
    let url = folder.appendingPathComponent("settings.json")
    guard FileManager.default.fileExists(atPath: url.path) else { return .standard }
    guard let settings = jsonObject(at: url, limit: 5_000_000) else { return .unreadable }
    guard let value = settings[retentionKey] else { return .standard }
    // JSON's true and false arrive as numbers too.
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let days = value as? Int, days >= 1 else { return .notValid }
    return .days(days)
}

/// Writes how long the account keeps conversations; nil goes back to Claude Code's own 30 days by removing the line.
@discardableResult
public func setRetention(days: Int?, in account: AccountCopy, backup: BackupSession, home: URL) throws -> LibraryWriteResult {
    try editSettings(of: account, backup: backup, home: home) { settings in
        if days == nil, settings[retentionKey] == nil { return false }
        settings[retentionKey] = days
        return true
    }
}

/// Changes the account's `settings.json`. `edit` says whether anything changed; if not, the file is left alone.
///
/// Refuses when the file is a link (it would change another account too) or exists but is not valid JSON. The file is
/// backed up first; a file that did not exist is recorded as added. Keys are written sorted and indented, as Claude
/// Code writes them.
private func editSettings(of account: AccountCopy, backup: BackupSession, home: URL, _ edit: (inout [String: Any]) throws -> Bool) throws -> LibraryWriteResult {
    guard let folder = cliFolder(of: account, home: home) else { throw LibraryError.noCLIFolder }
    let fm = FileManager.default
    let url = folder.appendingPathComponent("settings.json")
    var settings: [String: Any] = [:]
    let existed = (try? fm.attributesOfItem(atPath: url.path)) != nil
    if existed {
        if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil { throw LibraryError.folderIsLinked("settings.json") }
        guard let data = fm.contents(atPath: url.path), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw LibraryError.notAFile("settings.json")
        }
        settings = object
    }
    guard try edit(&settings) else { return LibraryWriteResult(changed: []) }
    let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    if existed { try backup.backupAndRecordRefresh(url) } else { backup.recordAdded(url) }
    try backup.finish()
    try (data + Data("\n".utf8)).write(to: url, options: .atomic)
    return LibraryWriteResult(changed: [url.path])
}

/// The servers written in `<folder>/.mcp.json`, with their commands and addresses (never their variable values).
public func readProjectMcpServers(at folder: String) -> [McpServerInfo] {
    parseMcpFile(at: URL(fileURLWithPath: folder).appendingPathComponent(".mcp.json"))
}
