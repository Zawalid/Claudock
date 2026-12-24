import Foundation
import ClaudeAccountsCore

// Skills, agents and commands read from the accounts' real Claude Code folders. This file turns what the engine finds
// (`AccountLibrary`, one per account) into the items the library pages show. It reads nothing itself and is pure, so
// fixtures can test it. `LibraryFilesModel` does the reading and the writing.

enum RealLibrary {
    /// Reads every account's folders. Runs off the main actor.
    nonisolated static func scan(accounts: [AccountCopy], home: URL) -> [String: AccountLibrary] {
        let main = accounts.first(where: \.isDefault) ?? accounts.first
        guard let main else { return [:] }
        var result: [String: AccountLibrary] = [:]
        for account in accounts { result[account.id] = readLibrary(for: account, main: main, home: home) }
        return result
    }

    struct Items {
        var skills: [LibraryItem] = []
        var agents: [LibraryItem] = []
        var commands: [LibraryItem] = []
    }

    /// The items to show: one per name, with how each account holds it. An account that reads Main's skill (a link) or
    /// Main's whole agents or commands folder holds it as `.shared`.
    static func items(from libraries: [String: AccountLibrary], accounts: [AccountCopy], home: URL, now: Date = Date()) -> Items {
        guard let main = accounts.first(where: \.isDefault) ?? accounts.first else { return Items() }
        var out = Items()

        // Skills.
        var skillNames = Set<String>()
        for library in libraries.values { skillNames.formUnion(library.skills.filter { !$0.isBroken }.map(\.name)) }
        for name in skillNames.sorted(by: Self.order) {
            var has: [String: Holding] = [:]
            var paths: [String: String] = [:]
            var source: LibrarySkillFile?
            for account in accounts {
                guard let library = libraries[account.id], let file = library.skills.first(where: { $0.name == name && !$0.isBroken }) else { continue }
                if account.id == main.id {
                    has[account.id] = .own
                    paths[account.id] = file.path
                    source = file
                    continue
                }
                switch library.skillStates[name] {
                case .shared:
                    has[account.id] = .shared
                case .fresh, nil:
                    // `nil` is an account whose folder the engine does not compare (the same folder as Main, say).
                    has[account.id] = .own
                    paths[account.id] = file.path
                    if source == nil { source = file }
                default:
                    break
                }
            }
            for (id, state) in has where state == .shared { paths[id] = paths[main.id] }
            guard let source else { continue }
            var item = LibraryItem(id: name, kind: .skill, name: name, desc: source.description, has: has)
            item.paths = paths
            item.body = source.text
            item.added = source.added
            item.source = source.addedFrom
            item.writtenName = parseFrontMatter(source.text)["name"] ?? ""
            item.updated = Self.day(source.modified, now: now)
            out.skills.append(item)
        }

        // Agents and commands.
        var agentNames = Set<String>()
        var commandNames = Set<String>()
        for library in libraries.values {
            agentNames.formUnion(library.agents.map(\.name))
            commandNames.formUnion(library.commands.map(\.name))
        }
        for name in agentNames.sorted(by: Self.order) {
            var has: [String: Holding] = [:]
            var paths: [String: String] = [:]
            var source: LibraryAgentFile?
            for account in accounts {
                guard let library = libraries[account.id], let file = library.agents.first(where: { $0.name == name }) else { continue }
                if account.id != main.id, library.agentsFolder == .sharedWithMain {
                    has[account.id] = .shared
                    continue
                }
                has[account.id] = .own
                paths[account.id] = file.path
                if account.id == main.id || source == nil { source = file }
            }
            for (id, state) in has where state == .shared { paths[id] = paths[main.id] }
            guard let source else { continue }
            var item = LibraryItem(id: name, kind: .agent, name: name, desc: source.description, has: has)
            item.paths = paths
            item.model = displayModel(source.model)
            item.tools = displayTools(source.tools)
            item.prompt = source.prompt
            item.updated = Self.day(source.modified, now: now)
            out.agents.append(item)
        }
        for name in commandNames.sorted(by: Self.order) {
            var has: [String: Holding] = [:]
            var paths: [String: String] = [:]
            var source: LibraryCommandFile?
            for account in accounts {
                guard let library = libraries[account.id], let file = library.commands.first(where: { $0.name == name }) else { continue }
                if account.id != main.id, library.commandsFolder == .sharedWithMain {
                    has[account.id] = .shared
                    continue
                }
                has[account.id] = .own
                paths[account.id] = file.path
                if account.id == main.id || source == nil { source = file }
            }
            for (id, state) in has where state == .shared { paths[id] = paths[main.id] }
            guard let source else { continue }
            var item = LibraryItem(id: name, kind: .command, name: "/" + name, desc: source.description, has: has)
            item.paths = paths
            item.model = displayModel(source.model)
            item.tools = displayTools(source.tools)
            item.prompt = source.prompt
            item.updated = Self.day(source.modified, now: now)
            out.commands.append(item)
        }
        return out
    }

    nonisolated private static func order(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }

    // MARK: How file values read in the editor

    static func displayModel(_ raw: String) -> String {
        let value = raw.lowercased()
        if value.contains("opus") { return "Opus" }
        if value.contains("sonnet") { return "Sonnet" }
        if value.contains("haiku") { return "Haiku" }
        // A model this editor has no name for is shown as written, never as "Inherit".
        return value.isEmpty || value == "inherit" ? "Inherit" : raw
    }

    static func fileModel(_ display: String) -> String? {
        if display == "Inherit" { return nil }
        return ["Opus", "Sonnet", "Haiku"].contains(display) ? display.lowercased() : display
    }

    static func displayTools(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "All tools" : text
    }

    static func fileTools(_ display: String) -> String? { display == "All tools" ? nil : display }

    /// "Today", "Yesterday", "3 days ago", or the date.
    static func day(_ date: Date?, now: Date) -> String {
        guard let date else { return "Unknown" }
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return "Yesterday" }
        if days > 1, days < 14 { return "\(days) days ago" }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// The text to save for an agent or command: the file as it is now with only the fields the owner changed rewritten,
    /// so fields the editor does not show stay. Nil when nothing changed.
    static func updatedText(current: String, item: LibraryItem) -> String? {
        let parsed = parseFrontMatter(current)
        let isCommand = item.kind == .command
        var changes: [(key: String, value: String?)] = []
        if item.desc != (parsed["description"] ?? "") { changes.append(("description", item.desc.isEmpty ? nil : item.desc)) }
        if item.model != displayModel(parsed["model"] ?? "") { changes.append(("model", fileModel(item.model))) }
        let toolsKey = isCommand ? "allowed-tools" : "tools"
        if item.tools != displayTools(parsed[toolsKey] ?? "") { changes.append((toolsKey, fileTools(item.tools))) }
        let prompt = item.prompt ?? parsed.body
        let bodyChanged = prompt != parsed.body
        if changes.isEmpty, !bodyChanged { return nil }
        return rewriteFrontMatter(in: current, set: changes, body: bodyChanged ? prompt : nil)
    }

    /// "~/.claude/skills/x" for a path under the home folder.
    static func abbreviated(_ path: String, home: URL) -> String {
        let root = home.path
        if path == root { return "~" }
        return path.hasPrefix(root + "/") ? "~" + path.dropFirst(root.count) : path
    }
}
