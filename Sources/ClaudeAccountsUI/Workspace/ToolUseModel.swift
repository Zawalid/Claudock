import Foundation
import Observation
import ClaudeAccountsCore

/// Reads what the conversations called, for the Unused page. Reading changes nothing and runs off the main actor; the
/// first read of a long history takes a moment, after that only transcripts that changed are read again.
@MainActor
@Observable
final class ToolUseModel {
    /// Nil until the first read is done: nothing is called unused before then.
    private(set) var use: ToolUse?

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let cache: ToolUseCache
    @ObservationIgnored var accounts: @MainActor () -> [AccountCopy] = { [] }
    @ObservationIgnored private var lastRead: Date?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        cache = ToolUseCache(file: dependencies.context.supportDir.appendingPathComponent("cache/tool-use.plist"))
    }

    /// Reads again unless the last read is newer than `maxAge` seconds. A call during a read waits for it.
    func reload(maxAge: TimeInterval = 0) async {
        if let task { return await task.value }
        if maxAge > 0, let lastRead, dependencies.now().timeIntervalSince(lastRead) < maxAge { return }
        let accounts = accounts()
        guard !accounts.isEmpty else { return }
        let home = dependencies.context.home
        let work = Task { [weak self, cache] in
            let found = await Self.scan(accounts: accounts, home: home, cache: cache)
            guard let self else { return }
            if use != found { use = found }
            lastRead = dependencies.now()
        }
        task = work
        await work.value
        task = nil
    }

    @concurrent
    private nonisolated static func scan(accounts: [AccountCopy], home: URL, cache: ToolUseCache) async -> ToolUse {
        let found = scanToolUse(accounts: accounts, home: home, cache: cache)
        cache.save()
        return found
    }
}
