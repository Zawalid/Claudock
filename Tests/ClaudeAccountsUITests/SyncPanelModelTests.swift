import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct SyncPanelModelTests {
    @Test func syncPanelShowsPlanBeforeApply() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        try box.addSession("s2", to: box.alphaSessions)
        let panel = SyncPanelModel(dependencies: box.dependencies())

        // No plan shown yet: the button is off and a sync does nothing.
        #expect(panel.canSyncNow == false)
        await panel.syncNow()
        #expect(box.records(in: box.betaSessions).isEmpty)

        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])

        let plan = try #require(panel.plan)
        #expect(plan.destinationId == "beta")
        #expect(plan.sources.map(\.sourceId) == ["alpha"])
        #expect(plan.sources.first?.adds == 2)
        #expect(panel.canSyncNow)
        #expect(box.records(in: box.betaSessions).isEmpty)
    }

    @Test func syncNowIsDisabledWhileCopyRunning() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        let lister = ProbeLister(["1 /usr/sbin/cfprefsd", box.processLine(for: box.beta)])
        let panel = SyncPanelModel(dependencies: box.dependencies(lister: lister))

        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])

        #expect(panel.plan?.sources.first?.adds == 1)
        #expect(panel.canSyncNow == false)
        #expect(panel.syncDisabledReason == "Quit Beta first: Claude cannot be changed while it is open")
        await panel.syncNow()
        #expect(box.records(in: box.betaSessions).isEmpty)
    }

    @Test func unverifiedRunningStateDisablesSyncNow() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        let panel = SyncPanelModel(dependencies: box.dependencies(lister: FailingLister()))

        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])

        #expect(panel.plan != nil)
        #expect(panel.canSyncNow == false)
        #expect(panel.syncDisabledReason?.contains("Cannot tell whether Beta is open") == true)
    }

    @Test func runningIsCheckedAgainRightBeforeApplying() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        let lister = ProbeLister()
        let panel = SyncPanelModel(dependencies: box.dependencies(lister: lister))
        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])
        #expect(panel.canSyncNow)

        lister.set(["1 /usr/sbin/cfprefsd", box.processLine(for: box.beta)])
        await panel.syncNow()

        #expect(box.records(in: box.betaSessions).isEmpty)
        #expect(panel.canSyncNow == false)
        #expect(panel.syncDisabledReason == "Quit Beta first: Claude cannot be changed while it is open")
    }

    @Test func planListsEverySource() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let gamma = try box.makeGamma()
        try box.writeConfig([box.alpha, box.beta, gamma.copy])
        try box.addSession("s1", to: box.alphaSessions)
        try box.addSession("g1", to: gamma.sessions)
        try box.addSession("g2", to: gamma.sessions)
        let panel = SyncPanelModel(dependencies: box.dependencies())

        await panel.show(destination: "beta", accounts: [box.alpha, box.beta, gamma.copy])

        let plan = try #require(panel.plan)
        #expect(plan.sources.map(\.sourceId) == ["alpha", "gamma"])
        #expect(plan.sources.map(\.adds) == [1, 2])
        #expect(plan.sources.map(\.sourceLabel) == ["Alpha", "Gamma"])
    }

    @Test func missingSectionsAreShownAsSomethingToDo() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        let accounts = try box.writeSectionLayouts()
        let panel = SyncPanelModel(dependencies: box.dependencies())

        await panel.show(destination: "beta", accounts: [accounts.alpha, accounts.beta])

        let plan = try #require(panel.plan)
        let layout = try #require(plan.sources.first?.layout)
        #expect(layout.missingSections == ["Atlas"])
        #expect(layout.assignmentsChanged == 1)
        #expect(plan.missingSectionsText == "Create these sections in Beta: Atlas")
    }

    @Test func realSyncWritesRecordsAndUndoRestoresThem() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        try box.addSession("s2", to: box.alphaSessions)
        var refreshed = 0
        let panel = SyncPanelModel(dependencies: box.dependencies())
        panel.afterChange = { refreshed += 1 }
        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])

        await panel.syncNow()

        #expect(box.records(in: box.betaSessions) == ["local_s1.json", "local_s2.json"])
        let result = try #require(panel.result)
        #expect(result.summary == "2 written, 0 failed")
        let stamp = try #require(result.stamp)
        #expect(refreshed == 1)
        // The plan is computed again after the run: nothing is left to do.
        #expect(panel.plan?.hasWork == false)

        let candidate = try #require(panel.undoCandidate)
        #expect(candidate.stamp == stamp)
        #expect(candidate.createdHere)
        panel.requestUndo()
        await panel.confirmUndo()

        #expect(box.records(in: box.betaSessions).isEmpty)
        #expect(box.trashedNames() == ["local_s1.json", "local_s2.json"])
        #expect(panel.undoMessage?.contains("removed 2") == true)
        #expect(refreshed == 2)
    }

    @Test func undoNeverOffersAnUndoneBackupAgain() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let older = try box.addSession("old", to: box.betaSessions)
        try box.writeBackup(stamp: "20261201-100000", added: [older.path])
        try box.addSession("s1", to: box.alphaSessions)
        let panel = SyncPanelModel(dependencies: box.dependencies())
        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])
        await panel.syncNow()
        let stamp = try #require(panel.result?.stamp)
        #expect(panel.undoCandidate?.stamp == stamp)

        panel.requestUndo()
        await panel.confirmUndo()

        #expect(box.records(in: box.betaSessions) == ["local_old.json"])
        // The undone run is not offered again; the older backup is.
        #expect(panel.undoCandidate?.stamp == "20261201-100000")
        #expect(panel.undoCandidate?.createdHere == false)

        // A fresh panel (as after a relaunch) does not offer it either.
        let later = SyncPanelModel(dependencies: box.dependencies())
        await later.show(destination: "beta", accounts: [box.alpha, box.beta])
        #expect(later.undoCandidate?.stamp == "20261201-100000")
    }

    @Test func undoCandidateIsNilOnceTheOnlyBackupIsUndone() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        let panel = SyncPanelModel(dependencies: box.dependencies())
        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])
        await panel.syncNow()
        panel.requestUndo()
        await panel.confirmUndo()

        #expect(panel.undoCandidate == nil)
        panel.requestUndo()
        #expect(panel.pendingUndo == nil)
    }

    @Test func undoRequiresConfirmation() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        let panel = SyncPanelModel(dependencies: box.dependencies())
        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])
        await panel.syncNow()
        #expect(box.records(in: box.betaSessions) == ["local_s1.json"])

        // Confirming without having asked does nothing.
        await panel.confirmUndo()
        #expect(box.records(in: box.betaSessions) == ["local_s1.json"])

        panel.requestUndo()
        let pending = try #require(panel.pendingUndo)
        #expect(pending.details.contains("1 added file"))
        #expect(box.records(in: box.betaSessions) == ["local_s1.json"])
        panel.cancelUndo()
        #expect(panel.pendingUndo == nil)
        await panel.confirmUndo()
        #expect(box.records(in: box.betaSessions) == ["local_s1.json"])
    }

    @Test func undoOffersTheNewestBackupThatTouchedTheAccount() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let record = try box.addSession("s1", to: box.betaSessions)
        let other = try box.addSession("o1", to: box.alphaSessions)
        try box.writeBackup(stamp: "20261210-100000", added: [record.path])
        try box.writeBackup(stamp: "20261211-100000", added: [other.path])
        let panel = SyncPanelModel(dependencies: box.dependencies())

        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])

        #expect(panel.undoCandidate?.stamp == "20261210-100000")
        #expect(panel.undoCandidate?.createdHere == false)
    }

    @Test func aNewerRunThatTouchedTheAccountWinsOverOneCreatedHere() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        let panel = SyncPanelModel(dependencies: box.dependencies())
        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])
        await panel.syncNow()
        let mine = try #require(panel.result?.stamp)
        #expect(panel.undoCandidate?.stamp == mine)
        #expect(panel.undoCandidate?.createdHere == true)

        // A launcher or terminal run touched the same account later.
        let record = box.betaSessions.appendingPathComponent("local_s1.json")
        try box.writeBackup(stamp: "29991231-100000", added: [record.path])
        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])

        #expect(panel.undoCandidate?.stamp == "29991231-100000")
        #expect(panel.undoCandidate?.createdHere == false)
        #expect(panel.undoCandidate?.details.contains("another run") == true)
    }

    @Test func theBackupAnUndoTookIsNotOfferedAsTheNextUndo() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let record = try box.addSession("s1", to: box.betaSessions)
        try "changed".write(to: record, atomically: true, encoding: .utf8)
        // A run that refreshed the record: undoing it overwrites the current content, which is backed up first.
        let folder = box.backups.appendingPathComponent("20261210-100000/files", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = folder.appendingPathComponent("local_s1.json")
        try "original".write(to: saved, atomically: true, encoding: .utf8)
        let manifest = BackupManifest(stamp: "20261210-100000", added: [], refreshed: [.init(path: record.path, backup: saved.path)])
        try JSONEncoder().encode(manifest).write(to: box.backups.appendingPathComponent("20261210-100000/manifest.json"))
        let panel = SyncPanelModel(dependencies: box.dependencies())
        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])
        #expect(panel.undoCandidate?.stamp == "20261210-100000")

        panel.requestUndo()
        await panel.confirmUndo()

        #expect(try String(contentsOf: record, encoding: .utf8) == "original")
        #expect(panel.undoMessage?.contains("undo-20261210-100000") == true)
        #expect(panel.undoCandidate == nil)
    }

    @Test func selectionChangeDiscardsStalePlan() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        try box.addSession("b1", to: box.betaSessions)
        let lister = GatedLister()
        let panel = SyncPanelModel(dependencies: box.dependencies(lister: lister))
        lister.holdNextCall()

        let slow = Task { await panel.show(destination: "beta", accounts: [box.alpha, box.beta]) }
        try await waitUntil("planning for beta started") { lister.callCount >= 1 }
        await panel.show(destination: "alpha", accounts: [box.alpha, box.beta])
        lister.release()
        await slow.value

        #expect(panel.destinationId == "alpha")
        #expect(panel.plan?.destinationId == "alpha")
        #expect(panel.plan?.sources.first?.sourceId == "beta")
    }

    @Test func guardRefusalKeepsSyncNowDisabled() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("s1", to: box.alphaSessions)
        // A record without the fields the guard expects.
        try UIBox.writeJSON(["unexpected": true], to: box.betaSessions.appendingPathComponent("local_bad.json"))
        let panel = SyncPanelModel(dependencies: box.dependencies())

        await panel.show(destination: "beta", accounts: [box.alpha, box.beta])

        #expect(panel.plan?.refusals.isEmpty == false)
        #expect(panel.canSyncNow == false)
    }
}
