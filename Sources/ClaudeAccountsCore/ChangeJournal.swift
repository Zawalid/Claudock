import Foundation

/// One change this app made, as the backup folder it left behind records it. Every write takes a backup first, in
/// `<root>/<stamp>[-label]/`, with a `manifest.json` of what was added and what was replaced; that folder is the log.
public struct JournalEntry: Equatable, Sendable, Identifiable {
    public var stamp: String
    public var date: Date
    /// The part of the folder name after the time: `library`, `plugins`, `undo-20261211-183629`. Nil when there is none.
    public var label: String?
    /// Files the change created.
    public var added: [String]
    /// Files the change replaced, whose old versions are in the backup.
    public var refreshed: [String]
    /// The change was undone, so undoing it again is refused.
    public var undone: Bool

    public var id: String { stamp }
    /// The backup an undo took of what it overwrote.
    public var isUndoCopy: Bool { isUndoSafetyStamp(stamp) }
    public var paths: [String] { added + refreshed }

    public init(stamp: String, date: Date, label: String?, added: [String], refreshed: [String], undone: Bool) {
        self.stamp = stamp
        self.date = date
        self.label = label
        self.added = added
        self.refreshed = refreshed
        self.undone = undone
    }
}

/// The changes under `root` newer than `since`, newest first, at most `limit`. Reads only. A folder without a
/// manifest (a run that crashed before it finished) or with one that cannot be read is left out.
public func readChangeJournal(root: URL, since: Date, limit: Int = 400) -> [JournalEntry] {
    let fm = FileManager.default
    let names = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted(by: >)
    var entries: [JournalEntry] = []
    for name in names {
        guard let date = journalDate(of: name), date >= since else { continue }
        let folder = root.appendingPathComponent(name, isDirectory: true)
        guard
            let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
            let manifest = try? JSONDecoder().decode(BackupManifest.self, from: data)
        else { continue }
        let label = name.count > 16 ? String(name.dropFirst(16)) : nil
        entries.append(JournalEntry(
            stamp: name, date: date, label: label, added: manifest.added, refreshed: manifest.refreshed.map(\.path),
            undone: isUndone(stamp: name, root: root)
        ))
        if entries.count >= limit { break }
    }
    return entries
}

/// The time a stamp starts with, `yyyyMMdd-HHmmss`, in the local zone. Nil for a name that does not start with one.
func journalDate(of stamp: String) -> Date? {
    guard stamp.count >= 15 else { return nil }
    let head = String(stamp.prefix(15))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.date(from: head)
}
