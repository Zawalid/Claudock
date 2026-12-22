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
    @ObservationIgnored private let cache = UsageScanCache()
    @ObservationIgnored var accounts: @MainActor () -> [AccountCopy] = { [] }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var again = false

    init(dependencies: AppDependencies, store: WatchStore) {
        self.dependencies = dependencies
        self.store = store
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
        }
        task = work
        await work.value
        task = nil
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
        let ids = accounts.map(\.id)
        store.loadMeasured(
            RealUsage.days(from: scan.records, accounts: ids, now: now),
            events: RealUsage.events(from: scan.hits, accounts: ids),
            lastAnswer: RealUsage.lastAnswers(from: scan.records, accounts: ids),
            shared: scan.shared,
            plan: plan
        )
        lastRead = now
    }

    @concurrent
    private nonisolated static func scan(accounts: [AccountCopy], home: URL, since: Date, cache: UsageScanCache) async -> UsageScan {
        scanUsageAndLimits(accounts: accounts, home: home, since: since, cache: cache)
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
