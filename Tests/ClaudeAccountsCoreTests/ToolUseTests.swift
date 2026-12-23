import Foundation
import Testing
@testable import ClaudeAccountsCore

/// What conversations called, from made-up transcripts.
struct ToolUseTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent("tool-use-\(UUID().uuidString)", isDirectory: true)
    private var account: AccountCopy { AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: home.appendingPathComponent("data").path) }
    private var file: URL { home.appendingPathComponent(".claude/projects/code/c.jsonl") }

    init() throws {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude/projects/code/c/subagents"), withIntermediateDirectories: true)
    }

    private func used(_ name: String, input: String = "{}", day: Int) -> String {
        #"{"type":"assistant","timestamp":"2026-12-\#(day)T10:00:00.000Z","message":{"id":"m\#(day)","content":[{"type":"tool_use","id":"t","name":"\#(name)","input":\#(input)}]}}"# + "\n"
    }

    private func typed(_ content: String, day: Int) -> String {
        #"{"type":"user","timestamp":"2026-12-\#(day)T10:00:00Z","message":{"content":"\#(content)"}}"# + "\n"
    }

    private func second(_ day: Int) throws -> Int {
        Int(try Date.ISO8601FormatStyle().parse("2026-12-\(day)T10:00:00Z").timeIntervalSince1970)
    }

    private func scan(_ cache: ToolUseCache = ToolUseCache()) -> ToolUse {
        scanToolUse(accounts: [account], home: home, cache: cache)
    }

    @Test func skillsAgentsServersAndTypedCommandsAreCounted() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let text = typed("hello", day: 10)
            + used("Skill", input: #"{"skill":"kit:draw"}"#, day: 11)
            + used("mcp__plugin_kit_srv__look", day: 12)
            + used("mcp__notes__add__one", day: 13)
            + typed("<command-message>ship</command-message>\\n<command-name>/ship</command-name>", day: 14)
        try Data(text.utf8).write(to: file)
        try Data(used("Agent", input: #"{"subagent_type":"kit:helper"}"#, day: 15).utf8)
            .write(to: home.appendingPathComponent(".claude/projects/code/c/subagents/a.jsonl"))

        let found = scan()
        #expect(found.last == [
            "call/kit:draw": try second(11), "server/plugin_kit_srv": try second(12), "server/notes": try second(13),
            "call/ship": try second(14), "agent/kit:helper": try second(15),
        ])
        #expect(found.since == (try second(10)))
    }

    @Test func talkingAboutACallIsNotOne() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        // A tool result and a message that quote a command and a call, as when a transcript is read back.
        let quoted = #"{"type":"user","timestamp":"2026-12-11T10:00:00Z","message":{"content":[{"type":"tool_result","content":"<command-name>/quoted</command-name> \"name\":\"mcp__x__y\""}]}}"# + "\n"
        try Data((quoted + typed("see <command-name>/inside</command-name>", day: 12)).utf8).write(to: file)
        #expect(scan().last.isEmpty)
    }

    @Test func openingASkillsFilesOrRunningItsScriptsCounts() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let text = used("Read", input: #"{"file_path":"/Users/x/.claude/skills/draw/SKILL.md"}"#, day: 11)
            + used("Bash", input: #"{"command":"node ~/.claude-two/skills/ship/scripts/go.mjs && cat /Users/x/.agents/skills/linked/notes.md"}"#, day: 12)
            + used("Bash", input: #"{"command":"cd /tmp && cat ~/.claude/skills/shown/SKILL.md; python3 -u $HOME/.claude/skills/tool/run.py"}"#, day: 12)
            // Listing, searching, copying or writing a skill is not using it, and neither is a path in a tool's result.
            + used("Bash", input: #"{"command":"ls ~/.claude/skills/listed/ && grep -r x ~/.claude/skills/searched/ && cp a ~/.claude/skills/copied/SKILL.md"}"#, day: 13)
            + used("Bash", input: #"{"command":"cat > ~/.claude/skills/written/SKILL.md <<EOF\nhello\nEOF"}"#, day: 13)
            + used("Edit", input: #"{"file_path":"/Users/x/.claude/skills/edited/SKILL.md"}"#, day: 13)
            + #"{"type":"user","timestamp":"2026-12-14T10:00:00Z","message":{"content":[{"type":"tool_result","content":"/Users/x/.claude/skills/listed/SKILL.md"}]}}"# + "\n"
        try Data(text.utf8).write(to: file)
        let day12 = try second(12)
        #expect(scan().last == [
            "file/draw": try second(11), "file/ship": day12, "file/linked": day12, "file/shown": day12, "file/tool": day12,
        ])
    }

    @Test func claudeCodesOwnCountsAreReadEvenWithNoConversation() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let at = try second(11)
        try Data(#"{"skillUsage":{"old":{"usageCount":3,"lastUsedAt":\#(at)000},"kit:draw":{"usageCount":1,"lastUsedAt":\#(at)000}},"pluginUsage":{"kit@shop":{"usageCount":4,"lastUsedAt":\#(at)000},"only-installed@shop":{"usageCount":0,"lastUsedAt":\#(at)000}},"mcpServers":{"x":{"env":{"KEY":"secret"}}}}"#.utf8)
            .write(to: home.appendingPathComponent(".claude.json"))
        let found = scan()
        #expect(found.last == ["call/old": at, "call/kit:draw": at, "plugin/kit": at])
        #expect(found.since == nil)
    }

    @Test func onlyWhatWasAddedIsReadAgain() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try Data(used("mcp__notes__add", day: 11).utf8).write(to: file)
        let cache = ToolUseCache()
        #expect(scan(cache).last == ["server/notes": try second(11)])
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(used("mcp__files__read", day: 12).utf8))
        try handle.close()
        let found = scan(cache)
        #expect(found.last == ["server/notes": try second(11), "server/files": try second(12)])
        #expect(found.since == (try second(11)))
    }
}
