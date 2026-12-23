import Foundation
import ClaudeAccountsCore

/// One plugin, skill or MCP server, with when the conversations last called it.
struct UnusedItem: Identifiable, Hashable, Sendable {
    enum Kind: Int, Sendable, CaseIterable { case plugin, skill, server }

    enum State: Hashable, Sendable {
        /// Switched on somewhere and not called for `RealUnused.days` days.
        case unused
        case used
        /// Switched off on every account that has it.
        case off
        /// The conversations cannot say: the reason, in words.
        case unknown(String)
    }

    var kind: Kind
    /// The plugin's id, the skill's folder name or the server's name.
    var ref: String
    var name: String
    var origin = ""
    var adds: String
    var lastUsed: Date?
    var state: State
    /// The accounts it is switched on in, and the ones that have it at all.
    var on: Set<String>
    var present: Set<String>

    var id: String { "\(kind)/\(ref)" }
}

/// Puts what the accounts hold next to what their conversations called. Pure: nothing here touches the disk.
enum RealUnused {
    static let days = 30

    struct Input {
        var plugins: [LibraryPlugin]
        var skills: [LibraryItem]
        var servers: [McpServer]
        var skillsOff: [String: Set<String>]
        var use: ToolUse
    }

    static func build(_ input: Input, now: Date) -> [UnusedItem] {
        let window = Double(days * 86_400)

        func item(_ kind: UnusedItem.Kind, ref: String, name: String, origin: String = "", adds: String, keys: [String],
                  prefixes: [String] = [], on: Set<String>, present: Set<String>, added: Date? = nil, silent: String? = nil) -> UnusedItem {
            var times = keys.compactMap { input.use.last[$0] }
            if !prefixes.isEmpty {
                times += input.use.last.filter { key, _ in prefixes.contains { key.hasPrefix($0) } }.map(\.value)
            }
            let last = times.max().map { Date(timeIntervalSince1970: TimeInterval($0)) }
            let state: UnusedItem.State
            if on.isEmpty { state = .off }
            else if let last, now.timeIntervalSince(last) <= window { state = .used }
            else if let silent { state = .unknown(silent) }
            else if let added, now.timeIntervalSince(added) < window { state = .unknown("Added \(ago(added, now: now).lowercased())") }
            else { state = .unused }
            return UnusedItem(kind: kind, ref: ref, name: name, origin: origin, adds: adds, lastUsed: last, state: state, on: on, present: present)
        }

        var out: [UnusedItem] = []
        for plugin in input.plugins where !plugin.market && !plugin.present.isEmpty {
            // A call by the plugin's name, or by the bare name of one of its parts: counting too much is the safe side.
            let keys = plugin.contents.compactMap { part -> String? in
                switch part.kind {
                case .skill, .command: "call/" + part.name
                case .agent: "agent/" + part.name
                case .mcp: nil
                }
            }
            out.append(item(
                .plugin, ref: plugin.id, name: plugin.name, origin: plugin.marketplace, adds: plugin.parts, keys: keys + ["plugin/" + plugin.name],
                prefixes: ["call/\(plugin.name):", "agent/\(plugin.name):", "server/plugin_\(toolName(plugin.name))_"],
                on: plugin.installedOn, present: plugin.present, added: plugin.installed,
                silent: plugin.runsByItself ? "Works without being called" : plugin.contents.isEmpty ? "Nothing to call" : nil
            ))
        }
        for skill in input.skills {
            // Claude calls a skill by the name in its file, which may differ from its folder.
            let written = skill.writtenName
            let present = Set(skill.has.keys)
            let on = present.filter { input.skillsOff[$0]?.contains(skill.name) != true }
            // A skill that is also a plugin of its own, or a copy synced from claude.ai, is called by a longer name.
            let keys = ([skill.name] + (written.isEmpty ? [] : [written])).flatMap { name in
                ["call/\(name)", "call/\(name):\(name)", "call/anthropic-skills:\(name)"]
            }
            out.append(item(
                .skill, ref: skill.name, name: skill.name, adds: skill.desc, keys: keys + ["file/" + skill.name],
                on: on, present: present, added: skill.added
            ))
        }
        for server in input.servers where server.source == .user {
            out.append(item(
                .server, ref: server.name, name: server.name, adds: describe(server.config),
                keys: ["server/" + toolName(server.name)], on: server.accounts, present: server.accounts
            ))
        }
        return out.sorted { a, b in
            if a.kind != b.kind { return a.kind.rawValue < b.kind.rawValue }
            let (first, second) = (a.lastUsed ?? .distantPast, b.lastUsed ?? .distantPast)
            if first != second { return a.state == .used ? first > second : first < second }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// The name as it appears inside a tool's name: Claude Code writes anything else as `_`.
    static func toolName(_ name: String) -> String {
        String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "-" || $0 == "_" ? $0 : "_" })
    }

    /// "Today", "Yesterday", "5 days ago", "6 weeks ago", "3 months ago", or "No record".
    static func ago(_ date: Date?, now: Date) -> String {
        guard let date else { return "No record" }
        let days = max(0, Int(now.timeIntervalSince(date) / 86_400))
        switch days {
        case 0: return "Today"
        case 1: return "Yesterday"
        case ..<14: return "\(days) days ago"
        case ..<60: return "\(days / 7) weeks ago"
        case ..<730: return "\(days / 30) months ago"
        default: return "\(days / 365) years ago"
        }
    }

    /// "npx, uses 2 keys" or "example.com, sends headers". Never the keys themselves.
    static func describe(_ config: McpConfig?) -> String {
        guard let config else { return "" }
        var words = [config.url.flatMap { URL(string: $0)?.host() } ?? config.command.map { ($0 as NSString).lastPathComponent } ?? "No command"]
        if !config.env.isEmpty { words.append("uses \(Words.plural(config.env.count, "key"))") }
        if config.hasHeaders { words.append("sends headers") }
        return words.joined(separator: ", ")
    }
}
