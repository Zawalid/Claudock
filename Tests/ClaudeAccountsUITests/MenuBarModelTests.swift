import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct MenuBarModelTests {
    private func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private func samples(_ now: Date, _ rows: [(Int, [String: Double])]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "version": 2,
            "samples": rows.map { ["t": (now.timeIntervalSince1970 - Double($0.0) * 60) * 1000, "org": "o", "u": $0.1] as [String: Any] },
        ])
    }

    @Test func eachAccountShowsItsOwnNumbersAndTheOneWithMostRoomIsOffered() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let now = box.dependencies().now()
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.usageFiles.reload()

        #expect(model.planCards.map(\.account.id) == ["alpha", "beta"])
        #expect(model.planCards.allSatisfy { $0.room == nil && $0.meters.allSatisfy { $0.percent == nil } })
        #expect(model.planBest(model.planCards) == nil)

        try samples(now, [(130, ["fh": 0, "sd": 84]), (120, ["fh": 3, "sd": 84]), (5, ["fh": 12, "sd": 84])])
            .write(to: box.alphaData.appendingPathComponent("plan-usage-history.json"))
        try samples(now, [(90, ["fh": 40, "sd": 10])]).write(to: box.betaData.appendingPathComponent("plan-usage-history.json"))
        await model.usageFiles.reload()

        let cards = model.planCards
        let alpha = try #require(cards.first)
        #expect(alpha.meters.map(\.label) == ["5 hours", "Week"])
        #expect(alpha.meters.map(\.percent) == [12, 84])
        #expect(alpha.meters.first?.note == "resets in about 3 h")
        #expect(alpha.footnote == "Read 5 min ago" && alpha.room == 16)
        #expect(cards.last?.footnote == "Read 1 h 30 min ago. Open Beta to update.")
        let best = try #require(model.planBest(cards))
        #expect(best.accountId == "beta")
        #expect(best.detail == "Most left: 60% of 5 hours, 90% of the week")
        #expect(!model.menuBarShowsLimit)
    }

    @Test func anOldNumberIsNotShownAsCurrentAndAnOpenAccountIsNotToldToOpen() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let now = box.dependencies().now()
        // Alpha's app is open and has saved nothing for hours. Nobody saw when that window began.
        try samples(now, [(1600, ["fh": 70, "sd": 49]), (154, ["fh": 99, "sd": 29])])
            .write(to: box.alphaData.appendingPathComponent("plan-usage-history.json"))
        try samples(now, [(154, ["fh": 99, "sd": 42])]).write(to: box.betaData.appendingPathComponent("plan-usage-history.json"))
        let lister = ProbeLister(["1 /usr/sbin/cfprefsd", box.processLine(for: box.alpha)])
        let model = AppModel(dependencies: box.dependencies(lister: lister))
        await model.refresh()
        await model.usageFiles.reload()

        let cards = model.planCards
        let alpha = try #require(cards.first)
        #expect(alpha.meters.map(\.percent) == [nil, 29])
        #expect(alpha.meters.first?.note == "last read 99%")
        // Only the week is known, which says nothing about the room there is now.
        #expect(alpha.room == nil)
        #expect(model.planBest(cards) == nil)
        #expect(!model.menuBarSpaces.contains { $0.isEmpty })
        #expect(alpha.footnote == "Read 2 h 34 min ago. To update, right-click Alpha's Claude icon in the menu bar.")
        // Beta is closed: it saves nothing, and what it read last still stands.
        #expect(cards.last?.meters.map(\.percent) == [99, 42] && cards.last?.room == 1)
        #expect(cards.last?.footnote == "Read 2 h 34 min ago. Open Beta to update.")
    }

    @Test func aFullWindowTurnsTheIconAndALimitMessageGivesTheExactEnd() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let cli = try box.writeCLIFolders()
        let now = box.dependencies().now()
        try samples(now, [(5, ["fh": 100, "sd": 20])]).write(to: box.alphaData.appendingPathComponent("plan-usage-history.json"))
        let back = Int(now.addingTimeInterval(7_200).timeIntervalSince1970)
        let line = #"{"type":"assistant","timestamp":"\#(stamp(now.addingTimeInterval(-600)))","error":"rate_limit","isApiErrorMessage":true,"message":{"id":"e1","model":"<synthetic>","content":[{"type":"text","text":"Claude AI usage limit reached|\#(back)"}]}}"#
        let folder = cli.main.appendingPathComponent("projects/p", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((line + "\n").utf8).write(to: folder.appendingPathComponent("s1.jsonl"))
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.usageFiles.reload()

        let alpha = try #require(model.planCards.first)
        #expect(alpha.meters.first?.percent == 100 && alpha.meters.first?.note == "back in 2 h 0 min")
        #expect(alpha.alert?.hasPrefix("Out of usage. Back at ") == true)
        #expect(alpha.room == 0)
        #expect(model.menuBarShowsLimit)
    }

    @Test func openingThePanelReadsTheAccountsWhenNothingWasReadYet() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        #expect(model.planCards.isEmpty)

        await model.refreshForMenuBar(panelOpened: true)

        #expect(model.planCards.map(\.account.label) == ["Alpha", "Beta"])
        #expect(model.fullPassCount == 1)
        await model.refreshForMenuBar(panelOpened: false)
        #expect(model.fullPassCount == 1)
    }

    @Test func theChoiceOfMenuBarDockOrBothIsKeptAndTheOldSwitchStillCounts() async throws {
        let keys = [AppPresence.key, AppPresence.oldMenuBarKey]
        let before = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, before) {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        #expect(AppPresence.current == .both)
        UserDefaults.standard.set(false, forKey: AppPresence.oldMenuBarKey)
        #expect(AppPresence.current == .dock)

        let box = try UIBox()
        defer { box.cleanup() }
        let model = AppModel(dependencies: box.dependencies())
        var changes = 0
        model.whenPresenceChanges { changes += 1 }

        model.workspace.settings.presence = .menuBar
        #expect(AppPresence.current == .menuBar && model.showsMenuBarItem && changes == 1)
        // Dragging the icon off the menu bar leaves the Dock.
        model.showsMenuBarItem = false
        #expect(AppPresence.current == .dock && !AppPresence.current.hasMenuBarItem)
        model.showsMenuBarItem = true
        #expect(AppPresence.current == .both)
        // Turning on what is already on does not move it off "menu bar".
        model.workspace.settings.presence = .menuBar
        model.showsMenuBarItem = true
        #expect(AppPresence.current == .menuBar)
        model.workspace.settings.resetAll()
        #expect(AppPresence.current == .both)
    }
}
