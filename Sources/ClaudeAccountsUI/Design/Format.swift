import Foundation

/// A path with the home folder written as `~`.
func abbreviated(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}

/// Short date words for the interface.
enum When {
    private static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "en_GB")))
    }

    /// "Today 11:52", "Yesterday 18:02", or "10 December" for anything older.
    static func listStamp(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "" }
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time(date))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday \(time(date))"
        }
        return date.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_GB")))
    }

    /// "Today at 09:14", "Yesterday at 18:02", or "10 December, 21:40".
    static func sentence(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today at \(time(date))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday at \(time(date))"
        }
        return date.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_GB"))) + ", " + time(date)
    }

    /// "10 December, 21:40", always with the date.
    static func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_GB"))) + ", " + time(date)
    }
}
