import Foundation

// Usage, measured from the Claude Code transcripts of each account: `<cli folder>/projects/<folder>/<id>.jsonl`, and the
// folders of sub agents inside them. Every answer Claude wrote carries the tokens it used and the time it was written.
// Reading changes nothing. Only numbers, times, model names and conversation ids are kept: no text of a conversation is
// held, and nothing is sent anywhere.
//
// What counts is the same as on the Sessions page: input tokens, output tokens and tokens written to the cache. Tokens
// read back from the cache are left out, so a long conversation is not counted again with every message.

/// One answer in a transcript.
public struct UsageEntry: Equatable, Sendable {
    /// The id of the answer; Claude Code writes one line per block of an answer, all with this id.
    public var messageId: String
    /// Seconds since the epoch.
    public var time: Int
    public var model: String
    public var tokens: Int
}

/// What one account used, at one moment, in one conversation.
public struct UsageRecord: Equatable, Sendable {
    public var account: String
    /// The Claude Code conversation: the name of its transcript.
    public var session: String
    public var time: Int
    public var model: String
    public var tokens: Int

    public init(account: String, session: String, time: Int, model: String, tokens: Int) {
        self.account = account; self.session = session; self.time = time; self.model = model; self.tokens = tokens
    }
}

/// What was read from each transcript, kept between scans and launches while its size and modification time stay the same.
public final class UsageScanCache: @unchecked Sendable {
    private struct Item: Codable, Sendable {
        var size: Int
        var modified: Double
        var offset: Int
        var mark: Data
        /// What the finished lines hold.
        var finished: UsageFileRead
        /// The same with an unfinished last line, when there is one.
        var whole: UsageFileRead?
        var read: UsageFileRead { whole ?? finished }
    }

    private let kept: Kept<Item>

    /// - Parameter file: where the numbers are kept between launches; nil keeps them in memory only.
    public init(file: URL? = nil) {
        kept = Kept(file: file, version: 2)
    }

    /// The number of files held.
    public var count: Int { kept.count }

    func file(at url: URL, size: Int, modified: Double) -> UsageFileRead {
        let key = url.path
        let held = kept[key]
        if let held, held.size == size, held.modified == modified { return held.read }
        // Only added to since last time: the new lines are read on their own.
        var finished = UsageFileRead()
        var offset = 0
        if let held, size > held.size, held.offset > 0, tailMark(of: url, before: held.offset) == held.mark {
            finished = held.finished
            offset = held.offset
        }
        let result = readUsage(at: url, from: offset, into: &finished)
        let item = Item(
            size: size, modified: modified, offset: result.offset, mark: tailMark(of: url, before: result.offset),
            finished: finished, whole: result.read == finished ? nil : result.read
        )
        kept[key] = item
        return result.read
    }

    /// Keeps what was read for the next launch, when something was.
    public func save() { kept.save() }
}

/// The answers of one transcript, each counted once. Sub agent lines are included: they use tokens too.
public func readUsageEntries(at url: URL) -> [UsageEntry] { readUsageFile(at: url).entries }

/// What one transcript holds: its answers, and the times Claude said a limit was reached.
public struct UsageFileRead: Equatable, Sendable, Codable {
    public var entries: [UsageEntry] = []
    public var hits: [LimitMessage] = []

    public init() {}

    // Written as three blocks and not one dictionary per answer: there are hundreds of thousands, read at every launch.
    private enum CodingKeys: String, CodingKey { case ids, models, numbers, hits }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hits = try values.decode([LimitMessage].self, forKey: .hits)
        let models = try values.decode([String].self, forKey: .models)
        let ids = try values.decode(String.self, forKey: .ids).split(separator: "\n", omittingEmptySubsequences: false)
        let numbers = try values.decode(Data.self, forKey: .numbers)
        guard numbers.count.isMultiple(of: 24), numbers.count == 0 || numbers.count / 24 == ids.count else {
            throw DecodingError.dataCorruptedError(forKey: .numbers, in: values, debugDescription: "Numbers and ids differ")
        }
        entries = try numbers.withUnsafeBytes { buffer in
            try (0..<buffer.count / 24).map { index in
                func number(_ at: Int) -> Int { Int(buffer.loadUnaligned(fromByteOffset: index * 24 + at * 8, as: Int64.self)) }
                let model = number(2)
                guard models.indices.contains(model) else {
                    throw DecodingError.dataCorruptedError(forKey: .models, in: values, debugDescription: "No such model")
                }
                return UsageEntry(messageId: String(ids[index]), time: number(0), model: models[model], tokens: number(1))
            }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var models: [String: Int] = [:]
        var numbers = Data(capacity: entries.count * 24)
        for entry in entries {
            let model = models[entry.model] ?? models.count
            models[entry.model] = model
            for number in [entry.time, entry.tokens, model] {
                withUnsafeBytes(of: Int64(number)) { numbers.append(contentsOf: $0) }
            }
        }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(hits, forKey: .hits)
        try values.encode(models.sorted { $0.value < $1.value }.map(\.key), forKey: .models)
        try values.encode(entries.map(\.messageId).joined(separator: "\n"), forKey: .ids)
        try values.encode(numbers, forKey: .numbers)
    }
}

/// A time a usage limit was reached, as the conversation log says it.
public struct LimitMessage: Equatable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable { case five, week, opus, other }
    public var account: String
    /// Seconds since the epoch of the message.
    public var time: Int
    public var kind: Kind
    /// Seconds since the epoch of the reset the message names, when it names one.
    public var resetsAt: Int?

    public init(account: String, time: Int, kind: Kind, resetsAt: Int?) {
        self.account = account; self.time = time; self.kind = kind; self.resetsAt = resetsAt
    }
}

public func readUsageFile(at url: URL) -> UsageFileRead {
    var finished = UsageFileRead()
    return readUsage(at: url, from: 0, into: &finished).read
}

/// Reads on from `offset`, adding the finished lines to `finished`. Returns all of it with an unfinished last line, and
/// where to carry on.
private func readUsage(at url: URL, from offset: Int, into finished: inout UsageFileRead) -> (read: UsageFileRead, offset: Int) {
    let usageMarker = Data("\"output_tokens\"".utf8)
    let errorMarker = Data("\"isApiErrorMessage\":true".utf8)
    var seen = Set(finished.entries.map(\.messageId))
    func date(_ text: String?) -> Date? {
        text.flatMap {
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0)) ?? (try? Date.ISO8601FormatStyle().parse($0))
        }
    }
    func take(_ line: Data, into out: inout UsageFileRead) {
        // Most lines are people's messages and tool results: skip them without reading them.
        let isError = line.range(of: errorMarker) != nil
        guard isError || line.range(of: usageMarker) != nil else { return }
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              (object["type"] as? String) == "assistant",
              let message = object["message"] as? [String: Any]
        else { return }
        if isError {
            if let when = date(object["timestamp"] as? String), let hit = parseLimitHit(text: messageText(message), at: when) {
                out.hits.append(LimitMessage(account: "", time: Int(when.timeIntervalSince1970), kind: hit.kind, resetsAt: hit.resetsAt.map { Int($0.timeIntervalSince1970) }))
            }
            return
        }
        guard let usage = message["usage"] as? [String: Any] else { return }
        let model = (message["model"] as? String) ?? ""
        if model.hasPrefix("<") { return }
        let id = (message["id"] as? String) ?? ""
        if !id.isEmpty, !seen.insert(id).inserted { return }
        let tokens = ((usage["input_tokens"] as? Int) ?? 0) + ((usage["output_tokens"] as? Int) ?? 0)
            + ((usage["cache_creation_input_tokens"] as? Int) ?? 0)
        guard tokens > 0, let when = date(object["timestamp"] as? String) else { return }
        out.entries.append(UsageEntry(messageId: id, time: Int(when.timeIntervalSince1970), model: model, tokens: tokens))
    }

    let keep = 2_000_000
    var unfinished: Data?
    let end = forEachLine(of: url, from: offset, keep: keep) { line, length, ended in
        guard length < keep else { return }
        if ended { take(line, into: &finished) } else { unfinished = line }
    }
    var all = finished
    if let unfinished { take(unfinished, into: &all) }
    return (all, end)
}

private func messageText(_ message: [String: Any]) -> String {
    if let text = message["content"] as? String { return text }
    return ((message["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
}

/// What a limit message says: which window, and when it starts again. Claude Code words it in several ways
/// ("You've hit your session limit · resets 3:45pm", "weekly limit · resets Mon 12:00am (Europe/Paris)",
/// "Claude AI usage limit reached|1760000000"), so it looks for the parts and does not depend on one sentence.
/// A line that does not look like a limit message, such as a plain "Rate limit reached" API error, gives nil.
public func parseLimitHit(text: String, at when: Date) -> (kind: LimitMessage.Kind, resetsAt: Date?)? {
    let lower = text.lowercased()
    guard lower.contains("limit") else { return nil }
    // The older form: an epoch second after a bar.
    if let range = lower.range(of: #"limit reached\|\d{9,11}"#, options: .regularExpression),
       let seconds = TimeInterval(lower[range].split(separator: "|").last ?? "") {
        return (.five, Date(timeIntervalSince1970: seconds))
    }
    guard lower.contains("reset") else { return nil }
    guard lower.contains("hit") || lower.contains("reached") || lower.contains("reach") else { return nil }
    let kind: LimitMessage.Kind = lower.contains("opus") ? .opus
        : (lower.contains("week") || lower.contains("7-day") || lower.contains("7 day")) ? .week
        : (lower.contains("session") || lower.contains("5-hour") || lower.contains("5 hour") || lower.contains("five hour")) ? .five
        : .other
    return (kind, resetMoment(in: lower, after: when))
}

private func resetMoment(in lower: String, after when: Date) -> Date? {
    guard let range = lower.range(of: #"resets?\s+(?:at\s+)?(?:(mon|tue|wed|thu|fri|sat|sun)[a-z]*,?\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)"#, options: .regularExpression) else { return nil }
    let piece = String(lower[range])
    guard let regex = try? NSRegularExpression(pattern: #"(?:(mon|tue|wed|thu|fri|sat|sun)[a-z]*,?\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)$"#),
          let match = regex.firstMatch(in: piece, range: NSRange(piece.startIndex..., in: piece))
    else { return nil }
    func group(_ i: Int) -> String? { Range(match.range(at: i), in: piece).map { String(piece[$0]) } }
    guard var hour = group(2).flatMap(Int.init), hour >= 1, hour <= 12, let meridiem = group(4) else { return nil }
    let minute = group(3).flatMap(Int.init) ?? 0
    if meridiem == "pm", hour != 12 { hour += 12 }
    if meridiem == "am", hour == 12 { hour = 0 }
    var calendar = Calendar(identifier: .gregorian)
    // The message names its zone in brackets, such as (Europe/Paris), in its own spelling: look in the original text.
    if let zone = lower.range(of: #"\(([a-z_]+/[a-z_]+)\)"#, options: .regularExpression) {
        let name = String(lower[zone].dropFirst().dropLast())
        if let found = TimeZone.knownTimeZoneIdentifiers.first(where: { $0.lowercased() == name }), let tz = TimeZone(identifier: found) { calendar.timeZone = tz }
        else { calendar.timeZone = .current }
    } else {
        calendar.timeZone = .current
    }
    var components = DateComponents(hour: hour, minute: minute, second: 0)
    if let day = group(1), let index = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"].firstIndex(of: day) { components.weekday = index + 1 }
    return calendar.nextDate(after: when, matching: components, matchingPolicy: .nextTime)
}

/// What the accounts used since `since`, from their transcripts.
///
/// An answer is counted once however many folders hold it: bringing a conversation into another account copies its
/// transcript, so the copy repeats the answers of the original. The default account's folder is read first, because that
/// is where a conversation is made before it is brought in; answers only another account's folder holds belong to it.
///
/// Accounts whose `projects` folder is the same one (linked) cannot be told apart: a transcript does not say which account
/// wrote it. Their answers and limit messages come under the first of them, and `UsageScan.shared` names the group.
public func scanUsage(accounts: [AccountCopy], home: URL, since: Date, cache: UsageScanCache) -> [UsageRecord] {
    scanUsageAndLimits(accounts: accounts, home: home, since: since, cache: cache).records
}

/// What the accounts used, and the limit messages they were shown, since `since`.
public struct UsageScan: Equatable, Sendable {
    public var records: [UsageRecord] = []
    public var hits: [LimitMessage] = []
    /// The accounts that hold one and the same `projects` folder, the one their numbers come under first.
    public var shared: [[String]] = []
}

public func scanUsageAndLimits(accounts: [AccountCopy], home: URL, since: Date, cache: UsageScanCache) -> UsageScan {
    let fm = FileManager.default
    let ordered = accounts.filter(\.isDefault) + accounts.filter { !$0.isDefault }
    let cutoff = Int(since.timeIntervalSince1970)
    var visited = Set<String>()
    var seenAnswers = Set<String>()
    var seenHits = Set<String>()
    var out = UsageScan()
    var groups: [String: [String]] = [:]
    var groupOrder: [String] = []
    var files: [(account: String, url: URL, under: URL, size: Int, modified: Double)] = []
    for account in ordered {
        let folder: URL
        if let dir = account.cliConfigDir, !dir.isEmpty {
            folder = URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true)
        } else if account.isDefault {
            folder = home.appendingPathComponent(".claude", isDirectory: true)
        } else {
            continue
        }
        let projects = folder.appendingPathComponent("projects", isDirectory: true).resolvingSymlinksInPath()
        if groups[projects.path] == nil { groupOrder.append(projects.path) }
        groups[projects.path, default: []].append(account.id)
        for name in ((try? fm.contentsOfDirectory(atPath: projects.path)) ?? []).sorted() where !name.hasPrefix(".") {
            let sub = projects.appendingPathComponent(name, isDirectory: true).resolvingSymlinksInPath()
            // A folder two accounts share through a link is read once.
            guard visited.insert(sub.path).inserted,
                  let walker = fm.enumerator(at: sub, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles])
            else { continue }
            for case let file as URL in walker where file.pathExtension == "jsonl" {
                guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                      values.isRegularFile == true, let modified = values.contentModificationDate, let size = values.fileSize
                else { continue }
                // Nothing in a file untouched since the cutoff is newer than the cutoff.
                guard Int(modified.timeIntervalSince1970) >= cutoff else { continue }
                files.append((account.id, file, sub, size, modified.timeIntervalSince1970))
            }
        }
    }
    inParallel(files.map { (url: $0.url, size: $0.size, modified: $0.modified) }, size: { $0.size }) {
        _ = cache.file(at: $0.url, size: $0.size, modified: $0.modified)
    }
    for file in files {
        let session = sessionName(of: file.url, under: file.under)
        let read = cache.file(at: file.url, size: file.size, modified: file.modified)
        for entry in read.entries where entry.time >= cutoff {
            if !entry.messageId.isEmpty, !seenAnswers.insert(entry.messageId).inserted { continue }
            out.records.append(UsageRecord(account: file.account, session: session, time: entry.time, model: entry.model, tokens: entry.tokens))
        }
        // A copy of a conversation repeats the messages of the original: a hit is counted once.
        for hit in read.hits where hit.time >= cutoff && seenHits.insert("\(hit.time)-\(hit.kind.rawValue)-\(hit.resetsAt ?? 0)").inserted {
            out.hits.append(LimitMessage(account: file.account, time: hit.time, kind: hit.kind, resetsAt: hit.resetsAt))
        }
    }
    out.shared = groupOrder.compactMap { path in groups[path].flatMap { $0.count > 1 ? $0 : nil } }
    return out
}

/// `<id>.jsonl` is conversation `<id>`; a file inside `<id>/` (a sub agent) belongs to `<id>` as well.
private func sessionName(of file: URL, under folder: URL) -> String {
    // The enumerator may spell the folder differently (/var and /private/var): compare by components from the end.
    let parts = file.resolvingSymlinksInPath().pathComponents
    let base = folder.resolvingSymlinksInPath().pathComponents
    var shared = 0
    while shared < min(parts.count, base.count), parts[shared] == base[shared] { shared += 1 }
    let below = Array(parts.dropFirst(shared))
    if below.count > 1 { return below[0] }
    return file.deletingPathExtension().lastPathComponent
}

/// The CSV of the Usage page: one line per day and account, in thousands of tokens.
public func usageCSV(rows: [(date: String, account: String, tokensK: Int)]) -> String {
    func field(_ text: String) -> String {
        let clean = text.replacingOccurrences(of: "\"", with: "\"\"")
        return text.contains(",") || text.contains("\"") || text.contains("\n") ? "\"\(clean)\"" : clean
    }
    return (["date,account,tokens_thousands"] + rows.map { "\($0.date),\(field($0.account)),\($0.tokensK)" }).joined(separator: "\n") + "\n"
}
