import Foundation
import ClaudeAccountsCore

/// Where the app shows itself. Read by the app delegate too: with a menu bar item, closing the window does not quit.
public enum AppPresence: String, CaseIterable, Identifiable, Sendable {
    case menuBar, both, dock

    public var id: String { rawValue }
    public var hasMenuBarItem: Bool { self != .dock }
    public var hasDockIcon: Bool { self != .menuBar }

    static let key = "presence"
    /// The one switch there was before this choice, for the menu bar item.
    static let oldMenuBarKey = "showMenuBar"

    public static var current: AppPresence {
        if let chosen = UserDefaults.standard.string(forKey: key).flatMap(AppPresence.init(rawValue:)) { return chosen }
        return UserDefaults.standard.object(forKey: oldMenuBarKey) as? Bool == false ? .dock : .both
    }
}

/// The menu bar panel: where every account stands, which one to use now, and the last conversations.
extension AppModel {
    /// One limit window of an account.
    struct PlanMeter: Identifiable, Equatable {
        var label: String
        /// Nil when there is no number for it.
        var percent: Int?
        /// When it starts over, or why there is no number.
        var note: String
        /// When it starts over, if known.
        var endsAt: Date?
        /// The number read last, when it is too old to be shown as the current one.
        var last: Int?
        var id: String { label }
    }

    struct PlanCard: Identifiable, Equatable {
        var account: AccountCopy
        var plan: String?
        var isOpen: Bool
        /// A limit that stops the account now, in a sentence.
        var alert: String?
        var meters: [PlanMeter]
        /// How old the numbers are.
        var footnote: String
        /// Asking for new numbers gave none, and the footnote says why.
        var refreshFailed = false
        var waiting: Int
        /// "Open" or "Show".
        var action: String
        var disabledReason: String?
        /// Percent left of the tighter of the two main windows; nil when nothing is known.
        var room: Int?
        var id: String { account.id }
    }

    /// The account to use now.
    struct PlanBest: Equatable {
        var accountId: String
        var title: String
        var detail: String
        var disabledReason: String?

        /// "Second has the most left: 53% of 5 hours, 67% of the week."
        var sentence: String { detail.replacingOccurrences(of: "Most left: ", with: "\(label) has the most left: ") + "." }
        var label: String
    }

    /// Told when the choice of menu bar, Dock or both changes, to show or remove the Dock icon.
    public func whenPresenceChanges(_ apply: @escaping () -> Void) {
        workspace.settings.presenceChanged = apply
    }

    /// The item is in the menu bar. Set in Settings, or by dragging the icon off the menu bar.
    public var showsMenuBarItem: Bool {
        get { workspace.settings.showMenuBar }
        set { workspace.settings.showMenuBar = newValue }
    }

    /// Some account is at a limit that has not started over yet.
    var menuBarShowsLimit: Bool {
        let now = now()
        let watch = workspace.watch
        if countedIds.contains(where: { watch.outNow($0, now: now) != nil || watch.sharedHit($0, now: now) != nil }) { return true }
        return watch.plan.values.contains { reading in
            [reading.fiveHour, reading.week].contains { window in
                guard let window, window.percent >= 100 else { return false }
                return window.resetsAt.map { $0 > now } ?? true
            }
        }
    }

    var planCards: [PlanCard] {
        let now = now()
        let watch = workspace.watch
        return accounts.map { account in
            let id = account.id
            let summary = summary(for: account)
            let key = openKey(for: account)
            let reading = watch.plan[id]
            let out = watch.outNow(id, now: now)
            let opus = watch.opusOut(id, now: now)
            let shared = watch.sharedHit(id, now: now)
            let running = status[id]?.desktopRunning == true && status[id]?.runningUnverified == false
            // An open app saves as it goes. One that stopped leaves a number that may be of a window already over.
            let fiveIsOld = running && reading?.fiveHourIsOld(now: now) == true

            /// A limit message gives the exact end. For accounts that share conversations it could be another's, so it
            /// only counts once the account's own number says it is full.
            func exactEnd(_ kind: LimitKind, percent: Double?) -> Date? {
                let message: LimitEvent? = kind == .opus ? opus : (out ?? ((percent ?? 0) >= 100 ? shared : nil))
                return message?.kind == kind ? message?.resetsAt : nil
            }
            func meter(_ label: String, _ kind: LimitKind, _ window: PlanReading.Window?) -> PlanMeter {
                if let end = exactEnd(kind, percent: window?.percent) {
                    return PlanMeter(label: label, percent: 100, note: "back in \(Words.until(Self.minutes(from: now, to: end)))", endsAt: end)
                }
                guard let window, window.resetsAt.map({ $0 > now }) ?? true else {
                    return PlanMeter(label: label, percent: nil, note: "no recent reading")
                }
                if kind == .five, fiveIsOld {
                    let last = Int(window.percent.rounded())
                    return PlanMeter(label: label, percent: nil, note: "last read \(last)%", last: last)
                }
                let note = window.resetsAt.map { "resets in about \(Self.roughly(Self.minutes(from: now, to: $0)))" } ?? ""
                return PlanMeter(label: label, percent: Int(window.percent.rounded()), note: note, endsAt: window.resetsAt)
            }

            var meters = [meter("5 hours", .five, reading?.fiveHour), meter("Week", .week, reading?.week)]
            if let window = reading?.weekOpus, window.percent > 0 { meters.append(meter("Opus week", .opus, window)) }

            var alert: String?
            if let out {
                alert = "Out of usage. " + (out.resetsAt.map { LimitsReal.back($0, now: now) } ?? "")
            } else if let shared, watch.group(of: id).allSatisfy({ watch.plan[$0] == nil }) {
                alert = "\(limitLabel(id)) reached a limit. " + (shared.resetsAt.map { LimitsReal.back($0, now: now) } ?? "")
            }

            let known = meters.prefix(2).compactMap(\.percent)
            // With the 5-hour number too old to use, only a week that is used up says anything about the room.
            let unsure = meters.first?.last != nil && (known.max() ?? 0) < 100
            let room: Int? = out != nil ? 0 : unsure ? nil : known.max().map { max(0, 100 - $0) }

            let problem = usageFiles.askProblems[id]
            var footnote: String
            if let reading {
                let age = Self.minutes(from: reading.takenAt, to: now)
                let when = age < 2 ? "just now" : age < 60 ? "\(age) min ago" : "\(Words.until(age)) ago"
                // An open app that stopped saving starts again when its menu bar icon is right-clicked.
                let next = running ? "To update, right-click \(account.label)'s Claude icon in the menu bar."
                    : "Open \(account.label) to update."
                // What can be asked for needs no other way to update.
                let old = age >= 30 && !usageFiles.hasAnswer(id)
                footnote = old ? "Read \(when). \(next)" : "Read \(when)"
                if let problem { footnote = "Read \(when). \(problem)" }
            } else {
                footnote = problem ?? "No numbers yet. They appear once \(account.label)'s Claude has been open."
            }

            return PlanCard(
                account: account, plan: extra(id).plan, isOpen: summary.isOpen, alert: alert, meters: meters,
                footnote: footnote, refreshFailed: problem != nil, waiting: summary.waitingCount, action: running ? "Show" : "Open",
                disabledReason: key.disabledReason, room: room
            )
        }
    }

    /// The account with the most left, when there is a choice to make.
    func planBest(_ cards: [PlanCard]) -> PlanBest? {
        let known = cards.filter { $0.room != nil }
        guard known.count > 1, let best = known.max(by: { ($0.room ?? 0) < ($1.room ?? 0) }), (best.room ?? 0) > 0 else { return nil }
        let detail = zip(["of 5 hours", "of the week"], best.meters)
            .compactMap { words, meter in meter.percent.map { "\(max(0, 100 - $0))% \(words)" } }
            .joined(separator: ", ")
        return PlanBest(
            accountId: best.id, title: "\(best.action) \(best.account.label)", detail: "Most left: \(detail)",
            disabledReason: best.disabledReason, label: best.account.label
        )
    }

    /// The newest conversations.
    var menuBarRecent: [WorkSession] {
        Array(
            workspace.sessions.sessions.filter { !$0.cliId.isEmpty }.sorted { $0.minutesAgo < $1.minutesAgo }
                .prefix(MenuBarLook.sessionCounts.max() ?? 5)
        )
    }

    /// Where the panel would carry a conversation on: the account asked for, else the one it was made in, else one
    /// whose app is open, else any that can. Nil when none can.
    func menuBarTarget(_ session: WorkSession, preferred: String?) -> String? {
        let open = accounts.map(\.id).filter { status[$0]?.desktopRunning == true }
        let candidates = [preferred, session.account].compactMap { $0 } + open + accounts.map(\.id)
        return candidates.first {
            opensSessionsInTerminal ? resumeBlockedReason(session, in: $0) == nil : desktopBlockedReason(session, in: $0) == nil
        }
    }

    /// Carries a conversation on from the panel, saying so when it could not be the account asked for.
    func resumeFromMenuBar(_ session: WorkSession, preferred: String?) {
        let asked = preferred ?? session.account
        guard let target = menuBarTarget(session, preferred: preferred) else {
            resumePreferred(session, in: asked)
            return
        }
        if target != asked {
            notify("\(accountLabel(asked)) cannot open this one, so it opens in \(accountLabel(target)).")
        }
        resumePreferred(session, in: target)
    }

    /// An estimate is not given to the minute: "40 min", "3 h", "6 d".
    private nonisolated static func roughly(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let hours = Int((Double(minutes) / 60).rounded())
        return hours < 48 ? "\(hours) h" : "\(Int((Double(hours) / 24).rounded())) d"
    }

    private nonisolated static func minutes(from start: Date, to end: Date) -> Int { max(0, Int(end.timeIntervalSince(start) / 60)) }

    /// Keeps the item current while the window is closed or in the background. Safe to call more than once.
    public func startMenuBarWatch() {
        guard menuBarTask == nil else { return }
        let sleep = dependencies.sleep
        menuBarTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.showsMenuBarItem || self.workspace.settings.limitAlerts { await self.refreshForMenuBar(panelOpened: false) }
                await self.checkLimitAlerts()
                if !self.legacyImportPending { await self.backups.runAutomaticBackupIfDue() }
                do { try await sleep(.seconds(60)) } catch { return }
            }
        }
    }

    /// How old the last answer from Claude Code gets before the background pass asks again.
    private static let askEvery: TimeInterval = 15 * 60
    /// The same when a warning is near, so that it does not come long after its level was passed.
    private static let askEveryWhenClose: TimeInterval = 5 * 60
    /// This far under the warning level counts as near.
    private static let closeMargin = 20

    /// A limit within reach of a warning that is wanted. A full one has nothing left to warn about.
    private var nearAWarning: Bool {
        guard workspace.settings.limitAlerts else { return false }
        let from = workspace.settings.limitWarnAt - Self.closeMargin
        return planCards.contains { card in
            card.meters.prefix(2).contains { $0.percent.map { $0 >= from && $0 < 100 } ?? false }
        }
    }

    /// Reads what the item shows: what is open, the limit numbers and, for an opened panel, the last conversations.
    /// An opened panel also runs the full pass when the last one is over a minute old. Reads only.
    func refreshForMenuBar(panelOpened: Bool) async {
        let stale = lastRefreshed.map { now().timeIntervalSince($0) > 60 } ?? true
        if loadState == .loading || (panelOpened && stale) {
            await refresh()
        } else {
            await refreshRunning()
        }
        guard panelOpened else {
            // The conversations are read ahead too: the first read takes a while, and the panel should open with them.
            async let usage: Void = usageFiles.reload(maxAge: 30)
            // The apps save too seldom to go by, so the icon and the alerts get numbers of their own.
            async let limits: Void = usageFiles.ask(maxAge: nearAWarning ? Self.askEveryWhenClose : Self.askEvery)
            if showsMenuBarItem { await sessionFiles.reload(maxAge: 300) }
            await usage
            await limits
            return
        }
        // Side by side: the conversations must not wait for the transcripts to be counted.
        async let usage: Void = usageFiles.reload(maxAge: 30)
        async let conversations: Void = sessionFiles.reload(maxAge: 30)
        // Nor for Claude Code, which takes a few seconds to say where the limits stand.
        async let limits: Void = usageFiles.ask(maxAge: 120)
        _ = await (usage, conversations)
        await loadAccountFacts()
        await limits
    }

    /// What a launch with no window still has to do: read where the accounts stand and keep watching.
    public func startWithoutWindow() async {
        applyStoredTheme()
        startMenuBarWatch()
        await start()
    }

    // MARK: Notifications

    /// Shows a notification now, to see that they arrive. Asks macOS first when it has not been asked.
    func sendTestNotification() async {
        guard await dependencies.notifier.authorize() else {
            notify("Allow notifications for \(Brand.productName) in System Settings, then try again.")
            return
        }
        // A new id each time: one that repeats replaces the last without showing again.
        await dependencies.notifier.post(LimitAlert(
            id: "test-\(UUID().uuidString)", title: "Notifications work",
            body: "\(Brand.productName) tells you here when an account is nearly full or runs out."
        ))
        notify("Sent. If nothing appeared, look at Focus and at System Settings, under Notifications.")
    }

    /// Turns limit notifications on or off. Turning them on asks macOS first; when it says no, they stay off.
    func setLimitAlerts(_ on: Bool) async {
        guard on else {
            workspace.settings.limitAlerts = false
            limitAlertTracker.reset()
            return
        }
        if await dependencies.notifier.authorize() {
            workspace.settings.limitAlerts = true
        } else {
            workspace.settings.limitAlerts = false
            notify("Allow notifications for \(Brand.productName) in System Settings, then turn this on again.")
        }
    }

    /// Sends the notifications that the last reading calls for. Waits for the first reading, so starting the app says nothing.
    func checkLimitAlerts() async {
        guard workspace.settings.limitAlerts else {
            limitAlertTracker.reset()
            return
        }
        guard workspace.watch.measured else { return }
        for alert in limitAlertTracker.alerts(for: planCards, warnAt: workspace.settings.limitWarnAt, now: now()) {
            await dependencies.notifier.post(await addingContinue(to: alert))
        }
    }
}

extension AppModel {
    /// What filled one of an account's windows, with each conversation named.
    func breakdownCard(_ accountId: String, window: BreakdownWindow) -> BreakdownCard {
        let watch = workspace.watch
        let names = Dictionary(
            workspace.sessions.sessions.filter { !$0.cliId.isEmpty }.map { ($0.cliId, BreakdownName(title: $0.title, project: $0.project, sessionId: $0.id)) },
            uniquingKeysWith: { first, _ in first }
        )
        // The first of a shared pair lists the tokens for both, unless it has its own readings to show instead.
        let first = watch.group(of: accountId).first ?? accountId
        let listedThere = first != accountId && watch.breakdowns[first]?[window]?.method == .tokens
        return RealBreakdown.card(
            watch.breakdowns[accountId]?[window], window: window, names: names,
            sharedWith: watch.group(of: accountId).filter { $0 != accountId }.map { accountLabel($0) },
            counted: !listedThere
        )
    }
}
