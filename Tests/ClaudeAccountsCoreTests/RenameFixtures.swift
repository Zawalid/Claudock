import Darwin
import Foundation
@testable import ClaudeAccountsCore

/// A made-up home holding every place Claude keeps a project's path: two accounts whose conversations are shared
/// through a link, two desktop data folders, a project with a subfolder and a worktree, and a look-alike sibling.
/// Nothing here comes from a real install.
struct RenameBox {
    let root: URL
    let home: URL
    let support: URL
    let project: String
    let sibling: String

    static let main = "11111111-1111-4111-8111-111111111111"
    static let api = "22222222-2222-4222-8222-222222222222"
    static let worktree = "33333333-3333-4333-8333-333333333333"
    static let other = "44444444-4444-4444-8444-444444444444"

    private let fm = FileManager.default

    var config: URL { home.appendingPathComponent(".claude", isDirectory: true) }
    var second: URL { home.appendingPathComponent(".claude-second", isDirectory: true) }
    var projects: URL { config.appendingPathComponent("projects", isDirectory: true) }
    var mainData: URL { home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true) }
    var secondData: URL { home.appendingPathComponent("Library/Application Support/Claude-Second", isDirectory: true) }
    var recordsFolder: URL { mainData.appendingPathComponent("claude-code-sessions/org/user", isDirectory: true) }
    var secondRecords: URL { secondData.appendingPathComponent("claude-code-sessions/org/user", isDirectory: true) }

    func store(_ folder: String) -> URL { projects.appendingPathComponent(encodedFolderName(folder), isDirectory: true) }

    init(name: String = "old-name") throws {
        let temporary = fm.temporaryDirectory.path
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let real = realpath(temporary, &buffer) == nil ? temporary : String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        root = URL(fileURLWithPath: real, isDirectory: true).appendingPathComponent("rn-\(UUID().uuidString.prefix(8))", isDirectory: true)
        home = root.appendingPathComponent("h", isDirectory: true)
        support = root.appendingPathComponent("support", isDirectory: true)
        project = home.appendingPathComponent("Projects/\(name)").path
        sibling = home.appendingPathComponent("Projects/\(name)-web").path
        try build()
    }

    func cleanup() {
        try? unlock(recordsFolder)
        try? fm.removeItem(at: root)
    }

    var inside: (api: String, worktree: String) { (project + "/api", project + "/.claude/worktrees/w") }

    static func line(_ cwd: String, _ id: String, text: String = "hello") -> String {
        #"{"type":"user","cwd":"\#(cwd)","sessionId":"\#(id)","message":{"role":"user","content":"\#(text)"},"timestamp":"2026-12-01T10:00:00.000Z"}"# + "\n"
    }

    func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func folder(_ path: String) throws { try fm.createDirectory(atPath: path, withIntermediateDirectories: true) }

    func text(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

    func transcript(_ folder: String, _ id: String) -> URL { store(folder).appendingPathComponent("\(id).jsonl") }

    private func build() throws {
        try folder(project + "/api")
        try folder(project + "/.claude/worktrees/w")
        try folder(sibling)
        try folder(support.path)

        try write("""
        {"permissions":{"allow":["Read(/\(project)/**)","Bash(npm test)"],"additionalDirectories":["\(project)/api"]}}
        """, to: URL(fileURLWithPath: project + "/.claude/settings.local.json"))
        try write(#"{"mcpServers":{"db":{"command":"\#(project)/bin/db"}}}"#, to: URL(fileURLWithPath: project + "/.mcp.json"))

        for (cwd, id) in [(project, Self.main), (inside.api, Self.api), (inside.worktree, Self.worktree), (sibling, Self.other)] {
            try write(Self.line(cwd, id, text: "look at \(cwd)/README"), to: transcript(cwd, id))
        }
        try write(Self.line(project, "agent"), to: store(project).appendingPathComponent("\(Self.main)/subagents/agent-1.jsonl"))
        try write(#"{"entries":[{"sessionId":"\#(Self.main)","projectPath":"\#(project)","fullPath":"\#(transcript(project, Self.main).path)"}]}"#,
                  to: store(project).appendingPathComponent("sessions-index.json"))
        try write("- [Fact](fact.md) - a thing\n", to: store(project).appendingPathComponent("memory/MEMORY.md"))
        try write("The folder is \(project).\n", to: store(project).appendingPathComponent("memory/fact.md"))

        try folder(second.path)
        try fm.createSymbolicLink(at: second.appendingPathComponent("projects"), withDestinationURL: projects)

        let settings = """
        {
          "numStartups": 3,
          "projects": {
            "\(project)": {
              "allowedTools": ["Bash(ls)"],
              "mcpServers": {"local": {"command": "\(project)/bin/serve", "args": ["--root", "\(project)"]}},
              "activeWorktreeSession": {"originalCwd": "\(project)", "worktreePath": "\(inside.worktree)"},
              "lastCost": 1.50
            },
            "\(inside.api)": {"allowedTools": []},
            "\(sibling)": {"allowedTools": ["Bash(pwd)"]}
          },
          "githubRepoPaths": {"me/app": ["\(project)", "\(sibling)"]}
        }
        """
        try write(settings, to: home.appendingPathComponent(".claude.json"))
        try write(#"{"projects":{"\#(project)":{"allowedTools":["Edit"]}}}"#, to: second.appendingPathComponent(".claude.json"))

        try write("""
        {"display":"cd \(project) && ls","project":"\(project)","timestamp":1}
        {"display":"hi","project":"\(sibling)","timestamp":2}
        {"display":"hi","project":"\(inside.api)","timestamp":3}

        """, to: config.appendingPathComponent("history.jsonl"))
        try write("""
        {"permissions":{"additionalDirectories":["\(project)"],"allow":["Edit(/\(project)/src/**)"]},"hooks":{"note":"cd \(project) && true"}}
        """, to: config.appendingPathComponent("settings.json"))
        try write(#"{"version":2,"plugins":{"x@y":[{"scope":"project","projectPath":"\#(project)","version":"1"}]}}"#,
                  to: config.appendingPathComponent("plugins/installed_plugins.json"))

        try write("""
        {"sessionId":"local_a","cliSessionId":"\(Self.main)","title":"Work on \(project)","cwd":"\(project)","originCwd":"\(project)",\
        "folderPlace":{"cwd":"\(project)","realPath":"\(project)"},"gitAnchorsFolderRealpath":"\(project)",\
        "shellFolders":["\(inside.api)"],"writtenBranches":["\(project)\\u0000main"],"rewindEdges":[{"from":"\(project)/a.swift","n":1}],\
        "sessionPermissionUpdates":[{"type":"addDirectories","directories":["\(project)"],"byFolder":{"\(project)":true}}],"createdAt":1}
        """, to: recordsFolder.appendingPathComponent("local_a.json"))
        try write(#"{"sessionId":"local_z","cliSessionId":"\#(Self.other)","cwd":"\#(sibling)","createdAt":1}"#,
                  to: recordsFolder.appendingPathComponent("local_z.json"))
        try write(#"{"tasks":[{"cwd":"\#(project)","prompt":"tidy \#(project) up"}]}"#, to: recordsFolder.appendingPathComponent("backlog/tasks.json"))
        try write(#"{"scheduledTasks":[{"cwd":"\#(inside.api)"}]}"#, to: recordsFolder.appendingPathComponent("scheduled-tasks.json"))
        try write("""
        {"worktrees":{"\(inside.worktree)":{"sourceRepo":"\(project)","path":"\(inside.worktree)"}},"untrackedDirGc":{"cwds":{"\(project)":7}}}
        """, to: mainData.appendingPathComponent("git-worktrees.json"))
        try write(#"{"preferences":{"trustedFolders":["\#(project)"],"byFolder":{"\#(project)":{"mode":"plan"}}}}"#,
                  to: mainData.appendingPathComponent("claude_desktop_config.json"))

        try write("""
        {"sessionId":"local_b","cliSessionId":"\(Self.worktree)","cwd":"\(inside.worktree)","originCwd":"\(project)",\
        "worktreePath":"\(inside.worktree)","createdAt":2}
        """, to: secondRecords.appendingPathComponent("local_b.json"))
    }

    /// Every file's bytes and every link's target, under the home, by path. The support folder is left out: records
    /// of renames are meant to stay.
    func snapshot() throws -> [String: Data] {
        var out: [String: Data] = [:]
        guard let walk = fm.enumerator(atPath: home.path) else { return out }
        while let name = walk.nextObject() as? String {
            let path = home.path + "/" + name
            switch walk.fileAttributes?[.type] as? FileAttributeType {
            case .typeSymbolicLink: out[name] = Data(("-> " + (try fm.destinationOfSymbolicLink(atPath: path))).utf8)
            case .typeDirectory: out[name + "/"] = Data()
            default: out[name] = try Data(contentsOf: URL(fileURLWithPath: path))
            }
        }
        return out
    }

    func lock(_ url: URL) throws { try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path) }
    func unlock(_ url: URL) throws { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
}

extension RenameBox {
    var world: RenameWorld {
        RenameWorld(home: home, supportDir: support, accounts: [
            AccountCopy(id: "main", label: "Claude", badge: "C", isDefault: true, dataDir: mainData.path),
            AccountCopy(id: "second", label: "Claude - Second", badge: "S", isDefault: false, dataDir: secondData.path, cliConfigDir: second.path),
        ])
    }

    /// A folder beside the project.
    func path(named name: String) -> String { (project as NSString).deletingLastPathComponent + "/" + name }

    func rename(to name: String) -> RenameRequest { RenameRequest(kind: .rename, old: project, new: path(named: name)) }

    /// The project renamed by hand, and the request that reconnects it.
    func moveByHand(to name: String) throws -> RenameRequest {
        try FileManager.default.moveItem(atPath: project, toPath: path(named: name))
        return RenameRequest(kind: .reconnect, old: project, new: path(named: name))
    }
}
