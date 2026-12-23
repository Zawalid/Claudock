import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

@MainActor
@Suite struct UnusedTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func daysAgo(_ days: Int) -> Int { Int(now.timeIntervalSince1970) - days * 86_400 }

    private func plugin(_ name: String, parts: [PluginPart] = [PluginPart(kind: .skill, name: "draw")], on: Set<String> = ["main"]) -> LibraryPlugin {
        LibraryPlugin(
            id: "\(name)@shop", name: name, by: "", desc: "", version: "1", latest: "1", parts: "1 skill",
            installedOn: on, market: false, present: ["main"], contents: parts, marketplace: "shop"
        )
    }

    private func items(
        plugins: [LibraryPlugin] = [], skills: [LibraryItem] = [], servers: [McpServer] = [],
        off: [String: Set<String>] = [:], used: [String: Int] = [:]
    ) -> [UnusedItem] {
        RealUnused.build(.init(plugins: plugins, skills: skills, servers: servers, skillsOff: off, use: ToolUse(last: used)), now: now)
    }

    private func state(_ list: [UnusedItem], _ name: String) -> UnusedItem.State? { list.first { $0.name == name }?.state }

    @Test func anyPartOfAPluginBeingCalledCountsForIt() {
        let list = items(
            plugins: [plugin("by-prefix"), plugin("by-server"), plugin("by-bare", parts: [PluginPart(kind: .command, name: "ship")]), plugin("long-ago"), plugin("never")],
            used: [
                "call/by-prefix:draw": daysAgo(2), "server/plugin_by-server_srv": daysAgo(3), "call/ship": daysAgo(4),
                "call/long-ago:draw": daysAgo(45),
            ]
        )
        #expect(state(list, "by-prefix") == .used)
        #expect(state(list, "by-server") == .used)
        #expect(state(list, "by-bare") == .used)
        #expect(state(list, "long-ago") == .unused)
        #expect(state(list, "never") == .unused)
        // Never used first, then the one used longest ago.
        #expect(list.filter { $0.state == .unused }.map(\.name) == ["never", "long-ago"])
    }

    @Test func whatCannotBeJudgedIsNeverCalledUnused() {
        var hooks = plugin("hooks")
        hooks.runsByItself = true
        var fresh = plugin("fresh")
        fresh.installed = now.addingTimeInterval(-3 * 86_400)
        let list = items(plugins: [hooks, plugin("empty", parts: []), fresh, plugin("off", on: [])])
        #expect(state(list, "hooks") == .unknown("Works without being called"))
        #expect(state(list, "empty") == .unknown("Nothing to call"))
        #expect(state(list, "fresh") == .unknown("Added 3 days ago"))
        #expect(state(list, "off") == .off)
    }

    @Test func aSkillIsMatchedByItsFolderOrTheNameInItsFileAndIsOffOnlyWhenEveryAccountHasItOff() {
        var renamed = LibraryItem(id: "folder", kind: .skill, name: "folder", desc: "", has: ["main": .own, "second": .shared])
        renamed.writtenName = "written"
        let quiet = LibraryItem(id: "quiet", kind: .skill, name: "quiet", desc: "", has: ["main": .own, "second": .own])
        let list = items(skills: [renamed, quiet], off: ["second": ["quiet"]], used: ["call/written": daysAgo(1)])
        #expect(state(list, "folder") == .used)
        #expect(state(list, "quiet") == .unused)
        #expect(list.first { $0.name == "quiet" }?.on == ["main"])
        let off = items(skills: [quiet], off: ["main": ["quiet"], "second": ["quiet"]])
        #expect(state(off, "quiet") == .off)
    }

    @Test func aSkillCountsUnderItsLongerNamesAndWhenItsFilesWereUsed() {
        func skill(_ name: String) -> LibraryItem { LibraryItem(id: name, kind: .skill, name: name, desc: "", has: ["main": .own]) }
        let list = items(
            skills: [skill("own-plugin"), skill("synced"), skill("opened"), skill("namesake")],
            used: [
                "call/own-plugin:own-plugin": daysAgo(1), "call/anthropic-skills:synced": daysAgo(1), "file/opened": daysAgo(1),
                "call/somebody:namesake": daysAgo(1),
            ]
        )
        #expect(state(list, "own-plugin") == .used)
        #expect(state(list, "synced") == .used)
        #expect(state(list, "opened") == .used)
        // Another plugin's skill that happens to share the name is not this one.
        #expect(state(list, "namesake") == .unused)
    }

    @Test func claudeCodesPluginCountCountsForThePlugin() {
        #expect(state(items(plugins: [plugin("kit")], used: ["plugin/kit": daysAgo(1)]), "kit") == .used)
    }

    @Test func onlyAccountsOwnServersAreListedAndTheirKeysNeverShown() {
        let config = McpConfig(command: "/usr/local/bin/npx", env: [McpEnvVar(key: "KEY", value: "secret")])
        func server(_ id: String, _ source: McpSource) -> McpServer {
            McpServer(id: id, name: id, transport: "stdio", source: source, config: config, accounts: ["main"])
        }
        let list = items(servers: [server("my notes", .user), server("kit/srv", .plugin("kit")), server("code/srv", .project("code"))], used: ["server/my_notes": daysAgo(1)])
        #expect(list.map(\.name) == ["my notes"])
        #expect(list[0].state == .used && list[0].adds == "npx, uses 1 key")
    }

    @Test func agesReadInWords() {
        func ago(_ days: Int) -> String { RealUnused.ago(now.addingTimeInterval(Double(-days * 86_400)), now: now) }
        #expect([ago(0), ago(1), ago(5), ago(42), ago(75), ago(800)] == ["Today", "Yesterday", "5 days ago", "6 weeks ago", "2 months ago", "2 years ago"])
        #expect(RealUnused.ago(nil, now: now) == "No record")
    }
}
