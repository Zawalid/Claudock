import Foundation

// The logic behind the `claude-accounts` command. `main.swift` only parses arguments, calls
// `runCommand` and exits with its result, so everything here can be tested without spawning a process.
//
// Exit codes: 0 success, 1 error (an exception, a failed item, bad usage), 2 guard refusal.
//
// Environment variables read by the command (see `RunnerContext.fromEnvironment`):
// - `CLAUDE_ACCOUNTS_HOME`: the support folder (holds `config.json` and `backups/`).
// - `CLAUDE_ACCOUNTS_HOME_OVERRIDE`: replaces the home folder (transcripts are looked up under `<home>/.claude`).
// The three testing-only variables below are honoured in debug builds only; release builds ignore them.
// - `CLAUDE_ACCOUNTS_LEGACY_COPIES` (testing only): path of an old `copies.json`, imported in memory when
//   there is no `config.json`.
// - `CLAUDE_ACCOUNTS_FAKE_PS_FILE` (testing only): the process lister reads its lines from this file instead
//   of running `ps`, so a test never depends on what runs on the real machine. An unreadable file fails closed
//   (every copy counts as running).
// - `CLAUDE_ACCOUNTS_TRASH_DIR` (testing only): `undo` moves removed files into this folder instead of the
//   user's real Trash.

// MARK: - Command line

public struct SyncOptions: Equatable, Sendable {
    public var dryRun: Bool
    public var layout: Bool
    public var target: String?
    public var quiet: Bool

    public init(dryRun: Bool = false, layout: Bool = false, target: String? = nil, quiet: Bool = false) {
        self.dryRun = dryRun
        self.layout = layout
        self.target = target
        self.quiet = quiet
    }
}

public enum Command: Equatable, Sendable {
    case list
    case guardCheck(target: String?)
    case sync(SyncOptions)
    case undo(stamp: String)
    case ensureCLI(id: String, quiet: Bool)
    case snapshot(to: String)
    case snapshots(in: String)
    case restore(folder: String, dryRun: Bool)
    case backup(to: String, transcripts: String?, dryRun: Bool, quiet: Bool)
    case importLegacy(copies: String?, dryRun: Bool)
    case installShim(binDir: String?, force: Bool, dryRun: Bool)
    case installCLI(binDir: String?, force: Bool, dryRun: Bool)
    case rebuildLauncher(id: String, dryRun: Bool)
    case doctor
    case help
}

public struct UsageError: Error, Equatable, LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public let usageText = """
usage: claude-accounts <command>

commands:
  list                                    show the configured accounts
  guard [--target <id>]                   check that each copy matches the layout this tool assumes
  sync [--dry-run] [--layout] [--target <id>] [--quiet]
                                          mirror session records (and optionally the sidebar layout)
  undo <stamp>                            undo the sync run with this backup stamp
  ensure-cli <id> [--quiet]               link the shared skills into a copy's CLI folder (run by its shell alias)
  snapshot --to <dir>                     save the small hand-built state (records, layout, settings, CLAUDE.md, agents, skills)
  snapshots --in <dir>                    list the snapshots in a folder, newest first
  restore <snapshot-folder> [--dry-run]   put a snapshot back into closed copies, backing up what it replaces
  backup --to <dir> [--transcripts <dir>] [--dry-run] [--quiet]
                                          snapshot into <dir>; with --transcripts also copy new and changed
                                          transcripts to <dir>/projects, and an account with its own history to
                                          <dir>/accounts/<id>/projects (Ctrl-C stops cleanly; --dry-run writes nothing)
  import-legacy [--copies <copies.json>] [--dry-run]
                                          create config.json from the old scripts' copies.json (only when there is
                                          no config.json yet) and rebuild the launchers of the extra accounts
  install-cli [--bin-dir <dir>] [--force] [--dry-run]
                                          link <dir>/claude-accounts (default ~/.local/bin) to this tool
  install-shim [--bin-dir <dir>] [--force] [--dry-run]
                                          write <dir>/claude-sync as a small script that runs `claude-accounts sync`
  rebuild-launcher <id> [--dry-run]       rebuild the launcher app of an account (the old one goes to the Trash)
  doctor                                  read-only checks: engine, links, launchers, hand-written shell aliases

exit codes: 0 success, 1 error (backup: also a failed file, an unreadable folder or an interrupted run),
  2 refusal (guard; restore: some entries blocked; backup: the transcripts destination was refused;
  import-legacy and rebuild-launcher: a copy is running; install-cli and install-shim: an existing file needs --force;
  any writing command: another write is running, from a launcher, a terminal or the app)
"""

/// Parses the arguments after the program name. Plain hand-written parsing; no third-party packages.
public func parseArguments(_ args: [String]) throws -> Command {
    guard let name = args.first else { throw UsageError("no command given") }
    let rest = Array(args.dropFirst())
    switch name {
    case "help", "--help", "-h":
        return .help
    case "list":
        guard rest.isEmpty else { throw UsageError("list takes no arguments") }
        return .list
    case "guard":
        var target: String?
        var index = 0
        while index < rest.count {
            switch rest[index] {
            case "--target":
                index += 1
                guard index < rest.count else { throw UsageError("--target needs an account id") }
                target = rest[index]
            default:
                throw UsageError("unknown argument for guard: \(rest[index])")
            }
            index += 1
        }
        return .guardCheck(target: target)
    case "sync":
        var options = SyncOptions()
        var index = 0
        while index < rest.count {
            switch rest[index] {
            case "--dry-run": options.dryRun = true
            case "--layout": options.layout = true
            case "--quiet": options.quiet = true
            case "--target":
                index += 1
                guard index < rest.count else { throw UsageError("--target needs an account id") }
                options.target = rest[index]
            default:
                throw UsageError("unknown argument for sync: \(rest[index])")
            }
            index += 1
        }
        return .sync(options)
    case "undo":
        guard rest.count == 1 else { throw UsageError("undo needs exactly one backup stamp") }
        return .undo(stamp: rest[0])
    case "ensure-cli":
        var id: String?
        var quiet = false
        for argument in rest {
            if argument == "--quiet" {
                quiet = true
            } else if argument.hasPrefix("--") {
                throw UsageError("unknown argument for ensure-cli: \(argument)")
            } else if id == nil {
                id = argument
            } else {
                throw UsageError("ensure-cli takes exactly one account id")
            }
        }
        guard let id else { throw UsageError("ensure-cli needs an account id") }
        return .ensureCLI(id: id, quiet: quiet)
    case "snapshot":
        guard rest.count == 2, rest[0] == "--to" else { throw UsageError("snapshot needs --to <folder>") }
        return .snapshot(to: rest[1])
    case "snapshots":
        guard rest.count == 2, rest[0] == "--in" else { throw UsageError("snapshots needs --in <folder>") }
        return .snapshots(in: rest[1])
    case "restore":
        var folder: String?
        var dryRun = false
        for argument in rest {
            if argument == "--dry-run" {
                dryRun = true
            } else if argument.hasPrefix("--") {
                throw UsageError("unknown argument for restore: \(argument)")
            } else if folder == nil {
                folder = argument
            } else {
                throw UsageError("restore takes exactly one snapshot folder")
            }
        }
        guard let folder else { throw UsageError("restore needs a snapshot folder") }
        return .restore(folder: folder, dryRun: dryRun)
    case "backup":
        var to: String?
        var transcripts: String?
        var dryRun = false
        var quiet = false
        var index = 0
        while index < rest.count {
            switch rest[index] {
            case "--dry-run": dryRun = true
            case "--quiet": quiet = true
            case "--to":
                index += 1
                guard index < rest.count else { throw UsageError("--to needs a folder") }
                to = rest[index]
            case "--transcripts":
                index += 1
                guard index < rest.count else { throw UsageError("--transcripts needs a folder") }
                transcripts = rest[index]
            default:
                throw UsageError("unknown argument for backup: \(rest[index])")
            }
            index += 1
        }
        guard let to else { throw UsageError("backup needs --to <folder>") }
        return .backup(to: to, transcripts: transcripts, dryRun: dryRun, quiet: quiet)
    case "import-legacy":
        var copies: String?
        var dryRun = false
        var index = 0
        while index < rest.count {
            switch rest[index] {
            case "--dry-run": dryRun = true
            case "--copies":
                index += 1
                guard index < rest.count else { throw UsageError("--copies needs a file") }
                copies = rest[index]
            default:
                throw UsageError("unknown argument for import-legacy: \(rest[index])")
            }
            index += 1
        }
        return .importLegacy(copies: copies, dryRun: dryRun)
    case "install-shim", "install-cli":
        var binDir: String?
        var force = false
        var dryRun = false
        var index = 0
        while index < rest.count {
            switch rest[index] {
            case "--dry-run": dryRun = true
            case "--force": force = true
            case "--bin-dir":
                index += 1
                guard index < rest.count else { throw UsageError("--bin-dir needs a folder") }
                binDir = rest[index]
            default:
                throw UsageError("unknown argument for \(name): \(rest[index])")
            }
            index += 1
        }
        return name == "install-shim"
            ? .installShim(binDir: binDir, force: force, dryRun: dryRun)
            : .installCLI(binDir: binDir, force: force, dryRun: dryRun)
    case "doctor":
        guard rest.isEmpty else { throw UsageError("doctor takes no arguments") }
        return .doctor
    case "rebuild-launcher":
        let dryRun = rest.contains("--dry-run")
        let ids = rest.filter { $0 != "--dry-run" }
        if let unknown = ids.first(where: { $0.hasPrefix("--") }) {
            throw UsageError("unknown argument for rebuild-launcher: \(unknown)")
        }
        guard ids.count == 1 else { throw UsageError("rebuild-launcher needs exactly one account id") }
        return .rebuildLauncher(id: ids[0], dryRun: dryRun)
    default:
        throw UsageError("unknown command: \(name)")
    }
}

// MARK: - Context

/// Where a runner prints. Refusals and errors go to `err`, results to `out`.
public struct RunnerOutput: Sendable {
    public var out: @Sendable (String) -> Void
    public var err: @Sendable (String) -> Void

    public init(out: @escaping @Sendable (String) -> Void, err: @escaping @Sendable (String) -> Void) {
        self.out = out
        self.err = err
    }
}

/// Everything the commands need from the machine, injectable so tests never touch the real one.
public struct RunnerContext: Sendable {
    public static let legacyCopiesKey = "CLAUDE_ACCOUNTS_LEGACY_COPIES"
    public static let fakePsFileKey = "CLAUDE_ACCOUNTS_FAKE_PS_FILE"
    public static let trashDirKey = "CLAUDE_ACCOUNTS_TRASH_DIR"

    /// Holds `config.json` and `backups/`.
    public var supportDir: URL
    public var home: URL
    /// An old `copies.json` to import when `config.json` is missing.
    public var legacyCopies: URL?
    public var lister: any ProcessLister
    /// Lists processes WITH their environment (`ps -axwwE`), for `RunningCLIs`. Defaults to `lister`, so a test
    /// that injects one lister feeds both checks.
    public var cliLister: any ProcessLister
    public var eligibility: EligibilityContext
    public var claudeAppPlist: URL
    /// What `undo` uses to remove added files.
    public var remover: @Sendable (URL) throws -> Void
    /// Like `remover`, and returns where the item went when that is known (its place in the Trash), so the app can
    /// put it back. Nil when the remover does not say.
    public var removerLocating: @Sendable (URL) throws -> URL?
    /// Names of the testing-only environment variables that were set; `runCommand` warns about each on stderr.
    public var testingOverrides: [String]
    /// Asked by long-running commands (`backup`); true means stop cleanly. The executable sets it from SIGINT.
    public var isCancelled: @Sendable () -> Bool
    /// Where `import-legacy` builds launcher apps, `<home>/Applications` by default.
    public var launcherDir: URL
    /// The default folder of `install-cli` and `install-shim`, `<home>/.local/bin`.
    public var binDir: URL
    /// The running `claude-accounts` executable with symlinks resolved; nil when unknown. `install-cli` links to it.
    public var ownExecutable: URL?
    /// The prebuilt launcher template (`Contents/Resources/ClaudeLauncher` in the app bundle); nil when not found.
    public var launcherTemplate: URL?
    /// The Claude app launchers start, `/Applications/Claude.app`.
    public var claudeApp: URL

    public var configURL: URL { supportDir.appendingPathComponent("config.json") }
    public var backupsRoot: URL { supportDir.appendingPathComponent("backups", isDirectory: true) }

    public init(
        supportDir: URL,
        home: URL,
        legacyCopies: URL? = nil,
        lister: any ProcessLister = SystemProcessLister(),
        cliLister: (any ProcessLister)? = nil,
        eligibility: EligibilityContext,
        claudeAppPlist: URL = URL(fileURLWithPath: "/Applications/Claude.app/Contents/Info.plist"),
        remover: (@Sendable (URL) throws -> Void)? = nil,
        removerLocating: (@Sendable (URL) throws -> URL?)? = nil,
        testingOverrides: [String] = [],
        isCancelled: @escaping @Sendable () -> Bool = { false },
        launcherDir: URL? = nil,
        binDir: URL? = nil,
        ownExecutable: URL? = nil,
        launcherTemplate: URL? = nil,
        claudeApp: URL = URL(fileURLWithPath: LauncherNaming.defaultClaudeAppPath, isDirectory: true)
    ) {
        self.supportDir = supportDir
        self.home = home
        self.legacyCopies = legacyCopies
        self.lister = lister
        self.cliLister = cliLister ?? lister
        self.eligibility = eligibility
        self.claudeAppPlist = claudeAppPlist
        switch (remover, removerLocating) {
        case (nil, nil):
            self.remover = trashItem
            self.removerLocating = trashItemLocating
        case (let plain?, nil):
            self.remover = plain
            self.removerLocating = { url in try plain(url); return nil }
        case (nil, let locating?):
            self.remover = { url in _ = try locating(url) }
            self.removerLocating = locating
        case (let plain?, let locating?):
            self.remover = plain
            self.removerLocating = locating
        }
        self.testingOverrides = testingOverrides
        self.isCancelled = isCancelled
        self.launcherDir = launcherDir ?? home.appendingPathComponent("Applications", isDirectory: true)
        self.binDir = binDir ?? EngineLocation.defaultBinDir(home: home)
        self.ownExecutable = ownExecutable
        self.launcherTemplate = launcherTemplate
        self.claudeApp = claudeApp
    }

    /// True in debug builds only: the testing-only variables are honoured. Release builds (what `bundle.sh` ships)
    /// ignore them, so a stray variable can never turn the running checks off or send removals elsewhere.
    public static var testingOverridesAllowed: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// Builds the context from the process environment. Variables read:
    /// - `CLAUDE_ACCOUNTS_HOME`: the support folder (`config.json`, `backups/`).
    /// - `CLAUDE_ACCOUNTS_HOME_OVERRIDE`: replaces the home folder (transcripts are looked up under `<home>/.claude`).
    /// - Testing only, honoured only when `allowTestingOverrides` (debug builds):
    ///   - `CLAUDE_ACCOUNTS_FAKE_PS_FILE`: the process lister reads its lines from this file instead of running `ps`.
    ///   - `CLAUDE_ACCOUNTS_TRASH_DIR`: `undo` moves removed files into this folder instead of the real Trash.
    ///   - `CLAUDE_ACCOUNTS_LEGACY_COPIES`: an old `copies.json`, imported in memory when there is no `config.json`.
    /// Every variable that is in effect is listed in `testingOverrides`: `runCommand` prints
    /// `warning: testing override <NAME> is active` on stderr for each, and the app shows a banner.
    public static func fromEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment,
        allowTestingOverrides: Bool = testingOverridesAllowed
    ) -> RunnerContext {
        func nonEmpty(_ key: String) -> String? {
            guard let value = environment[key], !value.isEmpty else { return nil }
            return value
        }
        func testing(_ key: String) -> String? {
            allowTestingOverrides ? nonEmpty(key) : nil
        }
        let home = Paths.resolveHome(environment: environment)
        var lister: any ProcessLister = SystemProcessLister()
        var cliLister: any ProcessLister = SystemProcessLister(includeEnvironment: true)
        if let file = testing(fakePsFileKey) {
            lister = FileProcessLister(file: URL(fileURLWithPath: file))
            cliLister = lister
        }
        var remover: @Sendable (URL) throws -> Void = trashItem
        var locating: @Sendable (URL) throws -> URL? = trashItemLocating
        if let dir = testing(trashDirKey) {
            let folder = URL(fileURLWithPath: dir, isDirectory: true)
            remover = { url in _ = try moveIntoFolder(url, folder: folder) }
            locating = { url in try moveIntoFolder(url, folder: folder) }
        }
        let overrides = [Paths.supportOverrideKey, Paths.homeOverrideKey].filter { nonEmpty($0) != nil }
            + [legacyCopiesKey, fakePsFileKey, trashDirKey].filter { testing($0) != nil }
        let own = Bundle.main.executableURL?.resolvingSymlinksInPath()
        return RunnerContext(
            supportDir: Paths.resolveSupportDir(environment: environment),
            home: home,
            legacyCopies: testing(legacyCopiesKey).map { URL(fileURLWithPath: $0) },
            lister: lister,
            cliLister: cliLister,
            eligibility: .live(home: home),
            remover: remover,
            removerLocating: locating,
            testingOverrides: overrides,
            ownExecutable: own,
            launcherTemplate: own.flatMap(findLauncherTemplate(nextTo:))
        )
    }
}

/// A lister that reads `<pid> <command>` lines from a file. Testing only; fails closed when unreadable.
public struct FileProcessLister: ProcessLister {
    public var file: URL

    public init(file: URL) {
        self.file = file
    }

    public func lines() throws -> [String] {
        let text = try String(contentsOf: file, encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.allSatisfy(\.isWhitespace) }
    }
}

private func moveIntoFolder(_ url: URL, folder: URL) throws -> URL {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let target = folder.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
    try FileManager.default.moveItem(at: url, to: target)
    return target
}

// MARK: - Running a command

/// Runs one command and returns the exit code: 0 success, 1 error, 2 guard refusal.
public func runCommand(_ command: Command, context: RunnerContext, output: RunnerOutput) -> Int32 {
    for name in context.testingOverrides {
        output.err("warning: testing override \(name) is active")
    }
    switch command {
    case .help:
        output.out(usageText)
        return 0
    case .list:
        return runList(context: context, output: output)
    case .guardCheck(let target):
        return runGuard(target: target, context: context, output: output)
    case .sync(let options):
        if options.dryRun { return runSync(options, context: context, output: output) }
        return lockedWrite(context, output) { runSync(options, context: context, output: output) }
    case .undo(let stamp):
        return lockedWrite(context, output) { runUndo(stamp: stamp, context: context, output: output) }
    case .ensureCLI(let id, let quiet):
        return runEnsureCLI(id: id, quiet: quiet, context: context, output: output)
    case .snapshot(let folder):
        return runSnapshot(to: folder, context: context, output: output)
    case .snapshots(let folder):
        return runSnapshots(in: folder, context: context, output: output)
    case .restore(let folder, let dryRun):
        if dryRun { return runRestore(folder: folder, dryRun: true, context: context, output: output) }
        return lockedWrite(context, output) { runRestore(folder: folder, dryRun: false, context: context, output: output) }
    case .backup(let folder, let transcripts, let dryRun, let quiet):
        return runBackup(to: folder, transcripts: transcripts, dryRun: dryRun, quiet: quiet, context: context, output: output)
    case .importLegacy(let copies, let dryRun):
        if dryRun { return runImportLegacy(copies: copies, dryRun: true, context: context, output: output) }
        return lockedWrite(context, output) { runImportLegacy(copies: copies, dryRun: false, context: context, output: output) }
    case .installShim(let binDir, let force, let dryRun):
        if dryRun { return runInstallShim(binDir: binDir, force: force, dryRun: true, context: context, output: output) }
        return lockedWrite(context, output) { runInstallShim(binDir: binDir, force: force, dryRun: false, context: context, output: output) }
    case .installCLI(let binDir, let force, let dryRun):
        if dryRun { return runInstallCLI(binDir: binDir, force: force, dryRun: true, context: context, output: output) }
        return lockedWrite(context, output) { runInstallCLI(binDir: binDir, force: force, dryRun: false, context: context, output: output) }
    case .rebuildLauncher(let id, let dryRun):
        if dryRun { return runRebuildLauncher(id: id, dryRun: true, context: context, output: output) }
        return lockedWrite(context, output) { runRebuildLauncher(id: id, dryRun: false, context: context, output: output) }
    case .doctor:
        return runDoctor(context: context, output: output)
    }
}

/// Runs a writing command holding the write lock shared with launchers and the app. A busy lock is a refusal
/// (exit 2, nothing changed); a lock that cannot be taken at all is an error (exit 1).
private func lockedWrite(_ context: RunnerContext, _ output: RunnerOutput, _ body: () -> Int32) -> Int32 {
    do {
        return try WriteLock.with(in: context.supportDir, body)
    } catch let error as WriteLockError {
        output.err("refused: \(error.localizedDescription)")
        if case .busy = error { return 2 }
        return 1
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
}

/// `<supportDir>/config.json`, or the legacy `copies.json` (in memory only) when there is no config.
/// `~` in data folders is expanded with the context's home.
public func loadAccounts(_ context: RunnerContext) throws -> [AccountCopy] {
    var config: AppConfig
    if FileManager.default.fileExists(atPath: context.configURL.path) {
        config = try loadConfig(at: context.configURL)
    } else if let legacy = context.legacyCopies, FileManager.default.fileExists(atPath: legacy.path) {
        config = try importLegacyCopies(from: legacy, home: context.home)
    } else {
        throw RunnerError.noConfig(context.configURL.path)
    }
    for index in config.accounts.indices {
        config.accounts[index].dataDir = Paths.expandTilde(config.accounts[index].dataDir, home: context.home)
    }
    return config.accounts
}

private enum RunnerError: Error, LocalizedError {
    case noConfig(String)
    case unknownAccount(String)
    case noCLIFolder(String)
    case noDefaultAccount

    var errorDescription: String? {
        switch self {
        case .noCLIFolder(let name): return "\(name) has no CLI folder (cliConfigDir is not set)"
        case .noDefaultAccount: return "no default account is configured"
        case .noConfig(let path): return "no accounts configured: \(path) does not exist"
        case .unknownAccount(let name): return "unknown account: \(name)"
        }
    }
}

/// The account whose id (or, failing that, label) equals `name`, ignoring case.
func findAccount(_ name: String, in accounts: [AccountCopy]) throws -> AccountCopy {
    let wanted = name.lowercased()
    if let byId = accounts.first(where: { $0.id.lowercased() == wanted }) { return byId }
    if let byLabel = accounts.first(where: { $0.label.lowercased() == wanted }) { return byLabel }
    throw RunnerError.unknownAccount(name)
}

private func runList(context: RunnerContext, output: RunnerOutput) -> Int32 {
    do {
        let accounts = try loadAccounts(context)
        let running = RunningCopies(lister: context.lister)
        for copy in accounts {
            let report = checkCompatibility(copy: copy, claudeAppPlist: context.claudeAppPlist)
            output.out(
                "\(copy.id)  \(copy.label)  data=\(copy.dataDir)  running=\(running.isRunning(copy) ? "yes" : "no")"
                    + "  signedIn=\(report.hasIdentity ? "yes" : "no")"
            )
        }
        return 0
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
}

private func runGuard(target: String?, context: RunnerContext, output: RunnerOutput) -> Int32 {
    do {
        let accounts = try loadAccounts(context)
        let selected = try target.map { [try findAccount($0, in: accounts)] } ?? accounts
        var refused = false
        for copy in selected {
            let report = checkCompatibility(copy: copy, claudeAppPlist: context.claudeAppPlist)
            let version = report.claudeVersion.map { "Claude \($0)" } ?? "Claude version unknown"
            let state: String
            if !report.hasIdentity {
                state = "not signed in yet"
            } else {
                state = "\(report.sessionCount) session records, layout \(report.layoutOK ? "ok" : "not usable")"
            }
            output.out("\(copy.label): \(report.ok ? "ok" : "needs attention") (\(version), \(state))")
            for problem in report.problems { output.out("  problem: \(problem)") }
            for warning in report.warnings { output.out("  warning: \(warning)") }
            if !report.sessionsOK { refused = true }
        }
        return refused ? 2 : 0
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
}

/// The copies `undo` guards against running. With a `config.json` (or the testing legacy file): its accounts.
/// Without one (for example after `import-legacy` itself was undone) one guard set, whichever file exists:
/// the accounts of the old scripts' `copies.json` (or, without that file, the default copy's data folder), UNION the
/// data folder of every running copy, PLUS the whole `<home>/Library/Application Support` folder as a copy that counts
/// as running when the process list cannot be read (the lister fails closed), so any manifest path under it is refused.
func accountsForUndo(_ context: RunnerContext) throws -> [AccountCopy] {
    if pathItem(context.configURL) != .none || context.legacyCopies.map({ pathItem($0) != .none }) == true {
        return try loadAccounts(context)
    }
    let support = context.home.appendingPathComponent("Library/Application Support", isDirectory: true)
    var copies: [AccountCopy]
    let legacy = defaultLegacyCopiesURL(home: context.home)
    if pathItem(legacy) != .none {
        copies = try importLegacyCopies(from: legacy, home: context.home).accounts
    } else {
        copies = [AccountCopy(
            id: "default", label: "Claude", badge: "", isDefault: true,
            dataDir: support.appendingPathComponent("Claude", isDirectory: true).path
        )]
    }
    do {
        for (index, dir) in try RunningCopies(lister: context.lister).runningDataDirs().enumerated() {
            copies.append(AccountCopy(id: "running-\(index)", label: dir, badge: "", isDefault: false, dataDir: dir))
        }
    } catch {
        copies.append(AccountCopy(id: "unknown", label: "an unknown Claude copy", badge: "", isDefault: false, dataDir: support.path))
    }
    return copies
}

private func runUndo(stamp: String, context: RunnerContext, output: RunnerOutput) -> Int32 {
    do {
        let accounts = try accountsForUndo(context)
        let report = try undo(
            stamp: stamp,
            root: context.backupsRoot,
            running: RunningCopies(lister: context.lister),
            copies: accounts,
            remover: context.remover
        )
        output.out(
            "undo \(stamp): removed \(report.removed), restored \(report.restored), "
                + "skipped \(report.skipped), failed \(report.failed)"
        )
        for note in report.notes { output.out("  \(note)") }
        if let safety = report.safetyStamp {
            output.out("  what this undo replaced is saved in backup \(safety); to put it back: claude-accounts undo \(safety)")
        }
        return report.failed > 0 ? 1 : 0
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
}

// MARK: - Ensure CLI

/// `ensure-cli <id>`: links the main folder's skills into the copy's CLI folder and prunes dead links.
/// Safe to repeat, and needs no check for a running CLI (it only adds and removes links, never content).
/// With `--quiet` (what the shell alias passes) the counts line is printed only when something changed,
/// and the kept notes are left out.
private func runEnsureCLI(id: String, quiet: Bool, context: RunnerContext, output: RunnerOutput) -> Int32 {
    do {
        let accounts = try loadAccounts(context)
        let copy = try findAccount(id, in: accounts)
        guard let dir = copy.cliConfigDir, !dir.isEmpty else { throw RunnerError.noCLIFolder(copy.id) }
        guard let main = accounts.first(where: \.isDefault) else { throw RunnerError.noDefaultAccount }
        // The person chose not to share skills with this account, so none are linked back.
        if copy.keepsOwnSkills == true { return 0 }
        let result = repairSkillLinks(copy: copy, main: main)
        if !quiet || result.linked > 0 || result.pruned > 0 {
            output.out("linked \(result.linked), pruned \(result.pruned), kept \(result.kept.count)")
        }
        if !quiet {
            for note in result.kept { output.out("  \(note)") }
        }
        return 0
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
}

// MARK: - Sync

/// Creates the run's `BackupSession` the first time something is about to be written, so a run that writes
/// nothing leaves no backup folder behind. A session that was created but ended up recording nothing
/// (for example every item was skipped at apply time) stays as an empty, harmless, undoable folder; this
/// tool does not delete folders.
private final class LazyBackup {
    private let root: URL
    private(set) var session: BackupSession?

    init(root: URL) { self.root = root }

    func get() throws -> BackupSession {
        if let session { return session }
        let created = try BackupSession(root: root, label: nil)
        session = created
        return created
    }
}

private func sessionsNote(_ report: GuardReport) -> String {
    report.problems.filter { !$0.contains("claude_desktop_config") }.joined(separator: "; ")
}

private func layoutNote(_ report: GuardReport) -> String {
    report.problems.filter { $0.contains("claude_desktop_config") }.joined(separator: "; ")
}

/// Whether the sidebar layout is synced from `source` to `destination` in this run.
///
/// - When the destination has a `layoutFrom` naming the source (label or id, case-insensitive): when `--layout`
///   is given or the destination has `layoutAuto`.
/// - When the destination has no `layoutFrom`: only with `--layout` and `--target <destination>`, so every other
///   account is a source.
/// - A destination whose `layoutFrom` names another account never gets layout from this source.
private func layoutDirection(from source: AccountCopy, to destination: AccountCopy, options: SyncOptions, target: AccountCopy?) -> Bool {
    if let from = destination.layoutFrom, !from.isEmpty {
        let wanted = from.lowercased()
        guard wanted == source.label.lowercased() || wanted == source.id.lowercased() else { return false }
        return options.layout || destination.layoutAuto
    }
    return options.layout && target?.id == destination.id
}

private func runSync(_ options: SyncOptions, context: RunnerContext, output: RunnerOutput) -> Int32 {
    if !options.dryRun, windowReadOnly(supportDir: context.supportDir) {
        output.err("refused: Read only is on in Claudock, so nothing was brought in. Turn it off in Settings, Safety.")
        return 2
    }
    let accounts: [AccountCopy]
    do {
        accounts = try loadAccounts(context)
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
    let summary: SyncRunSummary
    do {
        summary = try performSync(options, accounts: accounts, context: context) { event in
            switch event.kind {
            case .message:
                if !options.quiet { output.out(event.text) }
            case .refusal:
                output.err("refused: \(event.text)")
            case .failure:
                output.err("error: \(event.text)")
            case .sessions, .layout:
                break
            }
        }
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
    if !options.dryRun && !options.quiet {
        if let stamp = summary.backupStamp {
            output.out("done: \(summary.written) written, \(summary.failed) failed. Undo with: claude-accounts undo \(stamp)")
        } else {
            output.out("done: \(summary.written) written, \(summary.failed) failed.")
        }
    }
    if summary.errored || summary.failed > 0 { return 1 }
    return summary.refused ? 2 : 0
}

/// One thing a sync run reports, in order. `message`, `refusal` and `failure` carry the line the command
/// prints; `sessions` and `layout` carry the plan of one source and destination pair for a window to show
/// (their `text` is empty).
public struct SyncEvent: Sendable {
    public enum Kind: Sendable {
        case message
        case refusal
        case failure
        /// The session plan of the pair. `destinationRunning` is true when a real run would skip the
        /// destination because it is running or its running state cannot be read.
        case sessions(adds: Int, refreshes: Int, destinationRunning: Bool)
        /// The layout plan of the pair, for a pair whose layout direction was chosen and is supported.
        case layout(LayoutPlan, destinationRunning: Bool)
    }

    public var kind: Kind
    public var text: String
    /// The pair the event is about; nil for an event about the whole run.
    public var source: AccountCopy?
    public var destination: AccountCopy?

    public init(kind: Kind, text: String, source: AccountCopy? = nil, destination: AccountCopy? = nil) {
        self.kind = kind
        self.text = text
        self.source = source
        self.destination = destination
    }
}

/// The outcome of `performSync`.
public struct SyncRunSummary: Equatable, Sendable {
    /// Records and layout configs written.
    public var written: Int
    /// Records that could not be written.
    public var failed: Int
    /// The stamp of the backup the run created, nil when it wrote nothing (always nil for a dry run).
    public var backupStamp: String?
    /// Something was refused (guard, not signed in when asked for by name, unusable layout).
    public var refused: Bool
    /// Something failed with an error.
    public var errored: Bool

    public init(written: Int = 0, failed: Int = 0, backupStamp: String? = nil, refused: Bool = false, errored: Bool = false) {
        self.written = written
        self.failed = failed
        self.backupStamp = backupStamp
        self.refused = refused
        self.errored = errored
    }
}

/// The `sync` command without printing: every source and destination pair of `accounts` (or only the
/// destination `options.target`), sessions always, layout only per `layoutDirection`, inside one lazily
/// created `BackupSession`. Events are reported in order through `onEvent`. A dry run never writes.
///
/// Throws only when `options.target` names no account.
public func performSync(
    _ options: SyncOptions,
    accounts: [AccountCopy],
    context: RunnerContext,
    onEvent: (SyncEvent) -> Void
) throws -> SyncRunSummary {
    let targetAccount = try options.target.map { try findAccount($0, in: accounts) }
    // A real run writes: one writer at a time across processes (throws `WriteLockError.busy`). A dry run reads only.
    let writeLock = options.dryRun ? nil : try WriteLock.acquire(in: context.supportDir)
    defer { writeLock?.release() }

    let running = RunningCopies(lister: context.lister)
    let lazyBackup = LazyBackup(root: context.backupsRoot)
    defer { try? lazyBackup.session?.finish() }

    var summary = SyncRunSummary()
    var notedUnsigned = Set<String>()
    var layoutDirectionChosen = false
    // When the process listing cannot be read, nothing can be written: no copy can be shown to be closed.
    let listingFailed = (try? context.lister.lines()) == nil

    func say(_ line: String, _ source: AccountCopy? = nil, _ destination: AccountCopy? = nil) {
        onEvent(SyncEvent(kind: .message, text: line, source: source, destination: destination))
    }
    func refuse(_ line: String, _ source: AccountCopy? = nil, _ destination: AccountCopy? = nil) {
        summary.refused = true
        onEvent(SyncEvent(kind: .refusal, text: line, source: source, destination: destination))
    }
    func fail(_ line: String, _ source: AccountCopy? = nil, _ destination: AccountCopy? = nil) {
        summary.errored = true
        onEvent(SyncEvent(kind: .failure, text: line, source: source, destination: destination))
    }

    // One snapshot of every copy at the start of the run decides what each pair may do.
    var reports: [String: GuardReport] = [:]
    for copy in accounts {
        reports[copy.id] = checkCompatibility(copy: copy, claudeAppPlist: context.claudeAppPlist)
    }

    for source in accounts {
        for destination in accounts where destination.id != source.id {
            if let targetAccount, destination.id != targetAccount.id { continue }
            guard let sourceReport = reports[source.id], let destinationReport = reports[destination.id] else { continue }
            let layoutWanted = layoutDirection(from: source, to: destination, options: options, target: targetAccount)
            if layoutWanted { layoutDirectionChosen = true }
            let pair = "\(source.label) -> \(destination.label)"

            // A copy that was never signed in is skipped, and only refused when it was asked for by name.
            if !sourceReport.hasIdentity || !destinationReport.hasIdentity {
                let unsigned = !sourceReport.hasIdentity ? source : destination
                if destination.id == targetAccount?.id && !destinationReport.hasIdentity {
                    if notedUnsigned.insert(unsigned.id).inserted {
                        refuse("\(unsigned.label) is not signed in yet, skipped", source, destination)
                    }
                } else if notedUnsigned.insert(unsigned.id).inserted {
                    say("\(unsigned.label) is not signed in yet, skipped", source, destination)
                }
                continue
            }
            guard sourceReport.sessionsOK else {
                refuse("\(pair): \(source.label) session records do not match the expected layout (\(sessionsNote(sourceReport)))", source, destination)
                continue
            }
            guard destinationReport.sessionsOK else {
                refuse("\(pair): \(destination.label) session records do not match the expected layout (\(sessionsNote(destinationReport)))", source, destination)
                continue
            }
            // A source with no records has nothing to offer.
            guard sourceReport.sessionCount > 0 else { continue }

            // Sessions.
            let plan = planSessionSync(from: source, to: destination, ctx: context.eligibility, running: running)
            onEvent(SyncEvent(
                kind: .sessions(adds: plan.adds.count, refreshes: plan.refreshes.count, destinationRunning: plan.skippedBecauseRunning),
                text: "", source: source, destination: destination
            ))
            let counts = "\(plan.adds.count) to add, \(plan.refreshes.count) to refresh"
            let hasWork = !plan.adds.isEmpty || !plan.refreshes.isEmpty
            if options.dryRun {
                let mark = listingFailed
                    ? " (cannot tell whether \(destination.label) is running, a real run would skip it)"
                    : " (running now, a real run would skip it)"
                say("\(pair): \(counts)" + (plan.skippedBecauseRunning ? mark : ""), source, destination)
            } else if plan.skippedBecauseRunning && hasWork {
                if listingFailed {
                    fail("\(pair): cannot tell whether \(destination.label) is running, skipped", source, destination)
                } else {
                    say("\(pair): skipped, \(destination.label) is running", source, destination)
                }
            } else {
                say("\(pair): \(counts)", source, destination)
                if hasWork {
                    do {
                        let result = try applySessionSync(
                            plan, from: source, to: destination, ctx: context.eligibility,
                            backup: try lazyBackup.get(), running: running
                        )
                        summary.written += result.written
                        summary.failed += result.failed
                        for message in result.errors { fail("\(pair): \(message)", source, destination) }
                        for message in result.skipped { say("  skipped \(message)", source, destination) }
                    } catch {
                        fail("\(pair): \(error.localizedDescription)", source, destination)
                    }
                }
            }

            // Layout.
            guard layoutWanted else { continue }
            guard destinationReport.layoutOK else {
                refuse("\(pair) layout: \(destination.label) layout config is not usable (\(layoutNote(destinationReport)))", source, destination)
                continue
            }

            var mirrored = Set<String>()
            if let dir = plan.destinationDir ?? resolveSessionsDir(for: destination, home: context.home) {
                mirrored = Set(readRecords(in: dir).records.map(\.sessionId))
            }
            if options.dryRun { mirrored.formUnion(plan.adds.map(\.sessionId)) }

            do {
                let layoutPlan = try planLayoutSync(from: source, to: destination, mirroredSessionIds: mirrored)
                if let reason = layoutPlan.unsupported {
                    refuse("\(pair) layout: \(reason)", source, destination)
                    continue
                }
                let missing = layoutPlan.missingSections.isEmpty ? "none" : layoutPlan.missingSections.joined(separator: ", ")
                let line = "\(pair) layout: \(layoutPlan.assignmentsChanged) assignments changed, "
                    + "\(layoutPlan.pinsCopied) pins added, \(layoutPlan.projectsInOrder) projects in order, "
                    + "missing sections: \(missing)"
                let destinationRunning = running.isRunning(destination)
                onEvent(SyncEvent(
                    kind: .layout(layoutPlan, destinationRunning: destinationRunning),
                    text: "", source: source, destination: destination
                ))
                if options.dryRun {
                    let mark = listingFailed
                        ? " (cannot tell whether \(destination.label) is running, a real run would skip it)"
                        : " (running now, a real run would skip it)"
                    say(line + (destinationRunning ? mark : ""), source, destination)
                } else if destinationRunning && layoutPlan.hasChanges {
                    if listingFailed {
                        fail("\(pair) layout: cannot tell whether \(destination.label) is running, skipped", source, destination)
                    } else {
                        say("\(pair) layout: skipped, \(destination.label) is running", source, destination)
                    }
                    continue
                } else {
                    say(line, source, destination)
                }
                for conflict in layoutPlan.conflicts { say("  conflict: \(conflict)", source, destination) }
                if !options.dryRun && layoutPlan.hasChanges {
                    try applyLayoutSync(
                        from: source, to: destination, mirroredSessionIds: mirrored,
                        backup: try lazyBackup.get(), running: running
                    )
                    summary.written += 1
                }
            } catch let error as LayoutSyncError {
                refuse("\(pair) layout: \(error.localizedDescription)", source, destination)
            } catch {
                fail("\(pair) layout: \(error.localizedDescription)", source, destination)
            }
        }
    }

    if options.layout && !layoutDirectionChosen {
        say("layout: no direction chosen, set layoutFrom or pass --target")
    }
    summary.backupStamp = lazyBackup.session?.stamp
    return summary
}

// MARK: - Snapshot and restore

private func fileCount(_ count: Int) -> String {
    "\(count) file\(count == 1 ? "" : "s")"
}

private func folderURL(_ path: String, context: RunnerContext) -> URL {
    URL(fileURLWithPath: Paths.expandTilde(path, home: context.home), isDirectory: true)
}

/// `snapshot --to <dir>`: saves the small hand-built state into a new dated folder under `<dir>`.
private func runSnapshot(to folder: String, context: RunnerContext, output: RunnerOutput) -> Int32 {
    do {
        let accounts = try loadAccounts(context)
        let manifest = try createSnapshot(
            accounts: accounts, to: folderURL(folder, context: context),
            supportDir: context.supportDir, home: context.home
        )
        output.out("snapshot: \(manifest.folder?.path ?? manifest.stamp)")
        output.out("\(fileCount(manifest.items.count)), \(manifest.totalBytes) bytes")
        for line in manifest.skipped { output.out("  skipped \(line)") }
        return 0
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
}

/// `snapshots --in <dir>`: one line per snapshot, newest first.
private func runSnapshots(in folder: String, context: RunnerContext, output: RunnerOutput) -> Int32 {
    let directory = folderURL(folder, context: context)
    let manifests = listSnapshots(in: directory)
    if manifests.isEmpty {
        output.out("no snapshots in \(directory.path)")
        return 0
    }
    for manifest in manifests {
        output.out("\(manifest.stamp)  \(fileCount(manifest.items.count))  \(manifest.totalBytes) bytes"
            + (manifest.skipped.isEmpty ? "" : "  \(manifest.skipped.count) skipped"))
    }
    return 0
}

/// `restore <snapshot-folder> [--dry-run]`: prints the plan; a real run writes it into closed copies under ONE
/// backup session (created only when something is written), so `undo <stamp>` reverts all of it.
/// Exit codes: 0 done, 1 error or a failed item, 2 some entries were blocked (or skipped at apply time).
private func runRestore(folder: String, dryRun: Bool, context: RunnerContext, output: RunnerOutput) -> Int32 {
    do {
        let accounts = try loadAccounts(context)
        let manifest = try loadSnapshot(at: folderURL(folder, context: context))
        let running = RunningCopies(lister: context.lister)
        let plan = planRestore(
            manifest, accounts: accounts, running: running, supportDir: context.supportDir, home: context.home
        )
        for change in plan.changes {
            switch change.action {
            case .add: output.out("add \(change.destination.path)")
            case .replace: output.out("replace \(change.destination.path)")
            case .blocked(let reason): output.out("blocked \(change.destination.path): \(reason)")
            case .unchanged: break
            }
        }
        output.out(
            "\(plan.adds.count) to add, \(plan.replaces.count) to replace, \(plan.unchanged.count) unchanged, "
                + "\(plan.blocked.count) blocked, \(plan.bytesToWrite) bytes to write"
        )
        if dryRun { return plan.hasBlockers ? 2 : 0 }
        guard !plan.pending.isEmpty else {
            output.out("done: 0 restored, 0 failed.")
            return plan.hasBlockers ? 2 : 0
        }

        let session = try BackupSession(root: context.backupsRoot, label: nil)
        defer { try? session.finish() }
        let result = try applyRestore(plan, backup: session, running: running)
        for line in result.errors { output.err("error: \(line)") }
        for line in result.notes where !line.hasPrefix("blocked ") { output.out("  \(line)") }
        // The undo hint only when something was written; a run that restored nothing has nothing to undo.
        output.out(
            "done: \(result.restored) restored, \(result.failed) failed."
                + (result.restored > 0 ? " Undo with: claude-accounts undo \(session.stamp)" : "")
        )
        if result.failed > 0 { return 1 }
        return plan.hasBlockers || result.restored < plan.pending.count ? 2 : 0
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
}

// MARK: - Backup

/// `backup --to <dir> [--transcripts <dir>] [--dry-run] [--quiet]`
///
/// Writes a snapshot into `--to` (the same as `snapshot --to`). With `--transcripts` it then copies the default
/// account's transcripts (`<cliConfigDir, or <home>/.claude>/projects`) into `<transcripts dir>/projects`, only
/// the new and changed files, never deleting anything there. The transcripts folder must already exist.
/// `--dry-run` writes nothing (no snapshot, no copies) and prints what a real run would do. Unless `--quiet`,
/// a progress line is printed at most once per second during a copy.
///
/// Interrupting (Ctrl-C, SIGINT; the executable turns it into `context.isCancelled`) stops after the file
/// being copied is cleaned up: it removes that file's partial copy, prints what was done and exits 1. The
/// files already copied stay, and running the command again continues from there.
///
/// A second Ctrl-C ends the process at once with exit 130; the file being copied then leaves one partial file
/// that the next run removes.
///
/// Exit codes: 0 done (or nothing to do); 2 the transcripts destination was refused, before or during the run
/// (missing, not writable, inside the source or the source inside it, not enough space, or another backup
/// holds its lock); 1 any other error: a snapshot problem, a missing transcripts folder, a failed file, an
/// unreadable folder found by the scan, or an interrupted run. When snapshot and transcripts differ, the higher code wins.
private func runBackup(
    to folder: String, transcripts: String?, dryRun: Bool, quiet: Bool, context: RunnerContext, output: RunnerOutput
) -> Int32 {
    var status: Int32 = 0
    if dryRun {
        do {
            let accounts = try loadAccounts(context)
            let collection = collectSnapshotItems(
                for: accounts, supportDir: context.supportDir, home: context.home, maxFileBytes: snapshotMaxFileBytes
            )
            output.out("dry run: snapshot would hold \(fileCount(collection.items.count))")
            for line in collection.skipped { output.out("  would skip \(line)") }
        } catch {
            output.err("error: \(error.localizedDescription)")
            status = 1
        }
    } else {
        status = runSnapshot(to: folder, context: context, output: output)
    }
    if let transcripts {
        let code = runTranscripts(to: transcripts, dryRun: dryRun, quiet: quiet, context: context, output: output)
        status = max(status, code)
    }
    if dryRun { output.out("dry run: nothing written") }
    return status
}

private func runTranscripts(to folder: String, dryRun: Bool, quiet: Bool, context: RunnerContext, output: RunnerOutput) -> Int32 {
    do {
        let accounts = try loadAccounts(context)
        guard accounts.contains(where: \.isDefault) else { throw RunnerError.noDefaultAccount }
        let plan = try planHistoryBackup(accounts: accounts, destination: folderURL(folder, context: context), home: context.home)
        for warning in plan.warnings { output.err("warning: \(warning)") }
        for folder in plan.missing {
            output.out("transcripts: \(folder.accountIds.joined(separator: ", ")) has no conversation history yet")
        }
        let links = (plan.skippedLinks > 0 ? ", \(plan.skippedLinks) links skipped" : "")
            + (plan.skippedPartials > 0 ? ", \(plan.skippedPartials) partial files skipped" : "")
        if plan.isEmpty {
            output.out("transcripts: nothing to copy, \(plan.unchangedCount) unchanged\(links)")
            return plan.warnings.isEmpty ? 0 : 1
        }
        output.out(
            "transcripts: \(plan.newCount) new, \(plan.changedCount) changed, \(plan.unchangedCount) unchanged, "
                + "\(plan.totalBytes) bytes to copy\(links)"
        )
        if dryRun { return plan.warnings.isEmpty ? 0 : 1 }

        var lastLine = ProcessInfo.processInfo.systemUptime
        let result = try runHistoryBackup(
            plan,
            progress: { done, total in
                let now = ProcessInfo.processInfo.systemUptime
                guard !quiet, now - lastLine >= 1 else { return }
                lastLine = now
                let percent = total > 0 ? Int(Double(done) / Double(total) * 100) : 100
                output.out("transcripts: \(done) of \(total) bytes (\(percent)%)")
            },
            isCancelled: context.isCancelled
        )
        output.out(
            "transcripts: copied \(result.copied), unchanged \(result.skippedUnchanged), failed \(result.failed), "
                + "\(result.bytesCopied) bytes"
        )
        for line in result.errors { output.err("error: \(line)") }
        if result.cancelled {
            output.err("cancelled: stopped early; run the same command again to continue")
            return 1
        }
        return result.failed > 0 || !plan.warnings.isEmpty ? 1 : 0
    } catch {
        output.err("error: \(error.localizedDescription)")
        // Destination refusals are 2; everything else (including a missing transcripts folder) is a plain error.
        switch error as? TranscriptError {
        case .destinationMissing, .destinationNotWritable, .destinationInsideSource, .sourceInsideDestination,
             .notEnoughSpace, .backupAlreadyRunning:
            return 2
        default:
            return 1
        }
    }
}
