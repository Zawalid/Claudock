import Darwin
import Foundation

// The sessions running right now. Claude Code writes one small file for each, `<config folder>/sessions/<pid>.json`,
// with what it is doing, and keeps it current. Reading only: nothing here writes or changes a running session.

/// What Claude Code says about one running session.
public struct LiveRecord: Equatable, Sendable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String
    /// "busy", "waiting" or "idle".
    public var status: String
    /// With "waiting": "permission prompt" or "input needed".
    public var waitingFor: String
    public var startedAt: Date
    /// When the status last changed.
    public var since: Date
    /// "claude-desktop" from the desktop app, "cli" from a terminal.
    public var entrypoint: String
    /// The config folder it was found in.
    public var configDir: String

    public init(
        pid: Int32, sessionId: String, cwd: String, status: String, waitingFor: String, startedAt: Date, since: Date,
        entrypoint: String, configDir: String
    ) {
        self.pid = pid; self.sessionId = sessionId; self.cwd = cwd; self.status = status; self.waitingFor = waitingFor
        self.startedAt = startedAt; self.since = since; self.entrypoint = entrypoint; self.configDir = configDir
    }
}

/// The records of one config folder, by pid. A record can outlive its process; see `findRunningSessions`.
public func readLiveRecords(in configDir: URL) -> [LiveRecord] {
    let folder = configDir.appendingPathComponent("sessions", isDirectory: true).resolvingSymlinksInPath()
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.filter { $0.hasSuffix(".json") }.compactMap { name -> LiveRecord? in
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)), data.count <= 200_000,
              let object = parseLine(data),
              let pid = (object["pid"] as? Int).flatMap(Int32.init(exactly:)), pid > 1,
              let sessionId = object["sessionId"] as? String, !sessionId.isEmpty, !sessionId.contains("/")
        else { return nil }
        // Claudock asking for usage is not a session.
        if object["entrypoint"] as? String == "sdk-cli",
           (object["cwd"] as? String).map({ ($0 as NSString).lastPathComponent }) == usageFolderName { return nil }
        func date(_ key: String) -> Date? {
            (object[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        }
        let startedAt = date("startedAt") ?? .distantPast
        return LiveRecord(
            pid: pid, sessionId: sessionId, cwd: object["cwd"] as? String ?? "", status: object["status"] as? String ?? "",
            waitingFor: object["waitingFor"] as? String ?? "", startedAt: startedAt,
            since: date("statusUpdatedAt") ?? date("updatedAt") ?? startedAt,
            entrypoint: object["entrypoint"] as? String ?? "", configDir: configDir.path
        )
    }.sorted { $0.pid < $1.pid }
}

// MARK: - Processes

public struct ProcessFacts: Equatable, Sendable {
    public var pid: Int32
    public var parent: Int32
    /// The path the program was started from, or its short name when its arguments cannot be read.
    public var executable: String
    public var arguments: [String]
    /// `CLAUDE_CONFIG_DIR` in its environment.
    public var configDir: String?
    public var started: Date
    /// Its terminal device, such as "/dev/ttys004".
    public var terminal: String?
    /// `TERM_PROGRAM` in its environment, such as "Apple_Terminal" or "iTerm.app".
    public var terminalProgram: String?

    public init(
        pid: Int32, parent: Int32, executable: String, arguments: [String], configDir: String? = nil, started: Date,
        terminal: String? = nil, terminalProgram: String? = nil
    ) {
        self.pid = pid; self.parent = parent; self.executable = executable; self.arguments = arguments
        self.configDir = configDir; self.started = started; self.terminal = terminal; self.terminalProgram = terminalProgram
    }
}

/// Asks about single processes, without running `ps`: the list is read every second while the panel is open.
public protocol ProcessInspector: Sendable {
    /// Nil when there is no such process.
    func facts(of pid: Int32) -> ProcessFacts?
    func children(of pid: Int32) -> [ProcessFacts]
}

public struct SystemProcessInspector: ProcessInspector {
    public init() {}

    public func facts(of pid: Int32) -> ProcessFacts? {
        var names: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&names, u_int(names.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        return facts(info)
    }

    public func children(of pid: Int32) -> [ProcessFacts] {
        var names: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&names, u_int(names.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // Processes can appear between the two calls.
        size += 32 * MemoryLayout<kinfo_proc>.stride
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&names, u_int(names.count), &list, &size, nil, 0) == 0 else { return [] }
        // Names only: what a child was started with is not asked for.
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride).filter { $0.kp_eproc.e_ppid == pid }.map { facts($0, arguments: false) }
    }

    private func facts(_ info: kinfo_proc, arguments: Bool = true) -> ProcessFacts {
        let pid = info.kp_proc.p_pid
        let start = info.kp_proc.p_un.__p_starttime
        // Another user's process (`login` between Terminal and the shell) gives no arguments, only its name.
        let parsed = arguments ? Self.argumentBuffer(of: pid).flatMap(Self.parseArguments) : nil
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        var terminal: String?
        if info.kp_eproc.e_tdev != -1, let device = devname(info.kp_eproc.e_tdev, S_IFCHR) {
            terminal = "/dev/" + String(cString: device)
        }
        return ProcessFacts(
            pid: pid, parent: info.kp_eproc.e_ppid, executable: parsed?.executable ?? name, arguments: parsed?.arguments ?? [],
            configDir: parsed?.configDir,
            started: Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000),
            terminal: terminal, terminalProgram: parsed?.terminalProgram
        )
    }

    private static func argumentBuffer(of pid: Int32) -> Data? {
        var names: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&names, u_int(names.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&names, u_int(names.count), &buffer, &size, nil, 0) == 0 else { return nil }
        return Data(buffer.prefix(size))
    }

    /// The kernel's buffer: the argument count, the program's path, padding, the arguments, then the environment,
    /// each ending with a zero byte.
    static func parseArguments(_ buffer: Data) -> (executable: String, arguments: [String], configDir: String?, terminalProgram: String?)? {
        let bytes = [UInt8](buffer)
        guard bytes.count > 4 else { return nil }
        let count = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        var at = 4
        func next() -> String? {
            guard at < bytes.count else { return nil }
            let end = bytes[at...].firstIndex(of: 0) ?? bytes.endIndex
            let text = String(decoding: bytes[at..<end], as: UTF8.self)
            at = end + 1
            return text
        }
        guard let executable = next(), !executable.isEmpty else { return nil }
        while at < bytes.count, bytes[at] == 0 { at += 1 }
        var arguments: [String] = []
        for _ in 0..<max(0, count) {
            guard let argument = next() else { break }
            arguments.append(argument)
        }
        var environment: [String: String] = [:]
        while let entry = next(), !entry.isEmpty {
            // Only these two are kept; the rest of the environment is none of this app's business.
            for name in ["CLAUDE_CONFIG_DIR", "TERM_PROGRAM"] where entry.hasPrefix(name + "=") {
                environment[name] = String(entry.dropFirst(name.count + 1))
            }
        }
        func value(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }
        return (executable, arguments, value("CLAUDE_CONFIG_DIR"), value("TERM_PROGRAM"))
    }
}

// MARK: - Running sessions

/// What holds a running session.
public enum SessionHost: Equatable, Sendable {
    /// The desktop app copy with this process id.
    case desktop(pid: Int32)
    /// A terminal: the app it runs in, when it can be told, and its device.
    case terminal(app: Int32?, device: String?)
}

public struct RunningSession: Equatable, Sendable {
    public var record: LiveRecord
    /// Nil when it belongs to none of the accounts.
    public var accountId: String?
    public var host: SessionHost
    /// It is idle and a shell runs under it: a command was left running in the background.
    public var runsShell: Bool
    /// The terminal it runs in, by the name it gives itself.
    public var terminalProgram: String?

    public init(record: LiveRecord, accountId: String?, host: SessionHost, runsShell: Bool, terminalProgram: String? = nil) {
        self.record = record; self.accountId = accountId; self.host = host; self.runsShell = runsShell
        self.terminalProgram = terminalProgram
    }
}

/// Every session running now, across the accounts' config folders, each once.
///
/// A desktop session belongs to the copy of the app that started it (copies share the default config folder, so only
/// the parent process tells). A terminal session belongs to the account of its `CLAUDE_CONFIG_DIR`, else of the
/// folder its record is in.
public func findRunningSessions(accounts: [AccountCopy], home: URL, processes: any ProcessInspector) -> [RunningSession] {
    let fallback = home.appendingPathComponent(".claude", isDirectory: true)
    let main = accounts.first(where: \.isDefault)

    func key(_ path: String) -> String {
        RunningCopies.normalized(URL(fileURLWithPath: Paths.expandTilde(path, home: home)).resolvingSymlinksInPath().path)
    }
    var configOwner: [String: String] = [:]
    var folders: [URL] = [fallback]
    if let main { configOwner[key(main.cliConfigDir.flatMap { $0.isEmpty ? nil : $0 } ?? fallback.path)] = main.id }
    for account in accounts {
        guard let dir = account.cliConfigDir, !dir.isEmpty else { continue }
        let url = URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true)
        folders.append(url)
        if configOwner[key(url.path)] == nil { configOwner[key(url.path)] = account.id }
    }
    var dataOwner: [String: String] = [:]
    for account in accounts { dataOwner[key(account.dataDir)] = account.id }

    var seen: Set<Int32> = []
    var found: [RunningSession] = []
    for folder in folders {
        for record in readLiveRecords(in: folder) where !seen.contains(record.pid) {
            guard let process = processes.facts(of: record.pid), isClaudeCode(process),
                  // A process that started after the record was written is another one, given the same number.
                  process.started <= record.startedAt.addingTimeInterval(5)
            else { continue }
            seen.insert(record.pid)

            var desktop: ProcessFacts?
            var application: Int32?
            var parent = process.parent
            for _ in 0..<12 where parent > 1 {
                guard let ancestor = processes.facts(of: parent) else { break }
                if ancestor.executable.hasSuffix("/Claude.app/Contents/MacOS/Claude"),
                   !ancestor.arguments.contains(where: { $0.hasPrefix("--type=") }) {
                    desktop = ancestor
                    break
                }
                // The outermost app is the one to bring forward, not a helper inside it.
                if ancestor.executable.contains(".app/Contents/MacOS/") { application = ancestor.pid }
                parent = ancestor.parent
            }

            let account: String?
            let host: SessionHost
            if let desktop {
                let flag = "--user-data-dir="
                if let argument = desktop.arguments.first(where: { $0.hasPrefix(flag) }) {
                    account = dataOwner[key(String(argument.dropFirst(flag.count)))]
                } else {
                    account = main?.id
                }
                host = .desktop(pid: desktop.pid)
            } else {
                account = process.configDir.map { configOwner[key($0)] } ?? configOwner[key(record.configDir)]
                host = .terminal(app: application, device: process.terminal)
            }
            let shell = record.status == "idle" && processes.children(of: record.pid).contains { child in
                ["zsh", "bash", "sh", "fish"].contains((child.executable as NSString).lastPathComponent)
            }
            found.append(RunningSession(
                record: record, accountId: account, host: host, runsShell: shell,
                terminalProgram: desktop == nil ? process.terminalProgram : nil
            ))
        }
    }
    return found.sorted { $0.record.pid < $1.record.pid }
}

private func isClaudeCode(_ process: ProcessFacts) -> Bool {
    let name = (process.executable as NSString).lastPathComponent
    if name == "claude" || process.executable.contains("/claude/versions/") { return true }
    guard name == "node" || name == "bun", let script = process.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return false }
    return (script as NSString).lastPathComponent == "claude" || script.contains("@anthropic-ai/claude-code")
}
