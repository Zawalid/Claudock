import Foundation

// Transcripts grow to hundreds of megabytes, so they are read in pieces, each line's objects are released as soon as the
// line is done, what was read is remembered between launches, and a file that only grew is read from where it stopped.

/// Calls `body` for each line from `offset` that is not empty, with the length of the whole line. A line longer than
/// `keep` is passed cut to its first `head` bytes. Returns the position after the last newline, so a later read can carry
/// on from there; a last line without one is passed too, with `ended` false.
@discardableResult
func forEachLine(
    of url: URL, from offset: Int = 0, keep: Int, head: Int = 300,
    _ body: (_ line: Data, _ length: Int, _ ended: Bool) -> Void
) -> Int {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return offset }
    defer { try? handle.close() }
    if offset > 0 { try? handle.seek(toOffset: UInt64(offset)) }
    var pending = Data()
    var length = 0
    var read = offset
    var end = offset

    func add(_ piece: Data) {
        length += piece.count
        if length <= keep { pending.append(piece) } else if pending.count > head { pending = Data(pending.prefix(head)) }
        else if pending.count < head { pending.append(piece.prefix(head - pending.count)) }
    }
    func finish(ended: Bool) {
        if length > 0 {
            let line = length > keep ? Data(pending.prefix(head)) : pending
            autoreleasepool { body(line, length, ended) }
        }
        pending.removeAll(keepingCapacity: true)
        length = 0
    }

    var more = true
    while more {
        autoreleasepool {
            guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else { more = false; return }
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let found = chunk.withUnsafeBytes { buffer -> Int? in
                    let from = start - chunk.startIndex
                    guard let base = buffer.baseAddress, let hit = memchr(base + from, 0x0A, buffer.count - from) else { return nil }
                    return chunk.startIndex + base.distance(to: UnsafeRawPointer(hit))
                }
                guard let newline = found else { add(chunk[start...]); break }
                add(chunk[start..<newline])
                finish(ended: true)
                start = newline + 1
                end = read + (start - chunk.startIndex)
            }
            read += chunk.count
        }
    }
    finish(ended: false)
    return end
}

/// The bytes just before `offset`: when they are still there, the file was added to and not written again.
func tailMark(of url: URL, before offset: Int) -> Data {
    guard offset > 0, let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
    defer { try? handle.close() }
    let count = min(offset, 64)
    try? handle.seek(toOffset: UInt64(offset - count))
    return (try? handle.read(upToCount: count)) ?? Data()
}

/// Runs `body` for each item on a few threads, the biggest first. Half the cores: the Mac is in use.
func inParallel<Item: Sendable>(_ items: [Item], size: (Item) -> Int, _ body: @Sendable (Item) -> Void) {
    guard items.count > 1 else { items.forEach(body); return }
    let ordered = items.map { ($0, size($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    let next = Counter()
    DispatchQueue.concurrentPerform(iterations: min(ordered.count, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))) { _ in
        while true {
            let index = next.take()
            guard index < ordered.count else { return }
            body(ordered[index])
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func take() -> Int { lock.withLock { defer { value += 1 }; return value } }
}

/// What was read from each file, by its path, kept in memory and between launches. It is read from disk on first use. A
/// file another version wrote, or a damaged one, counts as empty: everything in it can be read again from the transcripts.
final class Kept<Item: Codable & Sendable>: @unchecked Sendable {
    private struct Contents: Codable {
        var version: Int
        var items: [String: Item]
    }

    private let file: URL?
    private let version: Int
    private let lock = NSLock()
    private var items: [String: Item] = [:]
    private var opened = false
    private var changed = false
    private var saved: Date?

    /// Saved results are only a head start: what a file gained since is read from where they stop.
    private static var between: TimeInterval { 300 }

    init(file: URL?, version: Int) {
        self.file = file
        self.version = version
    }

    subscript(path: String) -> Item? {
        get { lock.withLock { open(); return items[path] } }
        set { lock.withLock { open(); items[path] = newValue; changed = true } }
    }

    var count: Int { lock.withLock { open(); return items.count } }

    private func open() {
        guard !opened else { return }
        opened = true
        guard let file, let data = try? Data(contentsOf: file),
              let contents = try? PropertyListDecoder().decode(Contents.self, from: data), contents.version == version
        else { return }
        items = contents.items
    }

    /// Writes when something changed, at most every few minutes. For this user alone: it holds the first line of each conversation. Entries of
    /// files that are gone are left out.
    func save() {
        guard let file, let held = lock.withLock({ () -> [String: Item]? in
            guard changed, saved.map({ Date().timeIntervalSince($0) >= Self.between }) ?? true else { return nil }
            changed = false
            saved = Date()
            return items
        }) else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let contents = Contents(version: version, items: held.filter { FileManager.default.fileExists(atPath: $0.key) })
        guard let data = try? encoder.encode(contents) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
