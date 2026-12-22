import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A RunnerBox whose config also names two CLI folders (main and a second copy), both inside the box.
private struct EnsureBox {
    let box: RunnerBox
    var mainCLI: URL { box.root.appendingPathComponent("main-cli", isDirectory: true) }
    var betaCLI: URL { box.root.appendingPathComponent(".claude-account2", isDirectory: true) }

    init(betaCLI: Bool = true) throws {
        box = try RunnerBox()
        var alpha = box.alpha
        var beta = box.beta
        alpha.cliConfigDir = mainCLI.path
        beta.cliConfigDir = betaCLI ? self.betaCLI.path : nil
        try saveConfig(AppConfig(accounts: [alpha, beta]), to: box.support.appendingPathComponent("config.json"))
        try FileManager.default.createDirectory(at: self.betaCLI, withIntermediateDirectories: true)
    }

    func cleanup() { box.cleanup() }

    func mainSkill(_ name: String) throws {
        let dir = mainCLI.appendingPathComponent("skills/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("skill".utf8).write(to: dir.appendingPathComponent("SKILL.md"))
    }

    func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    func run(_ id: String, quiet: Bool = false) -> (status: Int32, collected: Collected) {
        let collected = Collected()
        let status = runCommand(.ensureCLI(id: id, quiet: quiet), context: box.context(), output: collected.output)
        return (status, collected)
    }
}

@Suite struct EnsureCLITests {
    @Test func parsesEnsureCli() throws {
        #expect(try parseArguments(["ensure-cli", "beta"]) == .ensureCLI(id: "beta", quiet: false))
        #expect(try parseArguments(["ensure-cli", "beta", "--quiet"]) == .ensureCLI(id: "beta", quiet: true))
        #expect(try parseArguments(["ensure-cli", "--quiet", "beta"]) == .ensureCLI(id: "beta", quiet: true))
        #expect(throws: UsageError.self) { try parseArguments(["ensure-cli"]) }
        #expect(throws: UsageError.self) { try parseArguments(["ensure-cli", "a", "b"]) }
        #expect(throws: UsageError.self) { try parseArguments(["ensure-cli", "a", "--bogus"]) }
        #expect(usageText.contains("ensure-cli <id> [--quiet]"))
    }

    @Test func ensureCliRepairsLinks() throws {
        let env = try EnsureBox()
        defer { env.cleanup() }
        try env.mainSkill("alpha")
        try env.mainSkill("beta")
        // A dangling link into main, left by a skill that was removed there.
        let skills = env.betaCLI.appendingPathComponent("skills", isDirectory: true)
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: skills.appendingPathComponent("gone").path, withDestinationPath: "../../main-cli/skills/gone"
        )
        // A skill of its own is kept.
        try FileManager.default.createDirectory(at: skills.appendingPathComponent("alpha"), withIntermediateDirectories: true)
        try Data("own".utf8).write(to: skills.appendingPathComponent("alpha/SKILL.md"))

        let first = env.run("beta")
        #expect(first.status == 0)
        #expect(first.collected.out.first == "linked 1, pruned 1, kept 1")
        #expect(first.collected.outText.contains("skills/alpha has its own content"))
        #expect(env.isLink(skills.appendingPathComponent("beta")))
        #expect(!env.isLink(skills.appendingPathComponent("alpha")))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: skills.appendingPathComponent("gone").path)) == nil)

        // Safe to run again.
        let second = env.run("beta")
        #expect(second.status == 0)
        #expect(second.collected.out.first == "linked 0, pruned 0, kept 1")
    }

    @Test func anAccountThatKeepsItsOwnSkillsIsLeftAlone() throws {
        let env = try EnsureBox()
        defer { env.cleanup() }
        try env.mainSkill("alpha")
        try editConfig(context: env.box.context()) { config in
            let index = config.accounts.firstIndex { $0.id == "beta" }!
            config.accounts[index].keepsOwnSkills = true
        }

        let result = env.run("beta")

        #expect(result.status == 0)
        #expect(result.collected.out.isEmpty)
        #expect(!env.isLink(env.betaCLI.appendingPathComponent("skills/alpha")))
    }

    @Test func quietHidesKeptNotesAndIdleCounts() throws {
        let env = try EnsureBox()
        defer { env.cleanup() }
        try env.mainSkill("alpha")
        let skills = env.betaCLI.appendingPathComponent("skills/alpha", isDirectory: true)
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try Data("own".utf8).write(to: skills.appendingPathComponent("SKILL.md"))
        try env.mainSkill("beta")

        // Something changed: the counts line is still printed, the kept notes are not.
        let changed = env.run("beta", quiet: true)
        #expect(changed.status == 0)
        #expect(changed.collected.out == ["linked 1, pruned 0, kept 1"])
        // Nothing to do: silent.
        let idle = env.run("beta", quiet: true)
        #expect(idle.status == 0)
        #expect(idle.collected.out.isEmpty)
        #expect(idle.collected.err.isEmpty)
    }

    @Test func wholeFolderSkillsLinkIsANoteNotAnError() throws {
        let env = try EnsureBox()
        defer { env.cleanup() }
        try env.mainSkill("alpha")
        try FileManager.default.createSymbolicLink(
            atPath: env.betaCLI.appendingPathComponent("skills").path, withDestinationPath: "../main-cli/skills"
        )
        let result = env.run("beta")
        #expect(result.status == 0)
        #expect(result.collected.err.isEmpty)
        #expect(result.collected.out.first == "linked 0, pruned 0, kept 1")
        #expect(result.collected.outText.contains("whole-folder link"))
    }

    @Test func unknownAccountAndAccountWithoutCliFolderExitOne() throws {
        let env = try EnsureBox(betaCLI: false)
        defer { env.cleanup() }
        let unknown = env.run("nobody")
        #expect(unknown.status == 1)
        #expect(unknown.collected.errText.contains("unknown account: nobody"))
        #expect(unknown.collected.out.isEmpty)

        let noCLI = env.run("beta")
        #expect(noCLI.status == 1)
        #expect(noCLI.collected.errText.contains("no CLI folder"))
        #expect(noCLI.collected.out.isEmpty)
        // Not even in quiet mode.
        #expect(env.run("beta", quiet: true).status == 1)
    }

    @Test func noDefaultAccountExitsOne() throws {
        let env = try EnsureBox()
        defer { env.cleanup() }
        var accounts = [env.box.alpha, env.box.beta]
        accounts[0].isDefault = false
        accounts[1].cliConfigDir = env.betaCLI.path
        try saveConfig(AppConfig(accounts: accounts), to: env.box.support.appendingPathComponent("config.json"))
        let result = env.run("beta")
        #expect(result.status == 1)
        #expect(result.collected.errText.contains("no default account"))
    }

    @Test func missingConfigExitsOne() throws {
        let env = try EnsureBox()
        defer { env.cleanup() }
        try FileManager.default.removeItem(at: env.box.support.appendingPathComponent("config.json"))
        let result = env.run("beta")
        #expect(result.status == 1)
        #expect(result.collected.errText.contains("no accounts configured"))
    }
}
