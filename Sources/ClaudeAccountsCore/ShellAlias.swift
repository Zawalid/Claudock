import Foundation

// The managed block of shell aliases in `~/.zshrc`.
//
// The block sits between two exact marker lines and holds one alias per account that has its own CLI
// folder. Lines outside the markers are never changed: the file is edited as bytes, so even text that is
// not valid UTF-8, CRLF line endings or a missing final newline survive untouched.

public let aliasBlockStartMarker = "# >>> claude-accounts >>>"
public let aliasBlockEndMarker = "# <<< claude-accounts <<<"

public enum ShellAliasError: Error, Equatable, LocalizedError {
    /// A value that cannot be written into a shell alias (a line break, an empty or relative path, a name clash).
    case invalidValue(String)
    /// The markers in the file do not form exactly one block, so nothing was changed.
    case corruptBlock(String)
    /// The file exists but cannot be read (no permission, a folder, an I/O error). Nothing was changed.
    case unreadable(String)
    /// The path is a symbolic link whose target does not exist. It is never replaced, nothing was changed.
    case danglingLink(String)

    public var errorDescription: String? {
        switch self {
        case .invalidValue(let what): return "cannot write an alias for \(what)"
        case .corruptBlock(let why): return "the claude-accounts block in the shell file is damaged (\(why)), nothing was changed"
        case .unreadable(let why): return "cannot read the shell file (\(why)), nothing was changed"
        case .danglingLink(let path): return "\(path) is a symbolic link to a file that does not exist, nothing was changed"
        }
    }
}

// MARK: - Alias text

/// The alias name for an account, or nil when it gets none (the default account, or no CLI folder).
///
/// A CLI folder called `.claude-account<N>` gives `claude<N>`; any other folder gives `claude-<id>` with the
/// id reduced to letters, digits, `_` and `-`.
public func aliasName(for account: AccountCopy) -> String? {
    guard !account.isDefault, let dir = account.cliConfigDir, !dir.isEmpty else { return nil }
    let last = URL(fileURLWithPath: dir).lastPathComponent
    let prefix = ".claude-account"
    if last.hasPrefix(prefix) {
        let suffix = String(last.dropFirst(prefix.count))
        if !suffix.isEmpty, suffix.unicodeScalars.allSatisfy(isAliasNameScalar) {
            return "claude" + suffix
        }
    }
    let cleaned = String(String.UnicodeScalarView(account.id.unicodeScalars.map { isAliasNameScalar($0) ? $0 : "-" }))
    return "claude-" + cleaned
}

private func isAliasNameScalar(_ scalar: Unicode.Scalar) -> Bool {
    guard scalar.isASCII else { return false }
    let value = scalar.value
    return (value >= 0x30 && value <= 0x39) || (value >= 0x41 && value <= 0x5A) || (value >= 0x61 && value <= 0x7A)
        || scalar == "_" || scalar == "-"
}

/// What `previewAliasBlock` would show and `applyAliasBlock` would write, markers included, ending with a
/// line break. Empty when no account gets an alias.
///
/// Throws `ShellAliasError.invalidValue` for an empty id or engine path, a value with a control character
/// such as a line break, a relative config folder, or two accounts that would get the same alias name.
public func previewAliasBlock(
    accounts: [AccountCopy],
    enginePath: String = "claude-accounts",
    home: URL = Paths.home
) throws -> String {
    let lines = try aliasLines(accounts: accounts, enginePath: enginePath, home: home)
    guard !lines.isEmpty else { return "" }
    return ([aliasBlockStartMarker] + lines + [aliasBlockEndMarker]).joined(separator: "\n") + "\n"
}

private func aliasLines(accounts: [AccountCopy], enginePath: String, home: URL) throws -> [String] {
    var lines: [String] = []
    var seen = Set<String>()
    for account in accounts {
        guard let name = aliasName(for: account), let dir = account.cliConfigDir else { continue }
        guard !account.id.isEmpty, !hasControlCharacter(account.id) else {
            throw ShellAliasError.invalidValue("account id")
        }
        guard !enginePath.isEmpty, !hasControlCharacter(enginePath) else {
            throw ShellAliasError.invalidValue("engine path")
        }
        guard !hasControlCharacter(dir) else {
            throw ShellAliasError.invalidValue("cliConfigDir of \(account.id)")
        }
        let path = Paths.expandTilde(dir, home: home)
        guard path.hasPrefix("/") else {
            throw ShellAliasError.invalidValue("cliConfigDir of \(account.id)")
        }
        guard seen.insert(name).inserted else {
            throw ShellAliasError.invalidValue("alias name \(name) used by more than one account")
        }
        let body = "\(shellWord(enginePath)) ensure-cli \(shellWord(account.id)) --quiet; "
            + "CLAUDE_CONFIG_DIR=\(directoryWord(path, home: home)) claude"
        lines.append("alias \(name)=\(singleQuoted(body))")
    }
    return lines
}

private func hasControlCharacter(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
}

private func isSafeWordScalar(_ scalar: Unicode.Scalar) -> Bool {
    isAliasNameScalar(scalar) || "./:@+,".unicodeScalars.contains(scalar)
}

/// `'text'` with each single quote written as `'\''`.
private func singleQuoted(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// One shell word: left as it is when it only holds safe characters, single quoted otherwise.
private func shellWord(_ text: String) -> String {
    if !text.isEmpty, text.unicodeScalars.allSatisfy(isSafeWordScalar) { return text }
    return singleQuoted(text)
}

/// The config folder as a shell word, with a leading `$HOME` when it lives under the home folder.
private func directoryWord(_ path: String, home: URL) -> String {
    var homePath = home.path
    while homePath.count > 1, homePath.hasSuffix("/") { homePath.removeLast() }
    if path == homePath { return "$HOME" }
    if homePath != "/", path.hasPrefix(homePath + "/") {
        let rest = String(path.dropFirst(homePath.count))
        if rest.unicodeScalars.allSatisfy(isSafeWordScalar) { return "$HOME" + rest }
        return "\"$HOME\"" + shellWord(rest)
    }
    return shellWord(path)
}

// MARK: - Editing the file

/// Writes the block into the zshrc file.
///
/// - No file: it is created holding only the block (no backup, nothing to back up).
/// - A block there: only the text from the start marker to the end marker is replaced.
/// - No block: the block is appended, after one blank line when the file does not already end with one.
/// - Nothing alias-eligible in `accounts`: same as `removeAliasBlock`.
///
/// The file is backed up to `<backupDir>/zshrc-<yyyyMMdd-HHmmss>-<n>` first, and only when its new content
/// differs from the old (so a repeat run writes and backs up nothing). A symlinked file is written through
/// to its target; a link to a missing file throws `danglingLink` and is never replaced. Throws
/// `ShellAliasError.corruptBlock` without changing anything when the markers do not form exactly one block,
/// and `unreadable` when the file exists but cannot be read (only a missing file counts as "no file").
/// Returns whether the file changed.
///
/// Limits: markers are matched as whole lines, so a marker with trailing whitespace is not recognised as a
/// marker. A new block is appended at the END of the file, so its aliases override earlier aliases of the
/// same name in zsh. When the file is rewritten only its POSIX mode is preserved (extended attributes,
/// ACLs and hard links are not).
@discardableResult
public func applyAliasBlock(
    accounts: [AccountCopy],
    enginePath: String = "claude-accounts",
    zshrc: URL,
    backupDir: URL,
    home: URL = Paths.home
) throws -> Bool {
    let block = try previewAliasBlock(accounts: accounts, enginePath: enginePath, home: home)
    let target = try resolveTarget(of: zshrc)
    let old = try readBytes(at: target)
    let location = try findBlock(in: old ?? [])

    guard !block.isEmpty else {
        guard let old, let location else { return false }
        return try commit(old: old, new: removing(location, from: old), to: target, backupDir: backupDir)
    }
    let blockBytes = Array(block.utf8)
    guard let old else {
        return try commit(old: nil, new: blockBytes, to: target, backupDir: backupDir)
    }
    if let location {
        // Everything after the end marker, including its line break, stays.
        let core = Array(blockBytes.dropLast())
        let new = Array(old[..<location.start]) + core + Array(old[location.contentEnd...])
        return try commit(old: old, new: new, to: target, backupDir: backupDir)
    }
    var new = old
    if !new.isEmpty {
        if new.last != UInt8(ascii: "\n") { new.append(UInt8(ascii: "\n")) }
        if !endsWithBlankLine(new) { new.append(UInt8(ascii: "\n")) }
    }
    return try commit(old: old, new: new + blockBytes, to: target, backupDir: backupDir)
}

/// Removes the block and the one blank line before it. No block, or no file: nothing happens. The file is
/// backed up first and may end up empty, it is never deleted. Throws `corruptBlock` like `applyAliasBlock`.
@discardableResult
public func removeAliasBlock(zshrc: URL, backupDir: URL, home: URL = Paths.home) throws -> Bool {
    try applyAliasBlock(accounts: [], zshrc: zshrc, backupDir: backupDir, home: home)
}

// MARK: - Bytes

private struct BlockLocation {
    /// First byte of the start marker line.
    var start: Int
    /// End of the end marker's text, before its line break.
    var contentEnd: Int
    /// After the end marker's line break (or the end of the file).
    var next: Int
    /// First byte of the line before the start marker, when that line is blank.
    var blankLineBefore: Int?
}

private struct Line {
    var start: Int
    var contentEnd: Int
    var next: Int
}

private func splitLines(_ bytes: [UInt8]) -> [Line] {
    var lines: [Line] = []
    var start = 0
    var index = 0
    while index < bytes.count {
        if bytes[index] == UInt8(ascii: "\n") {
            let hasCR = index > start && bytes[index - 1] == UInt8(ascii: "\r")
            lines.append(Line(start: start, contentEnd: hasCR ? index - 1 : index, next: index + 1))
            start = index + 1
        }
        index += 1
    }
    if start < bytes.count { lines.append(Line(start: start, contentEnd: bytes.count, next: bytes.count)) }
    return lines
}

private func findBlock(in bytes: [UInt8]) throws -> BlockLocation? {
    let start = Array(aliasBlockStartMarker.utf8)
    let end = Array(aliasBlockEndMarker.utf8)
    let lines = splitLines(bytes)
    var starts: [Int] = []
    var ends: [Int] = []
    for (index, line) in lines.enumerated() {
        let content = bytes[line.start..<line.contentEnd]
        if content.elementsEqual(start) { starts.append(index) }
        if content.elementsEqual(end) { ends.append(index) }
    }
    if starts.isEmpty && ends.isEmpty { return nil }
    if starts.count > 1 || ends.count > 1 { throw ShellAliasError.corruptBlock("more than one block") }
    guard let first = starts.first else { throw ShellAliasError.corruptBlock("an end marker without a start marker") }
    guard let last = ends.first else { throw ShellAliasError.corruptBlock("a start marker without an end marker") }
    guard first < last else { throw ShellAliasError.corruptBlock("the markers are in the wrong order") }

    var blank: Int?
    if first > 0 {
        let before = lines[first - 1]
        if before.start == before.contentEnd { blank = before.start }
    }
    return BlockLocation(
        start: lines[first].start, contentEnd: lines[last].contentEnd, next: lines[last].next, blankLineBefore: blank
    )
}

private func removing(_ location: BlockLocation, from bytes: [UInt8]) -> [UInt8] {
    Array(bytes[..<(location.blankLineBefore ?? location.start)]) + Array(bytes[location.next...])
}

private func endsWithBlankLine(_ bytes: [UInt8]) -> Bool {
    guard bytes.last == UInt8(ascii: "\n") else { return false }
    var rest = bytes.dropLast()
    if rest.last == UInt8(ascii: "\r") { rest = rest.dropLast() }
    return rest.isEmpty || rest.last == UInt8(ascii: "\n")
}

/// The file to read and write: the path itself, or what a symbolic link points to. A link to nothing throws.
private func resolveTarget(of zshrc: URL) throws -> URL {
    let fm = FileManager.default
    let type = (try? fm.attributesOfItem(atPath: zshrc.path))?[.type] as? FileAttributeType
    if type == .typeSymbolicLink {
        guard fm.fileExists(atPath: zshrc.path) else { throw ShellAliasError.danglingLink(zshrc.path) }
        return zshrc.resolvingSymlinksInPath()
    }
    return zshrc
}

/// The file's bytes, or nil when it does not exist. Every other failure is thrown, so a file that is there
/// but unreadable is never mistaken for an empty or missing one.
private func readBytes(at url: URL) throws -> [UInt8]? {
    do {
        return [UInt8](try Data(contentsOf: url))
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        return nil
    } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
        return nil
    } catch {
        throw ShellAliasError.unreadable("\(url.path): \(error.localizedDescription)")
    }
}

/// Backs the old file up and writes the new bytes atomically, but only when they differ.
private func commit(old: [UInt8]?, new: [UInt8], to target: URL, backupDir: URL) throws -> Bool {
    if let old, old == new { return false }
    let fm = FileManager.default
    var permissions: NSNumber?
    if old != nil {
        permissions = try? fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        try fm.copyItem(at: target, to: uniqueBackupURL(in: backupDir))
    }
    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(new).write(to: target, options: .atomic)
    if let permissions {
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path)
    }
    return true
}

/// `zshrc-<yyyyMMdd-HHmmss>-<n>` with the first `n` that is not taken.
private func uniqueBackupURL(in folder: URL) -> URL {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let stamp = formatter.string(from: Date())
    var number = 1
    while true {
        let candidate = folder.appendingPathComponent("zshrc-\(stamp)-\(number)")
        if (try? FileManager.default.attributesOfItem(atPath: candidate.path)) == nil { return candidate }
        number += 1
    }
}
