import Foundation
import ClaudeAccountsCore

/// Turns what the engine read from the accounts' session files into what the Sessions and Projects pages show.
/// Pure: the same input always gives the same pages, and nothing here touches the disk.
enum RealSessions {
    struct Built: Equatable {
        var sessions: [WorkSession]
        var projects: [WorkProject]
        var servers: [ProjectServer]
        var mainId: String
        /// `local_<id>` to the record's file name, for bringing conversations in.
        var fileNames: [String: String]
    }

    static func build(
        scanned: [ScannedSession], infos: [String: ProjectInfo], accounts: [AccountCopy], home: URL, now: Date,
        pinned: Set<String>, defaultAccounts: [String: String]
    ) -> Built {
        let mainId = (accounts.first(where: \.isDefault) ?? accounts.first)?.id ?? "main"
        let order = accounts.map(\.id)
        let names = projectNames(for: scanned.map(\.cwd))

        var sessions: [WorkSession] = []
        var fileNames: [String: String] = [:]
        for item in scanned {
            if !item.fileName.isEmpty { fileNames[item.sessionId] = item.fileName }
            let holders = order.filter { item.holders.contains($0) }
            let newest = holders.max { lhs, rhs in
                let l = item.activity[lhs] ?? 0, r = item.activity[rhs] ?? 0
                return l != r ? l < r : lhs != mainId && rhs == mainId
            } ?? mainId
            var stale: [String] = []
            if newest == mainId, item.bringable, let top = item.cliIds[mainId], let topActivity = item.activity[mainId] {
                stale = holders.filter { holder in
                    guard holder != mainId, let cli = item.cliIds[holder] else { return false }
                    return cli != top && (item.activity[holder] ?? 0) < topActivity
                }
            }
            // A terminal conversation in a folder two accounts share cannot be told apart: both hold the newest copy.
            let latest = item.fileName.isEmpty && holders.count > 1 ? holders : [newest]
            let stats = item.stats ?? TranscriptStats()
            let last = item.lastActivityAt > 0 ? Date(timeIntervalSince1970: TimeInterval(item.lastActivityAt) / 1000) : nil
            let cwd = clean(item.cwd)
            sessions.append(WorkSession(
                id: item.sessionId,
                title: title(of: item, stats: stats),
                project: names[cwd] ?? "",
                account: newest,
                minutesAgo: last.map { max(0, Int(now.timeIntervalSince($0) / 60)) } ?? 0,
                minutes: stats.minutes,
                messages: stats.messages,
                tokensK: Int((Double(stats.tokens) / 1000).rounded()),
                files: stats.changed.count,
                commits: stats.commits,
                model: prettyModelName(stats.model),
                branch: stats.branch,
                prompt: stats.prompt,
                changed: stats.changed.prefix(8).map { relative($0, to: cwd) },
                holders: holders,
                newerIn: stale.first,
                newerBy: stale.isEmpty ? nil : mainId,
                pinned: pinned.contains(item.sessionId),
                cliId: item.cliSessionId,
                cwd: cwd,
                bringable: item.bringable,
                stale: Set(stale),
                latest: latest,
                hasTranscript: item.stats.map { !$0.partial } ?? false,
                reading: item.stats?.partial ?? false
            ))
        }

        var projects: [WorkProject] = []
        var servers: [ProjectServer] = []
        for (cwd, name) in names.sorted(by: { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }) {
            guard let info = infos[cwd], info.exists else { continue }
            projects.append(WorkProject(
                id: name, path: abbreviated(cwd, home: home), branch: info.branch, dirty: info.dirty,
                hasInstructions: info.hasInstructions, language: info.language, defaultAccount: defaultAccounts[cwd].flatMap { order.contains($0) ? $0 : nil },
                full: cwd, instructionsText: info.instructionsText,
                instructionsAgeDays: info.instructionsModified.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) }
            ))
            for server in info.servers {
                servers.append(ProjectServer(id: "\(name)/\(server.name)", name: server.name, transport: server.transport, project: name))
            }
        }
        return Built(sessions: sessions, projects: projects, servers: servers, mainId: mainId, fileNames: fileNames)
    }

    /// The folders that count as projects: not empty, not a scratch folder.
    static func projectFolders(of scanned: [ScannedSession]) -> [String] {
        Array(Set(scanned.map { clean($0.cwd) }.filter { !$0.isEmpty && !$0.contains("scratch-workspaces") })).sorted()
    }

    /// A short name for each folder: its last component, with the parent added where two folders share one.
    static func projectNames(for folders: [String]) -> [String: String] {
        let unique = Array(Set(folders.map(clean).filter { !$0.isEmpty && !$0.contains("scratch-workspaces") })).sorted()
        var counts: [String: Int] = [:]
        for folder in unique { counts[URL(fileURLWithPath: folder).lastPathComponent, default: 0] += 1 }
        var result: [String: String] = [:]
        var used = Set<String>()
        for folder in unique {
            let url = URL(fileURLWithPath: folder)
            let base = url.lastPathComponent
            var name = base
            if counts[base, default: 0] > 1 { name = "\(base) (\(url.deletingLastPathComponent().lastPathComponent))" }
            if !used.insert(name).inserted { name = folder }
            used.insert(name)
            result[folder] = name
        }
        return result
    }

    static func clean(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespaces)
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }

    static func abbreviated(_ path: String, home: URL) -> String {
        let root = home.path
        if path == root { return "~" }
        return path.hasPrefix(root + "/") ? "~" + path.dropFirst(root.count) : path
    }

    private static func relative(_ path: String, to folder: String) -> String {
        guard !folder.isEmpty, path.hasPrefix(folder + "/") else { return path }
        return String(path.dropFirst(folder.count + 1))
    }

    private static func title(of item: ScannedSession, stats: TranscriptStats) -> String {
        if let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        let first = stats.prompt.split(separator: "\n").first.map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Untitled conversation" }
        return trimmed.count > 80 ? String(trimmed.prefix(80)) + "..." : trimmed
    }

    /// The messages of a transcript as the reading dialog shows them.
    static func transcriptMessages(_ entries: [TranscriptEntry]) -> [TranscriptMessage] {
        entries.enumerated().map { index, entry in
            TranscriptMessage(
                id: index,
                speaker: entry.role == .you ? .you : entry.role == .claude ? .claude : .tools,
                pieces: [TranscriptPiece(text: entry.text, mono: entry.role == .tools)],
                quiet: entry.role == .tools,
                line: entry.line
            )
        }
    }
}
