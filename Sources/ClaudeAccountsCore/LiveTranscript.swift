import Foundation

// What a running session is doing, read from the end of its transcript: what Claude last said, the calls still waiting
// for a result, the plan, and commands left running. The file is read on from where the last read stopped.

public struct LiveTranscript: Equatable, Sendable {
    /// A tool call without a result yet.
    public struct Call: Equatable, Sendable {
        public var id: String
        public var name: String
        /// The command, the file, or empty.
        public var command: String
        /// What the call says it is for.
        public var note: String
        public var question: String
        public var options: [String]

        public init(id: String, name: String, command: String = "", note: String = "", question: String = "", options: [String] = []) {
            self.id = id; self.name = name; self.command = command; self.note = note
            self.question = question; self.options = options
        }
    }

    public enum StepState: Equatable, Sendable { case waiting, current, done }

    public struct Step: Equatable, Sendable {
        public var text: String
        public var state: StepState

        public init(text: String, state: StepState) {
            self.text = text; self.state = state
        }
    }

    /// The first thing you wrote in what was read.
    public private(set) var prompt = ""
    public private(set) var branch = ""
    /// The last thing Claude said.
    public private(set) var said = ""
    public private(set) var pending: [Call] = []
    public private(set) var steps: [Step] = []
    /// Commands left running in the background, oldest first.
    public var background: [String] { commands.map(\.command) }
    /// Its title: yours, else the model's, else the summary.
    public var title: String { [custom, generated, summary].first { !$0.isEmpty } ?? "" }

    private var custom = ""
    private var generated = ""
    private var summary = ""
    private var answer = ""
    private var commands: [Background] = []
    /// The task number of each step, or the id of the call that is making it.
    private var taskKeys: [String] = []

    private struct Background: Equatable, Sendable {
        var id: String
        var command: String
    }

    public init() {}

    public mutating func take(_ line: Data) {
        guard let object = parseLine(line), let type = object["type"] as? String else { return }
        switch type {
        case "custom-title": custom = object["customTitle"] as? String ?? custom
        case "ai-title": generated = object["aiTitle"] as? String ?? generated
        case "summary": summary = object["summary"] as? String ?? summary
        default: break
        }
        if (object["isSidechain"] as? Bool) == true || (object["isMeta"] as? Bool) == true { return }
        if let branch = object["gitBranch"] as? String, !branch.isEmpty { self.branch = branch }
        // A background command that ended is reported in a notice, whichever kind of line carries it.
        if line.range(of: Data("<task-id>".utf8)) != nil { notice(String(decoding: line, as: UTF8.self)) }
        guard let message = object["message"] as? [String: Any] else { return }
        if type == "user" {
            takeYours(message)
        } else if type == "assistant" {
            takeAnswer(message)
        }
    }

    /// A line too long to keep: only the call it answers is read from its start.
    mutating func skip(_ head: Data) {
        let text = String(decoding: head, as: UTF8.self)
        guard text.contains("tool_result"), let id = text.firstMatch(of: /"tool_use_id":"([^"]+)"/)?.1 else { return }
        resolve(String(id), "")
    }

    private mutating func takeYours(_ message: [String: Any]) {
        for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_result" {
            guard let id = block["tool_use_id"] as? String else { continue }
            var text = block["content"] as? String ?? ""
            if let parts = block["content"] as? [[String: Any]] {
                text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
            }
            resolve(id, text)
        }
        guard let text = humanText(message), !text.hasPrefix("<") else { return }
        pending = []
        // "[Request interrupted by user]" is the app speaking.
        guard !text.hasPrefix("[") else { return }
        if steps.allSatisfy({ $0.state == .done }) { replaceSteps([]) }
        if prompt.isEmpty { prompt = String(text.prefix(400)) }
    }

    private mutating func takeAnswer(_ message: [String: Any]) {
        // One answer is written a block at a time, under one id. A new id means the earlier calls are over.
        let id = message["id"] as? String ?? ""
        if id != answer {
            pending = []
            answer = id
        }
        for block in message["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text":
                let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { said = String(text.prefix(2000)) }
            case "tool_use":
                guard let name = block["name"] as? String, let callId = block["id"] as? String else { continue }
                take(callId, name: name, input: block["input"] as? [String: Any] ?? [:])
            default: break
            }
        }
    }

    private mutating func take(_ id: String, name: String, input: [String: Any]) {
        var call = Call(id: id, name: name)
        let target = input["command"] ?? input["file_path"] ?? input["notebook_path"] ?? input["pattern"] ?? input["url"] ?? input["query"]
        call.command = String((target as? String ?? "").prefix(2000))
        call.note = input["description"] as? String ?? ""
        if let question = (input["questions"] as? [[String: Any]])?.first {
            call.question = question["question"] as? String ?? ""
            call.options = (question["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
        }
        pending.append(call)
        plan(id, name: name, input: input)
        if name == "TaskStop" || name == "KillShell", let stopped = (input["task_id"] ?? input["shell_id"]) as? String {
            commands.removeAll { $0.id == stopped }
        }
    }

    private mutating func plan(_ id: String, name: String, input: [String: Any]) {
        func state(_ value: Any?) -> StepState {
            switch value as? String {
            case "completed": return .done
            case "in_progress": return .current
            default: return .waiting
            }
        }
        func steps(_ list: [[String: Any]]) -> [Step] {
            list.compactMap { item in (item["content"] as? String).map { Step(text: $0, state: state(item["status"])) } }
        }
        if name == "TodoWrite", let todos = input["todos"] as? [[String: Any]] {
            replaceSteps(steps(todos))
        } else if name.hasSuffix("__update_plan") {
            if let items = input["items"] as? [[String: Any]] {
                replaceSteps(steps(items))
                return
            }
            if input["advance"] as? Bool == true {
                if let now = self.steps.firstIndex(where: { $0.state == .current }) { self.steps[now].state = .done }
                if let next = self.steps.firstIndex(where: { $0.state == .waiting }) { self.steps[next].state = .current }
            }
            for number in input["done"] as? [Int] ?? [] where self.steps.indices.contains(number - 1) { self.steps[number - 1].state = .done }
            if let number = input["start"] as? Int, self.steps.indices.contains(number - 1) { self.steps[number - 1].state = .current }
        } else if name.hasSuffix("__wrap_up") {
            for index in self.steps.indices where self.steps[index].state == .current { self.steps[index].state = .done }
        } else if name == "TaskCreate", let subject = input["subject"] as? String {
            self.steps.append(Step(text: subject, state: .waiting))
            taskKeys.append(id)
        } else if name == "TaskUpdate", let task = input["taskId"] as? String, let index = taskKeys.firstIndex(of: task) {
            if input["status"] as? String == "deleted" {
                self.steps.remove(at: index)
                taskKeys.remove(at: index)
            } else if input["status"] != nil {
                self.steps[index].state = state(input["status"])
            }
        }
    }

    private mutating func replaceSteps(_ new: [Step]) {
        steps = new
        taskKeys = Array(repeating: "", count: new.count)
    }

    private mutating func resolve(_ id: String, _ text: String) {
        let call = pending.first { $0.id == id }
        pending.removeAll { $0.id == id }
        if let index = taskKeys.firstIndex(of: id), let number = text.firstMatch(of: /#(\d+)/)?.1 {
            taskKeys[index] = String(number)
        }
        if let call, let started = text.firstMatch(of: /running in background with ID: ([A-Za-z0-9_-]+)/)?.1 {
            commands.append(Background(id: String(started), command: call.command))
        }
    }

    private mutating func notice(_ text: String) {
        // The line is JSON, which may write "</" as "<\\/".
        for match in text.matches(of: /<task-id>([A-Za-z0-9_-]+)<\\?\/task-id>/) {
            let id = String(match.1)
            let rest = text[match.range.upperBound...].prefix(600)
            if rest.firstMatch(of: /<status>(completed|failed|killed|stopped)<\\?\/status>/) != nil {
                commands.removeAll { $0.id == id }
            }
        }
    }
}

/// One transcript being followed.
public struct LiveTranscriptReader: Sendable {
    public private(set) var transcript = LiveTranscript()
    /// How much of the end of a long file the first read takes.
    private let tail: Int
    private var offset = 0
    private var begun = false

    public init(tail: Int = 4 << 20) {
        self.tail = tail
    }

    public mutating func read(_ url: URL) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else { return }
        if size < offset {
            transcript = LiveTranscript()
            begun = false
        }
        if !begun {
            offset = max(0, size - tail)
            begun = true
        }
        guard size > offset else { return }
        var reading = transcript
        offset = forEachLine(of: url, from: offset, keep: TranscriptReading.keep, head: 2000) { line, length, ended in
            guard ended else { return }
            if length > TranscriptReading.keep { reading.skip(line) } else { reading.take(line) }
        }
        transcript = reading
    }
}

/// What a session is doing now.
public enum LiveState: Equatable, Sendable {
    case permission, question, working, background, idle
}

public func liveState(status: String, waitingFor: String, transcript: LiveTranscript?, runsShell: Bool) -> LiveState {
    switch status {
    case "waiting":
        if transcript?.pending.contains(where: { $0.name == "AskUserQuestion" }) == true { return .question }
        return waitingFor.contains("permission") ? .permission : .question
    case "busy":
        return .working
    default:
        return runsShell && !(transcript?.background.isEmpty ?? true) ? .background : .idle
    }
}
