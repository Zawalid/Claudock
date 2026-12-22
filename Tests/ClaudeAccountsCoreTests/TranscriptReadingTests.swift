import Foundation
import Testing
@testable import ClaudeAccountsCore

struct TranscriptReadingTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reading-\(UUID().uuidString)", isDirectory: true)
    private var url: URL { folder.appendingPathComponent("c.jsonl") }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func asked(_ text: String) -> String { #"{"type":"user","message":{"content":"\#(text)"}}"# + "\n" }

    private func answered(_ id: String, tokens: Int) -> String {
        #"{"type":"assistant","timestamp":"2026-12-20T10:00:00Z","message":{"id":"\#(id)","model":"claude-opus-4-5","usage":{"input_tokens":0,"output_tokens":\#(tokens)}}}"# + "\n"
    }

    private func write(_ text: String) throws { try Data(text.utf8).write(to: url) }

    private func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func usage(_ cache: UsageScanCache) throws -> [Int] {
        let values = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (values[.size] as? Int) ?? 0
        let modified = (values[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return cache.file(at: url, size: size, modified: modified).entries.map(\.tokens)
    }

    @Test func linesComeWholeAcrossPiecesAndLongOnesCut() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Longer than one piece of the file, then a short one and an unfinished one.
        let long = String(repeating: "a", count: 3_000_000)
        try write("\(long)\nshort\n\nlast")
        var seen: [(Int, Int, Bool)] = []
        let end = forEachLine(of: url, keep: 4_000_000) { line, length, ended in seen.append((line.count, length, ended)) }
        #expect(seen.map(\.0) == [3_000_000, 5, 4])
        #expect(seen.map(\.2) == [true, true, false])
        #expect(end == 3_000_000 + 1 + 6 + 1)

        var cut: [(Int, Int)] = []
        forEachLine(of: url, keep: 1000, head: 10) { line, length, _ in cut.append((line.count, length)) }
        #expect(cut.map(\.0) == [10, 5, 4])
        #expect(cut.map(\.1) == [3_000_000, 5, 4])
    }

    @Test func aFileThatOnlyGrewIsReadFromWhereItStopped() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(asked("first question") + answered("m1", tokens: 10))
        let numbers = TranscriptStatsCache()
        let counts = UsageScanCache()
        #expect(numbers.stats(for: url).tokens == 10)
        #expect(try usage(counts) == [10])

        // The same answer written again in another block is not counted again; a new one is.
        try append(answered("m1", tokens: 10) + asked("and again") + answered("m2", tokens: 5))
        let stats = numbers.stats(for: url)
        #expect(stats.tokens == 15 && stats.messages == 4 && stats.prompt == "first question")
        #expect(stats == readTranscriptStats(at: url))
        #expect(try usage(counts) == [10, 5])
    }

    @Test func aLineStillBeingWrittenIsCountedOnceWhenItIsDone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let whole = asked("question")
        let next = answered("m1", tokens: 7)
        try write(whole + next.dropLast(20))
        let numbers = TranscriptStatsCache()
        #expect(numbers.stats(for: url).messages == 1)
        try append(String(next.suffix(20)))
        let stats = numbers.stats(for: url)
        #expect(stats.messages == 2 && stats.tokens == 7)
    }

    @Test func aFileWrittenAgainIsReadFromTheStart() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(asked("one") + answered("m1", tokens: 10))
        let numbers = TranscriptStatsCache()
        let counts = UsageScanCache()
        _ = numbers.stats(for: url)
        _ = try usage(counts)

        try write(asked("something else altogether, and longer than before it was") + answered("m9", tokens: 3) + asked("more"))
        let stats = numbers.stats(for: url)
        #expect(stats.tokens == 3 && stats.prompt.hasPrefix("something else"))
        #expect(try usage(counts) == [3])
    }

    @Test func whatWasReadIsKeptForTheNextLaunch() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(asked("kept") + answered("m1", tokens: 10))
        let file = folder.appendingPathComponent("cache/conversations.plist")
        let first = TranscriptStatsCache(file: file)
        _ = first.stats(for: url)
        first.save()
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)

        let next = TranscriptStatsCache(file: file)
        #expect(next.known(url)?.prompt == "kept" && next.known(url)?.tokens == 10)

        // A damaged file costs a new read and nothing else.
        try Data("not a list".utf8).write(to: file)
        let damaged = TranscriptStatsCache(file: file)
        #expect(damaged.known(url) == nil)
        #expect(damaged.stats(for: url).tokens == 10)
    }

    @Test func theStartOfAFileGivesWhatWasAskedWithoutItsNumbers() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(#"{"type":"user","cwd":"/work/shop","message":{"content":"Fix the cart"}}"# + "\n" + answered("m1", tokens: 10))
        let peek = peekTranscript(at: url)
        #expect(peek.prompt == "Fix the cart" && peek.cwd == "/work/shop" && peek.partial)
        #expect(peek.tokens == 0 && peek.messages == 0)
    }

    @Test func theQuickListHasEveryConversationAndSaysItsNumbersAreNotRead() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let projects = folder.appendingPathComponent(".claude/projects/-work", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try Data((asked("Fix the cart") + answered("m1", tokens: 10)).utf8).write(to: projects.appendingPathComponent("a.jsonl"))
        let main = AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: folder.path)
        let cache = TranscriptStatsCache()

        let quick = scanTerminalSessions(accounts: [main], home: folder, recorded: [], cache: cache, quick: true)
        #expect(quick.map(\.sessionId) == ["cli_a"])
        #expect(quick.first?.stats?.partial == true && quick.first?.stats?.prompt == "Fix the cart")

        let full = scanTerminalSessions(accounts: [main], home: folder, recorded: [], cache: cache)
        #expect(full.first?.stats?.partial == false && full.first?.stats?.tokens == 10)
    }

    @Test func tokenNumbersComeBackAsTheyWereSaved() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(answered("m1", tokens: 10) + answered("", tokens: 3) + answered("m2", tokens: 5))
        let file = folder.appendingPathComponent("usage.plist")
        let first = UsageScanCache(file: file)
        let read = try usage(first)
        first.save()
        let next = UsageScanCache(file: file)
        #expect(next.count == 1)
        #expect(try usage(next) == read)
        #expect(read == [10, 3, 5])
    }

    @Test func aRecordIsParsedAgainOnlyWhenItsFileChanged() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = folder.appendingPathComponent("local_a.json")
        try Data(#"{"sessionId":"local_a","cliSessionId":"c1","title":"Old"}"#.utf8).write(to: record)
        #expect(readRecords(in: folder).records.map(\.title) == ["Old"])
        try Data(#"{"sessionId":"local_a","cliSessionId":"c1","title":"New name"}"#.utf8).write(to: record)
        #expect(readRecords(in: folder).records.map(\.title) == ["New name"])
        try Data("broken".utf8).write(to: record)
        #expect(readRecords(in: folder).skipped.map(\.reason) == ["not valid JSON"])
    }
}
