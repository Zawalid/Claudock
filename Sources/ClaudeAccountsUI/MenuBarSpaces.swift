import Foundation
import ClaudeAccountsCore

/// What the menu bar panel says about each account. Works from the plan cards, the readings and the counted tokens,
/// so everything here can be checked with a fixed time.
extension AppModel {
    /// Where a limit stands against using it evenly over its whole window.
    struct Pace: Equatable {
        /// Percent that would be used by now at an even pace.
        var expected: Double
        /// Percent under that pace; negative when over it.
        var reserve: Int
        var words: String { reserve > 3 ? "\(reserve)% in reserve" : reserve < -3 ? "\(-reserve)% ahead of pace" : "On pace" }
    }

    struct MenuBarSpace: Identifiable, Equatable {
        var card: PlanCard
        var fivePace: Pace?
        var weekPace: Pace?
        /// "Full on Thursday at this pace", when the week is heading there.
        var weekForecast: String?
        /// "read 5 min ago", or nil without a reading.
        var read: String?
        /// The numbers are old enough that the page says how to get new ones.
        var stale: Bool
        /// Nothing is known of this account's limits.
        var isEmpty: Bool
        var id: String { card.id }
    }

    /// Tokens and conversations of one account, or of several added up.
    struct MenuBarStats: Equatable {
        struct Day: Identifiable, Equatable {
            var id: Int
            var date: Date
            var tokensK: Int
        }

        struct Project: Identifiable, Equatable {
            var name: String
            var percent: Int
            var id: String { name }
        }

        var today: Int
        var week: Int
        /// Conversations that used tokens in the last 7 days.
        var conversations: Int
        /// The last 14 days, oldest first.
        var days: [Day]
        /// Where the last 7 days went: the three folders with the most, as shares of everything counted.
        var projects: [Project]
        /// The share of the last 7 days that is in none of them.
        var otherPercent: Int
        var busiest: Int { days.map(\.tokensK).max() ?? 0 }
    }

    /// Beside the refresh button: when an account last answered.
    var limitsRefreshWords: String {
        if usageFiles.asking { return "Asking Claude Code" }
        guard let at = usageFiles.answeredAt else { return "Limits" }
        let age = max(0, Int(now().timeIntervalSince(at) / 60))
        return age < 2 ? "Refreshed just now" : age < 60 ? "Refreshed \(age) min ago" : "Refreshed \(Words.until(age)) ago"
    }

    var menuBarSpaces: [MenuBarSpace] {
        let now = now()
        return planCards.map { space(for: $0, reading: workspace.watch.plan[$0.id], now: now) }
    }

    private func space(for card: PlanCard, reading: PlanReading?, now: Date) -> MenuBarSpace {
        let five = card.meters.first
        let week = card.meters.count > 1 ? card.meters[1] : nil
        let age = reading.map { max(0, Int(now.timeIntervalSince($0.takenAt) / 60)) }
        return MenuBarSpace(
            card: card,
            fivePace: Self.pace(five, length: 5 * 3600, reading: reading, now: now),
            weekPace: Self.pace(week, length: 7 * 86_400, reading: reading, now: now),
            weekForecast: (week?.percent ?? 100) < 100 ? reading?.weekFullBy.flatMap { Self.forecast($0, now: now) } : nil,
            read: age.map { $0 < 2 ? "read just now" : $0 < 60 ? "read \($0) min ago" : "read \(Words.until($0)) ago" },
            stale: (age ?? 0) >= 30,
            isEmpty: card.alert == nil && five?.percent == nil && five?.last == nil && week?.percent == nil
        )
    }

    /// "Full on Thursday at this pace". Nil once that time has passed.
    nonisolated static func forecast(_ full: Date, now: Date, calendar: Calendar = .current) -> String? {
        guard full > now else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: full)).day ?? 0
        let day = days == 0 ? "today" : days == 1 ? "tomorrow" : days >= 7 ? "in a week"
            : "on " + full.formatted(Date.FormatStyle(locale: Locale(identifier: "en_GB"), calendar: calendar, timeZone: calendar.timeZone).weekday(.wide))
        return "Full \(day) at this pace"
    }

    private nonisolated static func pace(_ meter: PlanMeter?, length: TimeInterval, reading: PlanReading?, now: Date) -> Pace? {
        guard let reading, now.timeIntervalSince(reading.takenAt) < 30 * 60,
              let percent = meter?.percent, percent < 100, let end = meter?.endsAt, end > now else { return nil }
        let elapsed = reading.takenAt.timeIntervalSince(end.addingTimeInterval(-length))
        // The first stretch of a window is too short to be a pace.
        guard elapsed >= length / 15, elapsed <= length else { return nil }
        let expected = elapsed / length * 100
        return Pace(expected: expected, reserve: Int((expected - Double(percent)).rounded()))
    }

    /// Nil until the transcripts have been counted once. `ids` are counted ids, so shared conversations are added once.
    func menuBarStats(_ ids: [String]) -> MenuBarStats? {
        let watch = workspace.watch
        guard watch.measured else { return nil }
        let lastWeek = watch.usageDays.filter { $0.daysAgo < 7 }
        var conversations = Set<String>()
        var perSession: [String: Int] = [:]
        for day in lastWeek {
            for id in ids {
                conversations.formUnion(day.conversationIds[id] ?? [])
                perSession.merge(day.sessionTokens[id] ?? [:], uniquingKeysWith: +)
            }
        }
        let shares = projects(perSession)
        return MenuBarStats(
            today: lastWeek.filter { $0.daysAgo == 0 }.reduce(0) { $0 + $1.tokens(ids) },
            week: lastWeek.reduce(0) { $0 + $1.tokens(ids) },
            conversations: conversations.count,
            days: watch.usageDays.filter { $0.daysAgo < 14 }.sorted { $0.daysAgo > $1.daysAgo }
                .map { .init(id: $0.daysAgo, date: $0.date, tokensK: $0.tokens(ids)) },
            projects: shares.named, otherPercent: shares.other
        )
    }

    private func projects(_ perSession: [String: Int]) -> (named: [MenuBarStats.Project], other: Int) {
        var names: [String: String] = [:]
        for session in workspace.sessions.sessions where !session.cliId.isEmpty && !session.project.isEmpty {
            names[session.cliId] = session.project
        }
        var totals: [String: Int] = [:]
        for (session, tokens) in perSession { totals[names[session] ?? "", default: 0] += tokens }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return ([], 0) }
        let named = totals.filter { !$0.key.isEmpty }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3)
        let shown = named.compactMap { name, tokens in
            let percent = Int((Double(tokens) / Double(sum) * 100).rounded())
            return percent > 0 ? MenuBarStats.Project(name: name, percent: percent) : nil
        }
        return (shown, max(0, 100 - shown.reduce(0) { $0 + $1.percent }))
    }

    /// How full each account is, in order: the tighter of its two limits. Nil when unknown. The icon says it aloud.
    var menuBarGauges: [MenuBarGauge] {
        planCards.map { MenuBarGauge(label: $0.account.label, used: $0.room.map { 100 - $0 }) }
    }
}

struct MenuBarGauge: Equatable {
    var label: String
    var used: Int?
}
