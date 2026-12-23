import Foundation
import Observation
import ClaudeAccountsCore

// Usage and limits. Anthropic publishes no live numbers to apps. Usage is counted from the transcripts of each account.
// How much of a limit is used has no source on this Mac, so only the limit messages found in the logs are kept.

/// Tokens of one day, in thousands, per account.
struct UsageDay: Identifiable, Hashable, Sendable {
    var id: Int { daysAgo }
    var daysAgo: Int
    var date: Date
    var tokensK: [String: Int]
    /// Tokens per model name, per account.
    var modelTokens: [String: [String: Int]] = [:]
    /// Tokens per hour of the day (24 values), per account.
    var hourTokens: [String: [Int]] = [:]
    /// The conversations that used tokens that day, per account.
    var conversationIds: [String: Set<String>] = [:]
    /// Tokens per conversation (the transcript name), per account.
    var sessionTokens: [String: [String: Int]] = [:]

    func tokens(_ ids: [String]) -> Int { ids.reduce(0) { $0 + (tokensK[$1] ?? 0) } }
}

enum LimitKind: String, CaseIterable, Identifiable, Sendable {
    case five, week, opus

    var id: String { rawValue }

    /// How the history names it.
    var hitName: String {
        switch self {
        case .five: return "5 hour limit"
        case .week: return "Weekly limit"
        case .opus: return "Opus weekly limit"
        }
    }
}

/// A time Claude told an account it had reached a limit, read from its conversation log.
struct LimitEvent: Identifiable, Hashable, Sendable {
    var id: String { "\(account)-\(Int(hitAt.timeIntervalSince1970))" }
    var account: String
    /// nil when the message did not say which window.
    var kind: LimitKind?
    var hitAt: Date
    var resetsAt: Date?
}

/// The numbers of the Usage page for a range and a choice of accounts.
struct UsageSummary: Sendable {
    var range: Int
    var ids: [String]
    var current: [UsageDay]
    var previous: [UsageDay]?
    var total: Int
    var totalBefore: Int?
    var activeDays: Int
    var activeBefore: Int?
    var best: UsageDay?
    var conversations: Int
    var conversationsBefore: Int?

    var comparisonLabel: String { range == 7 ? "previous 7 days" : range == 30 ? "previous 30 days" : "" }
}

struct ModelUse: Identifiable, Sendable {
    var id: String { name }
    var name: String
    var tokensK: Double
    var percent: Int
}

struct ProjectUse: Identifiable, Sendable {
    var id: String { name }
    var name: String
    var tokensK: Int
    var chats: Int
    var accounts: [String]
}

struct HeatCell: Sendable {
    var weekday: Int
    var hour: Int
    var value: Double
}

struct HeatGrid: Sendable {
    var cells: [HeatCell]
    var maxValue: Double
    var sum: Double
    /// First hour of the two busiest weekday hours in a row.
    var peakHour: Int
    /// A weekend day as a share of a weekday, in percent.
    var weekendPercent: Int
    /// Tokens a week.
    var perWeekK: Double

    func cell(weekday: Int, hour: Int) -> HeatCell? { cells.first { $0.weekday == weekday && $0.hour == hour } }
}

/// Usage and limits.
@MainActor
@Observable
final class WatchStore {
    var usageDays: [UsageDay] = []
    // What the Usage page remembers between visits.
    var usageRange = 30
    var usageOff: Set<String> = []
    var pinnedDay: Int?

    /// The first count of the transcripts is done.
    private(set) var measured = false

    /// Limit messages found in the logs, newest first.
    var limitEvents: [LimitEvent] = []
    /// What each account's Claude app last read of its plan limits.
    var plan: [String: PlanReading] = [:]
    /// What filled each account's two main windows, shared out between its conversations.
    var breakdowns: [String: [BreakdownWindow: LimitBreakdown]] = [:]
    /// The newest answer of each account.
    var lastAnswer: [String: Date] = [:]
    /// Accounts whose conversations are one folder, so what they used and which of them hit a limit cannot be told apart.
    /// The first of a group is the one their numbers come under.
    var shared: [[String]] = []
    /// Moves on while a limit is still ahead, so that countdowns and "out of usage" end on their own.
    private(set) var minute = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?

    func group(of id: String) -> [String] { shared.first { $0.contains(id) } ?? [id] }
    func isShared(_ id: String) -> Bool { group(of: id).count > 1 }
    /// False for the members of a group other than the first: their numbers are in the first's.
    func isCounted(_ id: String) -> Bool { group(of: id).first == id }

    var hasUsage: Bool { !usageDays.isEmpty }

    /// The limit numbers alone. They come from small files, so they show before the transcripts are counted.
    func loadPlan(_ plan: [String: PlanReading]) {
        if self.plan != plan { self.plan = plan }
    }

    /// Replaces everything with what was counted from the transcripts.
    func loadMeasured(
        _ days: [UsageDay], events: [LimitEvent] = [], lastAnswer: [String: Date] = [:], shared: [[String]] = [], plan: [String: PlanReading] = [:]
    ) {
        measured = true
        if self.shared != shared { self.shared = shared }
        if usageDays != days { usageDays = days }
        if limitEvents != events { limitEvents = events }
        if self.lastAnswer != lastAnswer { self.lastAnswer = lastAnswer }
        if self.plan != plan { self.plan = plan }
        tick()
    }

    /// Counts half minutes while a reset is still to come.
    private func tick() {
        ticker?.cancel()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.limitEvents.contains(where: { ($0.resetsAt ?? .distantPast) > Date() }) else { return }
                try? await Task.sleep(for: .seconds(30))
                if Task.isCancelled { return }
                self.minute += 1
            }
        }
    }

    /// Forgets all of it, for when no account is left.
    func clear() {
        ticker?.cancel()
        shared = []
        measured = false
        limitEvents = []
        lastAnswer = [:]
        plan = [:]
        breakdowns = [:]
        usageDays = []
        pinnedDay = nil
    }

    // MARK: Usage

    /// Accounts shown: all of `ids` except the ones switched off.
    func shownAccounts(_ ids: [String]) -> [String] { ids.filter { !usageOff.contains($0) } }

    /// Switches an account on or off in the chart. Refused (false) when it would leave none.
    @discardableResult
    func toggleUsage(_ id: String, among ids: [String]) -> Bool {
        if !usageOff.contains(id) {
            guard shownAccounts(ids).count > 1 else { return false }
            usageOff.insert(id)
        } else {
            usageOff.remove(id)
        }
        return true
    }

    /// Days from `from` (included) to `to` (excluded) days ago.
    private func days(_ from: Int, _ to: Int) -> [UsageDay] { usageDays.filter { $0.daysAgo >= from && $0.daysAgo < to } }

    private func conversations(_ list: [UsageDay], ids: [String]) -> Int {
        ids.reduce(0) { sum, id in sum + list.reduce(into: Set<String>()) { $0.formUnion($1.conversationIds[id] ?? []) }.count }
    }

    func summary(range: Int, ids: [String]) -> UsageSummary {
        let current = days(0, range)
        let previous: [UsageDay]? = 2 * range <= 90 ? days(range, 2 * range) : nil
        let best = current.reduce(nil as UsageDay?) { best, day in
            day.tokens(ids) > (best?.tokens(ids) ?? -1) ? day : best
        }
        return UsageSummary(
            range: range, ids: ids, current: current, previous: previous,
            total: current.reduce(0) { $0 + $1.tokens(ids) },
            totalBefore: previous.map { $0.reduce(0) { $0 + $1.tokens(ids) } },
            activeDays: current.filter { $0.tokens(ids) > 0 }.count,
            activeBefore: previous.map { $0.filter { $0.tokens(ids) > 0 }.count },
            best: best,
            conversations: conversations(current, ids: ids),
            conversationsBefore: previous.map { conversations($0, ids: ids) }
        )
    }

    /// Share of tokens per model for the shown accounts.
    func modelUse(_ summary: UsageSummary) -> [ModelUse] {
        guard summary.total > 0 else { return [] }
        var byName: [String: Int] = [:]
        for day in summary.current { for id in summary.ids { for (name, tokens) in day.modelTokens[id] ?? [:] { byName[name, default: 0] += tokens } } }
        let all = byName.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        let sum = max(all.reduce(0) { $0 + $1.value }, 1)
        var shown = all.prefix(5).map { ModelUse(name: $0.key, tokensK: Double($0.value) / 1000, percent: Int((Double($0.value) / Double(sum) * 100).rounded())) }
        let rest = all.dropFirst(5).reduce(0) { $0 + $1.value }
        if rest > 0 { shown.append(ModelUse(name: "Other", tokensK: Double(rest) / 1000, percent: Int((Double(rest) / Double(sum) * 100).rounded()))) }
        return shown
    }

    /// The top projects by tokens in the range: the tokens of each conversation, put under the folder it ran in.
    func projectUse(_ summary: UsageSummary, sessions: [WorkSession]) -> [ProjectUse] {
        var project: [String: String] = [:]
        for session in sessions where !session.project.isEmpty && !session.cliId.isEmpty { project[session.cliId] = session.project }
        var byName: [String: ProjectUse] = [:]
        var chats: [String: Set<String>] = [:]
        for day in summary.current {
            for id in summary.ids {
                for (conversation, tokens) in day.sessionTokens[id] ?? [:] {
                    guard let name = project[conversation] else { continue }
                    var use = byName[name] ?? ProjectUse(name: name, tokensK: 0, chats: 0, accounts: [])
                    use.tokensK += tokens
                    if !use.accounts.contains(id) { use.accounts.append(id) }
                    byName[name] = use
                    chats[name, default: []].insert(conversation)
                }
            }
        }
        return byName.values.map { use in
            var use = use
            use.tokensK = Int((Double(use.tokensK) / 1000).rounded())
            use.chats = chats[use.name]?.count ?? 0
            use.accounts = summary.ids.filter { use.accounts.contains($0) }
            return use
        }.sorted { ($0.tokensK, $1.name) > ($1.tokensK, $0.name) }.prefix(8).map { $0 }
    }

    /// The conversations of one day, for the pinned day.
    func conversations(on day: UsageDay, ids: [String], sessions: [WorkSession]) -> [WorkSession] {
        sessions.filter { Calendar.current.isDate($0.date(), inSameDayAs: day.date) && ids.contains($0.account) }
    }

    /// Weekday by hour, from the tokens counted in each hour.
    func heat(_ summary: UsageSummary) -> HeatGrid {
        var cells: [HeatCell] = []
        var maxValue = 0.0
        var sum = 0.0
        for weekday in 0..<7 {
            for hour in 0..<24 {
                var value = 0.0
                for day in summary.current where Calendar.current.component(.weekday, from: day.date) - 1 == weekday {
                    for id in summary.ids { value += Double(day.hourTokens[id]?[hour] ?? 0) / 1000 }
                }
                cells.append(HeatCell(weekday: weekday, hour: hour, value: value))
                maxValue = max(maxValue, value)
                sum += value
            }
        }
        let weekdayHours = (0..<24).map { hour in cells.filter { (1...5).contains($0.weekday) && $0.hour == hour }.reduce(0) { $0 + $1.value } }
        var peak = 0
        var peakValue = 0.0
        for hour in 0..<23 where weekdayHours[hour] + weekdayHours[hour + 1] > peakValue {
            peakValue = weekdayHours[hour] + weekdayHours[hour + 1]
            peak = hour
        }
        let calendar = Calendar.current
        let weekend = summary.current.filter { [1, 7].contains(calendar.component(.weekday, from: $0.date)) }
        let working = summary.current.filter { ![1, 7].contains(calendar.component(.weekday, from: $0.date)) }
        var ratio = 0
        if !weekend.isEmpty, !working.isEmpty {
            let weekendAverage = Double(weekend.reduce(0) { $0 + $1.tokens(summary.ids) }) / Double(weekend.count)
            let workingAverage = Double(working.reduce(0) { $0 + $1.tokens(summary.ids) }) / Double(working.count)
            if workingAverage > 0 { ratio = Int((weekendAverage / workingAverage * 100).rounded()) }
        }
        return HeatGrid(
            cells: cells, maxValue: maxValue, sum: sum, peakHour: peak, weekendPercent: ratio,
            perWeekK: Double(summary.total) / (Double(summary.range) / 7)
        )
    }

    // MARK: Limits, counted

    /// The messages under an account whose reset is still ahead.
    private func ahead(_ id: String, now: Date) -> [LimitEvent] {
        _ = minute
        return limitEvents.filter { $0.account == id && ($0.resetsAt ?? .distantPast) > now }
    }

    /// The limit an account is out of right now: a message whose reset is still ahead and that no answer followed, the one
    /// that lasts longest. An Opus limit leaves the other models, so it is not being out (see `opusOut`). Always nil for
    /// an account that shares its conversations: the message could be another's (see `sharedHit`).
    func outNow(_ id: String, now: Date) -> LimitEvent? {
        guard !isShared(id) else { return nil }
        return ahead(id, now: now).filter { event in
            guard event.kind != .opus else { return false }
            if let answered = lastAnswer[id], answered > event.hitAt.addingTimeInterval(60) { return false }
            return true
        }.max { ($0.resetsAt ?? .distantPast) < ($1.resetsAt ?? .distantPast) }
    }

    /// The Opus limit an account is at, when it is not out altogether.
    func opusOut(_ id: String, now: Date) -> LimitEvent? {
        guard !isShared(id) else { return nil }
        return ahead(id, now: now).filter { $0.kind == .opus }.max { ($0.resetsAt ?? .distantPast) < ($1.resetsAt ?? .distantPast) }
    }

    /// For accounts that share their conversations: a limit one of them was told about whose reset is still ahead.
    func sharedHit(_ id: String, now: Date) -> LimitEvent? {
        guard isShared(id), let first = group(of: id).first else { return nil }
        return ahead(first, now: now).max { ($0.resetsAt ?? .distantPast) < ($1.resetsAt ?? .distantPast) }
    }

    /// Tokens counted for an account in the last `hours` hours, by whole hours of the clock (the hour now counts in full).
    func counted(_ id: String, hours: Int, now: Date, calendar: Calendar = .current) -> Int {
        var total = 0
        for back in 0..<hours {
            guard let slot = calendar.date(byAdding: .hour, value: -back, to: now) else { continue }
            let start = calendar.startOfDay(for: now)
            let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: slot), to: start).day ?? 0
            guard let day = usageDays.first(where: { $0.daysAgo == ago }) else { continue }
            total += day.hourTokens[id]?[calendar.component(.hour, from: slot)] ?? 0
        }
        return total
    }
}
