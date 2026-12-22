import Foundation
import ClaudeAccountsCore

/// What the menu bar panel says about each account. Works only from the plan cards
/// and the readings, so everything here can be checked with a fixed time.
extension AppModel {
    /// What one account can still do, in words.
    struct Verdict: Equatable {
        var headline: String
        var detail: String
        var bad = false
    }

    /// The 5 hour window that is running: what was used, and where this pace ends up.
    struct WindowChart: Equatable {
        /// `x` runs from 0, when the window started, to 1, when it starts over.
        struct Point: Equatable {
            var x: Double
            var percent: Double
        }

        var startsAt: Date
        var endsAt: Date
        var points: [Point]
        /// The newest number.
        var percent: Int
        /// Where the line goes from the newest point if the pace stays: the reset, or the moment the window is full.
        /// Nil when the number is old or too new to say.
        var projection: Point?
        var fills: Bool { (projection?.percent ?? 0) >= 100 && percent < 100 }
    }

    struct WeekStrip: Equatable {
        struct Day: Identifiable, Equatable {
            var id: Int
            /// "Thu".
            var name: String
            /// Height of the bar, 0 to 1. Nil for a day still ahead.
            var fill: Double?
            /// Percent of the week's limit used that day.
            var used: Double?
            var isToday: Bool
        }

        var percent: Int
        /// "42% for 1 d 15 h".
        var left: String
        /// Empty when the days are not known.
        var days: [Day]
    }

    struct MenuBarSpace: Identifiable, Equatable {
        var card: PlanCard
        var verdict: Verdict
        /// Nothing is known of this account: the page says how to get numbers.
        var isEmpty: Bool
        var chart: WindowChart?
        var week: WeekStrip?
        var id: String { card.id }
    }

    var menuBarSpaces: [MenuBarSpace] {
        let now = now()
        return planCards.map { space(for: $0, reading: workspace.watch.plan[$0.id], now: now) }
    }

    private func space(for card: PlanCard, reading: PlanReading?, now: Date) -> MenuBarSpace {
        let five = card.meters.first
        let week = card.meters.count > 1 ? card.meters[1] : nil
        let chart = Self.chart(five, reading: reading, now: now)
        let verdict = Self.verdict(card: card, five: five, week: week, chart: chart, now: now)
        return MenuBarSpace(
            card: card, verdict: verdict,
            isEmpty: card.alert == nil && five?.percent == nil && week?.percent == nil,
            chart: chart, week: Self.strip(week, reading: reading, now: now)
        )
    }

    private nonisolated static func chart(_ meter: PlanMeter?, reading: PlanReading?, now: Date) -> WindowChart? {
        guard let reading, let percent = meter?.percent, let end = meter?.endsAt, end > now else { return nil }
        let length = 5.0 * 3600
        let start = end.addingTimeInterval(-length)
        func x(_ date: Date) -> Double { min(1, max(0, date.timeIntervalSince(start) / length)) }
        var points = [WindowChart.Point(x: 0, percent: 0)]
        points += reading.fiveHourTrace.filter { $0.date >= start }.map { .init(x: x($0.date), percent: min(100, $0.percent)) }
        // A limit message is newer and more exact than the last sample.
        if Double(percent) > (points.last?.percent ?? 0) {
            points.append(.init(x: x(percent >= 100 ? min(now, end) : reading.takenAt), percent: Double(percent)))
        }
        var chart = WindowChart(startsAt: start, endsAt: end, points: points, percent: percent)
        let elapsed = reading.takenAt.timeIntervalSince(start)
        // An old number says nothing about the pace now, and a few minutes are not a pace.
        if percent > 0, percent < 100, elapsed >= 20 * 60, now.timeIntervalSince(reading.takenAt) < 30 * 60 {
            let rate = Double(percent) / elapsed
            let full = reading.takenAt.addingTimeInterval((100 - Double(percent)) / rate)
            if full < end {
                chart.projection = .init(x: x(max(full, now)), percent: 100)
            } else {
                chart.projection = .init(x: 1, percent: Double(percent) + rate * end.timeIntervalSince(reading.takenAt))
            }
        }
        return chart
    }

    private nonisolated static func verdict(card: PlanCard, five: PlanMeter?, week: PlanMeter?, chart: WindowChart?, now: Date) -> Verdict {
        func left(_ date: Date) -> String { Words.until(max(0, Int(date.timeIntervalSince(now) / 60))) }
        if let percent = week?.percent, percent >= 100 {
            guard let end = week?.endsAt else { return Verdict(headline: "Week is used up", detail: "When it starts over was not seen", bad: true) }
            return Verdict(headline: "Back \(clock(end, now: now))", detail: "Out of the week's limit for \(left(end)) more", bad: true)
        }
        if let percent = five?.percent, percent >= 100 {
            guard let end = five?.endsAt else { return Verdict(headline: "Out of usage", detail: "When it starts over was not seen", bad: true) }
            return Verdict(headline: "Back at \(clock(end, now: now))", detail: "Out of the 5 hour limit for \(left(end)) more", bad: true)
        }
        if let alert = card.alert { return Verdict(headline: "Out of usage", detail: alert, bad: true) }
        if let percent = week?.percent, percent >= 90 {
            let detail = week?.endsAt.map { "The week starts over in \(left($0))" } ?? "When the week starts over was not seen"
            return Verdict(headline: "\(100 - percent)% of the week left", detail: detail, bad: true)
        }
        if let percent = five?.percent {
            if let chart, chart.fills, let projection = chart.projection {
                let full = chart.startsAt.addingTimeInterval(projection.x * 5 * 3600)
                if full <= now.addingTimeInterval(60) { return Verdict(headline: "About to fill up", detail: "\(percent)% used, starts over in \(left(chart.endsAt))", bad: true) }
                let early = Words.until(max(0, Int(chart.endsAt.timeIntervalSince(full) / 60)))
                return Verdict(headline: "Full in about \(left(full))", detail: "At this pace, \(early) before it starts over", bad: true)
            }
            if percent == 0 { return Verdict(headline: "Fresh and unused", detail: "The 5 hour limit starts with your next message") }
            guard let end = five?.endsAt else { return Verdict(headline: "\(100 - percent)% of 5 hours left", detail: "When it starts over was not seen") }
            // Without a recent number there is no pace to judge, only what is left.
            let headline = chart?.projection == nil ? "\(100 - percent)% of 5 hours left" : "Lasts until it resets"
            return Verdict(headline: headline, detail: "\(percent)% used, starts over in about \(left(end))")
        }
        if let percent = week?.percent {
            return Verdict(headline: "\(100 - percent)% of the week left", detail: "No recent 5 hour reading")
        }
        return Verdict(headline: "No reading yet", detail: "")
    }

    /// "18:32", or "Thu, 09:00" for another day.
    nonisolated static func clock(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let english = Locale(identifier: "en_GB")
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(english))
        guard !calendar.isDate(date, inSameDayAs: now) else { return time }
        return "\(date.formatted(.dateTime.weekday(.abbreviated).locale(english))), \(time)"
    }

    private nonisolated static func strip(_ meter: PlanMeter?, reading: PlanReading?, now: Date) -> WeekStrip? {
        guard let meter, let percent = meter.percent else { return nil }
        let end = meter.endsAt.flatMap { $0 > now ? $0 : nil }
        let left = end.map { "\(max(0, 100 - percent))% for \(Words.until(max(0, Int($0.timeIntervalSince(now) / 60))))" } ?? "\(max(0, 100 - percent))% left"
        var days: [WeekStrip.Day] = []
        if let end, let used = reading?.weekDays, used.count == 7 {
            let start = end.addingTimeInterval(-7 * 86_400)
            let top = used.compactMap { $0 }.max() ?? 0
            let today = Int(now.timeIntervalSince(start) / 86_400)
            days = used.enumerated().map { index, value in
                let date = start.addingTimeInterval(Double(index) * 86_400)
                let name = date.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "en_GB")))
                // The tallest day stands as high as the week's own number, so the strip also shows how full the week is.
                let fill = value.map { top > 0 ? $0 / top * min(1, Double(percent) / 100) : 0 }
                return WeekStrip.Day(id: index, name: name, fill: fill, used: value, isToday: index == today)
            }
        }
        return WeekStrip(percent: percent, left: left, days: days)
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
