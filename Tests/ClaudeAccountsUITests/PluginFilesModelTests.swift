import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Plugins, marketplaces and MCP servers against temp folders only.
@MainActor
@Suite struct PluginFilesModelTests {
    private struct Setup {
        let box: UIBox
        let cli: (alpha: AccountCopy, beta: AccountCopy, main: URL, copy: URL)
        let model: AppModel
        let lister: ProbeLister
    }

    private func put(_ folder: URL, _ path: String, _ text: String) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func make() async throws -> Setup {
        let box = try UIBox()
        let cli = try box.writeCLIFolders()
        let main = cli.main, copy = cli.copy
        let install = main.appendingPathComponent("plugins/cache/market/alpha/1.0.0")
        try put(install, ".claude-plugin/plugin.json", #"{"name":"alpha","version":"1.0.0","description":"Does alpha things","author":{"name":"Ann"}}"#)
        try put(install, "skills/one/SKILL.md", "---\nname: one\n---\n")
        try put(install, "agents/helper.md", "x")
        try put(install, ".mcp.json", #"{"mcpServers":{"alpha-srv":{"url":"https://a.example.com"}}}"#)
        try put(main, "plugins/installed_plugins.json", #"{"version":2,"plugins":{"alpha@market":[{"scope":"user","version":"1.0.0","installPath":"\#(install.path)"}]}}"#)
        try put(main, "settings.json", #"{"enabledPlugins":{"alpha@market":true},"model":"opus"}"#)
        try put(copy, "plugins/installed_plugins.json", #"{"version":2,"plugins":{"alpha@market":[{"scope":"user","version":"1.0.0","installPath":"\#(install.path)"}]}}"#)
        try put(copy, "settings.json", #"{"enabledPlugins":{"alpha@market":false}}"#)
        let market = main.appendingPathComponent("plugins/marketplaces/market")
        try put(main, "plugins/known_marketplaces.json", #"{"market":{"source":{"source":"github","repo":"acme/plugins"},"installLocation":"\#(market.path)","lastUpdated":"2026-11-02T10:00:00.000Z"}}"#)
        try put(market, ".claude-plugin/marketplace.json", #"{"name":"market","plugins":[{"name":"alpha","version":"1.1.0","description":"Does alpha things","source":"./plugins/alpha"},{"name":"gamma","description":"Does gamma","source":"./plugins/gamma","author":{"name":"Gus"}}]}"#)
        try put(market, "plugins/gamma/skills/g/SKILL.md", "---\nname: g\n---\n")
        try put(main, ".claude.json", #"{"mcpServers":{"notes":{"command":"npx","args":["-y","notes"],"env":{"API_KEY":"sk-live-secret"}}}}"#)
        let lister = ProbeLister()
        let model = AppModel(dependencies: box.dependencies(lister: lister))
        await model.refresh()
        await model.pluginFiles.reload()
        return Setup(box: box, cli: cli, model: model, lister: lister)
    }

    private func waitUntil(_ what: () -> Bool) async {
        for _ in 0..<100 where !what() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func readsPluginsMarketplacesAndServers() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let lib = s.model.workspace.library

        let alpha = try #require(lib.plugin("alpha@market"))
        #expect(alpha.name == "alpha" && alpha.by == "Ann")
        #expect(alpha.installedOn == ["alpha"])
        #expect(alpha.present == ["alpha", "beta"])
        #expect(alpha.version == "1.0.0" && alpha.latest == "1.1.0" && alpha.hasUpdate)
        #expect(alpha.parts == "1 skill, 1 agent, 1 MCP server")
        #expect(alpha.contents.map(\.name) == ["one", "helper", "alpha-srv"])
        #expect(!alpha.market)

        let gamma = try #require(lib.plugin("gamma@market"))
        #expect(gamma.market && gamma.by == "Gus" && gamma.parts == "1 skill")
        #expect(lib.plugins.count == 2)

        #expect(lib.markets.map(\.name) == ["market"])
        #expect(lib.markets[0].url == "acme/plugins" && lib.markets[0].count == 2 && lib.markets[0].accounts == ["alpha"])

        let notes = try #require(lib.server("notes"))
        #expect(notes.accounts == ["alpha"])
        #expect(notes.config?.command == "npx" && notes.config?.args == ["-y", "notes"])
        #expect(notes.config?.env.map(\.key) == ["API_KEY"])
        #expect(!String(describing: lib.servers).contains("sk-live-secret"))
        let fromPlugin = try #require(lib.server("alpha/alpha-srv"))
        #expect(fromPlugin.isPlugin && fromPlugin.transport == "HTTP" && fromPlugin.accounts == ["alpha"])
    }

    @Test func turningSeveralOffIsOneChangeWithOneUndo() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        try put(s.cli.main, "skills/mine/SKILL.md", "---\nname: mine\n---\n")
        let file = s.cli.main.appendingPathComponent("settings.json")
        let before = try Data(contentsOf: file)
        var undo: (@MainActor () -> Void)?
        var said = ""
        s.model.pluginFiles.sayWithUndo = { text, action in
            said = text
            undo = action
        }
        let plugin = UnusedItem(kind: .plugin, ref: "alpha@market", name: "alpha", adds: "", state: .unused, on: ["alpha"], present: ["alpha"])
        let skill = UnusedItem(kind: .skill, ref: "mine", name: "mine", adds: "", state: .unused, on: ["alpha"], present: ["alpha"])
        let server = UnusedItem(kind: .server, ref: "notes", name: "notes", adds: "", state: .unused, on: ["alpha"], present: ["alpha"])

        await s.model.pluginFiles.turnOff([plugin, skill, server])

        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect((object["enabledPlugins"] as? [String: Bool]) == ["alpha@market": false])
        #expect((object["skillOverrides"] as? [String: String]) == ["mine": "off"])
        #expect(said == "Turned off 2 items. Backed up first.")

        let run = try #require(undo)
        run()
        await waitUntil { (try? Data(contentsOf: file)) == before }
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func switchingAPluginOffWritesOnlyItsKeyAndUndoRestoresIt() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let alpha = try #require(s.model.workspace.library.plugin("alpha@market"))
        let file = s.cli.main.appendingPathComponent("settings.json")

        await s.model.pluginFiles.setEnabled(alpha, account: "alpha", on: false)

        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(object["model"] as? String == "opus")
        #expect((object["enabledPlugins"] as? [String: Bool]) == ["alpha@market": false])
        #expect(s.model.workspace.library.plugin("alpha@market")?.installedOn == [])
        #expect(s.model.toast?.contains("Turned off alpha on Alpha") == true)

        s.model.runToastAction()
        await waitUntil { s.model.workspace.library.plugin("alpha@market")?.installedOn == ["alpha"] }
        #expect(s.model.workspace.library.plugin("alpha@market")?.installedOn == ["alpha"])
        #expect(s.model.toast == "Undone")
    }

    @Test func aRunningClaudeCodeSessionRefusesTheSwitch() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let alpha = try #require(s.model.workspace.library.plugin("alpha@market"))
        s.lister.set(["77 claude CLAUDE_CONFIG_DIR=\(s.cli.main.path)"])
        let before = try Data(contentsOf: s.cli.main.appendingPathComponent("settings.json"))

        await s.model.pluginFiles.setEnabled(alpha, account: "alpha", on: false)

        #expect(try Data(contentsOf: s.cli.main.appendingPathComponent("settings.json")) == before)
        #expect(s.model.toast?.contains("Quit the Claude Code sessions") == true)
    }

    @Test func aBrokenSettingsFileIsLeftAlone() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let alpha = try #require(s.model.workspace.library.plugin("alpha@market"))
        try Data("{ broken".utf8).write(to: s.cli.copy.appendingPathComponent("settings.json"))

        await s.model.pluginFiles.setEnabled(alpha, account: "beta", on: true)

        #expect(try String(contentsOf: s.cli.copy.appendingPathComponent("settings.json"), encoding: .utf8) == "{ broken")
        #expect(s.model.toast?.contains("not a file") == true)
    }

    private func days(_ folder: URL) throws -> Int? {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("settings.json"))) as? [String: Any]
        return object?["cleanupPeriodDays"] as? Int
    }

    @Test func keepingConversationsLongerIsOneChangeForEveryAccount() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        let before = try Data(contentsOf: s.cli.main.appendingPathComponent("settings.json"))
        #expect(s.model.pluginFiles.retention == ["alpha": .standard, "beta": .standard])

        await s.model.pluginFiles.setRetention(days: 365)

        #expect(try days(s.cli.main) == 365)
        #expect(try days(s.cli.copy) == 365)
        #expect(s.model.pluginFiles.retention == ["alpha": .days(365), "beta": .days(365)])
        #expect(s.model.toast == "Claude Code now keeps conversations for 1 year. Backed up first.")

        s.model.runToastAction()
        await waitUntil { s.model.pluginFiles.retention["alpha"] == .standard }
        #expect(try Data(contentsOf: s.cli.main.appendingPathComponent("settings.json")) == before)
        #expect(try days(s.cli.copy) == nil)
    }

    @Test func anAccountThatAlreadyKeepsThatLongIsNotTouchedAndMayBeRunning() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        try put(s.cli.main, "settings.json", #"{"cleanupPeriodDays":365}"#)
        let before = try Data(contentsOf: s.cli.main.appendingPathComponent("settings.json"))
        s.lister.set(["77 claude CLAUDE_CONFIG_DIR=\(s.cli.main.path)"])

        await s.model.pluginFiles.setRetention(days: 365)

        #expect(try days(s.cli.copy) == 365)
        #expect(try Data(contentsOf: s.cli.main.appendingPathComponent("settings.json")) == before)
    }

    @Test func aRunningSessionRefusesTheWholeRetentionChange() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        s.lister.set(["77 claude CLAUDE_CONFIG_DIR=\(s.cli.copy.path)"])

        await s.model.pluginFiles.setRetention(days: 90)

        #expect(try days(s.cli.main) == nil)
        #expect(try days(s.cli.copy) == nil)
        #expect(s.model.toast?.contains("Quit the Claude Code sessions") == true)
    }

    @Test func anUnreadableSettingsFileIsLeftAloneWhileTheOthersChange() async throws {
        let s = try await make()
        defer { s.box.cleanup() }
        try Data("{ broken".utf8).write(to: s.cli.copy.appendingPathComponent("settings.json"))

        await s.model.pluginFiles.setRetention(days: 90)

        #expect(try days(s.cli.main) == 90)
        #expect(try String(contentsOf: s.cli.copy.appendingPathComponent("settings.json"), encoding: .utf8) == "{ broken")
    }

    @Test func theOtherAccountIsOfferedTheMainOnesServersAndTheMainOneNothing() async throws {
        let setup = try await make()
        defer { setup.box.cleanup() }
        // The fixture's only server needs a key, so there is nothing to run yet.
        #expect(setup.model.accountMatch(into: "beta") == nil)

        try put(setup.cli.main, ".claude.json", #"{"mcpServers":{"docs":{"type":"http","url":"https://docs.example.com"}}}"#)
        await setup.model.pluginFiles.reload()
        let match = try #require(setup.model.accountMatch(into: "beta"))
        #expect(match.commands == [["mcp", "add", "--scope", "user", "--transport", "http", "docs", "https://docs.example.com"]])
        #expect(match.plugins.isEmpty)
        #expect(setup.model.accountMatch(into: "alpha") == nil)
    }
}

@Suite struct RealPluginsTests {
    @Test func terminalLinesQuoteWhatNeedsIt() {
        #expect(RealPlugins.line(command: "claude2", ["plugin", "install", "a@market"]) == "claude2 plugin install a@market")
        #expect(RealPlugins.line(command: "claude", ["mcp", "add", "n", "--", "node", "it's here;rm"]) == "claude mcp add n -- node 'it'\\''s here;rm'")
    }
}
