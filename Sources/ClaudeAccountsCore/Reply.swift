import Foundation

// Sending a message into a session that is open in the desktop app. No window code here: the window is reached
// through what is passed in, so every rule is tested with a made-up one.

/// What the desktop app's window shows, as far as replying needs it.
public struct ReplyScreen: Equatable, Sendable {
    /// A window shows the session asked for.
    public var shows: Bool
    /// Message boxes in that window: more than one when two sessions sit side by side.
    public var boxes: Int
    /// What the box holds, empty when it shows only its hint.
    public var text: String
    public var canSend: Bool

    public init(shows: Bool, boxes: Int = 0, text: String = "", canSend: Bool = false) {
        self.shows = shows; self.boxes = boxes; self.text = text; self.canSend = canSend
    }
}

/// Why nothing was sent.
public enum ReplyRefusal: Equatable, Sendable {
    case empty, asking, gone, unreadable, notShown, noBox, sideBySide, draft, notTaken, movedAway, noSend, notSent
}

public enum ReplyOutcome: Equatable, Sendable {
    case sent
    /// Send was pressed and the session has not shown the message.
    case unconfirmed
    case refused(ReplyRefusal)
}

/// The ways into one session's window.
public struct ReplyDoor: Sendable {
    /// Nil when the window cannot be read at all.
    public var look: @Sendable () async -> ReplyScreen?
    /// Brings the session on screen.
    public var open: @Sendable () async -> Void
    /// Puts words in the box; an empty string empties it.
    public var write: @Sendable (String) async -> Void
    public var press: @Sendable () async -> Void
    /// Why the session cannot take a message now, read fresh.
    public var check: @Sendable () async -> ReplyRefusal?
    /// The session's own file has the message.
    public var arrived: @Sendable () async -> Bool
    public var pause: @Sendable (Duration) async throws -> Void

    public init(
        look: @escaping @Sendable () async -> ReplyScreen?,
        open: @escaping @Sendable () async -> Void,
        write: @escaping @Sendable (String) async -> Void,
        press: @escaping @Sendable () async -> Void,
        check: @escaping @Sendable () async -> ReplyRefusal?,
        arrived: @escaping @Sendable () async -> Bool,
        pause: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.look = look; self.open = open; self.write = write; self.press = press
        self.check = check; self.arrived = arrived; self.pause = pause
    }
}

/// The lines that hold words, so a box that spaces paragraphs its own way still compares.
public func replyLines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

/// Puts `text` into the session and presses Send, or says why not. Send is pressed only when the window shows the
/// session, has one box, that box was empty and now holds these lines, and the session is not asking anything.
/// It is pressed once: nothing here tries again. `patience` is how long the session may take to come on screen.
public func deliverReply(_ text: String, through door: ReplyDoor, patience: Duration = .seconds(12)) async -> ReplyOutcome {
    let lines = replyLines(text)
    guard !lines.isEmpty else { return .refused(.empty) }
    if let stop = await door.check() { return .refused(stop) }

    guard var screen = await door.look() else { return .refused(.unreadable) }
    if !screen.shows { await door.open() }
    var waits = 0
    // Reading a long conversation's window is slow, so the tries are bounded by time as well as by number.
    let deadline = ContinuousClock.now + patience
    while !screen.shows || screen.boxes == 0, waits < 40, ContinuousClock.now < deadline {
        do { try await door.pause(.milliseconds(250)) } catch { return .refused(.notShown) }
        screen = await door.look() ?? ReplyScreen(shows: false)
        waits += 1
    }
    guard screen.shows else { return .refused(.notShown) }
    guard screen.boxes > 0 else { return .refused(.noBox) }
    guard screen.boxes == 1 else { return .refused(.sideBySide) }
    guard replyLines(screen.text).isEmpty else { return .refused(.draft) }

    await door.write(text)
    do { try await door.pause(.milliseconds(500)) } catch { return .refused(.notShown) }
    guard let held = await door.look(), held.shows, held.boxes == 1 else { return .refused(.movedAway) }
    // Only words that are exactly the message are ever taken back out: anything else may have just been typed there.
    guard replyLines(held.text) == lines else { return .refused(.notTaken) }
    var stop: ReplyRefusal?
    if !held.canSend {
        stop = .noSend
    } else {
        // Read again at the last moment: a session can start asking while its box is being filled.
        stop = await door.check()
    }
    if let stop {
        await door.write("")
        return .refused(stop)
    }
    await door.press()

    for _ in 0..<12 {
        do { try await door.pause(.milliseconds(500)) } catch { break }
        guard await door.arrived() else { continue }
        // A busy session's file can gain a queued line that is not this one. Words still in the box were not taken.
        if let now = await door.look(), now.shows, replyLines(now.text) == lines { continue }
        return .sent
    }
    // Words still in the box were never sent. They are kept in the panel, so they are taken out of the app.
    if let still = await door.look(), still.shows, replyLines(still.text) == lines {
        await door.write("")
        return .refused(.notSent)
    }
    return .unconfirmed
}

/// Whether what was added to a session's file since `offset` holds the message. A session that was busy only
/// queues it, sometimes without its words.
public func replyArrived(in url: URL, since offset: Int, text: String, busy: Bool) -> Bool {
    guard let file = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? file.close() }
    guard (try? file.seek(toOffset: UInt64(max(0, offset)))) != nil, let added = try? file.readToEnd() else { return false }
    let wanted = replyLines(text).joined(separator: "\n")

    func holds(_ value: Any) -> Bool {
        switch value {
        case let string as String: return replyLines(string).joined(separator: "\n").contains(wanted)
        case let list as [Any]: return list.contains(where: holds)
        case let object as [String: Any]: return object.values.contains(where: holds)
        default: return false
        }
    }

    return added.split(separator: UInt8(ascii: "\n")).contains { line in
        guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              let kind = entry["type"] as? String, ["user", "queue-operation", "attachment"].contains(kind)
        else { return false }
        if busy, kind == "queue-operation", entry["operation"] as? String == "enqueue" { return true }
        return holds(entry)
    }
}

/// The desktop app's ids for a conversation in one account's copy: what that copy's window shows in its address.
public func desktopRecordIds(of cliId: String, account: AccountCopy, home: URL) -> Set<String> {
    guard let folder = resolveSessionsDir(for: account, home: home) else { return [] }
    return Set(readRecords(in: folder).records.filter { $0.cliSessionId == cliId }.map(\.sessionId))
}

/// Whether a window at this address shows one of these desktop sessions.
public func showsSession(_ url: URL, among ids: Set<String>) -> Bool {
    let parts = url.pathComponents
    return parts.count >= 3 && parts[1] == "epitaxy" && ids.contains(parts[2])
}
