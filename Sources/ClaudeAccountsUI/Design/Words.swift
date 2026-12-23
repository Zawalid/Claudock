import Foundation

/// Short phrases for the pages: times, durations, counts.
enum Words {
    /// "38 min ago", "yesterday, 22:37", "18 Dec": only the words that start a sentence lose their capital.
    static func lastUsed(minutes: Int, now: Date = Date()) -> String {
        let text = ago(minutes: minutes, now: now)
        let lower = ["Just", "Today", "Yesterday"]
        return lower.contains(where: text.hasPrefix) ? text.prefix(1).lowercased() + text.dropFirst() : text
    }

    /// "Just now", "38 min ago", "Today, 19:35", "Yesterday, 19:10", "18 Dec".
    static func ago(minutes: Int, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = now.addingTimeInterval(-Double(minutes) * 60)
        if minutes < 2 { return "Just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB")))
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday, \(time)" }
        return date.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_GB")))
    }

    /// "52 min", "2 h 11 min", and from two days on "79 days".
    static func duration(_ minutes: Int) -> String {
        if minutes >= 2 * 1440 { return "\(minutes / 1440) days" }
        return minutes >= 60 ? "\(minutes / 60) h \(String(format: "%02d", minutes % 60)) min" : "\(minutes) min"
    }

    /// "41 min", "1 h 52 min", "3 d 5 h": time until something.
    static func until(_ minutes: Int) -> String {
        if minutes >= 1440 { return "\(minutes / 1440) d \((minutes % 1440) / 60) h" }
        if minutes >= 60 { return "\(minutes / 60) h \(minutes % 60) min" }
        return "\(minutes) min"
    }

    /// Tokens given in thousands: "840 k", "2.9 M".
    static func tokens(k: Int) -> String {
        guard k >= 1000 else { return "\(k) k" }
        let value = String(format: "%.1f", Double(k) / 1000)
        return (value.hasSuffix(".0") ? String(value.dropLast(2)) : value) + " M"
    }

    /// "1 commit", "3 commits".
    static func plural(_ count: Int, _ one: String, _ many: String? = nil) -> String {
        "\(count) \(count == 1 ? one : (many ?? one + "s"))"
    }

    /// The word alone, for a label under its number: "commit" under 1, "commits" under 3.
    static func noun(_ count: Int, _ one: String) -> String {
        count == 1 ? one : one + "s"
    }

    /// The group a conversation falls in when a list is grouped by time.
    static func dayGroup(minutes: Int, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = now.addingTimeInterval(-Double(minutes) * 60)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        if days < 7 { return "This week" }
        if days < 14 { return "Last week" }
        return date.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "en_GB")))
    }
}
