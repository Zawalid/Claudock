import Foundation

/// How much of its plan limits an account has used, as its own Claude app last read it.
///
/// The Claude app keeps `plan-usage-history.json` in its data folder: a sample of percentages every few minutes while
/// it is reading them, for thirty days. It holds no reset times and nothing secret. This only reads it.
public struct PlanReading: Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        /// 0 to 100.
        public var percent: Double
        /// Worked out from when the window began or last started over, so it is close, not exact. Nil when unseen.
        public var resetsAt: Date?

        public init(percent: Double, resetsAt: Date? = nil) {
            self.percent = percent
            self.resetsAt = resetsAt
        }
    }

    /// One number at one moment.
    public struct Point: Equatable, Sendable {
        public var date: Date
        public var percent: Double

        public init(date: Date, percent: Double) {
            self.date = date
            self.percent = percent
        }
    }

    public var takenAt: Date
    /// The 5 hour numbers of the window now running, oldest first. Empty when its start was not seen.
    public var fiveHourTrace: [Point]
    /// How much of the week's limit was used on each of the seven days of the week now running, the first day first.
    /// Nil for days still ahead; empty when the week's end is not known.
    public var weekDays: [Double?]
    /// Each is nil when the file has no number for it, or the window the number belongs to has since ended.
    public var fiveHour: Window?
    public var week: Window?
    public var weekOpus: Window?
    public var weekSonnet: Window?

    public init(
        takenAt: Date, fiveHour: Window? = nil, week: Window? = nil, weekOpus: Window? = nil, weekSonnet: Window? = nil,
        fiveHourTrace: [Point] = [], weekDays: [Double?] = []
    ) {
        self.takenAt = takenAt
        self.fiveHourTrace = fiveHourTrace
        self.weekDays = weekDays
        self.fiveHour = fiveHour
        self.week = week
        self.weekOpus = weekOpus
        self.weekSonnet = weekSonnet
    }
}

public enum PlanUsageFile {
    public static let name = "plan-usage-history.json"
    static let sizeLimit = 20_000_000
    static let session: TimeInterval = 5 * 3600
    static let weekLength: TimeInterval = 7 * 86_400

    private struct Sample: Decodable {
        var t: Double
        var org: String?
        var u: [String: Double]
        var date: Date { Date(timeIntervalSince1970: t / 1000) }
    }

    private struct File: Decodable {
        var version: Int
        var samples: [Sample]
    }

    /// Nil when the app never saved one, or the file is not in the shape this knows.
    public static func read(dataDir: URL, now: Date) -> PlanReading? {
        let url = dataDir.appendingPathComponent(name)
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= sizeLimit,
              let data = try? Data(contentsOf: url)
        else { return nil }
        return reading(from: data, now: now)
    }

    public static func reading(from data: Data, now: Date) -> PlanReading? {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == 2,
              let newest = file.samples.max(by: { $0.t < $1.t })
        else { return nil }
        // The folder can have been signed in to more than one organisation; only the newest one is now.
        let samples = file.samples.filter { $0.org == newest.org }.sorted { $0.t < $1.t }
        let taken = newest.date
        var reading = PlanReading(takenAt: taken)

        if let percent = newest.u["fh"], now.timeIntervalSince(taken) < session {
            var window = PlanReading.Window(percent: percent)
            if percent > 0, let began = start(of: "fh", in: samples, within: 15 * 60) {
                window.resetsAt = began.addingTimeInterval(session)
            }
            // Past its own end, the number is of a window that is over.
            if let end = window.resetsAt, end <= now {
                reading.fiveHour = nil
            } else {
                reading.fiveHour = window
            }
        }

        var weekEnd: Date?
        var ended = now.timeIntervalSince(taken) >= weekLength
        if let reset = lastDrop(of: "sd", in: samples, within: 6 * 3600) {
            var next = reset.addingTimeInterval(weekLength)
            while next <= taken { next.addTimeInterval(weekLength) }
            if next <= now { ended = true } else { weekEnd = next }
        }
        if !ended {
            func window(_ key: String) -> PlanReading.Window? {
                newest.u[key].map { PlanReading.Window(percent: $0, resetsAt: weekEnd) }
            }
            reading.week = window("sd")
            reading.weekOpus = window("so")
            reading.weekSonnet = window("sn")
        }

        if let end = reading.fiveHour?.resetsAt {
            let start = end.addingTimeInterval(-session)
            reading.fiveHourTrace = samples.compactMap { sample in
                guard let value = sample.u["fh"], sample.date >= start else { return nil }
                return PlanReading.Point(date: sample.date, percent: value)
            }
        }
        if reading.week != nil, let weekEnd {
            reading.weekDays = days(of: samples, endingAt: weekEnd, now: now)
        }
        return reading
    }

    /// The week's number rose by this much on each 24 hours of the week. A day nobody read is 0, and what it used shows
    /// on the next day that was read.
    private static func days(of samples: [Sample], endingAt end: Date, now: Date) -> [Double?] {
        let start = end.addingTimeInterval(-weekLength)
        var reached = 0.0
        return (0..<7).map { index in
            let from = start.addingTimeInterval(Double(index) * 86_400)
            guard from <= now else { return nil }
            let top = samples.filter { $0.date >= from && $0.date < from.addingTimeInterval(86_400) }.compactMap { $0.u["sd"] }.max() ?? reached
            let used = max(0, top - reached)
            reached = max(reached, top)
            return used
        }
    }

    /// When the window now running was first seen: the last step from nothing, or from a higher number. Only when the
    /// samples on both sides are close enough for the time to mean something.
    private static func start(of key: String, in samples: [Sample], within gap: TimeInterval) -> Date? {
        for index in samples.indices.reversed() where index > samples.startIndex {
            let before = samples[index - 1], after = samples[index]
            guard let value = after.u[key], value > 0 else { return nil }
            let earlier = before.u[key] ?? 0
            if earlier == 0 || value < earlier - 2 {
                return after.date.timeIntervalSince(before.date) <= gap ? after.date : nil
            }
        }
        return nil
    }

    /// The last time the number went down, which is when the week started over.
    private static func lastDrop(of key: String, in samples: [Sample], within gap: TimeInterval) -> Date? {
        for index in samples.indices.reversed() where index > samples.startIndex {
            let before = samples[index - 1], after = samples[index]
            if let earlier = before.u[key], let value = after.u[key], value < earlier - 2 {
                return after.date.timeIntervalSince(before.date) <= gap ? after.date : nil
            }
        }
        return nil
    }
}
