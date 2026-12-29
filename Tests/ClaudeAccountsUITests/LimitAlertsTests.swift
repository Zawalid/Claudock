import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite(.serialized) struct LimitAlertsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func card(
        _ id: String, five: Int?, week: Int?, alert: String? = nil, fiveEnds: Date? = nil, weekEnds: Date? = nil,
        fiveLast: Int? = nil
    ) -> AppModel.PlanCard {
        let known = [five, week].compactMap { $0 }
        return AppModel.PlanCard(
            account: AccountCopy(id: id, label: id.capitalized, badge: String(id.prefix(1)).uppercased(), isDefault: false, dataDir: "/x/\(id)"),
            plan: nil, isOpen: false, alert: alert,
            meters: [
                AppModel.PlanMeter(label: "5 hours", percent: five, note: "", endsAt: fiveEnds, last: fiveLast),
                AppModel.PlanMeter(label: "Week", percent: week, note: "", endsAt: weekEnds),
            ],
            footnote: "", waiting: 0, action: "Open", disabledReason: nil,
            room: alert != nil ? 0 : known.max().map { max(0, 100 - $0) }
        )
    }

    @Test func startingTheAppSaysNothingAboutWhatWasAlreadySo() {
        var tracker = LimitAlertTracker()
        #expect(tracker.alerts(for: [card("alpha", five: 95, week: 100), card("beta", five: 10, week: 10)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 96, week: 100), card("beta", five: 10, week: 10)], now: now).isEmpty)
    }

    @Test func aWindowThatGetsNearlyFullIsAnnouncedOnceAndNamesTheAccountWithRoom() throws {
        var tracker = LimitAlertTracker()
        _ = tracker.alerts(for: [card("alpha", five: 40, week: 30), card("beta", five: 40, week: 10)], now: now)
        let alerts = tracker.alerts(for: [card("alpha", five: 40, week: 92), card("beta", five: 40, week: 10)], now: now)
        let alert = try #require(alerts.first)
        #expect(alerts.count == 1)
        #expect(alert.title == "Alpha is nearly full")
        #expect(alert.body == "Week is at 92%. Beta has 60% left.")
        #expect(alert.id == "limit-near-alpha")
        // Still nearly full, or dipping a little, is not news. Only a real fall re-arms it.
        #expect(tracker.alerts(for: [card("alpha", five: 40, week: 94), card("beta", five: 40, week: 10)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 40, week: 85), card("beta", five: 40, week: 10)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 40, week: 91), card("beta", five: 40, week: 10)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 40, week: 20), card("beta", five: 40, week: 10)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 40, week: 93), card("beta", five: 40, week: 10)], now: now).count == 1)
    }

    @Test func aNumberGoingOldDoesNotMakeTheSameNearlyFullWindowNewsAgain() {
        var tracker = LimitAlertTracker()
        _ = tracker.alerts(for: [card("alpha", five: 40, week: 30)], now: now)
        #expect(tracker.alerts(for: [card("alpha", five: 92, week: 30)], now: now).count == 1)
        #expect(tracker.alerts(for: [card("alpha", five: nil, week: 30, fiveLast: 92)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 93, week: 30)], now: now).isEmpty)
    }

    @Test func aFullWindowThatStartsOverIsAnnouncedWhenANumberShowsIt() throws {
        var tracker = LimitAlertTracker()
        _ = tracker.alerts(for: [card("alpha", five: 100, week: 40)], now: now)
        let alerts = tracker.alerts(for: [card("alpha", five: 3, week: 40)], now: now)
        let alert = try #require(alerts.first)
        #expect(alert.title == "Alpha has room again")
        #expect(alert.body == "5 hours is at 3% again.")
        #expect(tracker.alerts(for: [card("alpha", five: 4, week: 40)], now: now).isEmpty)
    }

    @Test func anOutAccountIsBackWhenTheLimitMessageEndsAndNoNumberContradictsIt() throws {
        var tracker = LimitAlertTracker()
        let end = now.addingTimeInterval(3_600)
        _ = tracker.alerts(for: [card("alpha", five: 100, week: 100, alert: "Out of usage.", fiveEnds: end, weekEnds: end)], now: now)
        // No number and the end has not come: nothing to say, even though the alert went.
        #expect(tracker.alerts(for: [card("alpha", five: nil, week: nil)], now: now.addingTimeInterval(60)).isEmpty)
        // The end has passed and there is still no number.
        let alerts = tracker.alerts(for: [card("alpha", five: nil, week: nil)], now: end.addingTimeInterval(60))
        #expect(alerts.count == 1 && alerts.first?.body == "5 hours should have started over. Week should have started over.")
    }

    @Test func anOldReadingWithNoKnownEndNeverClaimsALimitIsBack() {
        var tracker = LimitAlertTracker()
        _ = tracker.alerts(for: [card("alpha", five: 40, week: 100)], now: now)
        #expect(tracker.alerts(for: [card("alpha", five: 40, week: nil)], now: now.addingTimeInterval(86_400)).isEmpty)
        // It is still waiting: a later number below the limit says it.
        #expect(tracker.alerts(for: [card("alpha", five: 40, week: 5)], now: now.addingTimeInterval(90_000)).count == 1)
    }

    @Test func anAccountThatRunsOutIsSaidOnceUntilItHasHadRoomAgain() throws {
        var tracker = LimitAlertTracker()
        _ = tracker.alerts(for: [card("alpha", five: 95, week: 30)], now: now)
        let alerts = tracker.alerts(for: [card("alpha", five: 100, week: 30)], now: now)
        let alert = try #require(alerts.first)
        #expect(alerts.count == 1)
        #expect(alert.title == "Alpha is out of usage")
        #expect(alert.body == "5 hours is used up.")
        #expect(alert.ranOut == "alpha")
        // Still out, and the week filling up as well, are not news.
        #expect(tracker.alerts(for: [card("alpha", five: 100, week: 30)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 100, week: 100)], now: now).isEmpty)
        // Losing the numbers for a while is not having room.
        #expect(tracker.alerts(for: [card("alpha", five: nil, week: nil)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 100, week: 100)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 3, week: 30)], now: now).map(\.title) == ["Alpha has room again"])
        let again = tracker.alerts(for: [card("alpha", five: 100, week: 30)], now: now.addingTimeInterval(7_200))
        #expect(again.map(\.title) == ["Alpha is out of usage"])
        #expect(again.first?.id != alert.id)
    }

    @Test func anAccountAlreadyOutAtTheFirstLookIsNotAnnounced() {
        var tracker = LimitAlertTracker()
        #expect(tracker.alerts(for: [card("alpha", five: 100, week: 30)], now: now).isEmpty)
        #expect(tracker.alerts(for: [card("alpha", five: 100, week: 30)], now: now).isEmpty)
    }

    @Test func theOutOfUsageAlertSaysWhenItComesBack() throws {
        var tracker = LimitAlertTracker()
        var full = card("alpha", five: 100, week: 30)
        full.meters[0].note = "back in 2 h 10 min"
        _ = tracker.alerts(for: [card("alpha", five: 40, week: 30)], now: now)
        #expect(tracker.alerts(for: [full], now: now).map(\.body) == ["5 hours is used up, back in 2 h 10 min."])
    }

    @Test func theWarningComesAtTheChosenLevel() {
        var tracker = LimitAlertTracker()
        func look(_ five: Int) -> [LimitAlert] { tracker.alerts(for: [card("alpha", five: five, week: 10)], warnAt: 75, now: now) }
        #expect(look(40).isEmpty)
        let first = look(76)
        #expect(first.map(\.title) == ["Alpha is getting full"])
        #expect(first.map(\.body) == ["5 hours is at 76%."])
        // Ten points under the level re-arms it, not less.
        #expect(look(66).isEmpty)
        #expect(look(80).isEmpty)
        #expect(look(64).isEmpty)
        #expect(look(75).count == 1)
    }

    @Test func aHigherLevelSaysNothingUntilItIsReached() {
        var tracker = LimitAlertTracker()
        func look(_ five: Int) -> [LimitAlert] { tracker.alerts(for: [card("alpha", five: five, week: 10)], warnAt: 95, now: now) }
        #expect(look(40).isEmpty)
        #expect(look(92).isEmpty)
        #expect(look(96).map(\.title) == ["Alpha is nearly full"])
    }

    @Test func theChosenLevelIsKeptAndAResetPutsItBack() throws {
        let before = UserDefaults.standard.object(forKey: LimitAlertLevel.key)
        defer {
            if let before { UserDefaults.standard.set(before, forKey: LimitAlertLevel.key) } else { UserDefaults.standard.removeObject(forKey: LimitAlertLevel.key) }
        }
        let box = try UIBox()
        defer { box.cleanup() }
        UserDefaults.standard.removeObject(forKey: LimitAlertLevel.key)
        #expect(LimitAlertLevel.current == 90)
        // A number that is not one of the choices counts as none.
        UserDefaults.standard.set(33, forKey: LimitAlertLevel.key)
        #expect(LimitAlertLevel.current == 90)
        let model = AppModel(dependencies: box.dependencies())
        model.workspace.settings.limitWarnAt = 80
        #expect(LimitAlertLevel.current == 80)
        model.workspace.settings.resetAll()
        #expect(model.workspace.settings.limitWarnAt == 90 && LimitAlertLevel.current == 90)
    }

    @Test func notificationsHaveTheirOwnSettingsSection() {
        #expect(SettingsPage.Section.allCases.map(\.title) == ["General", "Appearance", "Notifications", "Safety", "Terminal", "Keyboard", "Advanced"])
    }

    @Test func turningNotificationsOnAsksMacOSAndStaysOffWhenItSaysNo() async throws {
        let before = UserDefaults.standard.object(forKey: LimitAlertPreference.key)
        defer {
            if let before { UserDefaults.standard.set(before, forKey: LimitAlertPreference.key) } else { UserDefaults.standard.removeObject(forKey: LimitAlertPreference.key) }
        }
        let box = try UIBox()
        defer { box.cleanup() }
        var denied = box.dependencies()
        denied.notifier = LimitNotifier(authorize: { false }, post: { _ in })
        let refused = AppModel(dependencies: denied)
        await refused.setLimitAlerts(true)
        #expect(!LimitAlertPreference.isOn && !refused.workspace.settings.limitAlerts)
        #expect(refused.toast?.hasPrefix("Allow notifications for") == true)

        let allowed = AppModel(dependencies: box.dependencies())
        await allowed.setLimitAlerts(true)
        #expect(LimitAlertPreference.isOn)
        await allowed.setLimitAlerts(false)
        #expect(!LimitAlertPreference.isOn)
        allowed.workspace.settings.limitAlerts = true
        allowed.workspace.settings.resetAll()
        #expect(!LimitAlertPreference.isOn)
    }

    actor Posted {
        private(set) var alerts: [LimitAlert] = []
        func add(_ alert: LimitAlert) { alerts.append(alert) }
    }


    @Test func aTestNotificationIsPostedEvenWithAlertsOffAndSaysWhenMacOSRefuses() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let posted = Posted()
        var allowed = box.dependencies()
        allowed.notifier = LimitNotifier(authorize: { true }, post: { await posted.add($0) })
        let model = AppModel(dependencies: allowed)
        await model.sendTestNotification()
        await model.sendTestNotification()
        let alerts = await posted.alerts
        #expect(alerts.map(\.title) == ["Notifications work", "Notifications work"])
        #expect(Set(alerts.map(\.id)).count == 2)

        var denied = box.dependencies()
        denied.notifier = LimitNotifier(authorize: { false }, post: { await posted.add($0) })
        let refused = AppModel(dependencies: denied)
        await refused.sendTestNotification()
        #expect(await posted.alerts.count == 2)
        #expect(refused.toast?.hasPrefix("Allow notifications for") == true)
    }

    @Test func aReadingThatCrossesTheLineIsPostedOnceAfterTheFirstLookOnly() async throws {
        let before = UserDefaults.standard.object(forKey: LimitAlertPreference.key)
        defer {
            if let before { UserDefaults.standard.set(before, forKey: LimitAlertPreference.key) } else { UserDefaults.standard.removeObject(forKey: LimitAlertPreference.key) }
        }
        let box = try UIBox()
        defer { box.cleanup() }
        _ = try box.writeCLIFolders()
        let posted = Posted()
        var dependencies = box.dependencies()
        let clock = dependencies.now()
        dependencies.notifier = LimitNotifier(authorize: { true }, post: { await posted.add($0) })
        let model = AppModel(dependencies: dependencies)
        await model.refresh()
        await model.setLimitAlerts(true)

        func write(_ percent: Double) throws {
            let rows: [(Int, [String: Double])] = [(10, ["fh": 5, "sd": percent])]
            let data = try JSONSerialization.data(withJSONObject: [
                "version": 2,
                "samples": rows.map { ["t": (clock.timeIntervalSince1970 - Double($0.0) * 60) * 1000, "org": "o", "u": $0.1] as [String: Any] },
            ])
            try data.write(to: box.alphaData.appendingPathComponent("plan-usage-history.json"))
        }
        try write(50)
        await model.usageFiles.reload()
        await model.checkLimitAlerts()
        #expect(await posted.alerts.isEmpty)

        try write(93)
        await model.usageFiles.reload(maxAge: 0)
        await model.checkLimitAlerts()
        await model.checkLimitAlerts()
        let alerts = await posted.alerts
        #expect(alerts.map(\.title) == ["Alpha is nearly full"])
    }
}

