import Foundation
import Testing
@testable import ClaudeAccountsCore

private struct FakeProcesses: ProcessInspector {
    var all: [ProcessFacts]
    func facts(of pid: Int32) -> ProcessFacts? { all.first { $0.pid == pid } }
    func children(of pid: Int32) -> [ProcessFacts] { all.filter { $0.parent == pid } }
}

private let started = Date(timeIntervalSince1970: 1_800_000_000)
private let desktopBinary = "/Applications/Claude.app/Contents/MacOS/Claude"

private func process(
    _ pid: Int32, parent: Int32 = 1, _ executable: String, _ arguments: [String] = [], config: String? = nil,
    at: Date = started, terminal: String? = nil
) -> ProcessFacts {
    ProcessFacts(
        pid: pid, parent: parent, executable: executable, arguments: [executable] + arguments, configDir: config,
        started: at, terminal: terminal
    )
}

private struct Box {
    let root: URL
    let home: URL
    let main: AccountCopy
    let work: AccountCopy

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        main = AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: root.appendingPathComponent("Claude").path)
        work = AccountCopy(
            id: "work", label: "Work", badge: "W", isDefault: false, dataDir: root.appendingPathComponent("Claude-Work").path,
            cliConfigDir: home.appendingPathComponent(".claude-work").path
        )
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    var mainConfig: URL { home.appendingPathComponent(".claude", isDirectory: true) }
    var workConfig: URL { home.appendingPathComponent(".claude-work", isDirectory: true) }

    func record(
        _ pid: Int32, in config: URL, status: String = "busy", waitingFor: String? = nil, entrypoint: String = "claude-desktop",
        session: String = "11111111-2222-3333-4444-555555555555", cwd: String = "/tmp/shop-web", at: Date = started
    ) throws {
        let folder = config.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let millis = Int(at.timeIntervalSince1970 * 1000)
        var object: [String: Any] = [
            "pid": Int(pid), "sessionId": session, "cwd": cwd, "status": status, "entrypoint": entrypoint,
            "startedAt": millis + 500, "updatedAt": millis + 900, "statusUpdatedAt": millis + 800, "kind": "interactive",
        ]
        if let waitingFor { object["waitingFor"] = waitingFor }
        try JSONSerialization.data(withJSONObject: object).write(to: folder.appendingPathComponent("\(pid).json"))
    }

    func find(_ processes: [ProcessFacts], accounts: [AccountCopy]? = nil) -> [RunningSession] {
        findRunningSessions(accounts: accounts ?? [main, work], home: home, processes: FakeProcesses(all: processes))
    }
}

@Suite struct LiveSessionsTests {
    @Test func readsARecord() throws {
        let box = try Box()
        try box.record(50, in: box.mainConfig, status: "waiting", waitingFor: "permission prompt")
        let records = readLiveRecords(in: box.mainConfig)
        #expect(records.count == 1)
        #expect(records[0].pid == 50)
        #expect(records[0].status == "waiting")
        #expect(records[0].waitingFor == "permission prompt")
        #expect(records[0].cwd == "/tmp/shop-web")
        #expect(records[0].since == started.addingTimeInterval(0.8))
    }

    @Test func filesThatAreNotRecordsAreSkipped() throws {
        let box = try Box()
        try box.record(50, in: box.mainConfig)
        let folder = box.mainConfig.appendingPathComponent("sessions")
        try Data("not json".utf8).write(to: folder.appendingPathComponent("51.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("52.json"))
        try Data("{\"pid\":50}".utf8).write(to: folder.appendingPathComponent("50.abc.key"))
        #expect(readLiveRecords(in: box.mainConfig).map(\.pid) == [50])
    }

    @Test func aDesktopSessionBelongsToTheCopyThatStartedIt() throws {
        let box = try Box()
        // Desktop copies all write into the same folder; only the parent process tells them apart.
        try box.record(50, in: box.mainConfig)
        try box.record(60, in: box.mainConfig, session: "22222222-2222-3333-4444-555555555555")
        let found = box.find([
            process(9, desktopBinary),
            process(10, desktopBinary, ["--user-data-dir=\(box.work.dataDir)"]),
            process(40, parent: 9, "/Applications/Claude.app/Contents/Helpers/disclaimer"),
            process(50, parent: 40, "/x/claude.app/Contents/MacOS/claude"),
            process(60, parent: 10, "/x/claude.app/Contents/MacOS/claude"),
        ])
        #expect(found.map(\.accountId) == ["main", "work"])
        #expect(found.map(\.host) == [.desktop(pid: 9), .desktop(pid: 10)])
    }

    @Test func aTerminalSessionBelongsToTheAccountOfItsConfigFolder() throws {
        let box = try Box()
        try box.record(50, in: box.workConfig, entrypoint: "cli")
        let found = box.find([
            process(7, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
            process(8, parent: 7, "/bin/zsh"),
            process(50, parent: 8, "/Users/x/.local/share/claude/versions/2.1.345", config: box.workConfig.path, terminal: "/dev/ttys004"),
        ])
        #expect(found.map(\.accountId) == ["work"])
        #expect(found.map(\.host) == [.terminal(app: 7, device: "/dev/ttys004")])
    }

    @Test func aTerminalSessionWithoutTheVariableUsesTheFolderItWasFoundIn() throws {
        let box = try Box()
        try box.record(50, in: box.workConfig, entrypoint: "cli")
        let found = box.find([process(50, "/opt/homebrew/bin/claude")])
        #expect(found.map(\.accountId) == ["work"])
        #expect(found.map(\.host) == [.terminal(app: nil, device: nil)])
    }

    @Test func aSharedSessionsFolderListsEachSessionOnce() throws {
        let box = try Box()
        try box.record(50, in: box.mainConfig)
        try FileManager.default.createDirectory(at: box.workConfig, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: box.workConfig.appendingPathComponent("sessions"), withDestinationURL: box.mainConfig.appendingPathComponent("sessions")
        )
        #expect(box.find([process(50, "/usr/local/bin/claude")]).count == 1)
    }

    @Test func aRecordLeftBehindIsNotARunningSession() throws {
        let box = try Box()
        try box.record(50, in: box.mainConfig)
        try box.record(51, in: box.mainConfig)
        try box.record(52, in: box.mainConfig)
        let found = box.find([
            // 50 is gone. 51's number now belongs to something else. 52's now belongs to a newer session.
            process(51, "/usr/bin/vim"),
            process(52, "/usr/local/bin/claude", at: started.addingTimeInterval(3600)),
        ])
        #expect(found.isEmpty)
    }

    @Test func claudeRunByNodeCounts() throws {
        let box = try Box()
        try box.record(50, in: box.mainConfig)
        let found = box.find([process(50, "/opt/homebrew/bin/node", ["/usr/lib/node_modules/@anthropic-ai/claude-code/cli.js"])])
        #expect(found.count == 1)
    }

    @Test func aShellUnderTheSessionMeansACommandIsRunning() throws {
        let box = try Box()
        try box.record(50, in: box.mainConfig, status: "idle")
        let alone = box.find([process(50, "/usr/local/bin/claude"), process(61, parent: 50, "/usr/bin/node")])
        let busy = box.find([process(50, "/usr/local/bin/claude"), process(61, parent: 50, "/bin/zsh")])
        #expect(alone.first?.runsShell == false)
        #expect(busy.first?.runsShell == true)
    }

    @Test func thisProcessCanBeInspected() throws {
        let facts = try #require(SystemProcessInspector().facts(of: getpid()))
        #expect(facts.parent == getppid())
        #expect(!facts.executable.isEmpty)
        #expect(!facts.arguments.isEmpty)
        #expect(facts.started <= Date())
        #expect(SystemProcessInspector().children(of: getppid()).contains { $0.pid == getpid() })
    }

    @Test func readsAProcessArgumentBuffer() {
        var buffer = Data()
        var count = Int32(2).littleEndian
        withUnsafeBytes(of: &count) { buffer.append(contentsOf: $0) }
        buffer.append(Data("/bin/claude\0\0\0".utf8))
        buffer.append(Data("claude\0--resume\0".utf8))
        buffer.append(Data("HOME=/Users/x\0CLAUDE_CONFIG_DIR=/Users/x/.claude two\0\0junk\0".utf8))
        let parsed = SystemProcessInspector.parseArguments(buffer)
        #expect(parsed?.executable == "/bin/claude")
        #expect(parsed?.arguments == ["claude", "--resume"])
        #expect(parsed?.configDir == "/Users/x/.claude two")
    }
}
