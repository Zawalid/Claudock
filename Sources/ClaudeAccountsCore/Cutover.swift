import Foundation

// Moving from the old scripts to this tool, and finding the tool itself once it is installed.
//
// - `import-legacy`: `copies.json` to `config.json` (only when there is none yet), and the launchers of the extra
//   accounts rebuilt so they call this tool.
// - `install-cli`: `~/.local/bin/claude-accounts`, a link to the helper inside the app bundle. Aliases and
//   launchers name this link, so moving the app only needs the link updated, not every alias and launcher.
// - `install-shim`: `~/.local/bin/claude-sync`, a two-line script that runs `claude-accounts sync`.
// - `doctor`: read-only checks, including hand-written shell aliases the managed block would clash with.
//
// Nothing here deletes: replaced files are backed up into a `BackupSession` first (`claude-accounts undo <stamp>`
// puts them back), a replaced launcher goes through the context's remover (the Trash), and the old scripts are
// never touched.

public enum CutoverError: Error, Equatable, LocalizedError {
    case invalidEnginePath(String)
    case cannotWrite(path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .invalidEnginePath(let path):
            "the engine path must be absolute and on one line: \(path)"
        case .cannotWrite(let path, let reason):
            "cannot write \(path): \(reason)"
        }
    }
}

// MARK: - Finding the engine

/// Where the `claude-accounts` tool lives.
public enum EngineLocation {
    public static let toolName = "claude-accounts"

    /// `<home>/.local/bin`, where `install-cli` puts its link by default.
    public static func defaultBinDir(home: URL) -> URL {
        home.appendingPathComponent(".local/bin", isDirectory: true)
    }

    /// `<binDir>/claude-accounts`, the stable path aliases and launchers name.
    public static func link(in binDir: URL) -> URL {
        binDir.appendingPathComponent(toolName)
    }

    /// `<app>/Contents/Helpers/claude-accounts`.
    public static func helper(inAppBundle app: URL) -> URL {
        app.appendingPathComponent("Contents/Helpers/\(toolName)")
    }
}

private func isExecutable(_ url: URL) -> Bool {
    FileManager.default.isExecutableFile(atPath: url.path)
}

/// The `.app` folder holding `executable` at `Contents/<folder>/<name>`, or nil when it is not inside one.
public func enclosingAppBundle(of executable: URL) -> URL? {
    let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
    let app = contents.deletingLastPathComponent()
    guard contents.lastPathComponent == "Contents", app.pathExtension == "app" else { return nil }
    return app
}

/// The launcher template that ships with the tool at `executable`: `Contents/Resources/ClaudeLauncher` in the app
/// bundle (the tool sits in `Contents/Helpers`), or `ClaudeLauncher` in the same folder (a build folder).
public func findLauncherTemplate(nextTo executable: URL) -> URL? {
    let folder = executable.deletingLastPathComponent()
    let candidates = [
        folder.deletingLastPathComponent().appendingPathComponent("Resources/ClaudeLauncher"),
        folder.appendingPathComponent("ClaudeLauncher"),
    ]
    return candidates.first(where: isExecutable)
}

/// The engine to RUN, first match wins:
/// 1. `configured` (the `enginePath` in `config.json`, `~` expanded), only when it exists and is executable;
/// 2. the helper inside the running app bundle, `<appBundle>/Contents/Helpers/claude-accounts`;
/// 3. the stable link, `<binDir>/claude-accounts` (default `<home>/.local/bin`).
/// Nil when none is there.
public func resolveEngineURL(configured: String?, appBundle: URL?, home: URL, binDir: URL? = nil) -> URL? {
    var candidates: [URL] = []
    if let configured, !configured.isEmpty {
        candidates.append(URL(fileURLWithPath: Paths.expandTilde(configured, home: home)))
    }
    if let appBundle { candidates.append(EngineLocation.helper(inAppBundle: appBundle)) }
    candidates.append(EngineLocation.link(in: binDir ?? EngineLocation.defaultBinDir(home: home)))
    return candidates.first(where: isExecutable)
}

/// The engine path to WRITE into aliases, launchers and the shim: the stable link `<binDir>/claude-accounts` when it
/// works (its own path, not where it points, so a moved app only needs the link updated), else the helper inside
/// `appBundle`. Nil when neither is there.
public func engineReferenceURL(appBundle: URL?, home: URL, binDir: URL? = nil) -> URL? {
    let link = EngineLocation.link(in: binDir ?? EngineLocation.defaultBinDir(home: home))
    if isExecutable(link) { return link }
    if let appBundle {
        let helper = EngineLocation.helper(inAppBundle: appBundle)
        if isExecutable(helper) { return helper }
    }
    return nil
}

/// `configured` with `~` expanded when it names an executable file, else nil. Used where a stale `enginePath` in
/// `config.json` (the app moved) must not be written into new aliases.
public func usableEnginePath(configured: String?, home: URL) -> String? {
    guard let configured, !configured.isEmpty else { return nil }
    let path = Paths.expandTilde(configured, home: home)
    return FileManager.default.isExecutableFile(atPath: path) ? path : nil
}

/// The engine path the cutover commands write: the stable link in `binDir` when it works, else the helper of the
/// app bundle this tool runs from. Nil otherwise: a build-folder path (`.build/release/claude-accounts`) is never
/// written into config, launchers or the shim, because it breaks as soon as that folder is cleaned.
func cliEngineReference(_ context: RunnerContext, binDir: URL) -> URL? {
    engineReferenceURL(appBundle: context.ownExecutable.flatMap(enclosingAppBundle(of:)), home: context.home, binDir: binDir)
}

/// The refusal printed (for a real run and a dry run alike) when `cliEngineReference` finds nothing stable.
func noStableEngineMessage(binDir: URL) -> String {
    "refused: no stable claude-accounts to point at: \(EngineLocation.link(in: binDir).path) does not exist and this "
        + "tool is not running from inside Claudock.app; run install-cli from the app bundle first "
        + "(\"/Applications/Claudock.app/Contents/Helpers/claude-accounts\" install-cli). Nothing was written."
}

// MARK: - Small file helpers

/// What is at a path, without following a final symbolic link.
enum PathItem: Equatable {
    case none
    case link(String)
    case folder
    case file
}

func pathItem(_ url: URL) -> PathItem {
    let fm = FileManager.default
    if let destination = try? fm.destinationOfSymbolicLink(atPath: url.path) { return .link(destination) }
    var isDirectory: ObjCBool = false
    guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return .none }
    return isDirectory.boolValue ? .folder : .file
}

private func describe(_ item: PathItem) -> String {
    switch item {
    case .none: "nothing"
    case .link(let destination): "a link to \(destination)"
    case .folder: "a folder"
    case .file: "a file"
    }
}

/// Writes a new item next to `target` with `make`, then renames it over `target` in one step (a link at `target`
/// is replaced itself, never written through). The temp item is ours and is removed on failure.
private func replaceAtomically(_ target: URL, make: (URL) throws -> Void) throws {
    let fm = FileManager.default
    let temp = target.deletingLastPathComponent()
        .appendingPathComponent(".\(target.lastPathComponent).new-\(UUID().uuidString)")
    do {
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try make(temp)
        guard rename(temp.path, target.path) == 0 else {
            throw CutoverError.cannotWrite(path: target.path, reason: String(cString: strerror(errno)))
        }
    } catch {
        if pathItem(temp) != .none { try? fm.removeItem(at: temp) }
        throw error
    }
}

private func folderArgument(_ value: String?, default fallback: URL, home: URL) -> URL {
    guard let value else { return fallback }
    return URL(fileURLWithPath: Paths.expandTilde(value, home: home), isDirectory: true)
}

// MARK: - import-legacy

/// `~/Personal/Projects/ClaudeAccounts/copies.json`, where the old scripts keep their list.
public func defaultLegacyCopiesURL(home: URL) -> URL {
    home.appendingPathComponent("Personal/Projects/ClaudeAccounts/copies.json")
}

/// `import-legacy [--copies <file>] [--dry-run]`
///
/// With a `config.json` that already has an `enginePath` it says so and changes nothing (exit 0). A `config.json`
/// WITHOUT one (written by an older app's first run) is finished instead: same checks, the launchers of its extra
/// accounts are rebuilt, then the config is backed up and rewritten with the engine path. Otherwise it reads `copies.json`
/// (`--copies`, else `CLAUDE_ACCOUNTS_LEGACY_COPIES`, else the old scripts' folder), sets `enginePath` (see
/// `cliEngineReference`), rebuilds the launcher of every extra account in the launcher folder (an old launcher
/// goes through the remover, the Trash), and writes `config.json` LAST, so a failed launcher leaves no config and
/// the command can simply be run again. Refuses (exit 2, nothing written) while an extra account's copy runs or
/// the process list cannot be read. Everything created is recorded in one backup session.
public func runImportLegacy(copies: String?, dryRun: Bool, context: RunnerContext, output: RunnerOutput) -> Int32 {
    let fm = FileManager.default
    var config: AppConfig
    // The config as read, when this run finishes one written without an engine path (an older app's first run).
    var existing: AppConfig?
    if pathItem(context.configURL) != .none {
        let current: AppConfig
        do {
            current = try loadConfig(at: context.configURL)
        } catch {
            output.err("error: cannot read \(context.configURL.path): \(error.localizedDescription)")
            return 1
        }
        if let path = current.enginePath, !path.isEmpty {
            output.out("already imported: \(context.configURL.path) exists, nothing changed")
            return 0
        }
        config = current
        existing = current
    } else {
        let copiesURL = copies.map { URL(fileURLWithPath: Paths.expandTilde($0, home: context.home)) }
            ?? context.legacyCopies ?? defaultLegacyCopiesURL(home: context.home)
        do {
            config = try importLegacyCopies(from: copiesURL, home: context.home)
        } catch {
            output.err("error: cannot read \(copiesURL.path): \(error.localizedDescription)")
            return 1
        }
        output.out("\(dryRun ? "would create" : "creating") \(context.configURL.path) from \(copiesURL.path)")
    }
    guard let engine = cliEngineReference(context, binDir: context.binDir) else {
        output.err(noStableEngineMessage(binDir: context.binDir))
        return 2
    }
    config.enginePath = engine.path

    if existing != nil {
        output.out("\(dryRun ? "would finish" : "finishing") the import: \(context.configURL.path) has no engine path; "
            + "it gets one and the launchers are rebuilt")
    }
    for account in config.accounts {
        let command = aliasName(for: account).map { "  command=\($0) (\(account.cliConfigDir ?? ""))" } ?? ""
        output.out("  \(account.id)  \(account.label)\(account.isDefault ? " (default)" : "")  data=\(account.dataDir)\(command)")
    }
    output.out("  enginePath=\(engine.path)")

    // Plan the launchers and check, before anything is written, that each can be built now.
    let running = RunningCopies(lister: context.lister)
    // Data folders expanded with this run's home for the running checks; the config keeps what it had.
    let extras = config.accounts.filter { !$0.isDefault }.map { account -> AccountCopy in
        var expanded = account
        expanded.dataDir = Paths.expandTilde(account.dataDir, home: context.home)
        return expanded
    }
    var refused = false
    var targets: [(account: AccountCopy, bundle: URL, existed: Bool)] = []
    for account in extras {
        let bundle: URL
        do {
            bundle = context.launcherDir.appendingPathComponent(try LauncherNaming.bundleName(label: account.label), isDirectory: true)
        } catch {
            output.err("error: \(account.label): \(error.localizedDescription)")
            return 1
        }
        let existed = pathItem(bundle) != .none
        let action = existed ? "rebuild" : "build"
        output.out((dryRun ? "would \(action) " : "will \(action) ") + bundle.path
            + (existed ? " (the old launcher goes to the Trash)" : "") + ", engine \(engine.path)")
        if running.isRunning(account) {
            output.err("refused: \(account.label) is running, or the list of running processes cannot be read; "
                + "quit that copy and run import-legacy again")
            refused = true
        }
        targets.append((account, bundle, existed))
    }
    let template = context.launcherTemplate
    if !extras.isEmpty {
        guard let template, isExecutable(template) else {
            output.err("error: the launcher template (ClaudeLauncher) was not found next to this tool")
            return 1
        }
        guard fm.fileExists(atPath: context.claudeApp.path) else {
            output.err("error: Claude is not installed at \(context.claudeApp.path)")
            return 1
        }
    }
    for line in aliasFindings(zshrc: context.home.appendingPathComponent(".zshrc"), accounts: config.accounts) {
        output.out(line)
    }
    if dryRun {
        output.out("dry run: nothing written")
        return refused ? 2 : 0
    }
    if refused { return 2 }

    let session: BackupSession
    do {
        session = try BackupSession(root: context.backupsRoot, label: "import-legacy")
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
    defer { try? session.finish() }

    for target in targets {
        // Checked again right before the build: the copy may have been opened since the plan.
        if running.isRunning(target.account) {
            output.err("refused: \(target.account.label) started running; config.json was not written, run import-legacy again once it is closed")
            return 2
        }
        guard let template else { return 1 }
        do {
            let built = try buildLauncher(
                for: target.account, templateBinary: template, engine: engine, claudeApp: context.claudeApp,
                into: context.launcherDir, remover: context.remover, onWarning: { output.err("warning: \($0)") }
            )
            if !target.existed { session.recordAdded(built) }
            output.out("built \(built.path)")
        } catch {
            output.err("error: \(target.account.label) launcher: \(error.localizedDescription); config.json was not written, "
                + "fix this and run import-legacy again")
            return 1
        }
    }

    if let existing {
        // Finishing: the config must still be the one planned against, and it is backed up before the rewrite.
        guard (try? loadConfig(at: context.configURL)) == existing else {
            output.err("refused: \(context.configURL.path) changed while importing, it was left as it is")
            return 2
        }
        do {
            try session.backupAndRecordRefresh(context.configURL)
            try saveConfig(config, to: context.configURL)
        } catch {
            output.err("error: cannot update \(context.configURL.path): \(error.localizedDescription)")
            return 1
        }
    } else {
        guard pathItem(context.configURL) == .none else {
            output.err("refused: \(context.configURL.path) appeared while importing, it was left as it is")
            return 2
        }
        do {
            try saveConfig(config, to: context.configURL)
            session.recordAdded(context.configURL)
        } catch {
            output.err("error: cannot write \(context.configURL.path): \(error.localizedDescription)")
            return 1
        }
    }
    output.out("done: config.json \(existing == nil ? "created" : "updated"), \(targets.count) launcher\(targets.count == 1 ? "" : "s") built. "
        + "Undo with: claude-accounts undo \(session.stamp)")
    if targets.contains(where: \.existed) {
        output.out("  undo does not bring a replaced launcher back; it is in the Trash")
    }
    return 0
}

// MARK: - rebuild-launcher

/// `rebuild-launcher <id> [--dry-run]`: rebuilds `Claude – <Label>.app` of an extra account in the launcher folder,
/// for a launcher `doctor` or the app reports as incomplete or missing. Same rules as `import-legacy`: the engine
/// written is the config's `enginePath` when it still works, else the stable one (`cliEngineReference`); refused
/// (exit 2, nothing written) while the copy runs or the process list cannot be read, checked again right before the
/// build; an old bundle goes through the remover (the Trash). The default copy has no launcher (exit 1).
public func runRebuildLauncher(id: String, dryRun: Bool, context: RunnerContext, output: RunnerOutput) -> Int32 {
    let account: AccountCopy
    let config: AppConfig
    do {
        config = try loadConfig(at: context.configURL)
        let accounts = try loadAccounts(context)
        account = try findAccount(id, in: accounts)
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
    guard !account.isDefault else {
        output.err("error: \(account.label) is the default copy; it is opened like any app and has no launcher")
        return 1
    }
    let engine = usableEnginePath(configured: config.enginePath, home: context.home).map { URL(fileURLWithPath: $0) }
        ?? cliEngineReference(context, binDir: context.binDir)
    guard let engine else {
        output.err(noStableEngineMessage(binDir: context.binDir))
        return 2
    }
    let bundle: URL
    do {
        bundle = context.launcherDir.appendingPathComponent(try LauncherNaming.bundleName(label: account.label), isDirectory: true)
    } catch {
        output.err("error: \(account.label): \(error.localizedDescription)")
        return 1
    }
    let existed = pathItem(bundle) != .none
    let action = existed ? "rebuild" : "build"
    output.out((dryRun ? "would \(action) " : "will \(action) ") + bundle.path
        + (existed ? " (the old launcher goes to the Trash)" : "") + ", engine \(engine.path)")
    let running = RunningCopies(lister: context.lister)
    if running.isRunning(account) {
        output.err("refused: \(account.label) is running, or the list of running processes cannot be read; quit it and try again")
        return 2
    }
    guard let template = context.launcherTemplate, isExecutable(template) else {
        output.err("error: the launcher template (ClaudeLauncher) was not found next to this tool")
        return 1
    }
    guard FileManager.default.fileExists(atPath: context.claudeApp.path) else {
        output.err("error: Claude is not installed at \(context.claudeApp.path)")
        return 1
    }
    if dryRun {
        output.out("dry run: nothing written")
        return 0
    }
    // Checked again right before the build: the copy may have been opened since.
    if running.isRunning(account) {
        output.err("refused: \(account.label) started running; nothing was changed")
        return 2
    }
    do {
        let built = try buildLauncher(
            for: account, templateBinary: template, engine: engine, claudeApp: context.claudeApp,
            into: context.launcherDir, remover: context.remover, onWarning: { output.err("warning: \($0)") }
        )
        output.out("built \(built.path)" + (existed ? "; the old launcher is in the Trash" : ""))
        return 0
    } catch {
        output.err("error: \(account.label) launcher: \(error.localizedDescription)")
        return 1
    }
}

// MARK: - install-shim

/// The `claude-sync` shim: runs `<engine> sync` with every argument passed on unchanged.
/// Throws when `engine` is not absolute or holds a control character (it could not be one shell word on one line).
public func shimScript(engine: String) throws -> String {
    guard engine.hasPrefix("/"), !engine.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
        throw CutoverError.invalidEnginePath(engine)
    }
    let quoted = "'" + engine.replacingOccurrences(of: "'", with: "'\\''") + "'"
    return "#!/bin/sh\n"
        + "# Written by `claude-accounts install-shim`: the old claude-sync command now runs the new engine.\n"
        + "exec \(quoted) sync \"$@\"\n"
}

/// `install-shim [--bin-dir <dir>] [--force] [--dry-run]`
///
/// Writes `<dir>/claude-sync` (default `~/.local/bin`). An identical shim is left alone. Anything else there is
/// refused (exit 2) unless `--force`; then it is first copied as it is (a link stays a link) into
/// `<support>/legacy/claude-sync-<stamp>` and into a backup session, and the shim replaces it in one rename, so a
/// link is replaced itself and the file it pointed at is never touched. A folder is never replaced.
func runInstallShim(binDir: String?, force: Bool, dryRun: Bool, context: RunnerContext, output: RunnerOutput) -> Int32 {
    let dir = folderArgument(binDir, default: context.binDir, home: context.home)
    let target = dir.appendingPathComponent("claude-sync")
    guard let engine = cliEngineReference(context, binDir: dir) else {
        output.err(noStableEngineMessage(binDir: dir))
        return 2
    }
    let script: String
    do {
        script = try shimScript(engine: engine.path)
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
    let existing = pathItem(target)
    if existing == .file, let data = FileManager.default.contents(atPath: target.path), data == Data(script.utf8) {
        output.out("already installed: \(target.path) runs \(engine.path) sync")
        return 0
    }
    if existing == .folder {
        output.err("refused: \(target.path) is a folder, it is never replaced")
        return 2
    }
    let legacyFolder = context.supportDir.appendingPathComponent("legacy", isDirectory: true)
    if existing != .none && !force {
        output.err("refused: \(target.path) is \(describe(existing)), not this shim; run install-shim --force to replace it "
            + "(it is copied to \(legacyFolder.path) first)")
        return 2
    }
    if dryRun {
        if existing == .none {
            output.out("would create \(target.path)")
        } else {
            output.out("would replace \(target.path) (\(describe(existing))), copying it to \(legacyFolder.path) first")
        }
        output.out("  it would run: \(engine.path) sync <arguments>")
        output.out("dry run: nothing written")
        return 0
    }

    let session: BackupSession
    do {
        session = try BackupSession(root: context.backupsRoot, label: "install-shim")
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
    defer { try? session.finish() }
    do {
        if existing != .none {
            try FileManager.default.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
            let saved = legacyFolder.appendingPathComponent("claude-sync-\(session.stamp)")
            try FileManager.default.copyItem(at: target, to: saved)
            try session.backupAndRecordRefresh(target)
            output.out("saved the old \(target.path) as \(saved.path)")
        }
        try replaceAtomically(target) { temp in
            try Data(script.utf8).write(to: temp)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temp.path)
        }
        if existing == .none { session.recordAdded(target) }
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
    output.out("installed \(target.path): runs \(engine.path) sync. Undo with: claude-accounts undo \(session.stamp)")
    return 0
}

// MARK: - install-cli

/// `install-cli [--bin-dir <dir>] [--force] [--dry-run]`
///
/// Makes `<dir>/claude-accounts` (default `~/.local/bin`) a link to this tool (the helper inside the app bundle).
/// A link that already points here is left alone; a link to `.../Contents/Helpers/claude-accounts` of another app
/// bundle (the app moved) is updated. A regular file or a link to anything else (even one named claude-accounts) is
/// refused (exit 2) unless `--force`; a folder always is.
/// What is replaced is backed up into a backup session first, and the new link goes in with one rename.
func runInstallCLI(binDir: String?, force: Bool, dryRun: Bool, context: RunnerContext, output: RunnerOutput) -> Int32 {
    guard let helper = context.ownExecutable, isExecutable(helper) else {
        output.err("error: cannot tell where this tool is, so there is nothing to link to")
        return 1
    }
    let dir = folderArgument(binDir, default: context.binDir, home: context.home)
    let link = EngineLocation.link(in: dir)
    let existing = pathItem(link)
    switch existing {
    case .link(let destination):
        if destination == helper.path || link.resolvingSymlinksInPath().path == helper.resolvingSymlinksInPath().path {
            output.out("already installed: \(link.path) -> \(helper.path)")
            return 0
        }
        // Without --force only a link to another app bundle's helper (the app moved) is replaced.
        let isBundleHelper = destination.hasSuffix("/Contents/Helpers/\(EngineLocation.toolName)")
        if !isBundleHelper && !force {
            output.err("refused: \(link.path) is \(describe(existing)), not the claude-accounts helper of an app bundle; "
                + "run install-cli --force to replace it (it is backed up first)")
            return 2
        }
    case .file:
        if !force {
            output.err("refused: \(link.path) is a file, not a link; run install-cli --force to replace it (it is backed up first)")
            return 2
        }
    case .folder:
        output.err("refused: \(link.path) is a folder, it is never replaced")
        return 2
    case .none:
        break
    }
    if dryRun {
        output.out(existing == .none
            ? "would create \(link.path) -> \(helper.path)"
            : "would replace \(link.path) (\(describe(existing))) with a link to \(helper.path)")
        output.out("dry run: nothing written")
        return 0
    }

    let session: BackupSession
    do {
        session = try BackupSession(root: context.backupsRoot, label: "install-cli")
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
    defer { try? session.finish() }
    do {
        if existing != .none { try session.backupAndRecordRefresh(link) }
        try replaceAtomically(link) { temp in
            try FileManager.default.createSymbolicLink(atPath: temp.path, withDestinationPath: helper.path)
        }
        if existing == .none { session.recordAdded(link) }
    } catch {
        output.err("error: \(error.localizedDescription)")
        return 1
    }
    output.out("installed \(link.path) -> \(helper.path). Undo with: claude-accounts undo \(session.stamp)")
    if !(ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains(Substring(dir.path)) {
        output.out("  note: \(dir.path) is not on this shell's PATH")
    }
    return 0
}

// MARK: - Hand-written aliases and doctor

/// An `alias claude<something>=...` line outside the managed block.
public struct HandWrittenAlias: Equatable, Sendable {
    /// 1-based line number.
    public var line: Int
    public var name: String
    public var text: String
}

private func shellLines(_ text: String) -> [String] {
    text.split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.hasSuffix("\r") ? String($0.dropLast()) : String($0) }
}

/// The 1-based lines of the managed block's two markers, or nil when the file has no single well-formed block.
public func managedBlockRange(in text: String) -> ClosedRange<Int>? {
    let lines = shellLines(text)
    let starts = lines.indices.filter { lines[$0] == aliasBlockStartMarker }
    let ends = lines.indices.filter { lines[$0] == aliasBlockEndMarker }
    guard starts.count == 1, ends.count == 1, let start = starts.first, let end = ends.first, start < end else { return nil }
    return (start + 1)...(end + 1)
}

/// The name an `alias NAME=...` line defines, or nil for any other line.
private func aliasDefinedName(_ line: String) -> String? {
    var rest = Substring(line).drop { $0 == " " || $0 == "\t" }
    guard rest.hasPrefix("alias"), let next = rest.dropFirst(5).first, next == " " || next == "\t" else { return nil }
    rest = rest.dropFirst(5).drop { $0 == " " || $0 == "\t" }
    guard let equals = rest.firstIndex(of: "=") else { return nil }
    let name = String(rest[..<equals])
    return name.isEmpty ? nil : name
}

/// Lines outside the managed block that define an alias named `claude` followed by letters, digits, `_` or `-`
/// (`claude2`, `claude-work`; not `claude` itself). Read only.
public func findHandWrittenClaudeAliases(in text: String) -> [HandWrittenAlias] {
    let block = managedBlockRange(in: text)
    var found: [HandWrittenAlias] = []
    for (index, line) in shellLines(text).enumerated() {
        let number = index + 1
        if let block, block.contains(number) { continue }
        guard let name = aliasDefinedName(line), name.hasPrefix("claude"), name.count > "claude".count else { continue }
        let suffix = name.dropFirst("claude".count)
        guard suffix.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") })
        else { continue }
        found.append(HandWrittenAlias(line: number, name: name, text: line))
    }
    return found
}

/// What `doctor` (and `import-legacy`) say about hand-written `claude<N>` aliases in `zshrc`. Never edits the file.
func aliasFindings(zshrc: URL, accounts: [AccountCopy]) -> [String] {
    guard let data = FileManager.default.contents(atPath: zshrc.path) else { return [] }
    let text = String(decoding: data, as: UTF8.self)
    let block = managedBlockRange(in: text)
    var managed = Set(accounts.compactMap(aliasName(for:)))
    if let block {
        let lines = shellLines(text)
        for number in block { if let name = aliasDefinedName(lines[number - 1]) { managed.insert(name) } }
    }
    var result: [String] = []
    for alias in findHandWrittenClaudeAliases(in: text) {
        result.append("\(zshrc.path) line \(alias.line): \(alias.text)")
        if managed.contains(alias.name) {
            if let block {
                let order = block.lowerBound > alias.line
                    ? "the managed block comes later in the file, so this line is never used"
                    : "this line comes after the managed block, so it silently replaces the managed alias"
                result.append("  delete this line by hand: the claude-accounts block also defines \(alias.name), "
                    + "and in zsh the later definition wins (\(order))")
            } else {
                // No block in the file yet: deleting the line now would leave the name undefined.
                result.append("  keep this line for now: config.json gives \(alias.name) to an account, but the managed "
                    + "claude-accounts block is not in this file yet. Once the block has been applied (it is added at the end "
                    + "of the file, and in zsh the later definition wins), delete this line by hand, then open a new "
                    + "terminal and run `type \(alias.name)` to check it names claude-accounts ensure-cli")
            }
        } else {
            result.append("  \(alias.name) is defined by hand and not managed by claude-accounts "
                + "(no account in config.json has a CLI folder giving this name); it keeps working as it is")
            if alias.text.contains("claude-add-account") {
                result.append("  it runs the old claude-add-account script; once that account's cliConfigDir is set in "
                    + "config.json and the managed block has been applied, delete this line by hand and check with "
                    + "`type \(alias.name)` in a new terminal")
            }
        }
    }
    return result
}

/// `doctor`: read-only checks. Prints what it finds; changes nothing. Exit 0, or 1 when the config cannot be read.
func runDoctor(context: RunnerContext, output: RunnerOutput) -> Int32 {
    var status: Int32 = 0
    var accounts: [AccountCopy] = []
    var configured: String?
    if pathItem(context.configURL) != .none {
        do {
            let config = try loadConfig(at: context.configURL)
            configured = config.enginePath
            accounts = try loadAccounts(context)
            output.out("config: \(context.configURL.path), \(accounts.count) accounts")
        } catch {
            output.out("config: \(context.configURL.path) cannot be read: \(error.localizedDescription)")
            status = 1
        }
    } else {
        output.out("config: \(context.configURL.path) does not exist yet (run import-legacy)")
        if let legacy = try? loadAccounts(context) { accounts = legacy }
    }

    let appBundle = context.ownExecutable.flatMap(enclosingAppBundle(of:))
    if let configured {
        let usable = usableEnginePath(configured: configured, home: context.home) != nil
        output.out("engine in config: \(configured)\(usable ? "" : " (missing or not executable, so it is skipped)")")
    }
    if let engine = resolveEngineURL(configured: configured, appBundle: appBundle, home: context.home, binDir: context.binDir) {
        output.out("engine used: \(engine.path)")
    } else {
        output.out("engine used: none found (run install-cli from the app bundle)")
    }

    let link = EngineLocation.link(in: context.binDir)
    switch pathItem(link) {
    case .none: output.out("cli link: \(link.path) missing (claude-accounts install-cli creates it)")
    case .link(let destination):
        output.out("cli link: \(link.path) -> \(destination)\(isExecutable(link) ? "" : " (broken: run install-cli again)")")
    case .file, .folder: output.out("cli link: \(link.path) is not a link (install-cli --force replaces it)")
    }

    let shim = context.binDir.appendingPathComponent("claude-sync")
    switch pathItem(shim) {
    case .none:
        output.out("claude-sync: \(shim.path) missing")
    case .file:
        let text = FileManager.default.contents(atPath: shim.path).map { String(decoding: $0, as: UTF8.self) } ?? ""
        output.out(text.contains("claude-accounts install-shim")
            ? "claude-sync: \(shim.path) is the shim"
            : "claude-sync: \(shim.path) is another script (install-shim --force replaces it)")
    case .link(let destination):
        output.out("claude-sync: \(shim.path) -> \(destination), the old script (install-shim --force replaces it)")
    case .folder:
        output.out("claude-sync: \(shim.path) is a folder")
    }

    for account in accounts where !account.isDefault {
        guard let name = try? LauncherNaming.bundleName(label: account.label) else { continue }
        let bundle = context.launcherDir.appendingPathComponent(name, isDirectory: true)
        if pathItem(bundle) == .none {
            output.out("launcher: \(bundle.path) missing (rebuild-launcher \(account.id) builds it)")
            continue
        }
        let engine = (NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))?["EnginePath"] as? String) ?? "none"
        output.out("launcher: \(bundle.path) \(launcherNeedsRepair(bundle) ? "needs rebuilding (rebuild-launcher \(account.id))" : "ok"), engine \(engine)")
    }

    let zshrc = context.home.appendingPathComponent(".zshrc")
    let findings = aliasFindings(zshrc: zshrc, accounts: accounts)
    output.out(findings.isEmpty ? "shell aliases: no hand-written claude<N> aliases in \(zshrc.path)" : "shell aliases:")
    for line in findings { output.out(line) }
    return status
}
