import Foundation
import ClaudeAccountsCore

/// Which of the two main limits is being broken down.
enum BreakdownWindow: String, CaseIterable, Sendable {
    case five, week

    var length: TimeInterval { self == .five ? 5 * 3600 : 7 * 86_400 }
    var title: String { self == .five ? "5 hours" : "Week" }
}

/// What a conversation is called, for a row of the breakdown.
struct BreakdownName: Equatable {
    var title: String
    var project: String
    /// Its id on the Sessions page.
    var sessionId: String?
}

struct BreakdownRow: Identifiable, Equatable {
    enum Kind: Equatable { case conversation, smaller, elsewhere }

    var id: String
    var kind: Kind
    var title: String
    var detail: String
    var percent: Int
    /// The conversation to open from this row, when it is one that can be shown.
    var open: String?
}

/// One account's breakdown, ready to draw.
struct BreakdownCard: Equatable {
    /// Follows the account's name: "has used 62% of its 5 hours".
    var head: String
    var rows: [BreakdownRow]
    /// The conversations gathered into the "smaller" row.
    var smaller: [BreakdownRow] = []
    var note: String?
    /// The rows are shares of tokens, not of the limit.
    var byTokens = false
}

enum RealBreakdown {
    /// Conversations listed on their own.
    static let listed = 5
    /// A window is first seen a little after it began: the work that started it came just before that reading.
    private static let lead: TimeInterval = 15 * 60

    /// When the window now running began, and whether that is known or only "one window ago".
    static func start(resetsAt: Date?, window: BreakdownWindow, now: Date) -> (time: Int, known: Bool) {
        guard let resetsAt else { return (Int(now.addingTimeInterval(-window.length).timeIntervalSince1970), false) }
        return (Int(resetsAt.addingTimeInterval(-window.length - lead).timeIntervalSince1970), true)
    }

    /// - Parameters:
    ///   - sharedWith: the other accounts that hold the same conversations.
    ///   - counted: false for all but the first of those, so that one list of tokens is not shown twice.
    static func card(
        _ breakdown: LimitBreakdown?, window: BreakdownWindow, names: [String: BreakdownName], sharedWith: [String], counted: Bool
    ) -> BreakdownCard {
        let its = window == .five ? "its 5 hours" : "its week"
        guard let breakdown else { return BreakdownCard(head: "has nothing to show for \(its)", rows: [], note: nil) }
        let others = sharedWith.count > 1
            ? sharedWith.dropLast().joined(separator: ", ") + " and " + (sharedWith.last ?? "") : (sharedWith.first ?? "")
        var head = "has used \(Int(breakdown.total.rounded()))% of \(its)"
        var notes: [String] = []
        switch breakdown.method {
        case .measured:
            if breakdown.rough { notes.append("Readings were far apart, so this leans on token counts.") }
            if !sharedWith.isEmpty {
                notes.append("Some of these may have run on \(others), which \(sharedWith.count > 1 ? "share" : "shares") these conversations.")
            }
        case .tokens:
            head = "is listed by tokens"
            guard counted else {
                return BreakdownCard(head: head, rows: [], note: "It shares conversations with \(others), where their tokens are listed.")
            }
            notes.append("There are not enough readings to share out the limit, so these are shares of the tokens in the last \(window == .five ? "5 hours" : "7 days").")
            if !sharedWith.isEmpty { notes.append("They include \(others), which \(sharedWith.count > 1 ? "share" : "shares") these conversations.") }
        }
        let listed = rows(breakdown, names: names)
        return BreakdownCard(
            head: head, rows: listed.rows, smaller: listed.smaller, note: notes.isEmpty ? nil : notes.joined(separator: " "),
            byTokens: breakdown.method == .tokens
        )
    }

    private static func rows(_ breakdown: LimitBreakdown, names: [String: BreakdownName]) -> (rows: [BreakdownRow], smaller: [BreakdownRow]) {
        let percents = whole(breakdown.shares.map(\.points) + [breakdown.elsewhere], total: Int(breakdown.total.rounded()))
        var rows: [BreakdownRow] = []
        var smaller: [BreakdownRow] = []
        for (share, percent) in zip(breakdown.shares, percents) {
            let name = names[share.session]
            let model = share.model.isEmpty ? "" : prettyModelName(share.model)
            let row = BreakdownRow(
                id: share.session, kind: .conversation, title: name?.title ?? "A conversation with no title",
                detail: [name?.project ?? "", model].filter { !$0.isEmpty }.joined(separator: ", "), percent: percent,
                open: name?.sessionId
            )
            if percent > 0, rows.count < listed { rows.append(row) } else { smaller.append(row) }
        }
        let together = smaller.reduce(0) { $0 + $1.percent }
        if together > 0 {
            rows.append(BreakdownRow(
                id: "smaller", kind: .smaller, title: Words.plural(smaller.count, "smaller conversation"), detail: "", percent: together
            ))
        } else {
            smaller = []
        }
        if let last = percents.last, last > 0 {
            rows.append(BreakdownRow(
                id: "elsewhere", kind: .elsewhere, title: "Not from Claude Code on this Mac",
                detail: "Chat, another device, or no reading at that time", percent: last
            ))
        }
        return (rows, smaller)
    }

    /// Whole numbers that add up to `total`: each is rounded down, then the largest remainders get one more.
    static func whole(_ values: [Double], total: Int) -> [Int] {
        var result = values.map { Int($0) }
        let order = values.indices.sorted { values[$0] - Double(result[$0]) > values[$1] - Double(result[$1]) }
        var left = total - result.reduce(0, +)
        for index in order where left > 0 && values[index] > 0 {
            result[index] += 1
            left -= 1
        }
        return result
    }
}
