import Foundation
import SwiftUI
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Searching inside conversations, against temp folders only.
@MainActor
@Suite struct TalkSearchTests {
    private func make() async throws -> (UIBox, AppModel) {
        let box = try UIBox()
        let cli = try box.writeCLIFolders()
        let project = box.home.appendingPathComponent("code/shop", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        for (id, title, text, minutes) in [("a", "Fix the cart", "the coupon is applied twice", 10), ("b", "Release notes", "mention the Coupon fix first", 60), ("c", "Plan the week", "nothing about that", 5)] {
            try UIBox.writeJSON(
                ["sessionId": "local_\(id)", "cliSessionId": "cli-\(id)", "cwd": project.path, "title": title, "isArchived": false, "lastActivityAt": 1_799_999_000_000 - minutes * 60_000],
                to: box.alphaSessions.appendingPathComponent("local_\(id).json")
            )
            let line = #"{"type":"user","timestamp":"2027-01-15T07:00:00.000Z","message":{"content":"\#(text)"}}"#
            try Data((line + "\n").utf8).write(to: cli.main.appendingPathComponent("projects/p/cli-\(id).jsonl"))
        }
        let model = AppModel(dependencies: box.dependencies())
        await model.refresh()
        await model.sessionFiles.reload()
        return (box, model)
    }

    @Test func findsTheConversationsThatSaidIt() async throws {
        let (box, model) = try await make()
        defer { box.cleanup() }
        let search = model.talkSearch()
        await search.search(" coupon ", in: model.workspace.sessions.sessions)
        #expect(search.words == "coupon")
        #expect(search.hits.keys.sorted() == ["local_a", "local_b"])
        #expect(search.hits["local_b"]?.shown.first?.match == "Coupon")
        #expect(!search.searching)

        // The list shows them beside those whose title or first request matches.
        let store = model.workspace.sessions
        store.filter.query = "coupon"
        #expect(Set(store.visible(also: search.found(for: store.filter.query)).map(\.id)) == ["local_a", "local_b"])
        // Results for other words are not used.
        store.filter.query = "coupons"
        #expect(search.found(for: store.filter.query).isEmpty)
    }

    @Test func twoLettersSearchTitlesOnly() async throws {
        let (box, model) = try await make()
        defer { box.cleanup() }
        let search = model.talkSearch()
        await search.search("coupon", in: model.workspace.sessions.sessions)
        await search.search("co", in: model.workspace.sessions.sessions)
        #expect(search.words.isEmpty && search.hits.isEmpty)
    }

    @Test func theAccountFilterStillApplies() async throws {
        let (box, model) = try await make()
        defer { box.cleanup() }
        let search = model.talkSearch()
        let store = model.workspace.sessions
        await search.search("coupon", in: store.sessions)
        store.filter.query = "coupon"
        store.filter.account = "beta"
        #expect(store.visible(also: search.found(for: "coupon")).isEmpty)
    }

    @Test func theMatchIsMarkedEverywhereItAppears() {
        let marked = TalkText.marked("Coupon or coupon, not both", "coupon")
        let runs = marked.runs.filter { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) }
        #expect(runs == ["Coupon", "coupon"])
        #expect(TalkText.marked("nothing", "").runs.allSatisfy { $0.backgroundColor == nil })
    }
}
