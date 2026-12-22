import Foundation
import Testing
@testable import ClaudeAccountsCore

/// `performSync`, the structured form of the `sync` command that the window uses.
@Suite struct PerformSyncTests {
    @Test func dryRunReportsEachPairWithoutWriting() throws {
        let box = try RunnerBox(betaLayoutAuto: true)
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)
        try box.addSession("two", to: box.alphaSessions)
        var sessions: [(String, Int, Int, Bool)] = []
        var layouts: [LayoutPlan] = []

        let summary = try performSync(
            SyncOptions(dryRun: true, target: "beta"), accounts: [box.alpha, box.beta], context: box.context()
        ) { event in
            switch event.kind {
            case .sessions(let adds, let refreshes, let running):
                sessions.append((event.source?.id ?? "", adds, refreshes, running))
            case .layout(let plan, _):
                layouts.append(plan)
            default:
                break
            }
        }

        #expect(sessions.count == 1)
        #expect(sessions.first?.0 == "alpha")
        #expect(sessions.first?.1 == 2)
        #expect(sessions.first?.3 == false)
        #expect(layouts.first?.missingSections == ["Gone"])
        #expect(summary.backupStamp == nil)
        #expect(box.backupFolders().isEmpty)
        #expect(try box.names(in: box.betaSessions).isEmpty)
    }

    @Test func realRunReturnsTheBackupStamp() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        try box.addSession("one", to: box.alphaSessions)

        let summary = try performSync(
            SyncOptions(target: "beta"), accounts: [box.alpha, box.beta], context: box.context()
        ) { _ in }

        #expect(summary.written == 1)
        #expect(summary.failed == 0)
        let stamp = try #require(summary.backupStamp)
        #expect(box.backupFolders() == [stamp])
        #expect(try box.names(in: box.betaSessions) == ["local_one.json"])
    }

    @Test func unknownTargetThrows() throws {
        let box = try RunnerBox()
        defer { box.cleanup() }
        #expect(throws: (any Error).self) {
            try performSync(SyncOptions(target: "nobody"), accounts: [box.alpha, box.beta], context: box.context()) { _ in }
        }
    }
}
