import Foundation
import Observation

// Skills, agents, commands, plugins, MCP servers and instructions, as they were last read from the accounts' folders.

/// How an account holds a skill, agent or command. Not holding it is `nil`.
enum Holding: Sendable, Hashable {
    /// Its own copy.
    case own
    /// It reads Main's copy.
    case shared
}

enum ItemKind: String, Sendable {
    case skill, agent, command
}

/// One skill, agent or command and which accounts have it.
struct LibraryItem: Identifiable, Hashable, Sendable {
    var id: String
    var kind: ItemKind
    var name: String
    var desc: String
    var has: [String: Holding]
    var updated = ""
    /// Skills: when the folder appeared, and the name written in its file, which may differ from the folder's.
    var added: Date?
    var writtenName = ""
    /// Skills: the page it was added from, when it was added from one.
    var source: String?
    /// Agents and commands: the tools it may use, "All tools" or a comma list.
    var tools = "All tools"
    var model = "Inherit"
    /// Agents and commands: the prompt text.
    var prompt: String?
    /// Where each holder's file is (a link reads Main's), and the text of a skill's SKILL.md.
    var paths: [String: String] = [:]
    var body: String?
    /// The key the agents page selects by: commands are told apart from agents of the same id.
    var key: String { kind == .command ? "cmd-" + id : id }
}

struct PluginPart: Hashable, Sendable {
    enum Kind: String, Sendable { case skill, agent, mcp, command }
    var kind: Kind
    var name: String
}

struct LibraryPlugin: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var by: String
    var desc: String
    var version: String
    var latest: String
    var parts: String
    /// The accounts it is installed on.
    var installedOn: Set<String>
    /// Not installed anywhere: it is in a marketplace only.
    var market: Bool
    /// The accounts it is installed on, switched on or off.
    var present: Set<String> = []
    var contents: [PluginPart] = []
    /// Where its files are (an installed plugin), absolute.
    var path = ""
    /// The marketplace it comes from.
    var marketplace = ""
    /// It has a part that works without being called, so conversations cannot say whether it is used.
    var runsByItself = false
    /// When it was first installed on an account.
    var installed: Date?
    /// The version each account that has it holds, and whether the marketplace says what the latest one is.
    var versions: [String: String] = [:]
    var latestKnown = true

    var hasUpdate: Bool {
        guard latestKnown else { return false }
        return versions.isEmpty ? version != latest : versions.values.contains { !$0.isEmpty && $0 != latest }
    }
    /// The accounts whose copy is older than the listed one.
    var outdated: [String] {
        present.filter { id in
            let held = versions[id] ?? version
            return !held.isEmpty && held != latest
        }.sorted()
    }
    /// "1.2", or "1.1, 1.2" when the accounts hold different ones.
    var versionText: String {
        let held = Set(versions.values.filter { !$0.isEmpty })
        return held.count > 1 ? held.sorted().joined(separator: ", ") : version
    }
}

struct Marketplace: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var url: String
    var count: Int
    var checked: String
    var builtin: Bool
    /// The accounts that have added it.
    var accounts: Set<String> = []
}

enum McpSource: Sendable, Hashable {
    case plugin(String)
    case project(String)
    case user
}

struct McpEnvVar: Sendable, Hashable {
    var key: String
    var value: String
}

struct McpConfig: Sendable, Hashable {
    var url: String?
    var command: String?
    var args: [String] = []
    var env: [McpEnvVar] = []
    var hasHeaders = false
}

struct McpServer: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var transport: String
    var source: McpSource
    var config: McpConfig?
    /// The accounts that have it written in their files. Whether it starts is not known until Claude Code runs it.
    var accounts: Set<String> = []
    /// What each account has written: two accounts may differ under one name.
    var configs: [String: McpConfig] = [:]

    var isPlugin: Bool { if case .plugin = source { return true } else { return false } }
}

enum InstructionMode: Sendable, Hashable {
    case own, shared
}

@MainActor
@Observable
final class LibraryStore {
    var skills: [LibraryItem] = []
    var agents: [LibraryItem] = []
    var commands: [LibraryItem] = []
    var plugins: [LibraryPlugin] = []
    var markets: [Marketplace] = []
    var servers: [McpServer] = []

    // What each list has open. Kept here so a new item can be shown after it is made.
    var selectedSkill: String?
    var selectedAgent: String?
    var selectedServer: String?

    // Instructions (CLAUDE.md per account).
    var claudeMd: [String: String] = [:]
    var instructionMode: [String: InstructionMode] = [:]
    var instructionAge: [String: Int] = [:]
    /// Text edited and not saved, per account.
    var drafts: [String: String] = [:]

    func items(_ kind: ItemKind) -> [LibraryItem] {
        switch kind {
        case .skill: return skills
        case .agent: return agents
        case .command: return commands
        }
    }

    func item(_ kind: ItemKind, _ id: String) -> LibraryItem? { items(kind).first { $0.id == id } }

    func update(_ kind: ItemKind, _ id: String, _ change: (inout LibraryItem) -> Void) {
        switch kind {
        case .skill: if let i = skills.firstIndex(where: { $0.id == id }) { change(&skills[i]) }
        case .agent: if let i = agents.firstIndex(where: { $0.id == id }) { change(&agents[i]) }
        case .command: if let i = commands.firstIndex(where: { $0.id == id }) { change(&commands[i]) }
        }
    }

    // MARK: Plugins

    func plugin(_ id: String) -> LibraryPlugin? { plugins.first { $0.id == id } }

    // MARK: MCP servers

    func server(_ id: String) -> McpServer? { servers.first { $0.id == id } }

    // MARK: Instructions

    func isShared(_ account: String) -> Bool { instructionMode[account] == .shared }

    /// The text saved on disk for an account: Main's when it reads Main's file.
    func savedText(_ account: String, mainID: String) -> String {
        isShared(account) ? (claudeMd[mainID] ?? "") : (claudeMd[account] ?? "")
    }

    func currentText(_ account: String, mainID: String) -> String {
        if !isShared(account), let draft = drafts[account] { return draft }
        return savedText(account, mainID: mainID)
    }

    func isDirty(_ account: String) -> Bool {
        guard !isShared(account), let draft = drafts[account] else { return false }
        return draft != claudeMd[account]
    }
}
