import Foundation
import Observation
import ClaudeAccountsCore

/// Counts what each account used from its Claude Code transcripts and puts it in the Watch store.
///
/// Reading changes nothing and runs off the main actor. The first count of a large history takes a moment; after that
/// only transcripts that changed are read again.
@MainActor
@Observable
final class UsageFilesModel {
    private(set) var loading = false
    private(set) var lastRead: Date?

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let store: WatchStore
    @ObservationIgnored private let cache: UsageScanCache
    @ObservationIgnored var accounts: @MainActor () -> [AccountCopy] = { [] }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var again = false

    init(dependencies: AppDependencies, store: WatchStore) {
        self.dependencies = dependencies
        self.store = store
        cache = UsageScanCache(file: dependencies.context.supportDir.appendingPathComponent("cache/usage.plist"))
    }

    /// Reads again unless the last read is newer than `maxAge` seconds. Calls during a read wait for it.
    func reload(maxAge: TimeInterval = 0) async {
        if let running = task {
            again = true
            await running.value
            return
        }
        if maxAge > 0, let last = lastRead, dependencies.now().timeIntervalSince(last) < maxAge, store.measured { return }
        let work = Task { [weak self] in
            repeat {
                guard let self else { return }
                self.again = false
                await self.readOnce()
            } while self?.again == true
            // Cleared here, with no pause after the last look at the flag: a call made in between would be dropped.
            self?.task = nil
        }
        task = work
        await work.value
    }

    private func readOnce() async {
        let accounts = accounts()
        guard !accounts.isEmpty else { store.clear(); return }
        loading = true
        defer { loading = false }
        let home = dependencies.context.home
        let now = dependencies.now()
        let since = Calendar.current.date(byAdding: .day, value: -(RealUsage.window - 1), to: Calendar.current.startOfDay(for: now)) ?? now
        // The limit numbers first: a first count of the transcripts can take a while, and they must not wait for it.
        let plan = await Self.planReadings(accounts: accounts, home: home, now: now)
        store.loadPlan(plan)
        let scan = await Self.scan(accounts: accounts, home: home, since: since, cache: cache)
        let counted = await Self.count(scan, accounts: accounts.map(\.id), now: now)
        store.loadMeasured(counted.days, events: counted.events, lastAnswer: counted.lastAnswer, shared: scan.shared, plan: plan)
        let breakdowns = await Self.breakdowns(scan, plan: plan, accounts: accounts, home: home, now: now)
        if store.breakdowns != breakdowns { store.breakdowns = breakdowns }
        lastRead = now
    }

    /// Adding up a long history takes a moment: not on the main thread.
    @concurrent
    private nonisolated static func count(
        _ scan: UsageScan, accounts: [String], now: Date
    ) async -> (days: [UsageDay], events: [LimitEvent], lastAnswer: [String: Date]) {
        (RealUsage.days(from: scan.records, accounts: accounts, now: now),
         RealUsage.events(from: scan.hits, accounts: accounts),
         RealUsage.lastAnswers(from: scan.records, accounts: accounts))
    }

    /// Accounts that share their conversations share the answers; each keeps its own readings.
    @concurrent
    private nonisolated static func breakdowns(
        _ scan: UsageScan, plan: [String: PlanReading], accounts: [AccountCopy], home: URL, now: Date
    ) async -> [String: [BreakdownWindow: LimitBreakdown]] {
        var result: [String: [BreakdownWindow: LimitBreakdown]] = [:]
        for account in accounts {
            let owner = scan.shared.first { $0.contains(account.id) }?.first ?? account.id
            let records = scan.records.filter { $0.account == owner }
            let folder = URL(fileURLWithPath: Paths.expandTilde(account.dataDir, home: home), isDirectory: true)
            let history = PlanUsageFile.history(dataDir: folder) ?? PlanHistory()
            for window in BreakdownWindow.allCases {
                let reading = window == .five ? plan[account.id]?.fiveHour : plan[account.id]?.week
                let start = RealBreakdown.start(resetsAt: reading?.resetsAt, window: window, now: now)
                result[account.id, default: [:]][window] = limitBreakdown(
                    records: records, samples: window == .five ? history.fiveHour : history.week,
                    start: start.time, startKnown: start.known, now: Int(now.timeIntervalSince1970)
                )
            }
        }
        return result
    }

    @concurrent
    private nonisolated static func scan(accounts: [AccountCopy], home: URL, since: Date, cache: UsageScanCache) async -> UsageScan {
        let found = scanUsageAndLimits(accounts: accounts, home: home, since: since, cache: cache)
        cache.save()
        return found
    }

    @concurrent
    private nonisolated static func planReadings(accounts: [AccountCopy], home: URL, now: Date) async -> [String: PlanReading] {
        var result: [String: PlanReading] = [:]
        for account in accounts {
            let folder = URL(fileURLWithPath: Paths.expandTilde(account.dataDir, home: home), isDirectory: true)
            result[account.id] = PlanUsageFile.read(dataDir: folder, now: now)
        }
        return result
    }

    /// The CSV of the range now shown.
    func csv(range: Int, ids: [String], label: (String) -> String) -> String {
        usageCSV(rows: RealUsage.csvRows(days: store.usageDays, range: range, ids: ids, label: label))
    }
}
