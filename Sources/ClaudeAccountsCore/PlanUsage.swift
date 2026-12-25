import Foundation

/// How much of its plan limits an account has used, as its own Claude app last read it.
///
/// The Claude app keeps `plan-usage-history.json` in its data folder: a sample of percentages every few minutes while
/// it is reading them, for thirty days. It holds no reset times and nothing secret. This only reads it.
///
/// An open app can stop reading: it may wait until its own menu bar icon is right-clicked, so a number can be hours old.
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

    public var takenAt: Date
    /// Each is nil when the file has no number for it, or the window the number belongs to has since ended.
    public var fiveHour: Window?
    public var week: Window?
    public var weekOpus: Window?
    public var weekSonnet: Window?
    /// When the week would be full if it went on filling as it has over the last days. An estimate; nil when there is
    /// not enough to make one, or when the week ends first.
    public var weekFullBy: Date?

    public init(takenAt: Date, fiveHour: Window? = nil, week: Window? = nil, weekOpus: Window? = nil, weekSonnet: Window? = nil) {
        self.takenAt = takenAt
        self.fiveHour = fiveHour
        self.week = week
        self.weekOpus = weekOpus
        self.weekSonnet = weekSonnet
    }

    /// The 5-hour number cannot be taken for the current one: nobody saw its window begin, so it may be over, and it
    /// has not been read again for a while. Only for an app that is open, which saves as it goes. A closed one saves
    /// nothing, and its last number is the best there is.
    public func fiveHourIsOld(now: Date) -> Bool {
        guard let fiveHour, fiveHour.resetsAt == nil else { return false }
        return now.timeIntervalSince(takenAt) >= PlanUsageFile.freshFor
    }
}

public enum PlanUsageFile {
    public static let name = "plan-usage-history.json"
    static let sizeLimit = 20_000_000
    static let session: TimeInterval = 5 * 3600
    /// How long a number whose window has no known end is still taken for the current one.
    static let freshFor: TimeInterval = 30 * 60
    /// The app saves a reading every fifteen minutes, often some seconds late: two further apart than this missed one.
    static let savesWithin: TimeInterval = 17 * 60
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

    /// Every reading the file holds, for sharing a window out. Nil when the file is not there or not understood.
    public static func history(dataDir: URL) -> PlanHistory? {
        let url = dataDir.appendingPathComponent(name)
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= sizeLimit,
              let data = try? Data(contentsOf: url)
        else { return nil }
        return history(from: data)
    }

    public static func history(from data: Data) -> PlanHistory? {
        guard let samples = current(data) else { return nil }
        func list(_ key: String) -> [PlanSample] {
            samples.compactMap { sample in sample.u[key].map { PlanSample(time: Int(sample.t / 1000), percent: $0) } }
        }
        return PlanHistory(fiveHour: list("fh"), week: list("sd"))
    }

    /// The samples of the organisation signed in to now, oldest first. The folder can have been signed in to more than
    /// one; only the newest sample's is the current one.
    private static func current(_ data: Data) -> [Sample]? {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == 2,
              let newest = file.samples.max(by: { $0.t < $1.t })
        else { return nil }
        return file.samples.filter { $0.org == newest.org }.sorted { $0.t < $1.t }
    }

    public static func reading(from data: Data, now: Date) -> PlanReading? {
        guard let samples = current(data), let newest = samples.last else { return nil }
        let taken = newest.date
        var reading = PlanReading(takenAt: taken)

        if let percent = newest.u["fh"], now.timeIntervalSince(taken) < session {
            var window = PlanReading.Window(percent: percent)
            // A start more than a window before this reading belongs to an earlier window.
            if percent > 0, let began = start(of: "fh", in: samples, within: savesWithin),
               began.addingTimeInterval(session) > taken {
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
            if reading.week != nil, let full = fullBy(in: samples, weekEnd: weekEnd), full > now { reading.weekFullBy = full }
        }
        return reading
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

    /// Carries the week's average rise over the last three days forward. It needs a day of samples since the week last
    /// started over, so that one busy hour is not taken for a habit.
    private static func fullBy(in samples: [Sample], weekEnd: Date?) -> Date? {
        guard let newest = samples.last, let latest = newest.u["sd"], latest < 100 else { return nil }
        var first = (date: newest.date, percent: latest)
        for sample in samples.reversed() {
            guard newest.date.timeIntervalSince(sample.date) <= 3 * 86_400 else { break }
            guard let percent = sample.u["sd"] else { continue }
            // Higher than what came after it: that was the week before.
            if percent > first.percent + 2 { break }
            first = (sample.date, percent)
        }
        let span = newest.date.timeIntervalSince(first.date)
        let rise = latest - first.percent
        guard span >= 86_400, rise >= 3 else { return nil }
        let full = newest.date.addingTimeInterval((100 - latest) / rise * span)
        if let weekEnd, full >= weekEnd { return nil }
        return full.timeIntervalSince(newest.date) <= weekLength ? full : nil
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
