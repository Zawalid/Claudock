import Foundation

// What was used, with the last time for each, from two places:
//   - the transcripts: skills, commands, sub agents and MCP servers that were called, and skill files that were opened or
//     run without a call;
//   - the counts Claude Code keeps for itself in `.claude.json` (`skillUsage`, `pluginUsage`), which outlive the
//     transcripts it deletes. They are not documented, so anything unexpected there is left out.
// Only names and times are kept: no text of a conversation or a setting is held, and nothing is changed or sent anywhere.

/// The last time each thing was called, on this Mac.
public struct ToolUse: Equatable, Sendable, Codable {
    /// Seconds since the epoch, by "call/<name>" (a skill or a command), "file/<name>" (a skill's files), "agent/<name>",
    /// "server/<name>" or "plugin/<name>" (Claude Code's own count).
    public var last: [String: Int]
    /// The time of the oldest conversation on this Mac: nothing before it can be known.
    public var since: Int?

    public init(last: [String: Int] = [:], since: Int? = nil) {
        self.last = last; self.since = since
    }

    mutating func add(_ other: ToolUse) {
        last.merge(other.last, uniquingKeysWith: max)
        since = [since, other.since].compactMap { $0 }.min()
    }

    fileprivate mutating func called(_ key: String, at time: Int) {
        last[key] = max(last[key] ?? 0, time)
    }
}

/// What was read from each transcript, kept between scans and launches while its size and modification time stay the same.
public final class ToolUseCache: @unchecked Sendable {
    private struct Item: Codable, Sendable {
        var size: Int
        var modified: Double
        var offset: Int
        var mark: Data
        var use: ToolUse
    }

    private let kept: Kept<Item>

    /// - Parameter file: where the results are kept between launches; nil keeps them in memory only.
    public init(file: URL? = nil) {
        kept = Kept(file: file, version: 2)
    }

    func file(at url: URL, size: Int, modified: Double) -> ToolUse {
        let held = kept[url.path]
        if let held, held.size == size, held.modified == modified { return held.use }
        // Only added to since last time: the new lines are read on their own.
        var use = ToolUse()
        var offset = 0
        if let held, size > held.size, held.offset > 0, tailMark(of: url, before: held.offset) == held.mark {
            use = held.use
            offset = held.offset
        }
        // An unfinished last line is taken too. Reading it again later changes nothing: only the latest time is kept.
        let end = readToolUse(at: url, from: offset, into: &use)
        kept[url.path] = Item(size: size, modified: modified, offset: end, mark: tailMark(of: url, before: end), use: use)
        return use
    }

    public func save() { kept.save() }
}

// Looked for before a line is read as JSON. `Data.range` is several times faster here than `memmem`.
private let skillMarker = Data(#""name":"Skill""#.utf8)
private let serverMarker = Data(#""name":"mcp__"#.utf8)
private let agentMarker = Data(#""subagent_type""#.utf8)
private let commandMarker = Data("<command-name>".utf8)
private let timeMarker = Data(#""timestamp":""#.utf8)
private let skillsMarker = Data("/skills/".utf8)
private let toolMarker = Data(#""type":"tool_use""#.utf8)

/// A path under an account's (or the shared) skills folder; the group is the skill's name.
private let skillPath = #"[^\s"';|&<>()]*/\.(?:claude[^/\s"']*|agents)/skills/([A-Za-z0-9_.:\-]+)/"#
/// The file the Read tool opened.
private let skillRead = try? NSRegularExpression(pattern: skillPath)
/// A command that runs a script of a skill, or prints one of its files: the path is the program, or what an interpreter
/// or `cat` is given. Listing, searching, copying and writing name the path too, and are not use.
private let skillRun = try? NSRegularExpression(
    pattern: #"(?:^|[;&|\n(]\s*|\b(?:node|python3?|bash|sh|zsh|ruby|bun|source|cat)\s+(?:-[\w-]+\s+)*)["']?"# + skillPath
)

private func lineDate(_ value: Any?) -> Int? {
    guard let text = value as? String,
          let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    else { return nil }
    return Int(date.timeIntervalSince1970)
}

@discardableResult
private func readToolUse(at url: URL, from offset: Int, into use: inout ToolUse) -> Int {
    // Reading on from where it stopped: the file's first time is already known.
    var dated = offset > 0 && use.since != nil
    var found = use
    let keep = 2_000_000
    let end = forEachLine(of: url, from: offset, keep: keep) { line, length, _ in
        guard length < keep else { return }
        let called = [skillMarker, serverMarker, agentMarker, commandMarker].contains { line.range(of: $0) != nil }
            || (line.range(of: skillsMarker) != nil && line.range(of: toolMarker) != nil)
        // Most lines call nothing: skip them without reading them.
        guard called || (!dated && line.range(of: timeMarker) != nil) else { return }
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let time = lineDate(object["timestamp"])
        else { return }
        if !dated {
            dated = true
            found.since = [found.since, time].compactMap { $0 }.min()
        }
        guard called, let message = object["message"] as? [String: Any] else { return }
        switch object["type"] as? String {
        case "assistant": takeCalls(message, at: time, into: &found)
        case "user": takeTypedCommand(message, at: time, into: &found)
        default: break
        }
    }
    use = found
    return end
}

private func takeCalls(_ message: [String: Any], at time: Int, into use: inout ToolUse) {
    for block in (message["content"] as? [[String: Any]]) ?? [] where block["type"] as? String == "tool_use" {
        guard let name = block["name"] as? String else { continue }
        let input = block["input"] as? [String: Any] ?? [:]
        if name == "Skill", let skill = (input["skill"] ?? input["command"]) as? String {
            use.called("call/" + bare(skill), at: time)
        } else if name == "Agent" || name == "Task", let agent = input["subagent_type"] as? String {
            use.called("agent/" + agent, at: time)
        } else if name.hasPrefix("mcp__") {
            // "mcp__<server>__<tool>".
            let rest = name.dropFirst(5)
            let server = rest.range(of: "__").map { rest[..<$0.lowerBound] } ?? rest
            use.called("server/" + server, at: time)
        } else if name == "Read", let path = input["file_path"] as? String {
            // A skill can be followed without being called: its file read, or one of its scripts run.
            for skill in skillNames(in: path, by: skillRead) { use.called("file/" + skill, at: time) }
        } else if name == "Bash", let command = input["command"] as? String {
            for skill in skillNames(in: command, by: skillRun) { use.called("file/" + skill, at: time) }
        }
    }
}

/// A command the person typed: Claude Code writes it as `<command-name>/name</command-name>` in a line of its own.
private func takeTypedCommand(_ message: [String: Any], at time: Int, into use: inout ToolUse) {
    let text = (message["content"] as? String)
        ?? ((message["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    guard text.hasPrefix("<command-"), let open = text.range(of: "<command-name>"),
          let close = text.range(of: "</command-name>", range: open.upperBound..<text.endIndex)
    else { return }
    let name = bare(String(text[open.upperBound..<close.lowerBound]))
    if !name.isEmpty { use.called("call/" + name, at: time) }
}

private func skillNames(in text: String, by pattern: NSRegularExpression?) -> [String] {
    guard text.contains("/skills/"), let pattern else { return [] }
    return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
        Range(match.range(at: 1), in: text).map { String(text[$0]) }
    }
}

/// Claude Code's own counts, from each account's `.claude.json`. Nothing else of the file is looked at.
private func claudeCodeCounts(accounts: [AccountCopy], home: URL) -> ToolUse {
    var files = Set<URL>()
    for account in accounts {
        if let dir = account.cliConfigDir, !dir.isEmpty {
            files.insert(URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true).appendingPathComponent(".claude.json"))
        }
        // The main account's is beside its folder, not inside it.
        if account.isDefault { files.insert(home.appendingPathComponent(".claude.json")) }
    }
    var out = ToolUse()
    for file in files {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size <= 20_000_000,
              let data = try? Data(contentsOf: file),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { continue }
        func entries(_ key: String) -> [(name: String, count: Int, time: Int)] {
            ((object[key] as? [String: Any]) ?? [:]).compactMap { name, value in
                guard let entry = value as? [String: Any], let used = entry["lastUsedAt"] as? Double else { return nil }
                return (name, entry["usageCount"] as? Int ?? 0, Int(used / 1000))
            }
        }
        for skill in entries("skillUsage") where skill.count > 0 { out.called("call/" + bare(skill.name), at: skill.time) }
        // A plugin that was only installed has a date and a count of none. Keys read "name@marketplace".
        for plugin in entries("pluginUsage") where plugin.count > 0 {
            out.called("plugin/" + String(plugin.name.prefix { $0 != "@" }), at: plugin.time)
        }
    }
    return out
}

private func bare(_ name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
}

/// What all the accounts used, whenever that was: their conversations (sub agents included) and Claude Code's counts.
public func scanToolUse(accounts: [AccountCopy], home: URL, cache: ToolUseCache) -> ToolUse {
    let fm = FileManager.default
    var visited = Set<String>()
    var files: [(url: URL, size: Int, modified: Double)] = []
    for account in accounts {
        let folder: URL
        if let dir = account.cliConfigDir, !dir.isEmpty {
            folder = URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true)
        } else if account.isDefault {
            folder = home.appendingPathComponent(".claude", isDirectory: true)
        } else {
            continue
        }
        let projects = folder.appendingPathComponent("projects", isDirectory: true).resolvingSymlinksInPath()
        for name in (try? fm.contentsOfDirectory(atPath: projects.path)) ?? [] where !name.hasPrefix(".") {
            let sub = projects.appendingPathComponent(name, isDirectory: true).resolvingSymlinksInPath()
            // A folder two accounts share through a link is read once.
            guard visited.insert(sub.path).inserted,
                  let walker = fm.enumerator(at: sub, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles])
            else { continue }
            for case let file as URL in walker where file.pathExtension == "jsonl" {
                guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                      values.isRegularFile == true, let modified = values.contentModificationDate, let size = values.fileSize
                else { continue }
                files.append((file, size, modified.timeIntervalSince1970))
            }
        }
    }
    inParallel(files, size: { $0.size }) { _ = cache.file(at: $0.url, size: $0.size, modified: $0.modified) }
    var out = claudeCodeCounts(accounts: accounts, home: home)
    for file in files { out.add(cache.file(at: file.url, size: file.size, modified: file.modified)) }
    return out
}
