import Foundation

/// What the menu bar item and its panel show, as chosen in the panel.
struct MenuBarLook: Codable, Equatable, Sendable {
    /// Which limits are written beside the icon.
    enum Limits: String, Codable, CaseIterable, Sendable { case both, five, week }
    /// How they are written: two small lines, one line, or two small bars.
    enum Style: String, Codable, CaseIterable, Sendable { case stacked, line, bars }

    var limits = Limits.both
    var style = Style.stacked
    /// Percentages say what is left rather than what is used, beside the icon and in the panel.
    var countsLeft = false
    var sessions = true
    var sessionCount = 3
    var projects = true
    /// The conversations that used most of an account's 5 hours.
    var breakdown = true
    var tokens = true
    var weekEstimate = true
    var moveAdvice = true
    var newSession = true
    var quit = true

    static let sessionCounts = [2, 3, 5]

    init() {}

    /// Anything a file does not say, or says in a way this version does not know, stays as it is by default.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? values.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let base = MenuBarLook()
        limits = read(.limits, base.limits)
        style = read(.style, base.style)
        countsLeft = read(.countsLeft, base.countsLeft)
        sessions = read(.sessions, base.sessions)
        sessionCount = read(.sessionCount, base.sessionCount)
        projects = read(.projects, base.projects)
        breakdown = read(.breakdown, base.breakdown)
        tokens = read(.tokens, base.tokens)
        weekEstimate = read(.weekEstimate, base.weekEstimate)
        moveAdvice = read(.moveAdvice, base.moveAdvice)
        newSession = read(.newSession, base.newSession)
        quit = read(.quit, base.quit)
    }
}
