import Foundation
import Testing
@testable import ClaudeAccountsUI

@MainActor
@Suite struct AccountMatchTests {
    private func plugin(_ name: String, on: Set<String>, present: Set<String>, market: Bool = false) -> LibraryPlugin {
        LibraryPlugin(
            id: "\(name)@shop", name: name, by: "", desc: "", version: "1", latest: "1", parts: "",
            installedOn: on, market: market, present: present, marketplace: "shop"
        )
    }

    private func server(_ name: String, on: Set<String>, config: McpConfig, source: McpSource = .user) -> McpServer {
        McpServer(id: name, name: name, transport: "stdio", source: source, config: config, accounts: on)
    }

    private let shop = Marketplace(id: "shop", name: "shop", url: "acme/plugins", count: 2, checked: "", builtin: false, accounts: ["main"])

    @Test func addsOnlyWhatTheOtherAccountLacksWithItsMarketplaceFirst() {
        let match = AccountMatch(
            plugins: [
                plugin("missing", on: ["main"], present: ["main"]),
                plugin("off-there", on: ["main"], present: ["main", "second"]),
                plugin("off-here", on: [], present: ["main"]),
                plugin("there", on: ["main", "second"], present: ["main", "second"]),
                plugin("listed", on: [], present: [], market: true),
            ],
            markets: [shop],
            servers: [
                server("notes", on: ["main"], config: McpConfig(command: "npx", args: ["-y", "notes"])),
                server("secret", on: ["main"], config: McpConfig(command: "npx", env: [McpEnvVar(key: "KEY", value: "x")])),
                server("headers", on: ["main"], config: McpConfig(url: "https://a.example.com", hasHeaders: true)),
                server("both", on: ["main", "second"], config: McpConfig(command: "npx")),
                server("shop/srv", on: ["main"], config: McpConfig(command: "npx"), source: .plugin("shop")),
                server("code/srv", on: ["main"], config: McpConfig(command: "npx"), source: .project("code")),
            ],
            from: "main", to: "second"
        )
        #expect(match.commands == [
            ["plugin", "marketplace", "add", "acme/plugins"],
            ["plugin", "install", "missing@shop"],
            ["mcp", "add", "--scope", "user", "notes", "--", "npx", "-y", "notes"],
        ])
        #expect(match.byHand.map(\.name) == ["secret", "headers"])
        #expect(!match.isEmpty)
    }

    @Test func nothingToRunWhenItLacksOnlyWhatMustBeAddedByHand() {
        let known = McpConfig(command: "npx", env: [McpEnvVar(key: "KEY", value: "x")])
        let match = AccountMatch(
            plugins: [plugin("there", on: ["main"], present: ["main", "second"])], markets: [shop],
            servers: [server("secret", on: ["main"], config: known)], from: "main", to: "second"
        )
        #expect(match.isEmpty && match.commands.isEmpty && match.byHand.count == 1)
    }

    @Test func aMarketplaceTheOtherAccountAlreadyKnowsIsNotAddedAgain() {
        var known = shop
        known.accounts = ["main", "second"]
        let match = AccountMatch(
            plugins: [plugin("missing", on: ["main"], present: ["main"])], markets: [known], servers: [], from: "main", to: "second"
        )
        #expect(match.commands == [["plugin", "install", "missing@shop"]])
    }
}
