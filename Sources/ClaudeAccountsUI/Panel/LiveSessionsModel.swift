import Foundation
import Observation
import ClaudeAccountsCore

/// The sessions running now, read from the small files Claude Code keeps for each one. Reads only.
@MainActor
@Observable
final class LiveSessionsModel {
    private(set) var sessions: [PanelSession] = []
    /// What runs has been read at least once, so an empty list means nothing runs.
    private(set) var hasRead = false

    /// How many wait for you.
    var waiting: Int { sessions.count { $0.state.needsYou } }

    @ObservationIgnored private let dependencies: AppDependencies
    @ObservationIgnored private let reader = LiveReader()
    @ObservationIgnored var accounts: @MainActor () -> [AccountCopy] = { [] }
    /// The titles the conversation list gives, by conversation id.
    @ObservationIgnored var titles: @MainActor () -> [String: String] = { [:] }
    /// Told of a running conversation the list does not have yet.
    @ObservationIgnored var unknown: @MainActor () -> Void = {}
    /// Told of each reading.
    @ObservationIgnored var heard: @MainActor ([PanelSession]) -> Void = { _ in }
    @ObservationIgnored private var asked: Set<String> = []

    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
    }

    func read() async {
        let accounts = accounts()
        guard !accounts.isEmpty else { return }
        let found = await reader.read(accounts: accounts, home: dependencies.context.home, processes: dependencies.processes)
        let titles = titles()
        let now = dependencies.now()
        let made = found.map { PanelSession.make($0.session, transcript: $0.transcript, title: titles[$0.session.record.sessionId], now: now) }
        if made != sessions { sessions = made }
        if !hasRead { hasRead = true }
        heard(made)
        let new = made.map(\.id).filter { titles[$0] == nil && !asked.contains($0) }
        if !new.isEmpty {
            asked.formUnion(new)
            unknown()
        }
    }

    /// The file a conversation is written to, when there is one.
    func transcriptFile(of id: String) async -> URL? {
        await reader.located(id, accounts: accounts(), home: dependencies.context.home)
    }

    /// The end of a conversation that is not running, for the detail of an old one.
    func transcript(of id: String) async -> LiveTranscript {
        await reader.once(id, accounts: accounts(), home: dependencies.context.home)
    }
}

/// Reads away from the main actor, keeping the place in each running transcript.
private actor LiveReader {
    struct Found: Sendable {
        var session: RunningSession
        var transcript: LiveTranscript
    }

    private var readers: [String: LiveTranscriptReader] = [:]
    private var files: [String: URL] = [:]

    func read(accounts: [AccountCopy], home: URL, processes: any ProcessInspector) -> [Found] {
        // A conversation open twice is one row: the one that changed last.
        var latest: [String: RunningSession] = [:]
        for session in findRunningSessions(accounts: accounts, home: home, processes: processes) {
            let id = session.record.sessionId
            if let kept = latest[id], kept.record.since >= session.record.since { continue }
            latest[id] = session
        }
        readers = readers.filter { latest[$0.key] != nil }
        files = files.filter { latest[$0.key] != nil }
        return latest.values.sorted { $0.record.pid < $1.record.pid }.map { session in
            let id = session.record.sessionId
            if files[id] == nil { files[id] = file(of: id, first: session.record.configDir, accounts: accounts, home: home) }
            var reader = readers[id] ?? LiveTranscriptReader()
            if let file = files[id] { reader.read(file) }
            readers[id] = reader
            return Found(session: session, transcript: reader.transcript)
        }
    }

    func located(_ id: String, accounts: [AccountCopy], home: URL) -> URL? {
        files[id] ?? file(of: id, first: nil, accounts: accounts, home: home)
    }

    func once(_ id: String, accounts: [AccountCopy], home: URL) -> LiveTranscript {
        var reader = LiveTranscriptReader(tail: 1 << 20)
        if let file = file(of: id, first: nil, accounts: accounts, home: home) { reader.read(file) }
        return reader.transcript
    }

    private func file(of id: String, first: String?, accounts: [AccountCopy], home: URL) -> URL? {
        guard !id.isEmpty, !id.contains("/") else { return nil }
        var folders = first.map { [URL(fileURLWithPath: $0, isDirectory: true)] } ?? []
        folders.append(home.appendingPathComponent(".claude", isDirectory: true))
        for account in accounts {
            guard let dir = account.cliConfigDir, !dir.isEmpty else { continue }
            folders.append(URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true))
        }
        for folder in folders {
            let projects = folder.appendingPathComponent("projects", isDirectory: true)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] where !name.hasPrefix(".") {
                let file = projects.appendingPathComponent(name).appendingPathComponent("\(id).jsonl")
                if FileManager.default.fileExists(atPath: file.path) { return file }
            }
        }
        return nil
    }
}
