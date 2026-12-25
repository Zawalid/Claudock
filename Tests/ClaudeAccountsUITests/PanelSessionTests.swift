import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func transcript(_ lines: [[String: Any]]) -> LiveTranscript {
    var transcript = LiveTranscript()
    for line in lines { transcript.take((try? JSONSerialization.data(withJSONObject: line)) ?? Data()) }
    return transcript
}

private func call(_ name: String, _ input: [String: Any], id: String = "t1") -> [String: Any] {
    ["type": "assistant", "message": ["id": "m-\(id)", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]]
}

private func says(_ text: String) -> [String: Any] {
    ["type": "assistant", "message": ["id": "said", "content": [["type": "text", "text": text]]]]
}

private func running(
    status: String = "busy", waitingFor: String = "", cwd: String = "/Users/x/shop-web", ago: TimeInterval = 240, shell: Bool = false
) -> RunningSession {
    RunningSession(
        record: LiveRecord(
            pid: 5, sessionId: "s-1", cwd: cwd, status: status, waitingFor: waitingFor, startedAt: now.addingTimeInterval(-900),
            since: now.addingTimeInterval(-ago), entrypoint: "claude-desktop", configDir: "/x"
        ),
        accountId: "alpha", host: .desktop(pid: 9), runsShell: shell
    )
}

private func make(_ running: RunningSession, _ lines: [[String: Any]] = [], title: String? = nil) -> PanelSession {
    PanelSession.make(running, transcript: transcript(lines), title: title, now: now)
}

@Suite struct PanelSessionTests {
    @Test func aPermissionSaysWhatItWantsToRun() {
        let session = make(
            running(status: "waiting", waitingFor: "permission prompt"),
            [call("Bash", ["command": "git push origin fix", "description": "Push the branch"])]
        )
        #expect(session.state == .permission)
        #expect(session.lead == "Wants to run")
        #expect(session.line == "git push origin fix")
        #expect(session.command == "git push origin fix")
        #expect(session.note == "Push the branch")
        #expect(session.since == now.addingTimeInterval(-240))
    }

    @Test func aPermissionForAFileNamesTheFile() {
        let waiting = running(status: "waiting", waitingFor: "permission prompt")
        let edit = make(waiting, [call("Edit", ["file_path": "/a/b/pricing.astro"])])
        #expect(edit.lead == "Wants to edit")
        #expect(edit.line == "pricing.astro")
        let other = make(waiting, [call("mcp__github__create_issue", [:])])
        #expect(other.lead == "Wants to use")
        #expect(other.line == "create issue")
        let plan = make(waiting, [call("ExitPlanMode", ["plan": "x"])])
        #expect(plan.lead == "Has a plan")
        #expect(plan.line == "for you to approve")
    }

    @Test func aQuestionShowsTheQuestionAndItsChoices() {
        let session = make(
            running(status: "waiting", waitingFor: "input needed"),
            [call("AskUserQuestion", ["questions": [["question": "Which one?", "options": [["label": "A"], ["label": "B"]]]]])]
        )
        #expect(session.state == .question)
        #expect(session.lead == "Asks")
        #expect(session.line == "Which one?")
        #expect(session.options == ["A", "B"])
    }

    @Test func workingSaysWhatItIsDoingAndWhichStep() {
        let plan = call("TodoWrite", ["todos": [
            ["content": "One", "status": "completed"], ["content": "Two", "status": "in_progress"], ["content": "Three", "status": "pending"],
        ]], id: "p")
        let done: [String: Any] = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "p", "content": "ok"]]]]
        let edit = make(running(), [plan, done, call("Edit", ["file_path": "/a/pricing.astro"])])
        #expect(edit.line == "Editing pricing.astro")
        #expect(make(running()).line == "Thinking")
        #expect(make(running(), [call("Bash", ["command": "pnpm test", "description": "Run the tests"])]).line == "Run the tests")
    }

    @Test func aBackgroundCommandIsWaitedOn() {
        let session = make(running(status: "idle", shell: true), [
            call("Bash", ["command": "docker build .", "run_in_background": true]),
            ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "Command running in background with ID: b1."]]]],
        ])
        #expect(session.state == .background)
        #expect(session.line == "Waiting on a command")
        #expect(session.command == "docker build .")
    }

    @Test func aRecentAnswerIsFinishedAndAnOldOneIsIdle() {
        let recent = make(running(status: "idle", ago: 600), [says("## Done\n\nThe notes are in **CHANGELOG.md**.")])
        #expect(recent.state == .finished)
        #expect(recent.line == "Done")
        #expect(recent.said.hasPrefix("## Done"))
        #expect(make(running(status: "idle", ago: 7200), [says("Ok.")]).state == .idle)
        #expect(make(running(status: "idle", ago: 60)).state == .idle)
    }

    @Test func theTitleComesFromTheListThenTheTranscriptThenTheFolder() {
        let named: [String: Any] = ["type": "ai-title", "aiTitle": "From the transcript"]
        let asked: [String: Any] = ["type": "user", "message": ["content": "Fix the cart total\nplease"]]
        #expect(make(running(), [named], title: "From the list").title == "From the list")
        #expect(make(running(), [named, asked]).title == "From the transcript")
        #expect(make(running(), [asked]).title == "Fix the cart total")
        #expect(make(running()).title == "shop-web")
    }

    @Test func aWorktreeBelongsToItsRepository() {
        #expect(PanelText.project("/Users/x/Personal/shop-web/.claude/worktrees/new-thing-1a2b") == "shop-web")
        #expect(PanelText.project("/Users/x/Personal/atlas-api/") == "atlas-api")
        #expect(PanelText.project("/tmp/claude/scratch-workspaces/x1") == "Scratch")
        #expect(PanelText.project("") == "No project")
    }

    @Test func agesAreShort() {
        #expect(PanelText.age(now.addingTimeInterval(-20), now: now) == "now")
        #expect(PanelText.age(now.addingTimeInterval(-240), now: now) == "4 min")
        #expect(PanelText.age(now.addingTimeInterval(-7300), now: now) == "2 h")
        #expect(PanelText.age(now.addingTimeInterval(-200_000), now: now) == "2 d")
    }

    @Test func markdownBecomesOnePlainLine() {
        #expect(PanelText.plain("\n\n- **All** `tests` pass, see [the log](http://x).\nMore.") == "All tests pass, see the log.")
        #expect(PanelText.plain("> quoted") == "quoted")
    }

    @Test func theStepIsShownApartAndOnlyWhileRunning() {
        let plan = call("TodoWrite", ["todos": [
            ["content": "One", "status": "completed"], ["content": "Two", "status": "in_progress"], ["content": "Three", "status": "pending"],
        ]], id: "p")
        let working = make(running(), [plan])
        #expect(working.progress == "2/3")
        #expect(working.ring == 2.0 / 3.0)
        #expect(make(running(status: "idle"), [plan]).progress == nil)
        #expect(make(running(), []).progress == nil && make(running(), []).ring == nil)
    }

    @Test func aRingNeverLooksFinishedWhileStillWorking() {
        let plan = call("TodoWrite", ["todos": [["content": "Only", "status": "in_progress"]]], id: "p")
        #expect(make(running(), [plan]).ring == 0.92)
    }

    @Test func whatWasAskedSaidAndUsedIsCarried() {
        let session = make(running(), [
            ["type": "user", "message": ["role": "user", "content": "Add a cinema"]],
            ["type": "assistant", "message": [
                "id": "a", "model": "claude-opus-5-6", "usage": ["input_tokens": 1, "cache_read_input_tokens": 619_999],
                "content": [["type": "text", "text": "## Looking\n\nat **photos** first."]],
            ]],
        ])
        #expect(session.asked == "Add a cinema")
        #expect(session.reply == "## Looking\n\nat **photos** first.")
        #expect(PanelText.excerpt(session.reply) == "Looking\nat **photos** first.")
        #expect(session.context == PanelContext(tokens: 620_000, window: 1_000_000))
        #expect(session.context?.words == "62% full")
        #expect(make(running()).context == nil)
    }

    @Test func aContextOfUnknownSizeIsCountedInTokens() {
        #expect(PanelContext(tokens: 124_400, window: nil).words == "124k tokens")
        #expect(PanelContext(tokens: 300, window: nil).words == "1k tokens")
        #expect(PanelContext(tokens: 4_000, window: 1_000_000).words == "1% full")
    }
}

@Suite struct EditedFileNameTests {
    @Test func aFileInTheSessionsFolderIsNamedFromThere() {
        #expect(PanelText.fileName("/w/shop/Sources/Cart.swift", in: "/w/shop") == "Sources/Cart.swift")
        #expect(PanelText.fileName("/w/shop/.claude/worktrees/tax-1a2b/Sources/Tax.swift", in: "/w/shop") == "Sources/Tax.swift")
        #expect(PanelText.fileName("/elsewhere/notes.md", in: "/w/shop") == "notes.md")
        #expect(PanelText.fileName("/w/shop-web/a.swift", in: "/w/shop") == "a.swift")
        #expect(PanelText.fileName("/w/a.swift", in: "") == "a.swift")
    }
}
