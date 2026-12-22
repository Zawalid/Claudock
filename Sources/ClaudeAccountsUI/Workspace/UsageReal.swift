import Foundation
import ClaudeAccountsCore

/// Turns what the engine counted from the transcripts into the days the Usage page draws. Pure.
enum RealUsage {
    /// How many days back the page can show: its longest range.
    static let window = 90

    /// One `UsageDay` for each of the last `window` days, today first, with a value for every account that used tokens.
    static func days(from records: [UsageRecord], accounts: [String], now: Date, calendar: Calendar = .current) -> [UsageDay] {
        let today = calendar.startOfDay(for: now)
        var days: [UsageDay] = (0..<window).map { ago in
            UsageDay(daysAgo: ago, date: calendar.date(byAdding: .day, value: -ago, to: today) ?? today, tokensK: [:])
        }
        var raw: [Int: [String: Int]] = [:]
        let known = Set(accounts)
        // Answers of one conversation, model and quarter hour are added up first, and then filed once: there are
        // hundreds of thousands of answers, and this runs every minute. No time zone changes within a quarter hour.
        var models: [String: String] = [:]
        var quarters: [Int: (ago: Int, hour: Int)] = [:]
        var index = 0
        while index < records.count {
            let record = records[index]
            let quarter = record.time / 900
            var tokens = 0
            while index < records.count, records[index].time / 900 == quarter, records[index].session == record.session,
                  records[index].account == record.account, records[index].model == record.model {
                tokens += records[index].tokens
                index += 1
            }
            guard known.contains(record.account) else { continue }
            let when = quarters[quarter] ?? {
                let time = Date(timeIntervalSince1970: TimeInterval(record.time))
                let start = calendar.startOfDay(for: time)
                return (calendar.dateComponents([.day], from: start, to: today).day ?? -1, calendar.component(.hour, from: time))
            }()
            quarters[quarter] = when
            let ago = when.ago
            guard ago >= 0, ago < window else { continue }
            raw[ago, default: [:]][record.account, default: 0] += tokens
            let model = models[record.model] ?? name(of: record.model)
            models[record.model] = model
            days[ago].modelTokens[record.account, default: [:]][model, default: 0] += tokens
            var hours = days[ago].hourTokens[record.account] ?? Array(repeating: 0, count: 24)
            hours[min(max(when.hour, 0), 23)] += tokens
            days[ago].hourTokens[record.account] = hours
            days[ago].conversationIds[record.account, default: []].insert(record.session)
            days[ago].sessionTokens[record.account, default: [:]][record.session, default: 0] += tokens
        }
        for (ago, perAccount) in raw {
            days[ago].tokensK = perAccount.mapValues { Int((Double($0) / 1000).rounded()) }
        }
        return days
    }

    /// The limit messages as events, newest first.
    static func events(from hits: [LimitMessage], accounts: [String]) -> [LimitEvent] {
        let known = Set(accounts)
        return hits.filter { known.contains($0.account) }.map { hit in
            LimitEvent(
                account: hit.account,
                kind: { switch hit.kind { case .five: .five; case .week: .week; case .opus: .opus; case .other: nil } }(),
                hitAt: Date(timeIntervalSince1970: TimeInterval(hit.time)),
                resetsAt: hit.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            )
        }.sorted { $0.hitAt > $1.hitAt }
    }

    /// The time of the newest answer of each account.
    static func lastAnswers(from records: [UsageRecord], accounts: [String]) -> [String: Date] {
        var out: [String: Date] = [:]
        let known = Set(accounts)
        for record in records where known.contains(record.account) {
            let at = Date(timeIntervalSince1970: TimeInterval(record.time))
            if at > (out[record.account] ?? .distantPast) { out[record.account] = at }
        }
        return out
    }

    static func name(of model: String) -> String {
        model.isEmpty ? "Unknown" : prettyModelName(model)
    }

    /// The lines of the CSV of a range: one per day and account that used tokens, oldest first.
    static func csvRows(days: [UsageDay], range: Int, ids: [String], label: (String) -> String, calendar: Calendar = .current) -> [(date: String, account: String, tokensK: Int)] {
        let format = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        return days.filter { $0.daysAgo < range }.sorted { $0.daysAgo > $1.daysAgo }.flatMap { day in
            ids.compactMap { id in
                guard let tokens = day.tokensK[id], tokens > 0 else { return nil }
                return (date: day.date.formatted(format), account: label(id), tokensK: tokens)
            }
        }
    }
}

/// Accounts that share their conversations are one line wherever usage or limits are counted.
extension AppModel {
    /// The accounts as they are counted: one for each group that shares its conversations.
    var countedIds: [String] { accounts.map(\.id).filter { workspace.watch.isCounted($0) } }

    private func joined(_ names: [String], _ last: String) -> String {
        names.count > 1 ? names.dropLast().joined(separator: ", ") + " \(last) " + (names.last ?? "") : names.joined()
    }

    /// "Main and Second" for the account that stands for a group, else its name.
    func countedLabel(_ id: String) -> String { joined(workspace.watch.group(of: id).map { accountLabel($0) }, "and") }

    /// "Main or Second": who a limit message under this account may be about.
    func limitLabel(_ id: String) -> String { joined(workspace.watch.group(of: id).map { accountLabel($0) }, "or") }

    /// Why an account's numbers are shown with another's, or nil when they are its own.
    func countedTogetherNote(_ id: String) -> String? {
        workspace.watch.isShared(id) ? "\(countedLabel(workspace.watch.group(of: id)[0])) share conversations, so they are counted together." : nil
    }

    /// One sentence for each group that shares its conversations.
    var countedTogetherNotes: [String] { workspace.watch.shared.compactMap { $0.first.flatMap { countedTogetherNote($0) } } }
}
