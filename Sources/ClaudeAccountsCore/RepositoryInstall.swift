import Foundation

// Putting what was found in a repository into an account. A skill or a plugin without a marketplace is copied into the
// account's skills; a marketplace plugin is installed by Claude Code's own commands.

private let sourceFile = ".claudock-source"

/// The page a skill was added from, when it was added from one.
public func skillSource(at folder: String) -> String? {
    guard let data = FileManager.default.contents(atPath: folder + "/" + sourceFile), data.count <= 600 else { return nil }
    let line = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    return line.hasPrefix("github.com/") ? line : nil
}

/// Copies a found skill, or a plugin with no marketplace, into `skills/<name>` and notes where it came from. Refuses a
/// name that is taken; the download is not changed.
@discardableResult
public func addRepositoryItem(
    _ item: RepoItem, from page: String, into copy: AccountCopy, backup: BackupSession, home: URL = Paths.home
) throws -> LibraryWriteResult {
    guard item.problem == nil, item.kind != .marketplacePlugin, let folder = item.folder else { throw RepositoryError.cannotAdd(item.name) }
    guard isValidLibraryName(item.name) else { throw LibraryError.invalidName(item.name) }
    // Looked at again, since the download could have changed after it was shown.
    guard linksStayIn(folder) else { throw RepositoryError.cannotAdd(item.name) }
    let fm = FileManager.default
    let skills = try library(copy, home: home) + "/skills"
    if (try? fm.destinationOfSymbolicLink(atPath: skills)) != nil { throw LibraryError.folderIsLinked("skills") }
    let to = URL(fileURLWithPath: skills + "/" + item.name, isDirectory: true)
    guard (try? fm.attributesOfItem(atPath: to.path)) == nil else { throw LibraryError.alreadyThere(item.name) }
    try fm.createDirectory(atPath: skills, withIntermediateDirectories: true)
    try fm.copyItem(at: URL(fileURLWithPath: folder, isDirectory: true), to: to)
    backup.recordAdded(to)
    let note = to.appendingPathComponent(sourceFile)
    // Removed first, so that writing never follows a link of that name.
    try? fm.removeItem(at: note)
    try Data((page + "\n").utf8).write(to: note)
    return LibraryWriteResult(changed: [to.path])
}

// MARK: - Claude Code

/// Where `claude` is installed, or nil.
public func findClaude(
    home: URL = Paths.home, isProgram: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
    list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
) -> String? {
    let folders = [
        ".local/bin", ".claude/local", ".npm-global/bin", ".bun/bin", ".volta/bin", ".yarn/bin", "Library/pnpm",
        ".asdf/shims", ".local/share/mise/shims",
    ]
    let own = folders.map { home.appendingPathComponent($0 + "/claude").path }
    if let found = (own + ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"]).first(where: isProgram) { return found }
    // nvm keeps one folder per Node version; the newest that has it wins.
    let versions = home.appendingPathComponent(".nvm/versions/node").path
    return list(versions).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        .map { "\(versions)/\($0)/bin/claude" }.first(where: isProgram)
}

/// What `claude` is run with for one account, or nil when the account has no folder of its own: with none named,
/// Claude Code would work in the main account's. Nothing in it lets the run stop to ask a question.
public func claudeEnvironment(
    program: String, account: AccountCopy, home: URL, base: [String: String] = ProcessInfo.processInfo.environment
) -> [String: String]? {
    guard let folder = try? library(account, home: home) else { return nil }
    var environment = base
    environment["HOME"] = home.path
    environment.removeValue(forKey: "CLAUDE_CONFIG_DIR")
    if !(account.isDefault && folder == home.appendingPathComponent(".claude").path) {
        environment["CLAUDE_CONFIG_DIR"] = folder
    }
    let own = (program as NSString).deletingLastPathComponent
    environment["PATH"] = [own, "/opt/homebrew/bin", "/usr/local/bin", base["PATH"] ?? "", "/usr/bin", "/bin"]
        .filter { !$0.isEmpty }.joined(separator: ":")
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["DISABLE_AUTOUPDATER"] = "1"
    return environment
}

/// What a `claude plugin` command run with `--json` came to.
public struct ClaudeAnswer: Equatable, Sendable {
    public var ok: Bool
    public var message: String

    public init(ok: Bool, message: String) {
        self.ok = ok
        self.message = message
    }

    public init(status: Int32, output: String) {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.allSatisfy(\.isWhitespace) }
        let object = lines.reversed().compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }.first
        if let object, let outcome = object["outcome"] as? String {
            ok = status == 0 && outcome == "ok"
            message = (object["message"] as? String) ?? (object["error"] as? String) ?? outcome
        } else {
            ok = status == 0
            message = lines.last ?? (status == 0 ? "Done." : "It ended with status \(status).")
        }
    }
}

/// What one run of `claude` printed. With no status it never ran or was stopped, and the text says why.
public struct ClaudeOutput: Equatable, Sendable {
    public var status: Int32?
    public var text: String

    public init(status: Int32? = nil, text: String) {
        self.status = status
        self.text = text
    }
}

/// Runs `claude` and waits for it, with nothing to read from and a limit on how long it may take.
public func claudeOutput(
    _ program: String, _ arguments: [String], environment: [String: String],
    directory: URL = FileManager.default.temporaryDirectory, timeout: TimeInterval = 180
) -> ClaudeOutput {
    let fm = FileManager.default
    let out = fm.temporaryDirectory.appendingPathComponent("claude-answer-\(UUID().uuidString)")
    guard fm.createFile(atPath: out.path, contents: nil), let handle = try? FileHandle(forWritingTo: out) else {
        return ClaudeOutput(text: "Claude Code could not be run.")
    }
    defer { try? handle.close(); try? fm.removeItem(at: out) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    process.environment = environment
    // Away from any project, so only the account's own settings apply.
    process.currentDirectoryURL = directory
    process.standardInput = FileHandle.nullDevice
    // A file, not a pipe: nothing has to read while it runs.
    process.standardOutput = handle
    process.standardError = handle
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    do { try process.run() } catch { return ClaudeOutput(text: "Claude Code could not be run: \(error.localizedDescription)") }
    if done.wait(timeout: .now() + timeout) == .timedOut {
        process.terminate()
        return ClaudeOutput(text: "It took too long and was stopped.")
    }
    let output = (try? Data(contentsOf: out)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    return ClaudeOutput(status: process.terminationStatus, text: output)
}

/// Runs `claude` and reads the answer of a command run with `--json`.
public func runClaudeProgram(
    _ program: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval = 180
) -> ClaudeAnswer {
    let run = claudeOutput(program, arguments, environment: environment, timeout: timeout)
    guard let status = run.status else { return ClaudeAnswer(ok: false, message: run.text) }
    return ClaudeAnswer(status: status, output: run.text)
}

public enum MarketplaceState: Equatable, Sendable {
    case absent
    /// Already added, from this repository.
    case same
    /// The name is used for another source.
    case taken(String)
    /// From this repository, but following another branch; nil is the default one.
    case otherBranch(String?)
}

/// Whether an account already has a marketplace by this name, so that one is never replaced by another.
public func marketplaceState(_ name: String, from link: GitHubLink, account: AccountCopy, home: URL) -> MarketplaceState {
    guard let known = readAccountPlugins(for: account, home: home).marketplaces.first(where: { $0.name == name }) else { return .absent }
    guard GitHubLink(known.source)?.slug.lowercased() == link.slug.lowercased() else { return .taken(known.source) }
    return known.ref == link.ref ? .same : .otherBranch(known.ref)
}

/// The plugins that, in Claude Code's own copy of the marketplace, are not what was shown. Claude Code fetches the
/// repository itself, and what it gets can differ from the download that was looked at: files left out of GitHub's
/// archives, or a branch that has moved since.
public func changedSinceShown(_ shown: [RepoItem], in marketplace: String, copy: URL, link: GitHubLink) -> [String] {
    var top = link
    top.path = ""
    guard let found = try? inspectRepository(at: copy, link: top), found.marketplace == marketplace else { return shown.map(\.name) }
    return shown.filter { item in
        guard let now = found.plugins.first(where: { $0.name == item.name }) else { return true }
        return now.runs != item.runs || now.unseen != item.unseen || now.problem != item.problem
    }.map(\.name)
}
