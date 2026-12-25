import Foundation
import Testing
@testable import ClaudeAccountsCore

private func line(_ object: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

private func you(_ text: String) -> Data {
    line(["type": "user", "message": ["role": "user", "content": text], "gitBranch": "main"])
}

private func says(_ text: String, message: String = "m1") -> Data {
    line(["type": "assistant", "message": ["id": message, "content": [["type": "text", "text": text]]]])
}

private func calls(_ name: String, _ input: [String: Any], id: String = "t1", message: String = "m1") -> Data {
    line(["type": "assistant", "message": ["id": message, "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]])
}

private func result(_ id: String, _ text: String = "ok") -> Data {
    line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": text]]]])
}

private func read(_ lines: [Data]) -> LiveTranscript {
    var transcript = LiveTranscript()
    for item in lines { transcript.take(item) }
    return transcript
}

private func yours(_ blocks: [String], _ more: [String: Any] = [:]) -> Data {
    var object: [String: Any] = ["type": "user", "message": ["role": "user", "content": blocks.map { ["type": "text", "text": $0] }]]
    object.merge(more) { $1 }
    return line(object)
}

private func answer(_ tokens: (Int, Int, Int), model: String = "claude-opus-5-6", message: String = "m1") -> Data {
    let usage = ["input_tokens": tokens.0, "cache_creation_input_tokens": tokens.1, "cache_read_input_tokens": tokens.2, "output_tokens": 900]
    return line(["type": "assistant", "message": ["id": message, "model": model, "usage": usage, "content": []]])
}

@Suite struct LiveTranscriptTests {
    @Test func theFilesEditedSinceYouLastAskedAreKept() {
        let failed = line(["type": "user", "message": ["role": "user", "content": [
            ["type": "tool_result", "tool_use_id": "t3", "content": "String not found", "is_error": true],
        ]]])
        var transcript = read([
            you("Fix it"),
            calls("Edit", ["file_path": "/w/cart.swift"], id: "t1"), result("t1"),
            calls("Read", ["file_path": "/w/tax.swift"], id: "t2", message: "m2"), result("t2"),
            calls("Edit", ["file_path": "/w/never.swift"], id: "t3", message: "m3"), failed,
            calls("Write", ["file_path": "/w/notes.md"], id: "t4", message: "m4"), result("t4"),
            calls("NotebookEdit", ["notebook_path": "/w/a.ipynb"], id: "t5", message: "m5"), result("t5"),
            calls("Edit", ["file_path": "/w/cart.swift"], id: "t6", message: "m6"), result("t6"),
            calls("Edit", ["file_path": "/w/pending.swift"], id: "t7", message: "m7"),
        ])
        #expect(transcript.edited == ["/w/notes.md", "/w/a.ipynb", "/w/cart.swift"])
        transcript.take(you("Now the tests"))
        #expect(transcript.edited.isEmpty)
    }

    @Test func theLastThingAskedAndWhatWasSaidSinceAreKept() {
        var transcript = read([you("Fix the cart total"), says("Fixed."), you("Now the tax", )])
        #expect(transcript.prompt == "Fix the cart total" && transcript.asked == "Now the tax")
        // The last answer is kept, but it is not an answer to this.
        #expect(transcript.said == "Fixed." && transcript.reply.isEmpty)
        transcript.take(says("Looking at the tax.", message: "m2"))
        #expect(transcript.reply == "Looking at the tax.")
    }

    @Test func whatTheAppsPutAroundAPromptIsNotWhatWasAsked() {
        var transcript = read([yours(["<system-reminder>\nA note.\n</system-reminder>", "Build it", "[Image: source: /x.png]"])])
        #expect(transcript.asked == "Build it")
        transcript.take(yours(["<system-reminder>x</system-reminder>\n\nShip it"]))
        #expect(transcript.asked == "Ship it")
        transcript.take(yours(["<task-notification>done</task-notification>"]))
        transcript.take(yours(["[Request interrupted by user]"]))
        transcript.take(yours(["This session is being continued from a previous conversation."], ["isCompactSummary": true]))
        transcript.take(yours(["Loaded skill text"], ["isMeta": true]))
        #expect(transcript.asked == "Ship it")
    }

    @Test func theSizeOfTheContextIsTheLastThingSent() {
        var transcript = read([answer((10, 2_000, 50_000))])
        #expect(transcript.contextTokens == 52_010 && transcript.model == "claude-opus-5-6")
        transcript.take(answer((5, 100, 60_000), message: "m2"))
        #expect(transcript.contextTokens == 60_105)
        // Notes the app writes itself carry no tokens.
        transcript.take(answer((0, 0, 0), model: "<synthetic>", message: "m3"))
        #expect(transcript.contextTokens == 60_105 && transcript.model == "claude-opus-5-6")
        // After compacting, the old figure is not true any more.
        transcript.take(line(["type": "system", "subtype": "compact_boundary"]))
        #expect(transcript.contextTokens == 0)
    }

    @Test func theWindowIsGivenOnlyWhereItIsCertain() {
        for model in [
            "claude-fable-5-2", "claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5", "claude-opus-4-7", "claude-opus-4-8",
            "claude-sonnet-5", "us.anthropic.claude-opus-4-7-v1:0", "claude-fable-5",
        ] {
            #expect(contextWindow(model: model, used: 1_000) == 1_000_000, "\(model)")
        }
        for model in ["claude-opus-4-6", "claude-sonnet-4-6", "claude-sonnet-4-20250514", "claude-haiku-4-5-20251001", "claude-3-5-sonnet", "glm-4", ""] {
            #expect(contextWindow(model: model, used: 1_000) == nil, "\(model)")
        }
        // More than 200,000 in use can only be the larger window.
        #expect(contextWindow(model: "claude-opus-4-6", used: 200_001) == 1_000_000)
    }

    @Test func keepsWhatWasSaidAndAsked() {
        let transcript = read([you("Fix the cart total"), says("Looking now.")])
        #expect(transcript.prompt == "Fix the cart total")
        #expect(transcript.said == "Looking now.")
        #expect(transcript.branch == "main")
        #expect(transcript.pending.isEmpty)
    }

    @Test func aCallWithoutAResultIsPending() {
        let waiting = read([calls("Bash", ["command": "git push", "description": "Push the branch"])])
        #expect(waiting.pending.map(\.name) == ["Bash"])
        #expect(waiting.pending.first?.command == "git push")
        #expect(waiting.pending.first?.note == "Push the branch")
        let done = read([calls("Bash", ["command": "git push"]), result("t1")])
        #expect(done.pending.isEmpty)
    }

    @Test func callsOfOneAnswerWaitTogetherAndTheNextAnswerClearsThem() {
        var transcript = read([calls("Read", ["file_path": "/a/b.swift"], id: "t1"), calls("Edit", ["file_path": "/a/c.swift"], id: "t2")])
        #expect(transcript.pending.map(\.command) == ["/a/b.swift", "/a/c.swift"])
        // A result too large to read never arrives; the next answer shows the calls are over.
        transcript.take(says("Done.", message: "m2"))
        #expect(transcript.pending.isEmpty)
    }

    @Test func aQuestionKeepsItsChoices() {
        let transcript = read([calls("AskUserQuestion", ["questions": [["question": "Which one?", "options": [["label": "A"], ["label": "B"]]]]])])
        #expect(transcript.pending.first?.question == "Which one?")
        #expect(transcript.pending.first?.options == ["A", "B"])
    }

    @Test func onePressAnswersOnlyOneQuestionWithOneChoiceToMake() {
        func pending(_ questions: [[String: Any]]) -> Bool? {
            read([calls("AskUserQuestion", ["questions": questions])]).pending.first?.oneAnswer
        }
        let one: [String: Any] = ["question": "Which?", "options": [["label": "A"], ["label": "B"]]]
        var several = one
        several["multiSelect"] = true
        #expect(pending([one]) == true)
        #expect(pending([several]) == false)
        #expect(pending([one, one]) == false)
        #expect(pending([["question": "Which?"]]) == false)
        // A choice without a name cannot be told from another, so none of them is pressed.
        #expect(pending([["question": "Which?", "options": [["label": "A"], ["value": "b"]]]]) == false)
    }

    @Test func yourNextMessageEndsWhatWasPending() {
        let transcript = read([calls("Bash", ["command": "ls"]), you("[Request interrupted by user]")])
        #expect(transcript.pending.isEmpty)
        #expect(transcript.prompt.isEmpty)
    }

    @Test func injectedMessagesAreNotYourPrompt() {
        let transcript = read([you("<system-reminder>x</system-reminder>"), you("Do the thing")])
        #expect(transcript.prompt == "Do the thing")
    }

    @Test func aSidechainIsIgnored() {
        let side = line(["type": "assistant", "isSidechain": true, "message": ["id": "s", "content": [["type": "text", "text": "helper"]]]])
        #expect(read([says("Main line."), side]).said == "Main line.")
    }

    @Test func titlesComeFromTheBestSource() {
        let summary = line(["type": "summary", "summary": "From summary"])
        let ai = line(["type": "ai-title", "aiTitle": "From the model"])
        let custom = line(["type": "custom-title", "customTitle": "Named by you"])
        #expect(read([summary]).title == "From summary")
        #expect(read([ai, summary]).title == "From the model")
        #expect(read([custom, ai]).title == "Named by you")
    }

    @Test func followsATodoList() {
        let transcript = read([calls("TodoWrite", ["todos": [
            ["content": "Read", "status": "completed"], ["content": "Fix", "status": "in_progress"], ["content": "Test", "status": "pending"],
        ]])])
        #expect(transcript.steps.map(\.text) == ["Read", "Fix", "Test"])
        #expect(transcript.steps.map(\.state) == [.done, .current, .waiting])
    }

    @Test func followsAPlanThatMovesForward() {
        let start = calls("mcp__ccd_turn__update_plan", ["items": [
            ["content": "One", "status": "in_progress"], ["content": "Two", "status": "pending"], ["content": "Three", "status": "pending"],
        ]], id: "p1")
        let advance = calls("mcp__ccd_turn__update_plan", ["advance": true], id: "p2", message: "m2")
        #expect(read([start, advance]).steps.map(\.state) == [.done, .current, .waiting])
        let jump = calls("mcp__ccd_turn__update_plan", ["done": [2], "start": 3], id: "p3", message: "m3")
        #expect(read([start, jump]).steps.map(\.state) == [.current, .done, .current])
        let wrap = calls("mcp__ccd_turn__wrap_up", ["recap": "x"], id: "p4", message: "m4")
        #expect(read([start, advance, wrap]).steps.map(\.state) == [.done, .done, .waiting])
    }

    @Test func followsTasksByTheirNumbers() {
        let transcript = read([
            calls("TaskCreate", ["subject": "First"], id: "c1"), result("c1", "Task #7 created successfully: First"),
            calls("TaskCreate", ["subject": "Second"], id: "c2", message: "m2"), result("c2", "Task #8 created successfully: Second"),
            calls("TaskUpdate", ["taskId": "8", "status": "in_progress"], id: "u1", message: "m3"), result("u1"),
            calls("TaskUpdate", ["taskId": "7", "status": "completed"], id: "u2", message: "m4"), result("u2"),
        ])
        #expect(transcript.steps.map(\.state) == [.done, .current])
    }

    @Test func aFinishedPlanGoesAwayWithYourNextMessage() {
        let done = calls("TodoWrite", ["todos": [["content": "Read", "status": "completed"]]])
        #expect(read([done, result("t1"), you("And now this")]).steps.isEmpty)
        let open = calls("TodoWrite", ["todos": [["content": "Read", "status": "in_progress"]]])
        #expect(read([open, result("t1"), you("Also this")]).steps.count == 1)
    }

    @Test func knowsWhichBackgroundCommandsStillRun() {
        let start = calls("Bash", ["command": "docker build .", "run_in_background": true])
        let running = read([start, result("t1", "Command running in background with ID: b7x. Output is being written to: /tmp/o")])
        #expect(running.background == ["docker build ."])
        let notice = you("<task-notification>\n<task-id>b7x</task-id>\n<status>completed</status>\n</task-notification>")
        #expect(read([start, result("t1", "Command running in background with ID: b7x."), notice]).background.isEmpty)
    }

    @Test func readsOnFromWhereItStopped() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(UUID().uuidString).jsonl")
        try (you("Start") + Data("\n".utf8) + says("Half")).write(to: file)
        var reader = LiveTranscriptReader()
        reader.read(file)
        // The last line has no newline yet, so it is read once it is whole.
        #expect(reader.transcript.prompt == "Start")
        #expect(reader.transcript.said.isEmpty)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        reader.read(file)
        #expect(reader.transcript.said == "Half")
    }

    @Test func aLongFileIsReadFromNearItsEnd() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("long-\(UUID().uuidString).jsonl")
        var data = you("Very first") + Data("\n".utf8)
        for index in 0..<200 { data += says("Answer \(index)", message: "m\(index)") + Data("\n".utf8) }
        try data.write(to: file)
        var reader = LiveTranscriptReader(tail: 2_000)
        reader.read(file)
        #expect(reader.transcript.said == "Answer 199")
        #expect(reader.transcript.prompt.isEmpty)
    }

    @Test func classifiesWhatASessionIsDoing() {
        let ask = read([calls("AskUserQuestion", ["questions": [["question": "Which?"]]])])
        let bash = read([calls("Bash", ["command": "ls"])])
        let background = read([calls("Bash", ["command": "sleep 9", "run_in_background": true]), result("t1", "Command running in background with ID: a1.")])
        #expect(liveState(status: "waiting", waitingFor: "permission prompt", transcript: bash, runsShell: false) == .permission)
        #expect(liveState(status: "waiting", waitingFor: "permission prompt", transcript: ask, runsShell: false) == .question)
        #expect(liveState(status: "waiting", waitingFor: "input needed", transcript: nil, runsShell: false) == .question)
        #expect(liveState(status: "busy", waitingFor: "", transcript: bash, runsShell: true) == .working)
        #expect(liveState(status: "idle", waitingFor: "", transcript: background, runsShell: true) == .background)
        #expect(liveState(status: "idle", waitingFor: "", transcript: background, runsShell: false) == .idle)
        #expect(liveState(status: "", waitingFor: "", transcript: nil, runsShell: false) == .idle)
    }
}
