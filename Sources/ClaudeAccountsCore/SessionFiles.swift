import Foundation

// Conversations and projects, read from the files Claude keeps: each account's Desktop session records
// (`local_*.json`, one folder per account) and the Claude Code transcripts (`<cli folder>/projects/*/<id>.jsonl`).
// Reading changes nothing. The only write here creates a project's CLAUDE.md, and refuses to replace one.

// MARK: - Transcripts

/// What a transcript says about its conversation.
public struct TranscriptStats: Equatable, Sendable {
    /// Messages from you and from Claude, tool results not counted.
    public var messages = 0
    public var tokens = 0
    /// The model of the last answer, as written in the file ("claude-opus-4-5-20251101").
    public var model = ""
    public var branch = ""
    /// The first thing you wrote.
    public var prompt = ""
    public var first: Date?
    public var last: Date?
    /// Files Claude edited or wrote, as written, in the order first touched.
    public var changed: [String] = []
    public var commits = 0
    /// The folder the conversation ran in, as Claude Code wrote it on its lines.
    public var cwd = ""

    public init() {}

    public var minutes: Int {
        guard let first, let last else { return 0 }
        return max(0, Int(last.timeIntervalSince(first) / 60))
    }
}

/// One message of the read only view of a transcript.
public struct TranscriptEntry: Equatable, Sendable {
    public enum Role: Sendable { case you, claude, tools }
    public var role: Role
    public var text: String
}

private let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

private func parseLine(_ line: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
}

private func isoDate(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }
    // Value styles, not `ISO8601DateFormatter`: making a formatter for every line took most of a scan.
    if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
    return try? Date.ISO8601FormatStyle().parse(text)
}

/// The text a person wrote in a user line, or nil for tool results, commands and system notes.
private func humanText(_ message: [String: Any]) -> String? {
    var text: String?
    if let content = message["content"] as? String {
        text = content
    } else if let blocks = message["content"] as? [[String: Any]] {
        let parts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        if !parts.isEmpty { text = parts.joined(separator: "\n") }
    }
    guard let text else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.hasPrefix("<command-") || trimmed.hasPrefix("<local-command") || trimmed.hasPrefix("Caveat:") { return nil }
    return trimmed
}

/// The lines of a file, without the newlines and without the empty ones, as slices of it. `Data.split` walks a byte at
/// a time through Foundation, which is far too slow for transcripts of hundreds of megabytes.
func lineSlices(of data: Data) -> [Data] {
    let ranges = data.withUnsafeBytes { buffer -> [Range<Int>] in
        guard let base = buffer.baseAddress else { return [] }
        var ranges: [Range<Int>] = []
        var start = 0
        while start < buffer.count {
            let found = memchr(base + start, 0x0A, buffer.count - start)
            let end = found.map { base.distance(to: UnsafeRawPointer($0)) } ?? buffer.count
            if end > start { ranges.append(start..<end) }
            start = end + 1
        }
        return ranges
    }
    return ranges.map { data[(data.startIndex + $0.lowerBound)..<(data.startIndex + $0.upperBound)] }
}

private func lines(of data: Data) -> [Data] { lineSlices(of: data).map { Data($0) } }

/// Reads a whole transcript for its numbers. A line over 400 KB (a huge tool result) is counted by its type only.
public func readTranscriptStats(at url: URL) -> TranscriptStats {
    var stats = TranscriptStats()
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return stats }
    var seen = Set<String>()
    // Claude Code writes one line per block of an answer, all with the same message id: count each answer once.
    var answers = Set<String>()
    // `git commit` calls by tool id, so one that failed can be taken back when its result is read.
    var commits = Set<String>()
    for raw in lineSlices(of: data) {
        let line = Data(raw)
        if line.count > 400_000 {
            let head = String(decoding: line.prefix(300), as: UTF8.self)
            if head.contains("\"type\":\"assistant\"") { stats.messages += 1 }
            continue
        }
        guard let object = parseLine(line), let type = object["type"] as? String else { continue }
        if (object["isSidechain"] as? Bool) == true || (object["isMeta"] as? Bool) == true { continue }
        if let date = isoDate(object["timestamp"]) {
            if stats.first == nil || date < stats.first! { stats.first = date }
            if stats.last == nil || date > stats.last! { stats.last = date }
        }
        if let branch = object["gitBranch"] as? String, !branch.isEmpty { stats.branch = branch }
        if stats.cwd.isEmpty, let cwd = object["cwd"] as? String, !cwd.isEmpty { stats.cwd = cwd }
        guard let message = object["message"] as? [String: Any] else { continue }
        if type == "user" {
            for block in (message["content"] as? [[String: Any]]) ?? [] where block["type"] as? String == "tool_result" && (block["is_error"] as? Bool) == true {
                if let id = block["tool_use_id"] as? String, commits.remove(id) != nil { stats.commits -= 1 }
            }
            if let text = humanText(message) {
                stats.messages += 1
                if stats.prompt.isEmpty { stats.prompt = String(text.prefix(400)) }
            }
        } else if type == "assistant" {
            let first = (message["id"] as? String).map { answers.insert($0).inserted } ?? true
            if first { stats.messages += 1 }
            if let model = message["model"] as? String, !model.isEmpty, !model.hasPrefix("<") { stats.model = model }
            if first, let usage = message["usage"] as? [String: Any] {
                stats.tokens += ((usage["input_tokens"] as? Int) ?? 0) + ((usage["output_tokens"] as? Int) ?? 0)
                    + ((usage["cache_creation_input_tokens"] as? Int) ?? 0)
            }
            for block in (message["content"] as? [[String: Any]]) ?? [] where block["type"] as? String == "tool_use" {
                guard let name = block["name"] as? String, let input = block["input"] as? [String: Any] else { continue }
                if editTools.contains(name), let path = (input["file_path"] ?? input["notebook_path"]) as? String, seen.insert(path).inserted {
                    stats.changed.append(path)
                }
                if name == "Bash", let command = input["command"] as? String, command.contains("git commit") {
                    stats.commits += 1
                    if let id = block["id"] as? String { commits.insert(id) }
                }
            }
        }
    }
    return stats
}

/// The messages of a transcript for reading, oldest first. Tool use is folded into one quiet line between messages.
/// The last `limit` entries, with a line first saying how many earlier ones are left out; the text of each is cut at
/// 6,000 characters. A message too large to read is shown as a line that says so.
public func readTranscript(at url: URL, limit: Int = 400) -> [TranscriptEntry] {
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [] }
    var out: [TranscriptEntry] = []
    var tools: [String] = []
    func flushTools() {
        guard !tools.isEmpty else { return }
        let shown = tools.prefix(6).joined(separator: ", ")
        out.append(TranscriptEntry(role: .tools, text: tools.count > 6 ? shown + ", and \(tools.count - 6) more" : shown))
        tools = []
    }
    for raw in lineSlices(of: data) {
        let line = Data(raw)
        if line.count > 400_000 {
            flushTools()
            out.append(TranscriptEntry(role: .tools, text: "A very large message is not shown here."))
            continue
        }
        guard let object = parseLine(line), let type = object["type"] as? String,
              (object["isSidechain"] as? Bool) != true, (object["isMeta"] as? Bool) != true,
              let message = object["message"] as? [String: Any]
        else { continue }
        if type == "user", let text = humanText(message) {
            flushTools()
            out.append(TranscriptEntry(role: .you, text: String(text.prefix(6000))))
        } else if type == "assistant" {
            var said: [String] = []
            var used: [String] = []
            for block in (message["content"] as? [[String: Any]]) ?? [] {
                switch block["type"] as? String {
                case "text":
                    if let text = block["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { said.append(text) }
                case "tool_use":
                    guard let name = block["name"] as? String else { continue }
                    let input = block["input"] as? [String: Any] ?? [:]
                    let target = (input["file_path"] ?? input["path"] ?? input["pattern"] ?? input["command"]) as? String
                    used.append(target.map { "\(name) \(String($0.prefix(60)))" } ?? name)
                default: break
                }
            }
            if !said.isEmpty {
                flushTools()
                out.append(TranscriptEntry(role: .claude, text: String(said.joined(separator: "\n\n").prefix(6000))))
            }
            tools += used
        }
    }
    flushTools()
    guard out.count > limit else { return out }
    let earlier = out.count - limit
    return [TranscriptEntry(role: .tools, text: "\(earlier) earlier entries are not shown.")] + out.suffix(limit)
}

/// Whether the account's own command line folder holds the transcript of `cliId` (directly or through a shared link):
/// only then does `claude --resume` in that account find the conversation.
public func accountHoldsTranscript(cliId: String, account: AccountCopy, home: URL) -> Bool {
    guard !cliId.isEmpty, !cliId.contains("/") else { return false }
    let folder: URL
    if let dir = account.cliConfigDir, !dir.isEmpty {
        folder = URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true)
    } else if account.isDefault {
        folder = home.appendingPathComponent(".claude", isDirectory: true)
    } else {
        return false
    }
    let projects = folder.appendingPathComponent("projects", isDirectory: true).resolvingSymlinksInPath()
    for name in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] where !name.hasPrefix(".") {
        let file = projects.appendingPathComponent(name).appendingPathComponent("\(cliId).jsonl")
        if FileManager.default.fileExists(atPath: file.path) { return true }
    }
    return false
}

/// "claude-opus-4-5-20251101" reads "Opus 4.5". An unknown name is returned as it is.
public func prettyModelName(_ raw: String) -> String {
    let lower = raw.lowercased()
    guard let family = ["opus", "sonnet", "haiku"].first(where: { lower.contains($0) }) else { return raw.isEmpty ? "Unknown" : raw }
    let parts = lower.split(separator: "-").map(String.init)
    guard let at = parts.firstIndex(of: family) else { return family.capitalized }
    var numbers: [String] = []
    for part in parts[(at + 1)...] where part.allSatisfy(\.isNumber) && part.count <= 2 { numbers.append(part) }
    // Names that put the version first ("claude-3-5-sonnet-...") carry it before the family.
    if numbers.isEmpty {
        for part in parts[..<at].reversed() where part.allSatisfy(\.isNumber) && part.count <= 2 { numbers.insert(part, at: 0) }
    }
    return ([family.capitalized] + [numbers.prefix(2).joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
}

// MARK: - Sessions

/// Transcript numbers kept between scans, keyed by file, and valid while its size and time are unchanged.
public final class TranscriptStatsCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (size: Int, modified: Date, stats: TranscriptStats)] = [:]

    public init() {}

    public func stats(for url: URL) -> TranscriptStats {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? Int) ?? 0
        let modified = (attributes?[.modificationDate] as? Date) ?? .distantPast
        if size > 150_000_000 { return TranscriptStats() }
        if let hit = lock.withLock({ entries[url.path] }), hit.size == size, hit.modified == modified { return hit.stats }
        let stats = readTranscriptStats(at: url)
        lock.withLock { entries[url.path] = (size, modified, stats) }
        return stats
    }
}

/// One conversation, across every account that holds a record of it.
public struct ScannedSession: Equatable, Sendable {
    /// `local_<uuid>`.
    public var sessionId: String
    /// `local_<uuid>.json`.
    public var fileName: String
    public var title: String?
    public var cwd: String
    /// The Claude Code conversation of the newest record: the transcript name, and what `--resume` takes.
    public var cliSessionId: String
    /// Milliseconds since the epoch of the newest record.
    public var lastActivityAt: Int
    /// Account ids that have a record, with the activity and conversation id each holds.
    public var holders: [String]
    public var activity: [String: Int]
    public var cliIds: [String: String]
    /// Main's copy would be brought into another account by the engine's sync (it is usable and mirrored).
    public var bringable: Bool
    public var transcript: String?
    public var stats: TranscriptStats?

    public init(
        sessionId: String, fileName: String, title: String?, cwd: String, cliSessionId: String, lastActivityAt: Int,
        holders: [String], activity: [String: Int], cliIds: [String: String], bringable: Bool = true,
        transcript: String? = nil, stats: TranscriptStats? = nil
    ) {
        self.sessionId = sessionId; self.fileName = fileName; self.title = title; self.cwd = cwd
        self.cliSessionId = cliSessionId; self.lastActivityAt = lastActivityAt; self.holders = holders
        self.activity = activity; self.cliIds = cliIds; self.bringable = bringable
        self.transcript = transcript; self.stats = stats
    }
}

/// Reads every account's session records and joins them by file name. Archived and remote conversations are left out.
/// `main` is the account the engine brings conversations from.
public func scanSessions(
    accounts: [AccountCopy], home: URL, eligibility: EligibilityContext, cache: TranscriptStatsCache
) -> [ScannedSession] {
    guard let main = accounts.first(where: \.isDefault) ?? accounts.first else { return [] }
    struct Held { var account: String; var record: SessionRecord }
    var byFile: [String: [Held]] = [:]
    var wanted: Set<String> = []
    for account in accounts {
        guard let dir = resolveSessionsDir(for: account, home: home) else { continue }
        let records = readRecords(in: dir).records
        if account.id == main.id { wanted = wantedSet(records, eligibility) }
        for record in records { byFile[record.fileName, default: []].append(Held(account: account.id, record: record)) }
    }

    // Where each transcript is: `<cli folder>/projects/<folder>/<id>.jsonl`, over every account's folder.
    var folders: [URL] = []
    for account in accounts {
        if let dir = account.cliConfigDir, !dir.isEmpty {
            folders.append(URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true))
        } else if account.isDefault {
            folders.append(home.appendingPathComponent(".claude", isDirectory: true))
        }
    }
    var index: [String: URL] = [:]
    var visited = Set<String>()
    for folder in folders {
        let projects = folder.appendingPathComponent("projects", isDirectory: true).resolvingSymlinksInPath()
        guard visited.insert(projects.path).inserted else { continue }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] where !name.hasPrefix(".") {
            let sub = projects.appendingPathComponent(name, isDirectory: true)
            for file in (try? FileManager.default.contentsOfDirectory(atPath: sub.path)) ?? [] where file.hasSuffix(".jsonl") {
                let id = String(file.dropLast(6))
                if index[id] == nil { index[id] = sub.appendingPathComponent(file) }
            }
        }
    }

    var result: [ScannedSession] = []
    for (fileName, held) in byFile.sorted(by: { $0.key < $1.key }) {
        guard let newest = held.max(by: { $0.record.lastActivityAt < $1.record.lastActivityAt }) else { continue }
        let record = newest.record
        guard !record.isArchived, record.envScopeId == nil || record.envScopeId == "builtin_local" else { continue }
        let transcript = index[record.cliSessionId]
        var activity: [String: Int] = [:]
        var cliIds: [String: String] = [:]
        for item in held {
            activity[item.account] = item.record.lastActivityAt
            cliIds[item.account] = item.record.cliSessionId
        }
        result.append(ScannedSession(
            sessionId: record.sessionId, fileName: fileName, title: record.title, cwd: record.cwd,
            cliSessionId: record.cliSessionId, lastActivityAt: record.lastActivityAt,
            holders: accounts.map(\.id).filter { activity[$0] != nil }, activity: activity, cliIds: cliIds,
            bringable: wanted.contains(fileName), transcript: transcript?.path,
            stats: transcript.map { cache.stats(for: $0) }
        ))
    }
    return result
}

// MARK: - Projects

/// What a project folder looks like.
public struct ProjectInfo: Equatable, Sendable {
    public var exists: Bool
    public var branch: String
    /// Files `git status` lists as changed or new.
    public var dirty: Int
    public var hasInstructions: Bool
    public var instructionsModified: Date?
    /// The text of CLAUDE.md, cut at 64 KB.
    public var instructionsText: String?
    public var language: String
    /// Servers written in the folder's `.mcp.json`.
    public var servers: [ProjectServerInfo]

    public init(
        exists: Bool, branch: String = "", dirty: Int = 0, hasInstructions: Bool = false, instructionsModified: Date? = nil,
        instructionsText: String? = nil, language: String = "Other", servers: [ProjectServerInfo] = []
    ) {
        self.exists = exists; self.branch = branch; self.dirty = dirty; self.hasInstructions = hasInstructions
        self.instructionsModified = instructionsModified; self.instructionsText = instructionsText
        self.language = language; self.servers = servers
    }
}

/// A server written in a project's `.mcp.json`.
public struct ProjectServerInfo: Equatable, Sendable {
    public var name: String
    /// "stdio", "http" or "sse".
    public var transport: String

    public init(name: String, transport: String) { self.name = name; self.transport = transport }
}

/// The servers in `<folder>/.mcp.json`, sorted by name. A missing or unreadable file gives none.
public func readProjectServers(at folder: String) -> [ProjectServerInfo] {
    guard let data = FileManager.default.contents(atPath: folder + "/.mcp.json"), data.count <= 1_000_000,
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let servers = object["mcpServers"] as? [String: Any]
    else { return [] }
    return servers.keys.sorted().map { name in
        let entry = servers[name] as? [String: Any] ?? [:]
        let declared = (entry["type"] as? String)?.lowercased()
        let transport = declared ?? (entry["url"] != nil ? "http" : "stdio")
        return ProjectServerInfo(name: name, transport: transport)
    }
}

/// The branch from `.git/HEAD` (a file `.git` that points elsewhere is followed), or empty when not a git folder.
public func gitBranch(of folder: String) -> String {
    let fm = FileManager.default
    var git = folder + "/.git"
    var isDirectory: ObjCBool = false
    guard fm.fileExists(atPath: git, isDirectory: &isDirectory) else { return "" }
    if !isDirectory.boolValue {
        guard let text = fm.contents(atPath: git).map({ String(decoding: $0, as: UTF8.self) }),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return "" }
        let target = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
        git = target.hasPrefix("/") ? target : folder + "/" + target
    }
    guard let head = fm.contents(atPath: git + "/HEAD").map({ String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) })
    else { return "" }
    if head.hasPrefix("ref: refs/heads/") { return String(head.dropFirst(16)) }
    return String(head.prefix(7))
}

/// The number of changed files `git status` reports, or 0 when git is missing, slow (over 4 seconds) or says no.
public func gitDirtyCount(of folder: String) -> Int {
    guard FileManager.default.fileExists(atPath: folder + "/.git") else { return 0 }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", folder, "status", "--porcelain"]
    var environment = ProcessInfo.processInfo.environment
    environment["GIT_OPTIONAL_LOCKS"] = "0"
    environment["GIT_TERMINAL_PROMPT"] = "0"
    process.environment = environment
    // Output goes to a file, not a pipe: nothing has to read while git runs, so no thread can be left waiting for one.
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("git-status-\(UUID().uuidString)")
    guard FileManager.default.createFile(atPath: out.path, contents: nil), let handle = try? FileHandle(forWritingTo: out) else { return 0 }
    defer { try? handle.close(); try? FileManager.default.removeItem(at: out) }
    process.standardOutput = handle
    process.standardError = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    do { try process.run() } catch { return 0 }
    if done.wait(timeout: .now() + 4) == .timedOut {
        process.terminate()
        return 0
    }
    guard process.terminationStatus == 0, let data = try? Data(contentsOf: out) else { return 0 }
    return data.split(separator: 0x0A, omittingEmptySubsequences: true).count
}

public func scanProject(at folder: String) -> ProjectInfo {
    let fm = FileManager.default
    var isDirectory: ObjCBool = false
    guard fm.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
        return ProjectInfo(exists: false, branch: "", dirty: 0, hasInstructions: false, instructionsModified: nil, instructionsText: nil, language: "Other", servers: [])
    }
    let instructions = folder + "/CLAUDE.md"
    func has(_ name: String) -> Bool { fm.fileExists(atPath: folder + "/" + name) }
    let language: String
    if has("Package.swift") || ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).contains(where: { $0.hasSuffix(".xcodeproj") }) {
        language = "Swift"
    } else if has("tsconfig.json") {
        language = "TypeScript"
    } else if has("package.json") {
        language = "JavaScript"
    } else if has("Cargo.toml") {
        language = "Rust"
    } else if has("go.mod") {
        language = "Go"
    } else if has("pyproject.toml") || has("requirements.txt") {
        language = "Python"
    } else {
        language = "Notes"
    }
    return ProjectInfo(
        exists: true, branch: gitBranch(of: folder), dirty: gitDirtyCount(of: folder),
        hasInstructions: fm.fileExists(atPath: instructions),
        instructionsModified: (try? fm.attributesOfItem(atPath: instructions))?[.modificationDate] as? Date,
        instructionsText: fm.contents(atPath: instructions).map { String(decoding: $0.prefix(65_536), as: UTF8.self) },
        language: language, servers: readProjectServers(at: folder)
    )
}

/// Creates `<folder>/CLAUDE.md` with `text`. Refuses when the folder is missing or the file (or a link of that name)
/// is already there; nothing else in the folder is touched.
@discardableResult
public func createProjectInstructions(in folder: String, text: String, backup: BackupSession) throws -> LibraryWriteResult {
    let fm = FileManager.default
    var isDirectory: ObjCBool = false
    guard folder.hasPrefix("/"), fm.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw LibraryError.missing(folder)
    }
    let url = URL(fileURLWithPath: folder + "/CLAUDE.md")
    guard (try? fm.attributesOfItem(atPath: url.path)) == nil else { throw LibraryError.alreadyThere("CLAUDE.md") }
    try Data(text.utf8).write(to: url, options: .withoutOverwriting)
    backup.recordAdded(url)
    return LibraryWriteResult(changed: [url.path])
}
