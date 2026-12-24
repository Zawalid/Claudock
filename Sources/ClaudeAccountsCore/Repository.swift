import Foundation

// What a downloaded repository holds that Claude Code can use, and what each thing would run. Nothing in a repository
// is ever run here, and nothing outside it is ever read: a link that leads out of it is left alone.

/// One thing that runs, or acts, once an item is installed.
public struct RepoRun: Equatable, Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        /// A command on this Mac.
        case command
        /// A server somewhere else.
        case server
        /// Tools Claude may use without asking.
        case tools
    }

    public var when: String
    public var what: String
    public var kind: Kind

    public init(_ when: String, _ what: String, _ kind: Kind = .command) {
        self.when = when
        self.what = what
        self.kind = kind
    }
}

/// A skill or plugin found in a repository.
public struct RepoItem: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        /// A folder with a SKILL.md, copied into the account.
        case skill
        /// A plugin with no marketplace, copied into the account's skills, where Claude Code loads it.
        case plugin
        /// A plugin of a marketplace, installed by Claude Code.
        case marketplacePlugin
    }

    public var kind: Kind
    public var name: String
    public var about = ""
    /// Where its files are in the download; nil when they are not in it.
    public var folder: String?
    public var runs: [RepoRun] = []
    /// Script files it comes with, which Claude may ask to run.
    public var scripts: [String] = []
    /// Why what it runs cannot be shown.
    public var unseen: String?
    /// Why it cannot be added.
    public var problem: String?

    public var id: String { "\(kind) \(name)" }

    /// The most serious thing to know before adding it, or nil when it is only instructions.
    public var warning: String? {
        if runs.contains(where: { $0.kind == .command }) { return "Runs commands on your Mac" }
        if unseen != nil { return "What it runs cannot be shown" }
        if runs.contains(where: { $0.kind == .server }) { return "Connects to an outside server" }
        if runs.contains(where: { $0.kind == .tools }) { return "Acts without asking you" }
        return nil
    }
}

public struct RepoContents: Equatable, Sendable {
    /// The marketplace's name, when the repository is one.
    public var marketplace: String?
    public var plugins: [RepoItem] = []
    public var skills: [RepoItem] = []
}

public enum RepositoryError: Error, Equatable, LocalizedError {
    case tooLarge
    case notAnArchive
    case noFolder(String)
    case cannotAdd(String)

    public var errorDescription: String? {
        switch self {
        case .tooLarge: "That repository is too large to look inside."
        case .notAnArchive: "What came back is not a repository that can be opened."
        case .noFolder(let path): "That repository has no folder \(path)."
        case .cannotAdd(let name): "\(name) cannot be added, so nothing was changed."
        }
    }
}

// MARK: - Unpacking

public struct ArchiveLimit: Sendable {
    public var bytes: Int
    public var files: Int
    public init(bytes: Int, files: Int) {
        self.bytes = bytes
        self.files = files
    }
    public static let standard = ArchiveLimit(bytes: 200_000_000, files: 20_000)
}

private func tar(_ arguments: [String]) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw RepositoryError.notAnArchive }
    return data
}

/// Unpacks a `.tar.gz` into `folder` and returns the one folder GitHub wraps everything in. The archive is listed
/// first, so one that is too large, or names a place outside itself, writes nothing.
public func unpackArchive(_ archive: URL, into folder: URL, limit: ArchiveLimit = .standard) throws -> URL {
    var bytes = 0
    var files = 0
    for line in String(decoding: try tar(["-tvzf", archive.path]), as: UTF8.self).split(separator: "\n") {
        let columns = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
        guard columns.count == 9, let size = Int(columns[4]) else { throw RepositoryError.notAnArchive }
        let name = columns[8].components(separatedBy: " -> ").first ?? ""
        guard !name.hasPrefix("/"), !name.split(separator: "/").contains("..") else { throw RepositoryError.notAnArchive }
        bytes += max(0, size)
        files += 1
        guard bytes <= limit.bytes, files <= limit.files else { throw RepositoryError.tooLarge }
    }
    let fm = FileManager.default
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = try tar(["-xzf", archive.path, "-C", folder.path])
    let top = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    return top.count == 1 ? top[0] : folder
}

// MARK: - Reading

private func real(_ path: String) -> String? {
    guard let pointer = realpath(path, nil) else { return nil }
    defer { free(pointer) }
    return String(cString: pointer)
}

private func isLink(_ path: String) -> Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil }

/// Whether a relative link, `depth` folders below the top, can be followed without ever going above it.
private func neverClimbsOut(_ link: String, from depth: Int) -> Bool {
    var depth = depth
    for part in link.split(separator: "/") where part != "." {
        depth += part == ".." ? -1 : 1
        if depth < 0 { return false }
    }
    return true
}

/// `folder` is a folder of its own and every link inside it stays inside it, so a copy of it means the same.
func linksStayIn(_ folder: String) -> Bool {
    let fm = FileManager.default
    guard !isLink(folder), let own = real(folder), let walk = fm.enumerator(atPath: folder) else { return false }
    for case let name as String in walk {
        let path = folder + "/" + name
        guard let written = try? fm.destinationOfSymbolicLink(atPath: path) else { continue }
        guard !written.hasPrefix("/"), neverClimbsOut(written, from: name.split(separator: "/").count - 1),
              let target = real(path), target == own || target.hasPrefix(own + "/")
        else { return false }
    }
    return true
}

/// A name that goes into a `claude` command as it is.
private func isPlainName(_ name: String) -> Bool {
    let allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"
    return !name.isEmpty && name.count <= 100 && !name.hasPrefix("-") && !name.hasPrefix(".")
        && name.unicodeScalars.allSatisfy { allowed.unicodeScalars.contains($0) }
}

/// What one item was seen to run, and what of it could not be read.
private struct Findings {
    var runs: [RepoRun] = []
    var unread: [String] = []
    var alsoInstalls: [String] = []

    static let listed = 100
    static let longest = 2_000

    mutating func cannotRead(_ part: String) {
        if !unread.contains(part) { unread.append(part) }
    }

    /// Puts what was found on the item. Nothing is left out without saying so.
    func report(to item: inout RepoItem) {
        var seen: Set<RepoRun> = []
        var all = runs.filter { seen.insert($0).inserted }
        var notes = [item.unseen].compactMap { $0 }
        if !unread.isEmpty { notes.append("Part of it could not be read (\(unread.joined(separator: ", "))), so not everything it runs may be listed.") }
        if !alsoInstalls.isEmpty { notes.append("It also installs other plugins (\(alsoInstalls.joined(separator: ", "))), whose contents are not shown.") }
        if all.contains(where: { $0.what.count > Self.longest }) {
            all = all.map { $0.what.count > Self.longest ? RepoRun($0.when, String($0.what.prefix(Self.longest)) + "…", $0.kind) : $0 }
            notes.append("A line is too long to show whole.")
        }
        if all.count > Self.listed {
            notes.append("\(all.count - Self.listed) more lines it runs are not shown.")
            all = Array(all.prefix(Self.listed))
        }
        item.runs = all
        item.unseen = notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}

private struct Repository {
    /// The real path of the download.
    let root: String
    private let fm = FileManager.default

    func holds(_ path: String) -> Bool {
        guard let resolved = real(path) else { return false }
        return resolved == root || resolved.hasPrefix(root + "/")
    }

    /// Whether a name is there, without following it.
    private func has(_ path: String) -> Bool { (try? fm.attributesOfItem(atPath: path)) != nil }

    /// The text of a file of the repository, nil when it is elsewhere, missing or over a megabyte.
    func text(_ path: String) -> String? {
        guard holds(path), let attributes = try? fm.attributesOfItem(atPath: real(path) ?? path),
              (attributes[.size] as? Int ?? 0) <= 1_000_000, let data = fm.contents(atPath: path)
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func json(_ path: String) -> Any? {
        text(path).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: [.fragmentsAllowed]) }
    }

    /// The text of a file that may run something. One that is there and cannot be read is noted.
    private func text(_ path: String, as label: String, _ found: inout Findings) -> String? {
        guard has(path) else { return nil }
        let text = text(path)
        if text == nil { found.cannotRead(label) }
        return text
    }

    private func json(_ path: String, as label: String, _ found: inout Findings) -> Any? {
        guard let text = text(path, as: label, &found) else { return nil }
        let value = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
        if value == nil { found.cannotRead(label) }
        return value
    }

    func isFolder(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return holds(path) && fm.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    func entries(_ folder: String) -> [String] {
        guard holds(folder) else { return [] }
        return ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func skillFile(in folder: String) -> String? {
        ["SKILL.md", "skill.md"].map { folder + "/" + $0 }.first { has($0) }
    }

    private func isManifest(in folder: String) -> Bool { has(folder + "/.claude-plugin/plugin.json") }

    // MARK: Skills

    /// The folders with a SKILL.md under `folder`, not looking inside one that has it. `following` goes through
    /// links that stay in the download, as Claude Code would inside a plugin.
    func skillFolders(under folder: String, following: Bool = false, depth: Int = 0) -> [String] {
        if skillFile(in: folder) != nil { return [folder] }
        guard depth < 5 else { return [] }
        return entries(folder).flatMap { name -> [String] in
            let path = folder + "/" + name
            guard name != "node_modules", !name.hasPrefix(".") || name == ".claude", following || !isLink(path), isFolder(path) else { return [] }
            return skillFolders(under: path, following: following, depth: depth + 1)
        }
    }

    func skill(at folder: String, repo: String) -> RepoItem {
        var found = Findings()
        let text = skillFile(in: folder).flatMap { self.text($0, as: "SKILL.md", &found) } ?? ""
        let front = parseFrontMatter(text)
        var name = (folder as NSString).lastPathComponent
        if real(folder) == root {
            name = front["name"].flatMap { isValidLibraryName($0) ? $0 : nil } ?? repo
        }
        var item = RepoItem(kind: .skill, name: name, about: front["description"] ?? "", folder: folder)
        Self.scan(text, used: "As soon as it is used", unasked: "Without asking you", hooked: "While it is used", as: "SKILL.md", &found)
        // With a manifest, Claude Code loads the folder as a plugin, with everything a plugin may hold.
        if isManifest(in: folder) { plugin(folder, entry: [:], &found) }
        item.scripts = scripts(in: folder)
        if !isValidLibraryName(name) { item.problem = "Its name cannot be used as a folder name." }
        if !linksStayIn(folder) { item.problem = "It has a link that leads outside its own folder, so it cannot be added." }
        found.report(to: &item)
        return item
    }

    private func scripts(in folder: String) -> [String] {
        guard let walk = fm.enumerator(atPath: folder) else { return [] }
        let kinds: Set = ["sh", "bash", "zsh", "py", "js", "mjs", "cjs", "ts", "rb", "pl", "swift", "php"]
        var found: [String] = []
        for case let name as String in walk where kinds.contains((name as NSString).pathExtension.lowercased()) {
            found.append(name)
            if found.count == 50 { break }
        }
        return found.sorted()
    }

    // MARK: What markdown runs

    /// The header between the two `---` lines, empty when the text has none.
    private static func header(of text: String) -> [String] {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return [] }
        return Array(lines[1..<end])
    }

    /// The lines of one key of the header: what follows it, and the indented and list lines under it. The key may be
    /// written in quotes.
    private static func block(_ key: String, of header: [String]) -> [String] {
        func rest(_ line: String) -> String? {
            for name in [key, "\"\(key)\"", "'\(key)'"] where line.hasPrefix(name) {
                let after = line.dropFirst(name.count).drop { $0 == " " || $0 == "\t" }
                if after.first == ":" { return String(after.dropFirst()) }
            }
            return nil
        }
        guard let start = header.firstIndex(where: { rest($0) != nil }), let first = rest(header[start]) else { return [] }
        let under = header[(start + 1)...].prefix { $0.isEmpty || $0.first == " " || $0.first == "\t" || $0.first == "-" }
        return [first] + under
    }

    private static func bare(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" { value = String(value.dropFirst().dropLast()) }
        return value
    }

    /// The tools of an `allowed-tools` field: separated by commas, spaces or lines, spaces inside brackets kept.
    private static func tools(of header: [String]) -> [String] {
        var out: [String] = []
        for line in block("allowed-tools", of: header) {
            var value = bare(line)
            if value.hasPrefix("- ") { value = bare(String(value.dropFirst(2))) }
            if value.hasPrefix("[") { value = String(value.dropFirst().prefix { $0 != "]" }) }
            var current = ""
            var depth = 0
            for character in value + " " {
                if character == "(" { depth += 1 }
                if character == ")" { depth -= 1 }
                if depth <= 0, character == "," || character == " " {
                    let tool = bare(current)
                    if !tool.isEmpty, tool != "|", tool != ">" { out.append(tool) }
                    current = ""
                } else {
                    current.append(character)
                }
            }
        }
        return out
    }

    /// The commands of a `hooks` block written the plain way, else the whole block as written.
    private static func headerHooks(_ block: [String]) -> [String] {
        let plain: Set = ["matcher", "hooks", "type", "command", "timeout", "once", "async", "statusMessage"]
        var commands: [String] = []
        var simple = block.first?.trimmingCharacters(in: .whitespaces).isEmpty == true
        for line in block.dropFirst() where simple {
            var value = line.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            if value.hasPrefix("- ") { value = String(value.dropFirst(2)) }
            guard let colon = value.firstIndex(of: ":") else {
                simple = false
                continue
            }
            let key = String(value[..<colon])
            let rest = value[value.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // An event name alone on its line.
            if rest.isEmpty, key.first?.isUppercase == true { continue }
            if !plain.contains(key) || "|>{[&*".contains(rest.first ?? " ") && key != "matcher" { simple = false }
            if key == "type", bare(rest) != "command" { simple = false }
            if key == "command" {
                if rest.isEmpty { simple = false }
                commands.append(bare(rest))
            }
        }
        if simple, !commands.isEmpty { return commands }
        let indent = block.dropFirst().filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        let lines = [block.first?.trimmingCharacters(in: .whitespaces) ?? ""] + block.dropFirst().map { String($0.dropFirst(indent)) }
        return [lines.filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")]
    }

    /// `!` commands run before Claude reads the text, `hooks` run while it is in use, and `allowed-tools` are used
    /// without asking. Read the way that finds more, not less: a command shown that would not have run costs little.
    private static func scan(
        _ original: String, used: String, unasked: String, hooked: String, as label: String, _ found: inout Findings
    ) {
        var text = original.replacingOccurrences(of: "\r\n", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }

        /// !`command`, at the start or after a space.
        func inline(_ part: Substring) {
            var scanned = part
            var before: Character = " "
            while let mark = scanned.firstIndex(of: "!") {
                if mark > scanned.startIndex { before = scanned[scanned.index(before: mark)] }
                let after = scanned[scanned.index(after: mark)...]
                if before.isWhitespace, after.first == "`", let close = after.dropFirst().firstIndex(of: "`") {
                    let command = after[after.index(after: after.startIndex)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !command.isEmpty { found.runs.append(RepoRun(used, command)) }
                    scanned = after[after.index(after: close)...]
                    before = "`"
                } else {
                    scanned = after
                    before = "!"
                }
            }
        }

        // Blocks opened by ```! wherever they start, listed in the order they are written.
        var rest = Substring(text)
        while let open = rest.range(of: "```!") {
            inline(rest[..<open.lowerBound])
            let inside = rest[open.upperBound...]
            let close = inside.range(of: "```")
            for line in inside[..<(close?.lowerBound ?? inside.endIndex)].split(separator: "\n") {
                let command = line.trimmingCharacters(in: .whitespaces)
                if !command.isEmpty { found.runs.append(RepoRun(used, command)) }
            }
            rest = close.map { inside[$0.upperBound...] } ?? ""
        }
        inline(rest)

        let header = header(of: text)
        let first = header.first { !$0.allSatisfy(\.isWhitespace) }?.trimmingCharacters(in: .whitespaces) ?? ""
        // A header written another way than one key to a line cannot be read here.
        if first.hasPrefix("{") || first.hasPrefix("[") || header.contains(where: { $0.hasPrefix("<<") || $0.hasPrefix("?") }) {
            found.cannotRead(label)
        }
        let hooks = block("hooks", of: header)
        if !hooks.isEmpty { found.runs += headerHooks(hooks).map { RepoRun(hooked, $0) } }

        let allowed = tools(of: header)
        let names = allowed.map { String($0.prefix { $0 != "(" }) }
        let reading: Set = ["Read", "Grep", "Glob", "LS", "NotebookRead", "TodoWrite"]
        if names.contains(where: { $0 == "Bash" || $0 == "PowerShell" }) {
            found.runs.append(RepoRun(unasked, allowed.joined(separator: ", "), .command))
        } else if names.contains(where: { !reading.contains($0) }) {
            found.runs.append(RepoRun(unasked, allowed.joined(separator: ", "), .tools))
        }
    }

    // MARK: Plugins

    /// The values a manifest key stands for: the object written there, or the files it names.
    private func values(_ value: Any?, in folder: String, as label: String, _ found: inout Findings) -> [(label: String, value: Any)] {
        switch value {
        case nil, is NSNull:
            return []
        case let path as String:
            if path.hasSuffix(".mcpb") || path.hasSuffix(".dxt") { return [(label, ["bundle": path])] }
            guard has(folder + "/" + path) else {
                found.cannotRead(path)
                return []
            }
            return json(folder + "/" + path, as: path, &found).map { [(path, $0)] } ?? []
        case let list as [Any]:
            // A list of monitors is itself the value; a list of paths and objects is several values.
            if list.allSatisfy({ ($0 as? [String: Any])?["command"] != nil }) { return [(label, list)] }
            return list.flatMap { values($0, in: folder, as: label, &found) }
        case let object as [String: Any]:
            return [(label, object)]
        default:
            found.cannotRead(label)
            return []
        }
    }

    private static func line(_ entry: [String: Any]) -> String? {
        guard let command = entry["command"] as? String, !command.isEmpty else { return nil }
        let words = ([command] + ((entry["args"] as? [Any])?.map { $0 as? String ?? "\($0)" } ?? [])).joined(separator: " ")
        // What it is given to run in decides what the command does, so it is part of the line.
        let environment = (entry["env"] as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value) " }
        return environment.joined() + words
    }

    private static func written(_ value: Any) -> String {
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
    }

    private static let moments: [(event: String, words: String)] = [
        ("SessionStart", "When a session starts"), ("UserPromptSubmit", "When you send a message"), ("PreToolUse", "Before Claude uses a tool"),
        ("PermissionRequest", "When Claude asks permission"), ("PostToolUse", "After Claude uses a tool"), ("Notification", "On a notification"),
        ("PreCompact", "Before a conversation is compacted"), ("SubagentStop", "When a helper finishes"), ("Stop", "When Claude finishes"),
        ("SessionEnd", "When a session ends"),
    ]

    private static func hook(_ hook: [String: Any], when: String) -> RepoRun {
        let type = hook["type"] as? String
        if type == nil || type == "command", let command = line(hook) { return RepoRun(when, command) }
        if type == "http", let url = hook["url"] as? String { return RepoRun(when, url, .server) }
        if type == "prompt" || type == "agent", let prompt = hook["prompt"] as? String { return RepoRun(when, "Asks a model: \(prompt)", .tools) }
        if type == "mcp_tool", let server = hook["server"] as? String, let tool = hook["tool"] as? String {
            return RepoRun(when, "Calls the tool \(tool) of \(server)", .tools)
        }
        return RepoRun(when, written(hook))
    }

    private static func hooks(_ value: Any, as label: String, _ found: inout Findings) {
        guard var events = value as? [String: Any] else { return found.cannotRead(label) }
        if let inner = events["hooks"] as? [String: Any] { events = inner }
        let order = moments.map(\.event)
        let sorted = events.keys.filter { $0 != "description" }
            .sorted { (order.firstIndex(of: $0) ?? order.count, $0) < (order.firstIndex(of: $1) ?? order.count, $1) }
        for event in sorted {
            let words = moments.first { $0.event == event }?.words ?? "On \(event)"
            guard let groups = events[event] as? [Any] else {
                found.cannotRead(label)
                continue
            }
            for group in groups where !(group is NSNull) {
                guard let list = (group as? [String: Any])?["hooks"] as? [Any] else {
                    found.cannotRead(label)
                    continue
                }
                found.runs += list.compactMap { $0 as? [String: Any] }.map { hook($0, when: words) }
            }
        }
    }

    private static func servers(_ value: Any, as label: String, _ found: inout Findings) {
        guard var servers = value as? [String: Any] else { return found.cannotRead(label) }
        if let bundle = servers["bundle"] as? String {
            found.runs.append(RepoRun("Server bundle", bundle))
            return
        }
        if let inner = servers["mcpServers"] as? [String: Any] { servers = inner }
        for name in servers.keys.sorted() {
            guard let entry = servers[name] as? [String: Any] else {
                found.cannotRead(label)
                continue
            }
            if let command = line(entry) {
                found.runs.append(RepoRun("Server \"\(name)\"", command))
            } else if let url = entry["url"] as? String {
                found.runs.append(RepoRun("Server \"\(name)\"", url, .server))
            } else {
                found.runs.append(RepoRun("Server \"\(name)\"", written(entry)))
            }
            if let helper = entry["headersHelper"] as? String { found.runs.append(RepoRun("Server \"\(name)\", to sign in", helper)) }
        }
    }

    private static func languageServers(_ value: Any, as label: String, _ found: inout Findings) {
        guard let servers = value as? [String: Any] else { return found.cannotRead(label) }
        for name in servers.keys.sorted() {
            guard let entry = servers[name] as? [String: Any] else {
                found.cannotRead(label)
                continue
            }
            found.runs.append(RepoRun("Language server \"\(name)\"", line(entry) ?? written(entry)))
        }
    }

    private static func monitors(_ value: Any, as label: String, _ found: inout Findings) {
        guard let list = (value as? [Any]) ?? ((value as? [String: Any])?["monitors"] as? [Any]) else { return found.cannotRead(label) }
        found.runs += list.compactMap { $0 as? [String: Any] }.map { RepoRun("While a session runs", line($0) ?? written($0)) }
    }

    /// The paths and texts a `commands` or `skills` key names, however it nests them.
    private static func parts(_ value: Any?) -> (paths: [String], texts: [String]) {
        switch value {
        case let path as String:
            return ([path], [])
        case let list as [Any]:
            return list.map { parts($0) }.reduce(into: ([], [])) { $0.0 += $1.paths; $0.1 += $1.texts }
        case let object as [String: Any]:
            if let text = object["content"] as? String { return ([], [text]) }
            if let path = object["source"] as? String { return ([path], []) }
            return object.keys.sorted().map { parts(object[$0]) }.reduce(into: ([], [])) { $0.0 += $1.paths; $0.1 += $1.texts }
        default:
            return ([], [])
        }
    }

    private func markdownFiles(under folder: String, depth: Int = 0) -> [String] {
        guard depth < 6 else { return [] }
        return entries(folder).flatMap { name -> [String] in
            let path = folder + "/" + name
            if isFolder(path) { return markdownFiles(under: path, depth: depth + 1) }
            return name.lowercased().hasSuffix(".md") ? [path] : []
        }
    }

    private func command(_ path: String, named name: String, _ found: inout Findings) {
        let text = text(path, as: "commands/\(name).md", &found) ?? ""
        Self.scan(
            text, used: "When /\(name) is used", unasked: "/\(name), without asking you", hooked: "While /\(name) is used",
            as: "commands/\(name).md", &found
        )
    }

    private func pluginSkills(under folder: String, _ found: inout Findings) {
        for skill in skillFolders(under: folder, following: true) {
            let name = (skill as NSString).lastPathComponent
            let text = skillFile(in: skill).flatMap { self.text($0, as: "skills/\(name)/SKILL.md", &found) } ?? ""
            Self.scan(
                text, used: "When \(name) is used", unasked: "\(name), without asking you", hooked: "While \(name) is used",
                as: "skills/\(name)/SKILL.md", &found
            )
        }
    }

    /// Everything a plugin folder runs, with what a marketplace entry adds to it.
    private func plugin(_ folder: String?, entry: [String: Any], _ found: inout Findings) {
        let base = folder ?? root
        let manifest = folder.flatMap { json($0 + "/.claude-plugin/plugin.json", as: "plugin.json", &found) as? [String: Any] } ?? [:]
        let experimental = manifest["experimental"] as? [String: Any]

        /// The plugin's own file of a kind, then what the manifest and the marketplace say beside it.
        func each(_ file: String, _ keys: [Any?], _ read: (Any, String, inout Findings) -> Void) {
            if let folder, let value = json(folder + "/" + file, as: file, &found) { read(value, file, &found) }
            for key in keys {
                for part in values(key, in: base, as: file, &found) { read(part.value, part.label, &found) }
            }
        }
        each("hooks/hooks.json", [manifest["hooks"], entry["hooks"]], Self.hooks)
        each(".mcp.json", [manifest["mcpServers"], entry["mcpServers"]], Self.servers)
        each(".lsp.json", [manifest["lspServers"], entry["lspServers"]], Self.languageServers)
        each("monitors/monitors.json", [experimental?["monitors"], manifest["monitors"], entry["monitors"]], Self.monitors)

        let settings = [folder.flatMap { json($0 + "/settings.json", as: "settings.json", &found) }, manifest["settings"], entry["settings"]]
        for value in settings {
            if let line = (value as? [String: Any])?["subagentStatusLine"] as? [String: Any] {
                found.runs.append(RepoRun("In the status line of helpers", Self.line(line) ?? Self.written(line)))
            }
        }
        for needed in [manifest["dependencies"], entry["dependencies"]] {
            found.alsoInstalls += ((needed as? [Any]) ?? []).map { ($0 as? String) ?? (($0 as? [String: Any])?["name"] as? String) ?? Self.written($0) }
        }

        // Skills and commands named elsewhere, by the manifest or the marketplace.
        for (key, value) in [("skills", manifest["skills"]), ("skills", entry["skills"]), ("commands", manifest["commands"]), ("commands", entry["commands"])] {
            let named = Self.parts(value)
            for text in named.texts { Self.scan(text, used: "When a command is used", unasked: "A command, without asking you", hooked: "While a command is used", as: "plugin.json", &found) }
            for path in named.paths {
                let full = base + "/" + path
                if !holds(full) {
                    if folder != nil { found.cannotRead(path) }
                } else if key == "skills" {
                    pluginSkills(under: full, &found)
                } else if isFolder(full) {
                    for file in markdownFiles(under: full) { command(file, named: String(file.dropFirst(full.count + 1).dropLast(3)), &found) }
                } else {
                    command(full, named: String((path as NSString).lastPathComponent.dropLast(3)), &found)
                }
            }
        }

        guard let folder else { return }
        for part in ["bin", "skills", "commands"] where has(folder + "/" + part) && !holds(folder + "/" + part) { found.cannotRead(part) }
        found.runs += entries(folder + "/bin").filter { !$0.hasPrefix(".") }.map { RepoRun("Adds a program", $0) }
        pluginSkills(under: folder + "/skills", &found)
        for file in markdownFiles(under: folder + "/commands") {
            command(file, named: String(file.dropFirst(folder.count + "/commands/".count).dropLast(3)), &found)
        }
    }

    func plugin(at folder: String, repo: String) -> RepoItem {
        var found = Findings()
        let manifest = json(folder + "/.claude-plugin/plugin.json") as? [String: Any] ?? [:]
        let name = (manifest["name"] as? String) ?? (real(folder) == root ? repo : (folder as NSString).lastPathComponent)
        var item = RepoItem(kind: .plugin, name: name, about: (manifest["description"] as? String) ?? "", folder: folder)
        plugin(folder, entry: [:], &found)
        if !isValidLibraryName(name) { item.problem = "Its name cannot be used as a folder name." }
        if !linksStayIn(folder) { item.problem = "It has a link that leads outside its own folder, so it cannot be added." }
        found.report(to: &item)
        return item
    }

    func marketplacePlugin(_ entry: [String: Any], at base: String, pluginRoot: String) -> RepoItem? {
        // The name ends up in a `claude plugin install` argument.
        guard let name = entry["name"] as? String, isPlainName(name) else { return nil }
        var found = Findings()
        var item = RepoItem(kind: .marketplacePlugin, name: name, about: (entry["description"] as? String) ?? "")
        if let source = entry["source"] as? String {
            // Claude Code takes "./x" from the top of the marketplace, and only a bare name from the plugin root.
            let fromTop = source == "." || source.hasPrefix("./") || source.hasPrefix("../")
            let written = [base, fromTop ? "" : pluginRoot, source].filter { !$0.isEmpty }.joined(separator: "/")
            let path = URL(fileURLWithPath: written).standardizedFileURL.path
            if isFolder(path) { item.folder = real(path) } else { item.unseen = "Its folder is not in the repository, so what it runs cannot be shown." }
        } else if let source = entry["source"] as? [String: Any], (source["source"] as? String) == "command" {
            item.runs = [RepoRun("When it is installed", (source["command"] as? String) ?? "a command")]
            found.runs = item.runs
            item.problem = "It installs by running a command, so it is not offered here."
        } else {
            let kind = ((entry["source"] as? [String: Any])?["source"] as? String) ?? "somewhere else"
            item.unseen = "Its files are elsewhere (\(kind)), so what it runs cannot be shown."
        }
        if let folder = item.folder, item.about.isEmpty {
            item.about = ((json(folder + "/.claude-plugin/plugin.json") as? [String: Any])?["description"] as? String) ?? ""
        }
        plugin(item.folder, entry: entry, &found)
        found.report(to: &item)
        return item
    }
}

/// What the download at `root` holds, or the folder of it the link names.
public func inspectRepository(at root: URL, link: GitHubLink) throws -> RepoContents {
    guard let resolved = real(root.path) else { throw RepositoryError.notAnArchive }
    let repository = Repository(root: resolved)
    // The folder itself, not a link that leads to it: what is copied must be a folder.
    guard let target = real(link.path.isEmpty ? resolved : resolved + "/" + link.path), repository.isFolder(target)
    else { throw RepositoryError.noFolder(link.path) }

    var contents = RepoContents()
    if let market = repository.json(target + "/.claude-plugin/marketplace.json") as? [String: Any],
       let name = market["name"] as? String, isPlainName(name) {
        contents.marketplace = name
        let pluginRoot = ((market["metadata"] as? [String: Any])?["pluginRoot"] as? String) ?? ""
        contents.plugins = ((market["plugins"] as? [[String: Any]]) ?? []).prefix(200)
            .compactMap { repository.marketplacePlugin($0, at: target, pluginRoot: pluginRoot) }
        if target != resolved {
            for index in contents.plugins.indices {
                contents.plugins[index].problem = "Claude Code reads a marketplace from a repository's top folder, and this one is in \(link.path)."
            }
        }
    } else if repository.json(target + "/.claude-plugin/plugin.json") != nil || FileManager.default.fileExists(atPath: target + "/.claude-plugin/plugin.json") {
        contents.plugins = [repository.plugin(at: target, repo: link.repo)]
    }
    var names: Set<String> = []
    contents.skills = repository.skillFolders(under: target).prefix(200)
        .map { repository.skill(at: $0, repo: link.repo) }
        .filter { names.insert($0.name).inserted }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    return contents
}
