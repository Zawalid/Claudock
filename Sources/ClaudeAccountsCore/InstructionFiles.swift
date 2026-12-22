import Foundation

// The CLAUDE.md of each account: reading it and saving it. Sharing it with Main is the engine's `.claudeMD` item
// (`planSwitch` / `applySwitch`). Reading changes nothing; saving backs the old file up first.

/// One account's CLAUDE.md.
public struct AccountInstructions: Equatable, Sendable {
    /// `<cli folder>/CLAUDE.md`, or nil when the account has no CLI folder.
    public var path: String?
    /// `.shared` when the file is a link to Main's, `.fresh` for a file of its own, `.absent` when there is none.
    public var state: ShareState
    /// The text, read through a link when there is one.
    public var text: String
    public var modified: Date?
}

/// Reads an account's CLAUDE.md. For Main (the default account) the file is always its own.
public func readInstructions(for copy: AccountCopy, main: AccountCopy, home: URL = Paths.home) -> AccountInstructions {
    let folder: String
    if let dir = copy.cliConfigDir, !dir.isEmpty {
        folder = Paths.expandTilde(dir, home: home)
    } else if copy.isDefault {
        folder = home.appendingPathComponent(".claude", isDirectory: true).path
    } else {
        return AccountInstructions(path: nil, state: .absent, text: "", modified: nil)
    }
    let path = folder + "/CLAUDE.md"
    let fm = FileManager.default
    let linked = (try? fm.destinationOfSymbolicLink(atPath: path)) != nil
    guard fm.fileExists(atPath: path) else {
        return AccountInstructions(path: path, state: linked ? .broken : .absent, text: "", modified: nil)
    }
    var state: ShareState = linked ? .shared : .fresh
    if linked, !copy.isDefault {
        var account = copy
        account.cliConfigDir = folder
        var mainCopy = main
        if (mainCopy.cliConfigDir ?? "").isEmpty { mainCopy.cliConfigDir = mainCLIFolder(of: main, home: home) }
        // A link that does not lead to Main's file is somebody else's setup: shown as it is, never treated as shared.
        if let found = shareState(for: account, main: mainCopy)[.claudeMD] { state = found }
    }
    let data = fm.contents(atPath: path) ?? Data()
    let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    return AccountInstructions(path: path, state: state, text: String(decoding: data, as: UTF8.self), modified: modified)
}

/// Saves `text` as the account's own CLAUDE.md. An existing file is copied into the backup first; a missing one is
/// created and recorded as added. Refuses when the file is a link (it would change Main's file).
@discardableResult
public func saveInstructions(
    text: String, in copy: AccountCopy, backup: BackupSession, home: URL = Paths.home
) throws -> LibraryWriteResult {
    let folder: String
    if let dir = copy.cliConfigDir, !dir.isEmpty {
        folder = Paths.expandTilde(dir, home: home)
    } else if copy.isDefault {
        folder = home.appendingPathComponent(".claude", isDirectory: true).path
    } else {
        throw LibraryError.noCLIFolder
    }
    let url = URL(fileURLWithPath: folder + "/CLAUDE.md")
    let fm = FileManager.default
    if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil { throw LibraryError.readsMains("CLAUDE.md") }
    if fm.fileExists(atPath: url.path) {
        try backup.backupAndRecordRefresh(url)
        try Data(text.utf8).write(to: url, options: .atomic)
    } else {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        backup.recordAdded(url)
    }
    return LibraryWriteResult(changed: [url.path])
}
