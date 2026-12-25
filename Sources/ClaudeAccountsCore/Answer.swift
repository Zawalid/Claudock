import Foundation

// Answering a session's question from outside the desktop app, by pressing one of its own choices. No window code
// here: the window is reached through what is passed in, so every rule is tested with a made-up one.

/// What the desktop app's window shows of a question.
public struct AnswerScreen: Equatable, Sendable {
    /// A window shows the session asked for.
    public var shows: Bool
    /// Question cards in that window: more than one when two sessions sit side by side.
    public var cards: Int
    /// What the card's choices are called, in order.
    public var choices: [String]
    /// The choices already marked.
    public var chosen: [Int]
    /// What is written in the card's box for another answer.
    public var typed: String

    public init(shows: Bool, cards: Int = 0, choices: [String] = [], chosen: [Int] = [], typed: String = "") {
        self.shows = shows; self.cards = cards; self.choices = choices; self.chosen = chosen; self.typed = typed
    }
}

/// Why the question was not answered.
public enum AnswerRefusal: Equatable, Sendable {
    case changed, gone, unreadable, notShown, noCard, sideBySide, different, begun, notSent, chosenNotSent
}

public enum AnswerOutcome: Equatable, Sendable {
    case answered
    /// The choice was pressed, the card is gone and the session has not recorded an answer.
    case unconfirmed
    case refused(AnswerRefusal)
}

/// The ways into one session's question.
public struct AnswerDoor: Sendable {
    /// Nil when the window cannot be read at all.
    public var look: @Sendable () async -> AnswerScreen?
    /// Brings the session on screen.
    public var open: @Sendable () async -> Void
    public var press: @Sendable (Int) async -> Void
    /// Why the question can no longer be answered, read fresh.
    public var check: @Sendable () async -> AnswerRefusal?
    /// The session's own file has the answer.
    public var answered: @Sendable () async -> Bool
    public var pause: @Sendable (Duration) async throws -> Void

    public init(
        look: @escaping @Sendable () async -> AnswerScreen?,
        open: @escaping @Sendable () async -> Void,
        press: @escaping @Sendable (Int) async -> Void,
        check: @escaping @Sendable () async -> AnswerRefusal?,
        answered: @escaping @Sendable () async -> Bool,
        pause: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.look = look; self.open = open; self.press = press
        self.check = check; self.answered = answered; self.pause = pause
    }
}

/// Whether a window's choices are the question's, in order. A choice is named by its label, and may go on with what
/// it says about itself.
public func choicesMatch(_ names: [String], _ labels: [String]) -> Bool {
    func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    guard !labels.isEmpty, names.count == labels.count else { return false }
    return zip(names, labels).allSatisfy { name, label in
        let name = flat(name), label = flat(label)
        guard !label.isEmpty, name.hasPrefix(label) else { return false }
        guard let next = name.dropFirst(label.count).first else { return true }
        return !next.isLetter && !next.isNumber
    }
}

/// Presses choice `index` of the question whose choices are `labels`, or says why not. It is pressed only when the
/// window shows the session, has one card with exactly those choices, nothing is marked or written on it yet, and
/// the session is still asking that question. It is pressed once: nothing here tries again.
public func deliverAnswer(
    _ index: Int, of labels: [String], through door: AnswerDoor, patience: Duration = .seconds(12)
) async -> AnswerOutcome {
    guard labels.indices.contains(index) else { return .refused(.different) }
    if let stop = await door.check() { return .refused(stop) }

    guard var screen = await door.look() else { return .refused(.unreadable) }
    if !screen.shows { await door.open() }
    var waits = 0
    // Reading a long conversation's window is slow, so the tries are bounded by time as well as by number.
    let deadline = ContinuousClock.now + patience
    while !screen.shows || screen.cards == 0, waits < 40, ContinuousClock.now < deadline {
        do { try await door.pause(.milliseconds(250)) } catch { return .refused(.notShown) }
        screen = await door.look() ?? AnswerScreen(shows: false)
        waits += 1
    }
    guard screen.shows else { return .refused(.notShown) }
    guard screen.cards > 0 else { return .refused(.noCard) }
    guard screen.cards == 1 else { return .refused(.sideBySide) }
    guard choicesMatch(screen.choices, labels) else { return .refused(.different) }
    guard screen.chosen.isEmpty, screen.typed.isEmpty else { return .refused(.begun) }
    // Read again at the last moment: the question can be answered or replaced while the window is found.
    if let stop = await door.check() { return .refused(stop) }
    await door.press(index)

    for _ in 0..<12 {
        do { try await door.pause(.milliseconds(500)) } catch { break }
        if await door.answered() { return .answered }
    }
    if let still = await door.look(), still.shows, still.cards == 1, choicesMatch(still.choices, labels) {
        return .refused(still.chosen.contains(index) ? .chosenNotSent : .notSent)
    }
    return .unconfirmed
}
