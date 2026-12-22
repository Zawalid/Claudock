import Foundation

/// Source of process listing lines, each shaped like `<pid> <command and arguments>`.
public protocol ProcessLister: Sendable {
    func lines() throws -> [String]
}

/// Runs `/bin/ps -axww -o pid=,command=` and returns its output lines.
public struct SystemProcessLister: ProcessLister {
    public struct Failure: Error, Equatable {
        public var status: Int32
    }

    /// Thrown when the listing contains no process lines; a real `ps -ax` is never empty.
    public struct EmptyListing: Error, Equatable {}

    /// With `includeEnvironment` the listing is `ps -axwwE`: each line ends with the process's environment, which
    /// `RunningCLIs` needs. `RunningCopies` needs the plain form.
    public let includeEnvironment: Bool

    public init(includeEnvironment: Bool = false) {
        self.includeEnvironment = includeEnvironment
    }

    public func lines() throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = [includeEnvironment ? "-axwwE" : "-axww", "-o", "pid=,command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Read before waiting so a full pipe buffer cannot block the child.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(status: process.terminationStatus)
        }
        return try Self.parse(data)
    }

    /// Splits raw `ps` output into lines, failing when no non-blank line is present.
    static func parse(_ data: Data) throws -> [String] {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.allSatisfy(\.isWhitespace) }
        guard !lines.isEmpty else { throw EmptyListing() }
        return lines
    }
}

/// Detects which Claude desktop copies are currently running.
public struct RunningCopies {
    private let lister: ProcessLister

    public init(lister: ProcessLister) {
        self.lister = lister
    }

    /// Fails closed: when the listing cannot be read a copy might be running, so writing is not safe.
    public func isRunning(_ copy: AccountCopy) -> Bool {
        do {
            return try findPid(of: copy) != nil
        } catch {
            return true
        }
    }

    /// The pid of the copy's main process, or nil when it is not running or the listing failed.
    public func pid(of copy: AccountCopy) -> Int32? {
        try? findPid(of: copy)
    }

    private func findPid(of copy: AccountCopy) throws -> Int32? {
        try pids(of: copy).first
    }

    /// Every main process of the copy. A folder matches in its raw and its symlink-resolved form (both sides),
    /// ignoring case and trailing or duplicate slashes. Throws when the listing cannot be read.
    public func pids(of copy: AccountCopy) throws -> [Int32] {
        let lines = try lister.lines()
        let raw = Paths.expandTilde(copy.dataDir)
        let own = Set([Self.normalized(raw), Self.normalized(resolvedPath(raw))])
        var found: [Int32] = []
        for line in lines {
            guard let process = Self.parseMainProcess(line) else { continue }
            guard let dir = process.userDataDir else {
                // A main process without the flag is the default copy.
                if copy.isDefault { found.append(process.pid) }
                continue
            }
            if own.contains(Self.normalized(dir)) || own.contains(Self.normalized(resolvedPath(dir))) {
                found.append(process.pid)
            }
        }
        return found
    }

    /// How many main processes of the desktop app are running, whatever their data folder. Throws when the listing
    /// cannot be read.
    public func mainProcessCount() throws -> Int {
        try lister.lines().compactMap { Self.parseMainProcess($0) }.count
    }

    /// The `--user-data-dir` of every running Claude main process. Throws when the listing cannot be read.
    public func runningDataDirs() throws -> [String] {
        try lister.lines().compactMap { Self.parseMainProcess($0)?.userDataDir }
    }

    private struct MainProcess {
        var pid: Int32
        var userDataDir: String?
    }

    private static let executableSuffix = "Claude.app/Contents/MacOS/Claude"
    private static let userDataDirFlag = "--user-data-dir="

    /// Parses one `ps` line. Returns nil unless it is the Claude main process (no `--type=` argument).
    private static func parseMainProcess(_ line: String) -> MainProcess? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let space = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }),
              let pid = Int32(trimmed[trimmed.startIndex..<space])
        else { return nil }
        let command = String(trimmed[space...].drop(while: { $0 == " " || $0 == "\t" }))

        // The executable path may contain spaces, so look for the suffix followed by a space or the end.
        var searchStart = command.startIndex
        var arguments: String?
        while let found = command.range(of: executableSuffix, range: searchStart..<command.endIndex) {
            let precededBySlash = found.lowerBound > command.startIndex
                && command[command.index(before: found.lowerBound)] == "/"
            let atEnd = found.upperBound == command.endIndex
            if precededBySlash && (atEnd || command[found.upperBound] == " ") {
                arguments = String(command[found.upperBound...])
                break
            }
            searchStart = found.upperBound
        }
        guard let arguments else { return nil }

        let padded = arguments.hasPrefix(" ") ? arguments : " " + arguments
        if padded.contains(" --type=") { return nil }

        var userDataDir: String?
        if let flag = padded.range(of: " " + userDataDirFlag) {
            let rest = padded[flag.upperBound...]
            let end = rest.range(of: " --")?.lowerBound ?? rest.endIndex
            userDataDir = String(rest[rest.startIndex..<end]).trimmingCharacters(in: .whitespaces)
        }
        return MainProcess(pid: pid, userDataDir: userDataDir)
    }

    /// Normalises a path for comparison: collapses duplicate and trailing slashes, resolves `.` and `..`
    /// segments textually, and lowercases (macOS volumes are case-insensitive by default).
    static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(part)
        }
        return ("/" + parts.joined(separator: "/")).lowercased()
    }
}

/// Detects running Claude Code CLI sessions and the config folder each one uses, from a listing that includes
/// each process's environment (`ps -axwwE -o pid=,command=`).
///
/// A session is a process whose program is `claude` (any folder), a versioned native install
/// (`.../claude/versions/<v>`), or `node`/`bun` running `claude` or the `@anthropic-ai/claude-code` package. The
/// desktop app (`Claude.app/Contents/MacOS/Claude`) is not one. Its folder is `CLAUDE_CONFIG_DIR` from its
/// environment, else `<home>/.claude`.
///
/// Fails closed: when the listing cannot be read, or a session's environment cannot be read (no `HOME=` or
/// `PATH=` in it, as for a process `ps` shows without one), every folder counts as in use.
public struct RunningCLIs {
    private let lister: ProcessLister
    private let home: URL

    public init(lister: ProcessLister, home: URL) {
        self.lister = lister
        self.home = home
    }

    struct Unknown: Error {}

    /// True when a session uses `configDir` (or a folder inside or around it), or when that cannot be ruled out.
    public func isRunning(configDir: String) -> Bool {
        do {
            let wanted = forms(of: configDir)
            for dir in try configDirs() {
                let used = forms(of: dir)
                for a in wanted {
                    for b in used where isInside(a, directory: b, normalized: true) || isInside(b, directory: a, normalized: true) {
                        return true
                    }
                }
            }
            return false
        } catch {
            return true
        }
    }

    /// The config folder of every running session. Throws when the listing or a session's environment cannot be read.
    public func configDirs() throws -> [String] {
        var dirs: [String] = []
        for line in try lister.lines() {
            guard let session = Self.parseSession(line) else { continue }
            guard session.environmentKnown else { throw Unknown() }
            dirs.append(session.configDir ?? home.appendingPathComponent(".claude", isDirectory: true).path)
        }
        return dirs
    }

    private func forms(of path: String) -> [String] {
        let expanded = Paths.expandTilde(path, home: home)
        return [expanded, resolvedPath(expanded)].map(RunningCopies.normalized)
    }

    struct Session: Equatable {
        var configDir: String?
        var environmentKnown: Bool
    }

    private static let variable = "CLAUDE_CONFIG_DIR="

    /// Parses one line of `ps -axwwE -o pid=,command=`. Nil unless it is a Claude Code session.
    static func parseSession(_ line: String) -> Session? {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let space = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }),
              Int32(trimmed[trimmed.startIndex..<space]) != nil
        else { return nil }
        let command = String(trimmed[space...].drop(while: { $0 == " " || $0 == "\t" }))
        let words = command.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let program = words.first, isSession(program: program, words: words) else { return nil }

        let padded = " " + command
        let environmentKnown = padded.contains(" HOME=") || padded.contains(" PATH=") || padded.contains(" " + variable)
        var configDir: String?
        if let found = padded.range(of: " " + variable, options: .backwards) {
            let rest = padded[found.upperBound...]
            // The value runs up to the next ` NAME=` (the next variable) or the end of the line.
            var end = rest.endIndex
            var index = rest.startIndex
            while let gap = rest.range(of: " ", range: index..<rest.endIndex) {
                let after = rest[gap.upperBound...]
                if let equals = after.firstIndex(of: "="), isVariableName(after[after.startIndex..<equals]) {
                    end = gap.lowerBound
                    break
                }
                index = gap.upperBound
            }
            let value = String(rest[rest.startIndex..<end]).trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { configDir = value }
        }
        return Session(configDir: configDir, environmentKnown: environmentKnown)
    }

    private static func isVariableName(_ name: Substring) -> Bool {
        guard let first = name.unicodeScalars.first, !name.isEmpty else { return false }
        let letters = CharacterSet.letters.union(CharacterSet(charactersIn: "_"))
        guard first.isASCII, letters.contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && (letters.contains($0) || CharacterSet.decimalDigits.contains($0)) }
    }

    private static func isSession(program: String, words: [String]) -> Bool {
        let name = (program as NSString).lastPathComponent
        if name == "claude" { return true }
        if program.contains("/claude/versions/") { return true }
        if name == "node" || name == "bun" {
            // The script is the first argument that is not an option.
            guard let script = words.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return false }
            return (script as NSString).lastPathComponent == "claude" || script.contains("@anthropic-ai/claude-code")
        }
        return false
    }
}
