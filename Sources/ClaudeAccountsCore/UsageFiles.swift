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

/// What was read from each transcript, kept while its size and modification time stay the same.
public final class UsageScanCache: @unchecked Sendable {
    private struct Item {
        var size: Int
        var modified: Double
        var read: UsageFileRead
    }

    private let lock = NSLock()
    private var items: [String: Item] = [:]

    public init() {}

    /// The number of files held.
    public var count: Int { lock.withLock { items.count } }

    func file(at url: URL, size: Int, modified: Double) -> UsageFileRead {
        let key = url.path
        if let hit = lock.withLock({ items[key] }), hit.size == size, hit.modified == modified { return hit.read }
        let read = readUsageFile(at: url)
        lock.withLock { items[key] = Item(size: size, modified: modified, read: read) }
        return read
    }
}

/// The answers of one transcript, each counted once. Sub agent lines are included: they use tokens too.
public func readUsageEntries(at url: URL) -> [UsageEntry] { readUsageFile(at: url).entries }

/// What one transcript holds: its answers, and the times Claude said a limit was reached.
public struct UsageFileRead: Equatable, Sendable {
    public var entries: [UsageEntry] = []
    public var hits: [LimitMessage] = []
}

/// A time a usage limit was reached, as the conversation log says it.
public struct LimitMessage: Equatable, Sendable {
    public enum Kind: String, Sendable { case five, week, opus, other }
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
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return UsageFileRead() }
    let usageMarker = Data("\"output_tokens\"".utf8)
    let errorMarker = Data("\"isApiErrorMessage\":true".utf8)
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let plain = ISO8601DateFormatter()
    func date(_ text: String?) -> Date? { text.flatMap { formatter.date(from: $0) ?? plain.date(from: $0) } }
    var seen = Set<String>()
    var out = UsageFileRead()
    for raw in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
        // Most lines are people's messages and tool results: skip them without reading them.
        guard raw.count < 2_000_000 else { continue }
        let isError = raw.range(of: errorMarker) != nil
        guard isError || raw.range(of: usageMarker) != nil else { continue }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(raw))) as? [String: Any],
              (object["type"] as? String) == "assistant",
              let message = object["message"] as? [String: Any]
        else { continue }
        if isError {
            if let when = date(object["timestamp"] as? String), let hit = parseLimitHit(text: messageText(message), at: when) {
                out.hits.append(LimitMessage(account: "", time: Int(when.timeIntervalSince1970), kind: hit.kind, resetsAt: hit.resetsAt.map { Int($0.timeIntervalSince1970) }))
            }
            continue
        }
        guard let usage = message["usage"] as? [String: Any] else { continue }
        let model = (message["model"] as? String) ?? ""
        if model.hasPrefix("<") { continue }
        let id = (message["id"] as? String) ?? ""
        if !id.isEmpty, !seen.insert(id).inserted { continue }
        let tokens = ((usage["input_tokens"] as? Int) ?? 0) + ((usage["output_tokens"] as? Int) ?? 0)
            + ((usage["cache_creation_input_tokens"] as? Int) ?? 0)
        guard tokens > 0, let when = date(object["timestamp"] as? String) else { continue }
        out.entries.append(UsageEntry(messageId: id, time: Int(when.timeIntervalSince1970), model: model, tokens: tokens))
    }
    return out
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
                let session = sessionName(of: file, under: sub)
                let read = cache.file(at: file, size: size, modified: modified.timeIntervalSince1970)
                for entry in read.entries where entry.time >= cutoff {
                    if !entry.messageId.isEmpty, !seenAnswers.insert(entry.messageId).inserted { continue }
                    out.records.append(UsageRecord(account: account.id, session: session, time: entry.time, model: entry.model, tokens: entry.tokens))
                }
                // A copy of a conversation repeats the messages of the original: a hit is counted once.
                for hit in read.hits where hit.time >= cutoff && seenHits.insert("\(hit.time)-\(hit.kind.rawValue)-\(hit.resetsAt ?? 0)").inserted {
                    out.hits.append(LimitMessage(account: account.id, time: hit.time, kind: hit.kind, resetsAt: hit.resetsAt))
                }
            }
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
