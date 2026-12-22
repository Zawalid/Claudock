import SwiftUI

// Small pieces shared by Usage, Limits, Activity, Health and Backups.

/// The width the content has, so a page can pick the wide or the compact layout (the prototype's 1300 pt breakpoint).
struct WatchWidth<Content: View>: View {
    @State private var width: CGFloat = 1000
    @ViewBuilder var content: (CGFloat) -> Content

    var body: some View {
        content(width)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// An icon and a word, for a button.
struct WatchActionLabel: View {
    var symbol: String
    var title: String

    var body: some View {
        HStack(spacing: 6) {
            Symbol(symbol, size: 12.5)
            Text(title)
        }
    }
}

/// The 11.5 pt uppercase title of a table column.
struct WatchColumnTitle: View {
    var title: String
    var trailing = false
    var width: CGFloat?

    init(_ title: String, trailing: Bool = false, width: CGFloat? = nil) {
        self.title = title
        self.trailing = trailing
        self.width = width
    }

    var body: some View {
        Text(title.uppercased())
            .tracking(0.5)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Tone.faint)
            .lineLimit(1)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: trailing ? .trailing : .leading)
            .frame(width: width, alignment: trailing ? .trailing : .leading)
    }
}

/// A one line note with an info icon: "Limits are estimates read from the logs on this Mac."
struct WatchFootnote: View {
    var text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Symbol("info.circle", size: 12.5).foregroundStyle(Tone.faint)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Tone.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The title of a section with its margin: 15 pt semibold, a grey count, anything at the right.
struct WatchSection<Content: View, Trailing: View>: View {
    var title: String
    var count: String?
    var top: CGFloat = 34
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHead(title, count: count) { trailing }
            content
        }
        .padding(.top, top)
    }
}

extension WatchSection where Trailing == EmptyView {
    init(_ title: String, count: String? = nil, top: CGFloat = 34, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.top = top
        self.trailing = EmptyView()
        self.content = content()
    }
}

/// An account's colour dot.
struct WatchDot: View {
    var color: Color
    var size: CGFloat = 8
    var hollow = false

    var body: some View {
        Circle()
            .fill(hollow ? Color.clear : color)
            .overlay { if hollow { Circle().strokeBorder(color, lineWidth: 1.5) } }
            .frame(width: size, height: size)
    }
}

/// English short and long day and month names, so the pages read the same whatever the Mac's language.
enum WatchDates {
    static let weekdayShort = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    static let weekdayLong = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    static let monthShort = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    static let monthLong = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    /// 0 is Sunday, as in the prototype.
    static func weekday(_ date: Date) -> Int { Calendar.current.component(.weekday, from: date) - 1 }
    static func day(_ date: Date) -> Int { Calendar.current.component(.day, from: date) }
    static func month(_ date: Date) -> Int { Calendar.current.component(.month, from: date) - 1 }

    /// "Sun 20 Dec".
    static func short(_ date: Date) -> String { "\(weekdayShort[weekday(date)]) \(day(date)) \(monthShort[month(date)])" }
    /// "Sunday 20 December".
    static func long(_ date: Date) -> String { "\(weekdayLong[weekday(date)]) \(day(date)) \(monthLong[month(date)])" }
    /// "20 December".
    static func dayMonth(_ date: Date) -> String { "\(day(date)) \(monthLong[month(date)])" }
    /// "21:10".
    static func clock(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "Today, 08:02", "Yesterday, 22:14", "17 Dec, 22:14".
    static func stamp(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today, \(clock(date))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday, \(clock(date))"
        }
        return "\(day(date)) \(monthShort[month(date)]), \(clock(date))"
    }

    /// "just now", "5 minutes ago", "13 hours ago", "2 days ago".
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 2 { return "just now" }
        if minutes < 60 { return Words.plural(minutes, "minute") + " ago" }
        if minutes < 1440 { return Words.plural(minutes / 60, "hour") + " ago" }
        return Words.plural(minutes / 1440, "day") + " ago"
    }
}
