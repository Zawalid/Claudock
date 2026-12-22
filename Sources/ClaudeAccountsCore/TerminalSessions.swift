import Foundation

// Conversations started in a terminal with `claude` leave a transcript but no record in the Claude app. Those are found
// here, from `<cli folder>/projects/<folder>/<id>.jsonl`, so they sit in the list next to the app's own conversations.
// Reading changes nothing. A terminal conversation is not brought into another account by the engine's sync (it has no
// record to copy), so it is listed as not bringable; it can still be read and resumed from the account that holds it.

/// Terminal conversations of the accounts: every transcript that no app record points to and that holds a message.
///
/// The id is `cli_<transcript id>`. The accounts that hold it are the ones whose folder contains the transcript, a folder
/// two accounts share through a link counting for both.
public func scanTerminalSessions(
    accounts: [AccountCopy], home: URL, recorded: [ScannedSession], cache: TranscriptStatsCache, quick: Bool = false
) -> [ScannedSession] {
    let fm = FileManager.default
    var known = Set<String>()
    for item in recorded {
        known.insert(item.cliSessionId)
        known.formUnion(item.cliIds.values)
    }

    struct Found { var url: URL; var holders: [String]; var modified: Date }
    var found: [String: Found] = [:]
    for account in accounts {
        let folder: URL
        if let dir = account.cliConfigDir, !dir.isEmpty {
            folder = URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true)
        } else if account.isDefault {
            folder = home.appendingPathComponent(".claude", isDirectory: true)
        } else {
            continue
        }
        let projects = folder.appendingPathComponent("projects", isDirectory: true).resolvingSymlinksInPath()
        for name in ((try? fm.contentsOfDirectory(atPath: projects.path)) ?? []).sorted() where !name.hasPrefix(".") {
            let sub = projects.appendingPathComponent(name, isDirectory: true)
            for file in ((try? fm.contentsOfDirectory(atPath: sub.path)) ?? []).sorted() where file.hasSuffix(".jsonl") {
                let id = String(file.dropLast(6))
                guard !known.contains(id) else { continue }
                let url = sub.appendingPathComponent(file)
                let modified = ((try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
                if var hit = found[id] {
                    if !hit.holders.contains(account.id) { hit.holders.append(account.id) }
                    if modified > hit.modified { hit.modified = modified; hit.url = url }
                    found[id] = hit
                } else {
                    found[id] = Found(url: url, holders: [account.id], modified: modified)
                }
            }
        }
    }

    if !quick { cache.prepare(found.values.map(\.url)) }

    var out: [ScannedSession] = []
    for (id, item) in found.sorted(by: { $0.key < $1.key }) {
        let stats = quick ? cache.known(item.url) ?? peekTranscript(at: item.url) : cache.stats(for: item.url)
        guard !stats.prompt.isEmpty else { continue }
        let last = stats.last ?? item.modified
        let at = Int(last.timeIntervalSince1970 * 1000)
        var activity: [String: Int] = [:]
        var cliIds: [String: String] = [:]
        for holder in item.holders { activity[holder] = at; cliIds[holder] = id }
        out.append(ScannedSession(
            sessionId: "cli_\(id)", fileName: "", title: nil, cwd: stats.cwd, cliSessionId: id, lastActivityAt: at,
            holders: accounts.map(\.id).filter { item.holders.contains($0) }, activity: activity, cliIds: cliIds,
            bringable: false, transcript: item.url.path, stats: stats
        ))
    }
    return out
}
