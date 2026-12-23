import Foundation

// Searching what was said in a conversation: your messages and Claude's replies, read from the transcript each time.
// Nothing is indexed or kept. What a tool read or ran is not searched.

/// Where a search was found in one message.
public struct TalkMatch: Equatable, Sendable {
    /// The line of the transcript, as `TranscriptEntry.line`.
    public var line: Int
    public var role: TranscriptEntry.Role
    /// The words around the match, on one line, cut with "..." where there is more.
    public var before: String
    public var match: String
    public var after: String

    public init(line: Int, role: TranscriptEntry.Role, before: String, match: String, after: String) {
        self.line = line
        self.role = role
        self.before = before
        self.match = match
        self.after = after
    }
}

public struct TalkHits: Equatable, Sendable {
    /// The first few, oldest first.
    public var shown: [TalkMatch]
    /// How many messages match.
    public var count: Int

    public init(shown: [TalkMatch], count: Int) {
        self.shown = shown
        self.count = count
    }
}

/// Capitals do not matter; accents do. Nil when nothing matches or there is nothing to look for.
public func searchConversation(at url: URL, for query: String, shown: Int = 2) -> TalkHits? {
    let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !wanted.isEmpty, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
    // Reading every line as JSON is slow, so the bytes are looked through first.
    let needle = plainRun(wanted)
    if let needle, !data.withUnsafeBytes({ holds($0, needle) }) { return nil }

    var matches: [TalkMatch] = []
    var count = 0
    for (number, raw) in lineSlices(of: data).enumerated() {
        guard raw.count <= 400_000 else { continue }
        if let needle, !raw.withUnsafeBytes({ holds($0, needle) }) { continue }
        autoreleasepool {
            guard let (role, text) = spoken(Data(raw)), let found = text.range(of: wanted, options: .caseInsensitive) else { return }
            count += 1
            if matches.count < shown { matches.append(snippet(text, found, line: number, role: role)) }
        }
    }
    return count > 0 ? TalkHits(shown: matches, count: count) : nil
}

/// Where every account's transcripts are: `<cli folder>/projects/<folder>/<id>.jsonl`, by conversation id.
public func transcriptFiles(accounts: [AccountCopy], home: URL) -> [String: URL] {
    var index: [String: URL] = [:]
    var visited = Set<String>()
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
        guard visited.insert(projects.path).inserted else { continue }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] where !name.hasPrefix(".") {
            let sub = projects.appendingPathComponent(name, isDirectory: true)
            for file in (try? FileManager.default.contentsOfDirectory(atPath: sub.path)) ?? [] where file.hasSuffix(".jsonl") {
                let id = String(file.dropLast(6))
                if index[id] == nil { index[id] = sub.appendingPathComponent(file) }
            }
        }
    }
    return index
}

/// What one line of a transcript says, when it is one of the two of you speaking.
private func spoken(_ line: Data) -> (TranscriptEntry.Role, String)? {
    guard let object = parseLine(line), let type = object["type"] as? String,
          (object["isSidechain"] as? Bool) != true, (object["isMeta"] as? Bool) != true,
          (object["isCompactSummary"] as? Bool) != true,
          let message = object["message"] as? [String: Any]
    else { return nil }
    if type == "assistant" {
        let said = ((message["content"] as? [[String: Any]]) ?? [])
            .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        return said.isEmpty ? nil : (.claude, said.joined(separator: "\n\n"))
    }
    guard type == "user", var text = humanText(message) else { return nil }
    // Notes the app writes into your message are not your words.
    while let open = text.range(of: "<system-reminder>"),
          let close = text.range(of: "</system-reminder>", range: open.upperBound..<text.endIndex) {
        text.removeSubrange(open.lowerBound..<close.upperBound)
    }
    let notes = ["<task-notification", "<ci-monitor-event", "<side-sessions-event", "[Request interrupted"]
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty || notes.contains(where: text.hasPrefix) ? nil : (.you, text)
}

private let before = 40
private let after = 90

private func snippet(_ text: String, _ found: Range<String.Index>, line: Int, role: TranscriptEntry.Role) -> TalkMatch {
    let start = text.index(found.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
    let end = text.index(found.upperBound, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
    func oneLine(_ part: Substring) -> String {
        var out = ""
        var space = false
        for character in part {
            if character.isWhitespace {
                space = true
            } else {
                if space { out.append(" ") }
                space = false
                out.append(character)
            }
        }
        return space ? out + " " : out
    }
    var lead = oneLine(text[start..<found.lowerBound])
    var tail = oneLine(text[found.upperBound..<end])
    if start > text.startIndex {
        // Not from the middle of a word.
        if let space = lead.firstIndex(of: " "), lead.index(after: space) < lead.endIndex { lead = String(lead[lead.index(after: space)...]) }
        lead = "..." + lead
    }
    if end < text.endIndex { tail += "..." }
    return TalkMatch(line: line, role: role, before: lead, match: oneLine(text[found]), after: tail)
}

/// The longest stretch of `query` that a transcript holds byte for byte, capitals aside: plain ASCII with nothing JSON
/// would write another way. Nil when there is too little of it to rule a file out.
private func plainRun(_ query: String) -> [UInt8]? {
    var best: [UInt8] = []
    var run: [UInt8] = []
    for byte in query.utf8 {
        if byte >= 0x20, byte < 0x7F, byte != 0x22, byte != 0x5C, byte != 0x2F {
            run.append(byte >= 0x41 && byte <= 0x5A ? byte + 32 : byte)
            if run.count > best.count { best = run }
        } else {
            run = []
        }
    }
    return best.count >= 2 ? best : nil
}

/// Whether `needle`, in small letters, is in the bytes, capitals or not.
private func holds(_ bytes: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Bool {
    guard let base = bytes.baseAddress, let first = needle.first, bytes.count >= needle.count else { return false }
    let capital = first >= 0x61 && first <= 0x7A ? first - 32 : first
    let end = bytes.count - needle.count + 1
    func next(_ byte: UInt8, from: Int) -> Int {
        guard from < end, let found = memchr(base + from, Int32(byte), end - from) else { return end }
        return base.distance(to: UnsafeRawPointer(found))
    }
    var small = next(first, from: 0)
    var large = capital == first ? end : next(capital, from: 0)
    while min(small, large) < end {
        let at = min(small, large)
        var index = 1
        while index < needle.count {
            var byte = base.load(fromByteOffset: at + index, as: UInt8.self)
            if byte >= 0x41, byte <= 0x5A { byte += 32 }
            if byte != needle[index] { break }
            index += 1
        }
        if index == needle.count { return true }
        if at == small { small = next(first, from: at + 1) } else { large = next(capital, from: at + 1) }
    }
    return false
}
