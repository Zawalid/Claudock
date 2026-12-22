import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A temp world with a transcripts source folder and a backup destination folder. Never touches the real machine.
private struct TBox {
    let root: URL
    let source: URL
    let destination: URL

    var projects: URL { destination.appendingPathComponent("projects", isDirectory: true) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-tests-\(UUID().uuidString)", isDirectory: true)
        source = root.appendingPathComponent("source", isDirectory: true)
        destination = root.appendingPathComponent("drive", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    func cleanup() {
        // Restore permissions a test may have removed, then remove the temp world.
        chmod(destination.path, 0o755)
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func write(_ relative: String, _ text: String, modified: Date? = nil) throws -> URL {
        let url = source.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        return url
    }

    func backedUp(_ relative: String) -> URL { projects.appendingPathComponent(relative) }

    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func modified(_ url: URL) throws -> Date {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
    }

    /// Every path under `url`, relative to it, sorted. The run's lock file is left out.
    func files(under url: URL) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: url.path) else { return [] }
        return (enumerator.allObjects as? [String] ?? []).filter { !$0.hasSuffix(transcriptLockName) }.sorted()
    }

    func partials() -> [String] { files(under: destination).filter { $0.contains(".partial-") } }

    func plan(availableSpace: (URL) -> Int64? = { _ in nil }) throws -> TranscriptPlan {
        try planTranscriptBackup(source: source, destination: destination, availableSpace: availableSpace)
    }

    @discardableResult
    func run(
        _ plan: TranscriptPlan? = nil,
        options: TranscriptCopyOptions = TranscriptCopyOptions(),
        progress: (Int64, Int64) -> Void = { _, _ in },
        isCancelled: () -> Bool = { false }
    ) throws -> TranscriptResult {
        let plan = try plan ?? self.plan()
        return try runTranscriptBackup(plan, progress: progress, isCancelled: isCancelled, options: options)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    @discardableResult func next() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var value: Bool { lock.withLock { raised } }
    func raise() { lock.withLock { raised = true } }
}

private func posix(_ code: POSIXErrorCode) -> POSIXError { POSIXError(code) }

@Suite struct TranscriptBackupTests {
    @Test func copiesOnlyNewAndChanged() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a/one.jsonl", "one")
        try box.write("b/two.jsonl", "two")
        let first = try box.plan()
        #expect(first.newCount == 2)
        #expect(first.changedCount == 0)
        #expect(first.totalBytes == 6)
        let firstRun = try box.run(first)
        #expect(firstRun.copied == 2)
        #expect(box.text(box.backedUp("a/one.jsonl")) == "one")

        try box.write("a/one.jsonl", "one-changed")
        try box.write("c/three.jsonl", "three")
        // A file only the destination has stays: nothing is ever deleted there.
        try Data("keep".utf8).write(to: box.projects.appendingPathComponent("only-here.jsonl"))

        let second = try box.plan()
        #expect(second.newCount == 1)
        #expect(second.changedCount == 1)
        #expect(second.unchangedCount == 1)
        #expect(second.totalBytes == Int64("one-changed".utf8.count + "three".utf8.count))
        #expect(Set(second.items.map(\.relativePath)) == ["a/one.jsonl", "c/three.jsonl"])
        let result = try box.run(second)
        #expect(result.copied == 2)
        #expect(result.skippedUnchanged == 1)
        #expect(result.failed == 0)
        #expect(result.cancelled == false)
        #expect(result.errors.isEmpty)
        #expect(result.bytesCopied == second.totalBytes)
        #expect(box.text(box.backedUp("a/one.jsonl")) == "one-changed")
        #expect(box.text(box.backedUp("c/three.jsonl")) == "three")
        #expect(box.text(box.backedUp("b/two.jsonl")) == "two")
        #expect(box.text(box.projects.appendingPathComponent("only-here.jsonl")) == "keep")
    }

    @Test func secondRunCopiesNothing() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a/one.jsonl", "one")
        try box.write("b/two.jsonl", "two")
        try box.run()
        let again = try box.plan()
        #expect(again.items.isEmpty)
        #expect(again.unchangedCount == 2)
        #expect(again.totalBytes == 0)
        let result = try box.run(again)
        #expect(result.copied == 0)
        #expect(result.skippedUnchanged == 2)
        #expect(result.bytesCopied == 0)
    }

    @Test func unchangedFileSkippedBySizeAndModificationDate() throws {
        let box = try TBox()
        defer { box.cleanup() }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let file = try box.write("a/one.jsonl", "aaaa", modified: base)
        try box.run()
        // The copy carries the source's modification date, which is what makes later runs idempotent.
        #expect(abs(try box.modified(box.backedUp("a/one.jsonl")).timeIntervalSince(base)) < 0.01)

        // Same size, one second newer: inside the 2 second tolerance, still unchanged.
        try FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(1)], ofItemAtPath: file.path)
        #expect(try box.plan().unchangedCount == 1)
        // Same size, ten seconds newer: changed.
        try Data("bbbb".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(10)], ofItemAtPath: file.path)
        let plan = try box.plan()
        #expect(plan.changedCount == 1)
        try box.run(plan)
        #expect(box.text(box.backedUp("a/one.jsonl")) == "bbbb")
        // A source that is older than its copy is not "changed".
        try FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(-100)], ofItemAtPath: file.path)
        #expect(try box.plan().unchangedCount == 1)
    }

    @Test func changedFileIsReplacedAtomically() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a/one.jsonl", "old")
        try box.run()
        try box.write("a/one.jsonl", "new-and-longer")
        let plan = try box.plan()

        // While the new bytes are being written, the old copy is intact and the new bytes go to a sibling partial.
        let observed = Flag()
        let seenOld = Flag()
        var options = TranscriptCopyOptions()
        options.writer = { fd, buffer in
            if box.text(box.backedUp("a/one.jsonl")) == "old", box.partials().count == 1 { seenOld.raise() }
            observed.raise()
            try writeAll(fd, buffer)
        }
        try box.run(plan, options: options)
        #expect(observed.value)
        #expect(seenOld.value)
        #expect(box.text(box.backedUp("a/one.jsonl")) == "new-and-longer")
        #expect(box.partials().isEmpty)
    }

    @Test func cancelStopsBetweenFiles() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        try box.write("b.jsonl", "b")
        try box.write("c.jsonl", "c")
        let plan = try box.plan()
        let checks = Counter()
        // Asked before each file: the first file is allowed, the second is refused.
        let result = try box.run(plan, isCancelled: { checks.next() >= 2 })
        #expect(result.cancelled)
        #expect(result.copied == 1)
        #expect(box.files(under: box.projects).count == 1)
        #expect(box.partials().isEmpty)
    }

    @Test func reportsProgress() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "12345")
        try box.write("b.jsonl", "1234567")
        try box.write("c.jsonl", "123")
        let plan = try box.plan()
        var calls: [(Int64, Int64)] = []
        try box.run(plan, progress: { calls.append(($0, $1)) })
        #expect(calls.count >= 3)
        #expect(calls.allSatisfy { $0.1 == 15 })
        #expect(zip(calls, calls.dropFirst()).allSatisfy { $0.0 <= $1.0 })
        #expect(calls.last?.0 == 15)
    }

    @Test func missingDestinationFailsBeforeCopying() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        let missing = box.root.appendingPathComponent("not-mounted", isDirectory: true)
        #expect(throws: TranscriptError.destinationMissing) {
            try planTranscriptBackup(source: box.source, destination: missing, availableSpace: { _ in nil })
        }
        #expect(!FileManager.default.fileExists(atPath: missing.path))

        // A destination that goes away between plan and run fails the run before any file is copied.
        let plan = try box.plan()
        try FileManager.default.removeItem(at: box.destination)
        #expect(throws: TranscriptError.destinationMissing) { try box.run(plan) }
        #expect(!FileManager.default.fileExists(atPath: box.destination.path))

        // A file is not a destination folder.
        let file = box.root.appendingPathComponent("a-file")
        try Data("x".utf8).write(to: file)
        #expect(throws: TranscriptError.destinationMissing) {
            try planTranscriptBackup(source: box.source, destination: file, availableSpace: { _ in nil })
        }
    }

    @Test func missingSourceFails() throws {
        let box = try TBox()
        defer { box.cleanup() }
        let missing = box.root.appendingPathComponent("no-such-source")
        #expect(throws: TranscriptError.sourceMissing) {
            try planTranscriptBackup(source: missing, destination: box.destination, availableSpace: { _ in nil })
        }
    }

    @Test func destinationFullLeavesNoPartialFile() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a/one.jsonl", "one")
        let plan = try box.plan()
        var options = TranscriptCopyOptions()
        options.writer = { _, _ in throw posix(.ENOSPC) }
        #expect {
            try box.run(plan, options: options)
        } throws: { error in
            guard case TranscriptError.notEnoughSpace = error else { return false }
            return true
        }
        #expect(box.partials().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.backedUp("a/one.jsonl").path))
    }

    @Test func diskFullStopsTheRunAtOnce() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        try box.write("b.jsonl", "b")
        try box.write("c.jsonl", "c")
        let plan = try box.plan()
        let writes = Counter()
        var options = TranscriptCopyOptions()
        options.writer = { fd, buffer in
            if writes.next() == 2 { throw posix(.ENOSPC) }
            try writeAll(fd, buffer)
        }
        #expect {
            try box.run(plan, options: options)
        } throws: { error in
            guard case TranscriptError.notEnoughSpace = error else { return false }
            return true
        }
        #expect(writes.value == 2)
        #expect(box.files(under: box.projects) == ["a.jsonl"])
        #expect(box.partials().isEmpty)
    }

    @Test func otherCopyErrorsAreCollectedAndTheRunContinues() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        try box.write("b.jsonl", "b")
        try box.write("c.jsonl", "c")
        let plan = try box.plan()
        let writes = Counter()
        var options = TranscriptCopyOptions()
        options.writer = { fd, buffer in
            if writes.next() == 2 { throw posix(.EIO) }
            try writeAll(fd, buffer)
        }
        let result = try box.run(plan, options: options)
        #expect(result.copied == 2)
        #expect(result.failed == 1)
        #expect(result.errors.count == 1)
        #expect(result.errors[0].hasPrefix("b.jsonl"))
        #expect(box.files(under: box.projects) == ["a.jsonl", "c.jsonl"])
        #expect(box.partials().isEmpty)
    }

    @Test func sourceIsNeverModified() throws {
        let box = try TBox()
        defer { box.cleanup() }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        try box.write("a/one.jsonl", "one", modified: base)
        try box.write("b/two.jsonl", "two-two", modified: base.addingTimeInterval(5))
        func state() throws -> [String: (Data, Date)] {
            var result: [String: (Data, Date)] = [:]
            for name in box.files(under: box.source) {
                let url = box.source.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                if isDirectory.boolValue { result[name + "/"] = (Data(), try box.modified(url)); continue }
                result[name] = (try Data(contentsOf: url), try box.modified(url))
            }
            return result
        }
        let before = try state()
        try box.run()
        try box.write("a/one.jsonl", "one-two", modified: base.addingTimeInterval(60))
        let mid = try state()
        try box.run()
        let after = try state()
        #expect(Set(before.keys) == Set(after.keys))
        for (name, value) in mid { #expect(after[name]?.0 == value.0 && after[name]?.1 == value.1, "\(name)") }
        for (name, value) in before where name == "b/two.jsonl" || name == "b/" {
            #expect(after[name]?.0 == value.0 && after[name]?.1 == value.1, "\(name)")
        }
    }

    @Test func symlinksAreSkippedAndCounted() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("real.jsonl", "real")
        let outside = box.root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("s.jsonl"))
        try FileManager.default.createSymbolicLink(at: box.source.appendingPathComponent("link.jsonl"), withDestinationURL: outside.appendingPathComponent("s.jsonl"))
        try FileManager.default.createSymbolicLink(at: box.source.appendingPathComponent("linked-dir"), withDestinationURL: outside)
        let plan = try box.plan()
        #expect(plan.skippedLinks == 2)
        #expect(plan.items.map(\.relativePath) == ["real.jsonl"])
        try box.run(plan)
        #expect(box.files(under: box.projects) == ["real.jsonl"])
    }

    @Test func aSymlinkedSourceRootIsFollowed() throws {
        // A copy's projects folder is often a link to the main one; the root itself must work.
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        let link = box.root.appendingPathComponent("projects-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.source)
        let plan = try planTranscriptBackup(source: link, destination: box.destination, availableSpace: { _ in nil })
        #expect(plan.items.map(\.relativePath) == ["a.jsonl"])
        #expect(plan.skippedLinks == 0)
    }

    @Test func dsStoreIsSkipped() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        try box.write("sub/.DS_Store", "junk")
        let plan = try box.plan()
        #expect(plan.items.map(\.relativePath) == ["a.jsonl"])
        #expect(plan.skippedLinks == 0)
    }

    @Test func destinationInsideSourceIsRefused() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        let inside = box.source.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        #expect(throws: TranscriptError.destinationInsideSource) {
            try planTranscriptBackup(source: box.source, destination: inside, availableSpace: { _ in nil })
        }
        #expect(throws: TranscriptError.destinationInsideSource) {
            try planTranscriptBackup(source: box.source, destination: box.source, availableSpace: { _ in nil })
        }
        // Reached through a link, the resolved path still counts.
        let link = box.root.appendingPathComponent("drive-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inside)
        #expect(throws: TranscriptError.destinationInsideSource) {
            try planTranscriptBackup(source: box.source, destination: link, availableSpace: { _ in nil })
        }
        #expect(box.files(under: inside).isEmpty)
    }

    @Test func sourceInsideDestinationIsRefused() throws {
        let box = try TBox()
        defer { box.cleanup() }
        let nested = box.destination.appendingPathComponent("transcripts", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: nested.appendingPathComponent("a.jsonl"))
        #expect(throws: TranscriptError.sourceInsideDestination) {
            try planTranscriptBackup(source: nested, destination: box.destination, availableSpace: { _ in nil })
        }
    }

    @Test func leftoverPartialCleanupIsLimitedToTheNamingPattern() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a/one.jsonl", "one")
        let folder = box.projects.appendingPathComponent("a", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mine = folder.appendingPathComponent("one.jsonl.partial-\(UUID().uuidString)")
        let notUUID = folder.appendingPathComponent("one.jsonl.partial-abc")
        let noSuffix = folder.appendingPathComponent("two.partial")
        let outsideProjects = box.destination.appendingPathComponent("z.jsonl.partial-\(UUID().uuidString)")
        let ordinary = folder.appendingPathComponent("keep.jsonl")
        for url in [mine, notUUID, noSuffix, outsideProjects, ordinary] { try Data("x".utf8).write(to: url) }
        // A symlink named like a partial is not ours either.
        let linkNamed = folder.appendingPathComponent("link.partial-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: linkNamed, withDestinationURL: ordinary)

        try box.run()
        #expect(!FileManager.default.fileExists(atPath: mine.path))
        for url in [notUUID, noSuffix, outsideProjects, ordinary] {
            #expect(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent)")
        }
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: linkNamed.path)) != nil)
        #expect(box.text(box.backedUp("a/one.jsonl")) == "one")
    }

    @Test func largeFilesAreCopiedInChunksAndCancelBetweenChunks() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("big.jsonl", String(repeating: "x", count: 20))
        let plan = try box.plan()
        let cancel = Flag()
        var options = TranscriptCopyOptions()
        options.bigFileBytes = 8
        options.chunkBytes = 4
        options.writer = { fd, buffer in
            try writeAll(fd, buffer)
            cancel.raise()
        }
        var progress: [Int64] = []
        let result = try box.run(plan, options: options, progress: { done, _ in progress.append(done) }, isCancelled: { cancel.value })
        #expect(result.cancelled)
        #expect(result.copied == 0)
        #expect(progress == [4])
        #expect(box.partials().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.backedUp("big.jsonl").path))

        // Without the cancel, every chunk reports and the file lands whole.
        var chunks: [Int64] = []
        var plain = TranscriptCopyOptions()
        plain.bigFileBytes = 8
        plain.chunkBytes = 4
        let done = try box.run(plan, options: plain, progress: { value, _ in chunks.append(value) })
        #expect(done.copied == 1)
        #expect(chunks == [4, 8, 12, 16, 20, 20])
        #expect(box.text(box.backedUp("big.jsonl"))?.count == 20)
    }

    @Test func aSourceThatChangesDuringTheCopyIsRetriedOnce() throws {
        let box = try TBox()
        defer { box.cleanup() }
        let file = try box.write("live.jsonl", "line one\n")
        let plan = try box.plan()
        let writes = Counter()
        var options = TranscriptCopyOptions()
        options.writer = { fd, buffer in
            try writeAll(fd, buffer)
            // The live session appends while the first attempt is running.
            if writes.next() == 1 {
                let handle = try FileHandle(forWritingTo: file)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data("line two\n".utf8))
                try handle.close()
            }
        }
        let result = try box.run(plan, options: options)
        #expect(result.copied == 1)
        #expect(result.failed == 0)
        #expect(box.text(box.backedUp("live.jsonl")) == "line one\nline two\n")
        #expect(writes.value == 2)
        #expect(box.partials().isEmpty)
    }

    @Test func aSourceThatKeepsChangingIsReportedAsFailed() throws {
        let box = try TBox()
        defer { box.cleanup() }
        let file = try box.write("live.jsonl", "line one\n")
        let plan = try box.plan()
        var options = TranscriptCopyOptions()
        options.writer = { fd, buffer in
            try writeAll(fd, buffer)
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("more\n".utf8))
            try handle.close()
        }
        let result = try box.run(plan, options: options)
        #expect(result.copied == 0)
        #expect(result.failed == 1)
        #expect(result.errors.count == 1)
        #expect(result.errors[0].contains("changed while it was being copied"))
        #expect(result.errors[0].contains("next run"))
        #expect(!FileManager.default.fileExists(atPath: box.backedUp("live.jsonl").path))
        #expect(box.partials().isEmpty)
    }

    @Test func notEnoughSpaceIsCheckedWithAOneGiBMargin() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "0123456789")
        let margin: Int64 = 1024 * 1024 * 1024
        #expect(throws: TranscriptError.notEnoughSpace(needed: 10 + margin, available: 100)) {
            try box.plan(availableSpace: { _ in 100 })
        }
        // Exactly enough passes; an unreadable capacity skips the check.
        #expect(try box.plan(availableSpace: { _ in 10 + margin }).items.count == 1)
        #expect(try box.plan(availableSpace: { _ in nil }).items.count == 1)
        // Nothing to copy never fails on space.
        try box.run()
        #expect(try box.plan(availableSpace: { _ in 0 }).items.isEmpty)
    }

    @Test func aReadOnlyDestinationIsRefused() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        try #require(chmod(box.destination.path, 0o555) == 0)
        #expect(throws: TranscriptError.destinationNotWritable) { try box.plan() }
        #expect(box.files(under: box.destination).isEmpty)
    }

    @Test func aDestinationProjectsLinkIsRefused() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        let elsewhere = box.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.projects, withDestinationURL: elsewhere)
        #expect(throws: TranscriptError.destinationNotWritable) { try box.plan() }
        #expect(box.files(under: elsewhere).isEmpty)
    }

    @Test func aLinkedFolderInsideTheDestinationNeverLeadsOutOfIt() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a/one.jsonl", "one")
        let elsewhere = box.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: box.projects, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.projects.appendingPathComponent("a"), withDestinationURL: elsewhere)
        let result = try box.run()
        #expect(result.failed == 1)
        #expect(result.copied == 0)
        #expect(box.files(under: elsewhere).isEmpty)
    }

    @Test func foldersAreMadeOneComponentAtATimeAndNeverThroughALink() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a/b/x.jsonl", "x")
        try box.write("ok/y.jsonl", "y")
        let elsewhere = box.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: box.projects, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.projects.appendingPathComponent("a"), withDestinationURL: elsewhere)
        let result = try box.run()
        // The item below the link is refused and nothing at all is created in the folder the link points to.
        #expect(result.failed == 1)
        #expect(result.errors[0].hasPrefix("a/b/x.jsonl"))
        #expect(result.copied == 1)
        #expect(box.files(under: elsewhere).isEmpty)
        #expect(box.text(box.backedUp("ok/y.jsonl")) == "y")
        // The same holds when the link is deeper, and when the folder is a plain file.
        try FileManager.default.createDirectory(at: box.projects.appendingPathComponent("deep"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.projects.appendingPathComponent("deep/c"), withDestinationURL: elsewhere)
        try Data("file".utf8).write(to: box.projects.appendingPathComponent("plain"))
        try box.write("deep/c/d/z.jsonl", "z")
        try box.write("plain/q.jsonl", "q")
        let again = try box.run()
        #expect(again.failed == 3)
        #expect(box.files(under: elsewhere).isEmpty)
        #expect(box.text(box.projects.appendingPathComponent("plain")) == "file")
    }

    @Test func aSecondRunWhileTheLockIsHeldIsRefused() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        let plan = try box.plan()
        try FileManager.default.createDirectory(at: box.projects, withIntermediateDirectories: true)
        let lockPath = box.projects.appendingPathComponent(transcriptLockName).path
        let held = open(lockPath, O_RDWR | O_CREAT, 0o600)
        try #require(held >= 0)
        try #require(flock(held, LOCK_EX | LOCK_NB) == 0)
        // A leftover partial must survive a refused run: the lock comes before the cleanup.
        let partial = box.projects.appendingPathComponent("x.jsonl.partial-\(UUID().uuidString)")
        try Data("p".utf8).write(to: partial)
        #expect(throws: TranscriptError.backupAlreadyRunning) { try box.run(plan) }
        #expect(FileManager.default.fileExists(atPath: partial.path))
        #expect(box.files(under: box.projects).filter { !$0.contains(".partial-") }.isEmpty)
        close(held)

        let result = try box.run(plan)
        #expect(result.copied == 1)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        // The lock file stays, and a run never lets it be copied over from the source.
        #expect(FileManager.default.fileExists(atPath: lockPath))
    }

    @Test func theLockIsHeldForTheWholeRunAndReleasedAfterwards() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        let lockPath = box.projects.appendingPathComponent(transcriptLockName).path
        var heldDuringCopy = false
        var options = TranscriptCopyOptions()
        options.writer = { fd, buffer in
            let probe = open(lockPath, O_RDWR)
            if probe >= 0 {
                heldDuringCopy = flock(probe, LOCK_EX | LOCK_NB) != 0
                close(probe)
            }
            try writeAll(fd, buffer)
        }
        try box.run(options: options)
        #expect(heldDuringCopy)
        let probe = open(lockPath, O_RDWR)
        defer { close(probe) }
        #expect(flock(probe, LOCK_EX | LOCK_NB) == 0)
    }

    @Test func theLockFileAndPartialNamedSourceFilesAreSkippedByThePlan() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a.jsonl", "a")
        try box.write(transcriptLockName, "not mine")
        try box.write("sub/\(transcriptLockName)", "not mine")
        try box.write("b.jsonl.partial-\(UUID().uuidString)", "half")
        try box.write("c.partial-nope", "kept: not our pattern")
        let plan = try box.plan()
        #expect(plan.items.map(\.relativePath) == ["a.jsonl", "c.partial-nope"])
        #expect(plan.skippedPartials == 1)
        #expect(plan.skippedLinks == 0)
        try box.run(plan)
        #expect(box.files(under: box.projects) == ["a.jsonl", "c.partial-nope"])
    }

    @Test func aFullDiskWhileMakingAFolderStopsTheRun() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("a/one.jsonl", "one")
        try box.write("b/two.jsonl", "two")
        let plan = try box.plan()
        let errors: [any Error] = [
            POSIXError(.ENOSPC), POSIXError(.EDQUOT), CocoaError(.fileWriteOutOfSpace),
            NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
                NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)),
            ]),
        ]
        for error in errors {
            // The first folder below projects fails; the projects folder itself is made normally.
            var options = TranscriptCopyOptions()
            options.makeFolder = { path in
                if path.hasSuffix("/a") || path.hasSuffix("/b") { throw error }
                try makeOneFolder(path)
            }
            #expect {
                try box.run(plan, options: options)
            } throws: { thrown in
                guard case TranscriptError.notEnoughSpace = thrown else { return false }
                return true
            }
        }
        #expect(box.partials().isEmpty)
        // A full disk while making the projects folder itself is the same refusal.
        var options = TranscriptCopyOptions()
        options.makeFolder = { _ in throw POSIXError(.ENOSPC) }
        #expect {
            try box.run(plan, options: options)
        } throws: { thrown in
            guard case TranscriptError.notEnoughSpace = thrown else { return false }
            return true
        }
        // Other folder errors are per-file failures.
        var other = TranscriptCopyOptions()
        other.makeFolder = { path in
            if path.hasSuffix("/a") { throw POSIXError(.EACCES) }
            try makeOneFolder(path)
        }
        let result = try box.run(plan, options: other)
        #expect(result.failed == 1)
        #expect(result.copied == 1)
    }

    @Test func aPlanItemThatEscapesTheDestinationIsRefused() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try Data("x".utf8).write(to: box.root.appendingPathComponent("outside.jsonl"))
        let plan = TranscriptPlan(
            source: box.source, destination: box.destination,
            items: [TranscriptItem(relativePath: "../../outside.jsonl", size: 1, change: .new)],
            totalBytes: 1, newCount: 1, changedCount: 0, unchangedCount: 0, skippedLinks: 0, warnings: []
        )
        let result = try box.run(plan)
        #expect(result.failed == 1)
        #expect(result.copied == 0)
        #expect(box.text(box.root.appendingPathComponent("outside.jsonl")) == "x")
        #expect(box.files(under: box.destination) == ["projects"])
    }

    @Test func nestedFoldersAreCreatedOnlyInsideTheDestination() throws {
        let box = try TBox()
        defer { box.cleanup() }
        try box.write("-Users-me-proj/deep/er/one.jsonl", "one")
        try box.run()
        #expect(box.files(under: box.destination) == [
            "projects", "projects/-Users-me-proj", "projects/-Users-me-proj/deep",
            "projects/-Users-me-proj/deep/er", "projects/-Users-me-proj/deep/er/one.jsonl",
        ])
    }
}

// MARK: - The backup command

private struct CommandBox {
    let box: RunnerBox
    let drive: URL
    let transcripts: URL

    init() throws {
        box = try RunnerBox()
        drive = box.root.appendingPathComponent("drive", isDirectory: true)
        transcripts = box.root.appendingPathComponent("transcripts-drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
    }

    func cleanup() { box.cleanup() }

    func run(_ command: Command, cancelled: @escaping @Sendable () -> Bool = { false }) -> (status: Int32, out: Collected) {
        let collected = Collected()
        var context = box.context()
        context.isCancelled = cancelled
        let status = runCommand(command, context: context, output: collected.output)
        return (status, collected)
    }

    var transcriptFile: URL { transcripts.appendingPathComponent("projects/p/cli-one.jsonl") }
}

@Suite struct BackupCommandTests {
    @Test func parsesTheBackupArguments() throws {
        #expect(try parseArguments(["backup", "--to", "/d"]) == .backup(to: "/d", transcripts: nil, dryRun: false, quiet: false))
        #expect(try parseArguments(["backup", "--to", "/d", "--transcripts", "/t", "--dry-run", "--quiet"])
            == .backup(to: "/d", transcripts: "/t", dryRun: true, quiet: true))
        #expect(try parseArguments(["backup", "--dry-run", "--transcripts", "/t", "--to", "/d"])
            == .backup(to: "/d", transcripts: "/t", dryRun: true, quiet: false))
        #expect(throws: UsageError.self) { try parseArguments(["backup"]) }
        #expect(throws: UsageError.self) { try parseArguments(["backup", "--to"]) }
        #expect(throws: UsageError.self) { try parseArguments(["backup", "--to", "/d", "--transcripts"]) }
        #expect(throws: UsageError.self) { try parseArguments(["backup", "--to", "/d", "--bogus"]) }
        #expect(usageText.contains("backup --to <dir>"))
        #expect(usageText.contains("2 refusal"))
    }

    @Test func backupWritesASnapshotAndCopiesTranscripts() throws {
        let world = try CommandBox()
        defer { world.cleanup() }
        try world.box.addSession("one", to: world.box.alphaSessions)
        let first = world.run(.backup(to: world.drive.path, transcripts: world.transcripts.path, dryRun: false, quiet: false))
        #expect(first.status == 0)
        #expect(listSnapshots(in: world.drive).count == 1)
        #expect(first.out.outText.contains("snapshot: "))
        #expect(first.out.outText.contains("transcripts: 1 new, 0 changed, 0 unchanged"))
        #expect(try world.box.names(in: world.transcripts.appendingPathComponent("projects/p")) == ["cli-one.jsonl"])
        #expect(first.out.outText.contains("transcripts: copied 1, unchanged 0, failed 0"))

        let second = world.run(.backup(to: world.drive.path, transcripts: world.transcripts.path, dryRun: false, quiet: false))
        #expect(second.status == 0)
        #expect(second.out.outText.contains("transcripts: nothing to copy, 1 unchanged"))
    }

    @Test func backupWithoutTranscriptsOnlyWritesTheSnapshot() throws {
        let world = try CommandBox()
        defer { world.cleanup() }
        try world.box.addSession("one", to: world.box.alphaSessions)
        let result = world.run(.backup(to: world.drive.path, transcripts: nil, dryRun: false, quiet: false))
        #expect(result.status == 0)
        #expect(listSnapshots(in: world.drive).count == 1)
        #expect(!result.out.outText.contains("transcripts"))
        #expect(try world.box.names(in: world.transcripts).isEmpty)
    }

    @Test func dryRunWritesNothing() throws {
        let world = try CommandBox()
        defer { world.cleanup() }
        try world.box.addSession("one", to: world.box.alphaSessions)
        let result = world.run(.backup(to: world.drive.path, transcripts: world.transcripts.path, dryRun: true, quiet: false))
        #expect(result.status == 0)
        #expect(try world.box.names(in: world.drive).isEmpty)
        #expect(try world.box.names(in: world.transcripts).isEmpty)
        #expect(result.out.outText.contains("dry run: snapshot would hold"))
        #expect(result.out.outText.contains("transcripts: 1 new, 0 changed, 0 unchanged"))
        #expect(result.out.outText.contains("dry run: nothing written"))
        // A dry run also leaves the plan's destination alone when it does not exist yet.
        let missing = world.box.root.appendingPathComponent("not-mounted")
        let failing = world.run(.backup(to: world.drive.path, transcripts: missing.path, dryRun: true, quiet: false))
        #expect(failing.status == 2)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func aMissingTranscriptsDestinationIsAnErrorAndIsNotCreated() throws {
        let world = try CommandBox()
        defer { world.cleanup() }
        try world.box.addSession("one", to: world.box.alphaSessions)
        let missing = world.box.root.appendingPathComponent("not-mounted")
        let result = world.run(.backup(to: world.drive.path, transcripts: missing.path, dryRun: false, quiet: false))
        #expect(result.status == 2)
        #expect(result.out.errText.contains("error:"))
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func aCancelledRunStopsAndExitsWithOne() throws {
        let world = try CommandBox()
        defer { world.cleanup() }
        try world.box.addSession("one", to: world.box.alphaSessions)
        let result = world.run(.backup(to: world.drive.path, transcripts: world.transcripts.path, dryRun: false, quiet: false), cancelled: { true })
        #expect(result.status == 1)
        #expect(result.out.errText.contains("cancelled"))
        #expect(!FileManager.default.fileExists(atPath: world.transcriptFile.path))
    }

    @Test func aFailedCopyGivesExitOne() throws {
        let world = try CommandBox()
        defer { world.cleanup() }
        try world.box.addSession("one", to: world.box.alphaSessions)
        // The transcript cannot be read: the item fails, the run goes on, the exit code is 1.
        let transcript = world.box.home.appendingPathComponent(".claude/projects/p/cli-one.jsonl")
        try #require(chmod(transcript.path, 0o000) == 0)
        defer { chmod(transcript.path, 0o644) }
        let result = world.run(.backup(to: world.drive.path, transcripts: world.transcripts.path, dryRun: false, quiet: false))
        #expect(result.status == 1)
        #expect(result.out.outText.contains("failed 1"))
        #expect(result.out.errText.contains("cli-one.jsonl"))
    }

    @Test func destinationRefusalsExitTwoAndOtherErrorsExitOne() throws {
        let world = try CommandBox()
        defer { world.cleanup() }
        try world.box.addSession("one", to: world.box.alphaSessions)
        let projects = world.box.home.appendingPathComponent(".claude/projects", isDirectory: true)
        func backup(_ transcripts: String) -> Int32 {
            world.run(.backup(to: world.drive.path, transcripts: transcripts, dryRun: false, quiet: true)).status
        }
        // Inside the source, and the source inside the destination: refusals.
        let inside = projects.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        #expect(backup(inside.path) == 2)
        #expect(backup(world.box.home.appendingPathComponent(".claude").path) == 2)
        // Not writable: refusal.
        try #require(chmod(world.transcripts.path, 0o555) == 0)
        #expect(backup(world.transcripts.path) == 2)
        chmod(world.transcripts.path, 0o755)
        // Another backup holds the destination's lock: refusal.
        try FileManager.default.createDirectory(at: world.transcripts.appendingPathComponent("projects"), withIntermediateDirectories: true)
        let held = open(world.transcripts.appendingPathComponent("projects/\(transcriptLockName)").path, O_RDWR | O_CREAT, 0o600)
        try #require(held >= 0)
        try #require(flock(held, LOCK_EX | LOCK_NB) == 0)
        let locked = world.run(.backup(to: world.drive.path, transcripts: world.transcripts.path, dryRun: false, quiet: true))
        #expect(locked.status == 2)
        #expect(locked.out.errText.contains("already running"))
        close(held)
        #expect(backup(world.transcripts.path) == 0)
        // A missing transcripts folder at the source is a plain error, not a refusal.
        try FileManager.default.removeItem(at: projects)
        #expect(backup(world.transcripts.path) == 1)
    }

    @Test func noDefaultAccountIsAnError() throws {
        let world = try CommandBox()
        defer { world.cleanup() }
        var alpha = world.box.alpha
        alpha.isDefault = false
        try saveConfig(AppConfig(accounts: [alpha, world.box.beta]), to: world.box.support.appendingPathComponent("config.json"))
        let result = world.run(.backup(to: world.drive.path, transcripts: world.transcripts.path, dryRun: false, quiet: false))
        #expect(result.status == 1)
        #expect(result.out.errText.contains("no default account"))
    }
}
