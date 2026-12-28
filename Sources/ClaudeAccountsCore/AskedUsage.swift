import Foundation

// Fresh limit numbers from Claude Code itself. `claude -p /usage` prints how full each window is and when it starts
// over, without calling a model. Claude Code uses the sign-in it already has; nothing here looks at it.

/// The usage command, leaving no session behind, and without the account's own hooks, plugins or MCP servers.
public let usageArguments = ["-p", "/usage", "--no-session-persistence", "--strict-mcp-config", "--setting-sources", ""]

/// Where Claude Code is run from when asked for usage. It writes a session record like any run does, and the record
/// names this folder, which is how it is told apart from a session somebody started.
public let usageFolderName = "claude-accounts-usage"

public func usageFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(usageFolderName, isDirectory: true)
}

/// Runs the usage command and waits for what it prints.
public func askClaudeForUsage(_ program: String, environment: [String: String], timeout: TimeInterval = 45) -> ClaudeOutput {
    let folder = usageFolder()
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return claudeOutput(program, usageArguments, environment: environment, directory: folder, timeout: timeout)
}

/// The only variables of the app's own that Claude Code is given. Anything else stays behind: a sign-in or an address
/// left over from the shell that opened the app would answer in place of the account's own.
private let passedOn: Set<String> = [
    "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "PATH",
    "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy", "NODE_EXTRA_CA_CERTS",
]

/// What `claude` is run with to ask one account for its usage, or nil when the account has no folder of its own.
public func usageEnvironment(
    program: String, account: AccountCopy, home: URL, base: [String: String] = ProcessInfo.processInfo.environment
) -> [String: String]? {
    var kept = base.filter { passedOn.contains($0.key) }
    // The sign-in is kept under this name.
    if kept["USER"] == nil { kept["USER"] = NSUserName() }
    // Reset times then come in UTC: Claude Code's list of time zones can be older than the Mac's, and an hour out.
    kept["TZ"] = "UTC"
    return claudeEnvironment(program: program, account: account, home: home, base: kept)
}

/// The limits in what `/usage` printed. Nil when it holds none, as for a folder with no subscription signed in.
public func parseUsageReport(_ text: String, now: Date) -> PlanReading? {
    var reading = PlanReading(takenAt: now)
    let limit = #/\s*Current (?<name>session|week \([^)]*\)): <?(?<percent>\d+(?:\.\d+)?)% used(?<rest>.*)/#
    for line in text.split(whereSeparator: \.isNewline) {
        guard let found = line.wholeMatch(of: limit), let percent = Double(found.percent) else { continue }
        let window = PlanReading.Window(percent: percent, resetsAt: resetTime(in: found.rest, now: now))
        switch found.name {
        case "session": reading.fiveHour = window
        case "week (all models)": reading.week = window
        case let name where name.hasPrefix("week (Opus"): reading.weekOpus = window
        case let name where name.hasPrefix("week (Sonnet"): reading.weekSonnet = window
        default: break
        }
    }
    return reading.fiveHour == nil && reading.week == nil ? nil : reading
}

/// "resets Dec 28 at 3:20pm (Africa/Casablanca)", or with no day for the next time the clock says so.
private func resetTime(in text: Substring, now: Date) -> Date? {
    let pattern = #/resets (?:(?<month>[A-Z][a-z]{2}) (?<day>\d{1,2})(?:,| at) )?(?<hour>\d{1,2})(?::(?<minute>\d{2}))?(?<half>am|pm)(?: \((?<zone>[^)]+)\))?/#
    guard let found = text.firstMatch(of: pattern), let hour = Int(found.hour) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    if let zone = found.zone.flatMap({ TimeZone(identifier: String($0)) }) { calendar.timeZone = zone }
    var time = DateComponents(hour: hour % 12 + (found.half == "pm" ? 12 : 0), minute: found.minute.flatMap { Int($0) } ?? 0)
    guard let name = found.month, let day = found.day.flatMap({ Int($0) }) else {
        return calendar.nextDate(after: now, matching: time, matchingPolicy: .nextTime)
    }
    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    guard let month = months.firstIndex(of: String(name)) else { return nil }
    time.month = month + 1
    time.day = day
    // No year is printed: the one that puts it closest to now.
    let year = calendar.component(.year, from: now)
    let dates = [year - 1, year, year + 1].compactMap { year -> Date? in
        var dated = time
        dated.year = year
        return calendar.date(from: dated)
    }
    return dates.min { abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now)) }
}

extension PlanReading {
    /// One account's numbers from the two places they come: what its app saved, and what Claude Code said when asked.
    /// The newer numbers stand. Exact reset times come from the asked ones, for as long as their window runs.
    public static func latest(saved: PlanReading?, asked: PlanReading?, now: Date) -> PlanReading? {
        guard let asked else { return saved }
        guard let saved, saved.takenAt > asked.takenAt else {
            func running(_ window: Window?) -> Window? {
                if let end = window?.resetsAt, end <= now { return nil }
                return window
            }
            var result = PlanReading(
                takenAt: asked.takenAt, fiveHour: running(asked.fiveHour), week: running(asked.week),
                weekOpus: running(asked.weekOpus), weekSonnet: running(asked.weekSonnet)
            )
            // The forecast comes from the saved history, and holds while the week it was made in goes on.
            if let full = saved?.weekFullBy, let week = result.week, full > now, full < (week.resetsAt ?? .distantFuture),
               (saved?.week?.percent ?? 0) <= week.percent + 2 {
                result.weekFullBy = full
            }
            return result
        }
        /// The app saved since it was asked: the saved number, with the asked end.
        func joined(_ newer: Window?, _ older: Window?) -> Window? {
            guard let end = older?.resetsAt else { return newer }
            // Once the asked window is over, a number saved before its end belongs to it.
            if end <= now { return saved.takenAt < end ? nil : newer }
            guard var window = newer else { return older }
            window.resetsAt = end
            return window
        }
        var result = saved
        result.fiveHour = joined(saved.fiveHour, asked.fiveHour)
        result.week = joined(saved.week, asked.week)
        result.weekOpus = joined(saved.weekOpus, asked.weekOpus)
        result.weekSonnet = joined(saved.weekSonnet, asked.weekSonnet)
        if let full = result.weekFullBy, full >= (result.week.map { $0.resetsAt ?? .distantFuture } ?? .distantPast) {
            result.weekFullBy = nil
        }
        return result
    }
}
