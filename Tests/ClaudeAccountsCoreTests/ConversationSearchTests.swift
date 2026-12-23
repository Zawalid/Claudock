import Foundation
import Testing
@testable import ClaudeAccountsCore

@Suite struct ConversationSearchTests {
    private func line(_ type: String, _ content: Any, _ extra: [String: Any] = [:]) throws -> String {
        var object: [String: Any] = ["type": type, "message": ["role": type, "content": content]]
        for (key, value) in extra { object[key] = value }
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func said(_ text: String) -> [[String: Any]] { [["type": "text", "text": text]] }

    private func transcript(_ lines: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("talk-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }

    @Test func findsWhatYouAndClaudeWrote() throws {
        let url = try transcript([
            try line("user", "The total ignores the coupon when there are two items"),
            try line("assistant", said("Nothing to see here")),
            try line("assistant", said("The Coupon is applied before tax")),
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let hits = try #require(searchConversation(at: url, for: "coupon"))
        #expect(hits.count == 2)
        #expect(hits.shown.map(\.role) == [.you, .claude])
        #expect(hits.shown.map(\.line) == [0, 2])
        #expect(hits.shown[0].before == "The total ignores the ")
        #expect(hits.shown[0].match == "coupon")
        #expect(hits.shown[0].after == " when there are two items")
        #expect(hits.shown[1].match == "Coupon")
    }

    /// Only the words of the two of you: not what a tool read or ran, nor what was written for the model.
    @Test func leavesOutEverythingElse() throws {
        let url = try transcript([
            try line("user", [["type": "tool_result", "content": "coupon in a file"]]),
            try line("assistant", [["type": "tool_use", "name": "Bash", "input": ["command": "grep coupon ."]]]),
            try line("assistant", [["type": "thinking", "thinking": "the coupon"]]),
            try line("assistant", said("coupon from a sub-agent"), ["isSidechain": true]),
            try line("user", "coupon in a note", ["isMeta": true]),
            try line("user", "coupon in a summary of earlier talk", ["isCompactSummary": true]),
            try line("user", "<task-notification>coupon</task-notification>"),
            try line("user", "<system-reminder>\ncoupon\n</system-reminder>\nPlease carry on"),
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(searchConversation(at: url, for: "coupon") == nil)
        #expect(searchConversation(at: url, for: "carry on")?.count == 1)
    }

    @Test func ignoresCapitalsAccentedOnesToo() throws {
        let url = try transcript([
            try line("user", "Voici le Résumé demandé"),
            try line("assistant", said("He said \"apply it\" twice, then C:\\temp")),
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(searchConversation(at: url, for: "résumé")?.count == 1)
        #expect(searchConversation(at: url, for: "RÉSUMÉ")?.count == 1)
        #expect(searchConversation(at: url, for: "\"apply it\"")?.count == 1)
        #expect(searchConversation(at: url, for: "c:\\temp")?.count == 1)
        #expect(searchConversation(at: url, for: "absent") == nil)
        #expect(searchConversation(at: url, for: "   ") == nil)
    }

    @Test func showsTheFirstFewAndCountsTheRest() throws {
        let url = try transcript(try (1...5).map { try line("assistant", said("coupon \($0)")) })
        defer { try? FileManager.default.removeItem(at: url) }
        let hits = try #require(searchConversation(at: url, for: "coupon", shown: 2))
        #expect(hits.count == 5)
        #expect(hits.shown.map(\.after) == [" 1", " 2"])
    }

    @Test func aSnippetIsOneShortLine() throws {
        let long = String(repeating: "word ", count: 40) + "coupon\n\nand " + String(repeating: "more ", count: 60)
        let url = try transcript([try line("user", long)])
        defer { try? FileManager.default.removeItem(at: url) }
        let hit = try #require(searchConversation(at: url, for: "coupon")?.shown.first)
        #expect(hit.before.hasPrefix("...word"))
        #expect(hit.before.count <= 45)
        #expect(hit.after.hasPrefix(" and more"))
        #expect(hit.after.hasSuffix("..."))
        #expect(hit.after.count <= 95)
    }

    @Test func theReaderCanOpenAroundAnEarlyMatch() throws {
        let url = try transcript(try (0..<100).map { try line("user", "message \($0)") })
        defer { try? FileManager.default.removeItem(at: url) }
        let latest = readTranscript(at: url, limit: 10)
        #expect(latest.last?.text == "message 99")
        #expect(latest.last?.line == 99)

        let around = readTranscript(at: url, limit: 10, around: 30)
        #expect(around.contains { $0.line == 30 && $0.text == "message 30" })
        #expect(around.first?.text == "27 earlier entries are not shown.")
        #expect(around.last?.text == "63 later entries are not shown.")
        #expect(around.count == 12)
    }
}
