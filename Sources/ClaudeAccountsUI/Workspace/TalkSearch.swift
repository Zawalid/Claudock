import SwiftUI
import ClaudeAccountsCore

/// Searching inside conversations. Results are shown as they are found, newest conversation first.
@MainActor
@Observable
final class TalkSearch {
    /// Fewer letters would match nearly everything.
    static let shortest = 3
    private static let batch = 12

    /// What was found, by session id.
    private(set) var hits: [String: TalkHits] = [:]
    /// The words `hits` are for. Empty when nothing is being searched.
    private(set) var words = ""
    private(set) var searching = false

    @ObservationIgnored private let accounts: @MainActor () -> [AccountCopy]
    @ObservationIgnored private let home: URL
    /// The newest search; an older one still running stops adding to the results.
    @ObservationIgnored private var run = 0

    init(accounts: @escaping @MainActor () -> [AccountCopy], home: URL) {
        self.accounts = accounts
        self.home = home
    }

    static func worth(_ query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count >= shortest ? trimmed : ""
    }

    /// The conversations found for `query`, or none when the results are for other words.
    func found(for query: String) -> Set<String> {
        Self.worth(query) == words ? Set(hits.keys) : []
    }

    /// Stops when its task is cancelled or a newer search starts.
    func search(_ query: String, in sessions: [WorkSession]) async {
        run += 1
        let mine = run
        let wanted = Self.worth(query)
        if wanted != words {
            words = wanted
            hits = [:]
        }
        guard !wanted.isEmpty else { searching = false; return }
        searching = true
        defer { if mine == run { searching = false } }
        let files = await Self.files(accounts: accounts(), home: home)
        let asked = sessions.sorted { $0.minutesAgo < $1.minutesAgo }.compactMap { session in
            files[session.cliId].map { (session.id, $0) }
        }
        var start = 0
        var found: Set<String> = []
        while start < asked.count {
            guard mine == run, !Task.isCancelled else { return }
            let slice = Array(asked[start..<min(start + Self.batch, asked.count)])
            let some = await Self.look(slice, for: wanted)
            guard mine == run else { return }
            for (id, value) in some where hits[id] != value { hits[id] = value }
            found.formUnion(some.keys)
            start += Self.batch
        }
        // A conversation that no longer says it, or is gone.
        for id in hits.keys where !found.contains(id) { hits[id] = nil }
    }

    @concurrent
    private nonisolated static func files(accounts: [AccountCopy], home: URL) async -> [String: URL] {
        transcriptFiles(accounts: accounts, home: home)
    }

    @concurrent
    private nonisolated static func look(_ files: [(String, URL)], for words: String) async -> [String: TalkHits] {
        await withTaskGroup(of: (String, TalkHits?).self) { group in
            for (id, url) in files {
                group.addTask { (id, searchConversation(at: url, for: words)) }
            }
            var found: [String: TalkHits] = [:]
            for await (id, hits) in group { found[id] = hits }
            return found
        }
    }
}

/// How the words of a search are marked in text.
enum TalkText {
    private static var style: AttributeContainer {
        var style = AttributeContainer()
        style.backgroundColor = Tone.mark
        style.foregroundColor = Tone.text
        style.inlinePresentationIntent = .stronglyEmphasized
        return style
    }

    /// Marks every appearance of `words`, capitals aside.
    static func mark(_ text: inout AttributedString, _ words: String) {
        guard !words.isEmpty else { return }
        var from = text.startIndex
        while let range = text[from...].range(of: words, options: .caseInsensitive) {
            text[range].mergeAttributes(style)
            from = range.upperBound
        }
    }

    static func marked(_ text: String, _ words: String) -> AttributedString {
        var out = AttributedString(text)
        mark(&out, words)
        return out
    }

    /// The words around a match, with the match marked.
    static func snippet(_ match: TalkMatch) -> AttributedString {
        let found = AttributedString(match.match, attributes: style)
        return AttributedString(match.before) + found + AttributedString(match.after)
    }

    static func speaker(_ role: TranscriptEntry.Role) -> String { role == .you ? "You" : "Claude" }
}
