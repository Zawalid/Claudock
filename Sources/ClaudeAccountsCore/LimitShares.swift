import Foundation

// What used a limit: the rise of an account's percentage, shared out between the conversations that were writing while
// it rose. The percentages are the ones the account's Claude app saved; the tokens are from the conversation logs. How
// Anthropic weighs a token against a limit is not published, so the split within one step is an estimate.

/// One moment the Claude app noted how full a window was.
public struct PlanSample: Equatable, Sendable {
    /// Seconds since the epoch.
    public var time: Int
    /// 0 to 100.
    public var percent: Double

    public init(time: Int, percent: Double) {
        self.time = time
        self.percent = percent
    }
}

/// Every reading a file holds of the two main windows, oldest first.
public struct PlanHistory: Equatable, Sendable {
    public var fiveHour: [PlanSample]
    public var week: [PlanSample]

    public init(fiveHour: [PlanSample] = [], week: [PlanSample] = []) {
        self.fiveHour = fiveHour
        self.week = week
    }
}

public struct LimitShare: Equatable, Sendable {
    /// The Claude Code conversation: the name of its transcript.
    public var session: String
    /// The model that wrote most of its tokens in the window.
    public var model: String
    /// Points of the limit when measured; percent of the tokens otherwise.
    public var points: Double

    public init(session: String, model: String, points: Double) {
        self.session = session
        self.model = model
        self.points = points
    }
}

public struct LimitBreakdown: Equatable, Sendable {
    public enum Method: Equatable, Sendable {
        /// Shares of the percentage the account has used.
        case measured
        /// Shares of the tokens, for when there is no reading to share out.
        case tokens
    }

    public var method: Method
    /// The points shared out: the newest percentage when measured, 100 otherwise.
    public var total: Double
    /// Largest first.
    public var shares: [LimitShare]
    /// Points that rose while no conversation on this Mac was writing.
    public var elsewhere: Double
    /// Most of it rose between readings far apart, so it leans on the token counts.
    public var rough: Bool

    public init(method: Method, total: Double, shares: [LimitShare], elsewhere: Double = 0, rough: Bool = false) {
        self.method = method
        self.total = total
        self.shares = shares
        self.elsewhere = elsewhere
        self.rough = rough
    }
}

/// Readings further apart than this say little about who was writing when.
private let roughGap = 30 * 60
/// A number that falls by more than this has started over.
private let dip = 2.0

/// - Parameters:
///   - records: the answers of the accounts that share these conversations.
///   - start: when the window began, in seconds since the epoch.
///   - startKnown: false when `start` is only "one window ago", so that the readings cannot be shared out.
/// - Returns: nil when there is neither an answer nor a reading in the window.
public func limitBreakdown(records: [UsageRecord], samples: [PlanSample], start: Int, startKnown: Bool, now: Int) -> LimitBreakdown? {
    let inside = records.filter { $0.time > start && $0.time <= now }.sorted { $0.time < $1.time }
    let readings = startKnown ? samples.filter { $0.time > start && $0.time <= now }.sorted { $0.time < $1.time } : []
    guard !inside.isEmpty || !readings.isEmpty else { return nil }

    var models: [String: [String: Int]] = [:]
    var tokens: [String: Int] = [:]
    for record in inside {
        tokens[record.session, default: 0] += record.tokens
        models[record.session, default: [:]][record.model, default: 0] += record.tokens
    }
    func shares(_ points: [String: Double]) -> [LimitShare] {
        points.filter { $0.value > 0 }
            .map { session, value in
                let model = models[session]?.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? ""
                return LimitShare(session: session, model: model, points: value)
            }
            .sorted { $0.points != $1.points ? $0.points > $1.points : $0.session < $1.session }
    }

    guard !readings.isEmpty else {
        let sum = tokens.values.reduce(0, +)
        guard sum > 0 else { return nil }
        return LimitBreakdown(method: .tokens, total: 100, shares: shares(tokens.mapValues { Double($0) / Double(sum) * 100 }))
    }

    var points: [String: Double] = [:]
    var elsewhere = 0.0
    var farApart = 0.0
    var percent = 0.0
    // The last time the number moved, and the last time it was read.
    var moved = start
    var read = start
    var next = 0
    for reading in readings {
        if reading.percent < percent - dip {
            // The window before this one: nothing of it counts, and what is there now was used since the last reading.
            points = [:]
            elsewhere = 0
            farApart = 0
            percent = 0
            moved = read
        }
        if reading.percent > percent {
            let rise = reading.percent - percent
            while next < inside.count, inside[next].time <= moved { next += 1 }
            var writing: [String: Int] = [:]
            var at = next
            while at < inside.count, inside[at].time <= reading.time {
                writing[inside[at].session, default: 0] += inside[at].tokens
                at += 1
            }
            let sum = writing.values.reduce(0, +)
            if sum > 0 {
                for (session, count) in writing { points[session, default: 0] += rise * Double(count) / Double(sum) }
            } else {
                elsewhere += rise
            }
            if reading.time - read > roughGap { farApart += rise }
            moved = reading.time
        } else if reading.percent < percent {
            // Some of it has come back: what was shared out shrinks with it.
            let kept = reading.percent / percent
            points = points.mapValues { $0 * kept }
            elsewhere *= kept
            farApart *= kept
            moved = reading.time
        }
        percent = reading.percent
        read = reading.time
    }
    return LimitBreakdown(method: .measured, total: percent, shares: shares(points), elsewhere: elsewhere, rough: farApart > percent / 2)
}
