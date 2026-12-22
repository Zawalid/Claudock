import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A temp sandbox with a main CLI folder, a copy CLI folder and a fake trash.
private struct ShareBox {
    let base: URL
    var main: URL { base.appendingPathComponent("main-cli", isDirectory: true) }
    var cli: URL { base.appendingPathComponent("copy-cli", isDirectory: true) }
    var trash: URL { base.appendingPathComponent("trash", isDirectory: true) }

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-tests-\(UUID().uuidString)", isDirectory: true)
        for dir in [main, cli, trash] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: base) }

    var mainCopy: AccountCopy {
        AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: "/x/main", cliConfigDir: main.path)
    }

    var copy: AccountCopy {
        AccountCopy(id: "second", label: "Second", badge: "S", isDefault: false, dataDir: "/x/second", cliConfigDir: cli.path)
    }

    func mainFile(_ path: String, _ text: String = "main") throws {
        try put(main.appendingPathComponent(path), text)
    }

    func copyFile(_ path: String, _ text: String = "own") throws {
        try put(cli.appendingPathComponent(path), text)
    }

    private func put(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    func names(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    /// A remover that moves into the fake trash and records what it was given.
    func remover(_ log: TrashLog? = nil) -> (URL) throws -> Void {
        let trash = self.trash
        return { url in
            log?.urls.append(url)
            try FileManager.default.moveItem(
                at: url, to: trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            )
        }
    }

    func apply(
        _ item: ShareItem, to target: ShareState, running: Bool = false, confirm: Bool = true,
        log: TrashLog? = nil, space: (URL) -> Int64? = { _ in nil }, isCancelled: () -> Bool = { false }
    ) throws {
        let plan = planSwitch(item, to: target, copy: copy, main: mainCopy)
        try applySwitch(
            plan, running: running, confirm: confirm, remover: remover(log), availableSpace: space,
            isCancelled: isCancelled
        )
    }
}

private final class TrashLog { var urls: [URL] = [] }

@Suite struct ShareManagerTests {
    @Test func sharesByRelativeSymlinkToMain() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("projects/p1/a.jsonl")
        try box.apply(.projects, to: .shared)

        let link = box.cli.appendingPathComponent("projects")
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        #expect(!destination.hasPrefix("/"))
        #expect(destination == "../main-cli/projects")
        #expect(try box.read(link.appendingPathComponent("p1/a.jsonl")) == "main")
        #expect(shareState(for: box.copy, main: box.mainCopy)[.projects] == .shared)

        let plan = planSwitch(.projects, to: .shared, copy: box.copy, main: box.mainCopy)
        #expect(plan.steps.isEmpty)
    }

    @Test func planNamesTheRelativeLinkAndTouchesNothing() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try box.copyFile("agents/own.md")
        let plan = planSwitch(.agents, to: .shared, copy: box.copy, main: box.mainCopy)
        #expect(plan.linkDestination == "../main-cli/agents")
        #expect(plan.steps.contains { $0.contains("../main-cli/agents") })
        #expect(plan.bytes == 3)
        #expect(box.names(in: box.cli) == ["agents"])
        #expect(!box.isSymlink(box.cli.appendingPathComponent("agents")))
    }

    @Test func absoluteLinkToMainCountsAsShared() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("agents").path,
            withDestinationPath: box.main.appendingPathComponent("agents").path
        )
        #expect(shareState(for: box.copy, main: box.mainCopy)[.agents] == .shared)
    }

    @Test func statesFreshAbsentAndBroken() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("projects/p/a")
        try box.mainFile("CLAUDE.md")
        try box.mainFile("agents/a.md")
        try box.copyFile("CLAUDE.md", "mine")
        // projects: dangling link; agents: link pointing somewhere else.
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("projects").path, withDestinationPath: "../nowhere"
        )
        let elsewhere = box.base.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("agents").path, withDestinationPath: elsewhere.path
        )
        let states = shareState(for: box.copy, main: box.mainCopy)
        #expect(states[.projects] == .broken)
        #expect(states[.claudeMD] == .fresh)
        #expect(states[.agents] == .broken)

        let empty = try ShareBox()
        defer { empty.cleanUp() }
        #expect(shareState(for: empty.copy, main: empty.mainCopy)[.projects] == .absent)
    }

    @Test func noCLIFolderMeansNothingToManage() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        var copy = box.copy
        copy.cliConfigDir = nil
        #expect(shareState(for: copy, main: box.mainCopy).isEmpty)
    }

    @Test func mainFolderDefaultsToHomeDotClaude() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        var main = box.mainCopy
        main.cliConfigDir = nil
        #expect(mainCLIFolder(of: main, home: box.base) == box.base.appendingPathComponent(".claude").path)
        #expect(mainCLIFolder(of: box.mainCopy, home: box.base) == box.main.path)
    }

    @Test func freshCopiesAndReportsSize() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md", "12345")
        try box.mainFile("agents/sub/b.md", "123")
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("agents").path,
            withDestinationPath: "../main-cli/agents"
        )
        let plan = planSwitch(.agents, to: .fresh, copy: box.copy, main: box.mainCopy)
        #expect(plan.bytes == 8)
        #expect(box.isSymlink(box.cli.appendingPathComponent("agents")))  // planning changed nothing

        try box.apply(.agents, to: .fresh)
        let agents = box.cli.appendingPathComponent("agents")
        #expect(!box.isSymlink(agents))
        #expect(try box.read(agents.appendingPathComponent("a.md")) == "12345")
        #expect(try box.read(agents.appendingPathComponent("sub/b.md")) == "123")
        #expect(shareState(for: box.copy, main: box.mainCopy)[.agents] == .fresh)
        // The main item is untouched and no temp name is left behind.
        #expect(try box.read(box.main.appendingPathComponent("agents/a.md")) == "12345")
        #expect(box.names(in: box.cli) == ["agents"])
    }

    @Test func sharingMovesOwnItemToTrash() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("projects/p/main.jsonl")
        try box.copyFile("projects/q/own.jsonl", "mine")
        let log = TrashLog()
        try box.apply(.projects, to: .shared, log: log)

        let link = box.cli.appendingPathComponent("projects")
        #expect(box.isSymlink(link))
        #expect(log.urls.map(\.lastPathComponent) == ["projects"])
        #expect(log.urls.first?.deletingLastPathComponent().lastPathComponent == "copy-cli")
        let trashed = box.names(in: box.trash)
        #expect(trashed.count == 1)
        #expect(try box.read(box.trash.appendingPathComponent(trashed[0]).appendingPathComponent("q/own.jsonl")) == "mine")
        #expect(box.names(in: box.cli) == ["projects"])
    }

    @Test func failedTrashLeavesOwnItemAndNoLeftovers() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try box.copyFile("agents/own.md")
        struct Boom: Error {}
        let plan = planSwitch(.agents, to: .shared, copy: box.copy, main: box.mainCopy)
        #expect(throws: Boom.self) {
            try applySwitch(plan, running: false, confirm: true, remover: { _ in throw Boom() })
        }
        #expect(!box.isSymlink(box.cli.appendingPathComponent("agents")))
        #expect(try box.read(box.cli.appendingPathComponent("agents/own.md")) == "own")
        #expect(box.names(in: box.cli) == ["agents"])
    }

    @Test func claudeMDFileSwitchesBothWays() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("CLAUDE.md", "shared text")
        try box.copyFile("CLAUDE.md", "own text")
        let log = TrashLog()
        try box.apply(.claudeMD, to: .shared, log: log)
        let file = box.cli.appendingPathComponent("CLAUDE.md")
        #expect(box.isSymlink(file))
        #expect(try box.read(file) == "shared text")
        #expect(log.urls.count == 1)

        try box.apply(.claudeMD, to: .fresh)
        #expect(!box.isSymlink(file))
        #expect(try box.read(file) == "shared text")
        #expect(shareState(for: box.copy, main: box.mainCopy)[.claudeMD] == .fresh)
        #expect(box.names(in: box.cli) == ["CLAUDE.md"])
    }

    @Test func brokenLinkIsReplacedWhenSharing() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("agents").path, withDestinationPath: "../gone"
        )
        let log = TrashLog()
        try box.apply(.agents, to: .shared, log: log)
        #expect(shareState(for: box.copy, main: box.mainCopy)[.agents] == .shared)
        #expect(log.urls.isEmpty)
    }

    @Test func refusesWhileRunning() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try box.copyFile("agents/own.md")
        let log = TrashLog()
        #expect(throws: ShareError.copyRunning) {
            try box.apply(.agents, to: .shared, running: true, log: log)
        }
        #expect(log.urls.isEmpty)
        #expect(!box.isSymlink(box.cli.appendingPathComponent("agents")))
        #expect(try box.read(box.cli.appendingPathComponent("agents/own.md")) == "own")
    }

    @Test func refusesWhileRunningForFreshToo() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("agents").path, withDestinationPath: "../main-cli/agents"
        )
        #expect(throws: ShareError.copyRunning) {
            try box.apply(.agents, to: .fresh, running: true)
        }
        #expect(box.isSymlink(box.cli.appendingPathComponent("agents")))
    }

    @Test func largeSwitchNeedsConfirmation() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        let big = box.cli.appendingPathComponent("agents/big.bin")
        try FileManager.default.createDirectory(at: big.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(largeSwitchBytes) + 1024)
        try handle.close()

        let plan = planSwitch(.agents, to: .shared, copy: box.copy, main: box.mainCopy)
        #expect(plan.bytes > largeSwitchBytes)
        let log = TrashLog()
        #expect(throws: ShareError.confirmationRequired(plan.bytes)) {
            try applySwitch(plan, running: false, confirm: false, remover: box.remover(log))
        }
        #expect(log.urls.isEmpty)
        #expect(!box.isSymlink(box.cli.appendingPathComponent("agents")))

        // A small switch does not need confirmation.
        let small = try ShareBox()
        defer { small.cleanUp() }
        try small.mainFile("agents/a.md")
        try small.copyFile("agents/own.md")
        try small.apply(.agents, to: .shared, confirm: false)
        #expect(small.isSymlink(small.cli.appendingPathComponent("agents")))
    }

    @Test func neverLinksSettingsJSON() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("settings.json", "{}")
        try box.mainFile(".claude.json", "{}")
        try box.mainFile("CLAUDE.md")
        try box.copyFile("settings.json", "{\"own\":true}")
        let states = shareState(for: box.copy, main: box.mainCopy)
        let names = states.keys.map { item -> String in
            switch item {
            case .projects: "projects"
            case .claudeMD: "CLAUDE.md"
            case .agents: "agents"
            case .skill(let name): "skills/\(name)"
            }
        }
        #expect(!names.contains { $0.contains("settings") || $0.contains(".claude.json") })
        for item in [ShareItem.projects, .claudeMD, .agents] {
            for target in [ShareState.shared, .fresh] {
                let plan = planSwitch(item, to: target, copy: box.copy, main: box.mainCopy)
                #expect(!plan.steps.joined().contains("settings.json"))
                #expect(!plan.linkPath.hasSuffix("settings.json"))
            }
        }
        // A skill that is called settings.json cannot escape into the folder root either.
        #expect(throws: ShareError.self) {
            try box.apply(.skill("../settings.json"), to: .shared)
        }
        #expect(try box.read(box.cli.appendingPathComponent("settings.json")) == "{\"own\":true}")
    }

    @Test func skipsSkillsSynced() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("skills/alpha/SKILL.md")
        try box.mainFile("skills/synced/x/SKILL.md")
        try box.mainFile("skills/.DS_Store", "junk")
        try FileManager.default.createSymbolicLink(
            atPath: box.main.appendingPathComponent("skills/dead").path, withDestinationPath: "/no/such/place"
        )
        let states = shareState(for: box.copy, main: box.mainCopy)
        #expect(states[.skill("alpha")] == .absent)
        #expect(states[.skill("synced")] == nil)
        #expect(states[.skill(".DS_Store")] == nil)
        #expect(states[.skill("dead")] == nil)

        let result = repairSkillLinks(copy: box.copy, main: box.mainCopy)
        #expect(result.linked == 1)
        #expect(box.names(in: box.cli.appendingPathComponent("skills")) == ["alpha"])
        let link = box.cli.appendingPathComponent("skills/alpha")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "../../main-cli/skills/alpha")
        #expect(shareState(for: box.copy, main: box.mainCopy)[.skill("alpha")] == .shared)

        // Idempotent.
        let again = repairSkillLinks(copy: box.copy, main: box.mainCopy)
        #expect(again.linked == 0 && again.pruned == 0)
    }

    @Test func ownSkillsAreListedFreshAndNeverReplacedByRepair() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("skills/alpha/SKILL.md", "main alpha")
        try box.mainFile("skills/beta/SKILL.md")
        try box.copyFile("skills/alpha/SKILL.md", "my alpha")
        try box.copyFile("skills/mine/SKILL.md")
        let states = shareState(for: box.copy, main: box.mainCopy)
        #expect(states[.skill("alpha")] == .fresh)
        #expect(states[.skill("beta")] == .absent)
        #expect(states[.skill("mine")] == .fresh)

        let result = repairSkillLinks(copy: box.copy, main: box.mainCopy)
        #expect(result.linked == 1)
        #expect(result.kept.count == 1)
        #expect(result.kept[0].contains("alpha"))
        #expect(try box.read(box.cli.appendingPathComponent("skills/alpha/SKILL.md")) == "my alpha")
        #expect(!box.isSymlink(box.cli.appendingPathComponent("skills/mine")))
    }

    @Test func skillSwitchesBothWays() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("skills/alpha/SKILL.md", "alpha text")
        try box.apply(.skill("alpha"), to: .shared)
        let entry = box.cli.appendingPathComponent("skills/alpha")
        #expect(box.isSymlink(entry))
        try box.apply(.skill("alpha"), to: .fresh)
        #expect(!box.isSymlink(entry))
        #expect(try box.read(entry.appendingPathComponent("SKILL.md")) == "alpha text")
        #expect(box.names(in: box.cli.appendingPathComponent("skills")) == ["alpha"])
    }

    @Test func prunesDanglingSkillLinks() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("skills/alpha/SKILL.md")
        let skills = box.cli.appendingPathComponent("skills", isDirectory: true)
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        // Dangling link into main (relative and absolute), a dangling link elsewhere, a live own link.
        try FileManager.default.createSymbolicLink(atPath: skills.appendingPathComponent("gone1").path, withDestinationPath: "../../main-cli/skills/gone1")
        try FileManager.default.createSymbolicLink(atPath: skills.appendingPathComponent("gone2").path, withDestinationPath: box.main.appendingPathComponent("skills/gone2").path)
        try FileManager.default.createSymbolicLink(atPath: skills.appendingPathComponent("foreign").path, withDestinationPath: "/somewhere/else")

        let result = repairSkillLinks(copy: box.copy, main: box.mainCopy)
        #expect(result.pruned == 2)
        #expect(box.names(in: skills) == ["alpha", "foreign"])
    }

    @Test func wholeFolderSkillsLinkIsReportedAndLeftAlone() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("skills/alpha/SKILL.md")
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("skills").path, withDestinationPath: "../main-cli/skills"
        )
        let result = repairSkillLinks(copy: box.copy, main: box.mainCopy)
        #expect(result.linked == 0 && result.pruned == 0)
        #expect(result.kept.count == 1)
        #expect(box.isSymlink(box.cli.appendingPathComponent("skills")))
        #expect(shareState(for: box.copy, main: box.mainCopy)[.skill("alpha")] == .shared)
        #expect(throws: ShareError.skillsFolderLinked) {
            try box.apply(.skill("alpha"), to: .fresh)
        }
    }

    @Test func cancelledCopyLeavesNothingHalfMoved() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        for index in 0..<10 { try box.mainFile("agents/d\(index)/f.md", "file \(index)") }
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("agents").path, withDestinationPath: "../main-cli/agents"
        )
        var checks = 0
        #expect(throws: ShareError.cancelled) {
            try box.apply(.agents, to: .fresh, isCancelled: {
                checks += 1
                return checks > 5
            })
        }
        #expect(checks > 5)
        let agents = box.cli.appendingPathComponent("agents")
        #expect(box.isSymlink(agents))
        #expect(shareState(for: box.copy, main: box.mainCopy)[.agents] == .shared)
        #expect(box.names(in: box.cli) == ["agents"])  // no .agents.copying-* temp left
        #expect(box.names(in: box.main.appendingPathComponent("agents")).count == 10)
    }

    @Test func staleStateIsRefused() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try box.copyFile("agents/own.md")
        let plan = planSwitch(.agents, to: .shared, copy: box.copy, main: box.mainCopy)
        // The item changes after planning: it is already a link now.
        try FileManager.default.removeItem(at: box.cli.appendingPathComponent("agents"))
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("agents").path, withDestinationPath: "../main-cli/agents"
        )
        #expect(throws: ShareError.stalePlan) {
            try applySwitch(plan, running: false, confirm: true, remover: box.remover())
        }
    }

    @Test func refusesTheMainFolderItself() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        var same = box.mainCopy
        same.id = "alias"
        #expect(shareState(for: same, main: box.mainCopy).isEmpty)
        let plan = planSwitch(.agents, to: .fresh, copy: same, main: box.mainCopy)
        #expect(throws: ShareError.sameFolder) {
            try applySwitch(plan, running: false, confirm: true)
        }
    }

    @Test func sharingWithoutAMainSourceIsRefusedAndMovesNothing() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.copyFile("agents/own.md")
        let states = shareState(for: box.copy, main: box.mainCopy)
        #expect(states[.agents] == .fresh)

        let plan = planSwitch(.agents, to: .shared, copy: box.copy, main: box.mainCopy)
        #expect(plan.steps.isEmpty)
        #expect(plan.blockedReason != nil)

        let log = TrashLog()
        #expect(throws: ShareError.sourceMissing("agents")) {
            try box.apply(.agents, to: .shared, log: log)
        }
        // Applying a stale-looking plan built before the source vanished is refused too.
        #expect(throws: ShareError.sourceMissing("agents")) {
            try applySwitch(
                SwitchPlan(
                    item: .agents, target: .shared, from: .fresh, copyFolder: box.cli.path,
                    mainFolder: box.main.path, linkDestination: "../main-cli/agents", bytes: 3, steps: ["x"]
                ),
                running: false, confirm: true, remover: box.remover(log)
            )
        }
        #expect(log.urls.isEmpty)
        #expect(!box.isSymlink(box.cli.appendingPathComponent("agents")))
        #expect(try box.read(box.cli.appendingPathComponent("agents/own.md")) == "own")
        #expect(box.names(in: box.cli) == ["agents"])
        #expect(box.names(in: box.trash).isEmpty)
    }

    @Test func dotEntriesAndLeftoverTempsAreNotSkills() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        let id = UUID().uuidString
        try box.mainFile("skills/alpha/SKILL.md")
        try box.mainFile("skills/.alpha.linking-\(id)/SKILL.md")
        try box.mainFile("skills/.hidden/SKILL.md")
        try box.copyFile("skills/.beta.copying-\(id)/SKILL.md")
        let states = shareState(for: box.copy, main: box.mainCopy)
        let skills = states.keys.compactMap { item -> String? in
            if case .skill(let name) = item { name } else { nil }
        }
        #expect(skills == ["alpha"])
        let result = repairSkillLinks(copy: box.copy, main: box.mainCopy)
        #expect(result.linked == 1)
        #expect(!box.exists(box.cli.appendingPathComponent("skills/.hidden")))
        let plan = planSwitch(.skill(".hidden"), to: .shared, copy: box.copy, main: box.mainCopy)
        #expect(plan.blockedReason != nil && plan.steps.isEmpty)
    }

    @Test func staleTempItemsAreListedAndNeverDeleted() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        let a = UUID().uuidString
        let b = UUID().uuidString
        try box.copyFile(".agents.copying-\(a)/x.md")
        try box.copyFile("skills/.alpha.linking-\(b)", "link")
        try box.copyFile(".agents.copying-not-a-uuid/x.md")
        try box.copyFile(".hidden")
        try box.copyFile("agents/own.md")
        let found = staleTempItems(copy: box.copy).map(\.lastPathComponent)
        #expect(found == [".agents.copying-\(a)", ".alpha.linking-\(b)"])
        #expect(box.exists(box.cli.appendingPathComponent(".agents.copying-\(a)/x.md")))
        #expect(box.exists(box.cli.appendingPathComponent("skills/.alpha.linking-\(b)")))

        var none = box.copy
        none.cliConfigDir = nil
        #expect(staleTempItems(copy: none).isEmpty)
    }

    @Test func freshPlanSaysALeftoverCopyingItemKeepsTheData() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("agents").path, withDestinationPath: "../main-cli/agents"
        )
        let plan = planSwitch(.agents, to: .fresh, copy: box.copy, main: box.mainCopy)
        #expect(plan.steps.contains { $0.contains(".copying-") && $0.contains("on disk") })
    }

    @Test func trashedButNotLinkedIsReportedClearly() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try box.copyFile("agents/own.md", "mine")
        let plan = planSwitch(.agents, to: .shared, copy: box.copy, main: box.mainCopy)
        let cli = box.cli
        let trash = box.trash
        // A remover that really trashes the item, then makes the folder read-only so the link cannot be made.
        let lockingRemover: (URL) throws -> Void = { url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent("agents-trashed"))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cli.path)
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path) }
        #expect(throws: ShareError.movedToTrashButLinkFailed("agents")) {
            try applySwitch(plan, running: false, confirm: true, remover: lockingRemover)
        }
        #expect(try box.read(trash.appendingPathComponent("agents-trashed/own.md")) == "mine")
        #expect(ShareError.movedToTrashButLinkFailed("agents").errorDescription?.contains("Trash") == true)
    }

    @Test func aPlanThatGrewStillNeedsConfirmation() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try box.copyFile("agents/own.md")
        let plan = planSwitch(.agents, to: .shared, copy: box.copy, main: box.mainCopy)
        #expect(plan.bytes < largeSwitchBytes)

        let big = box.cli.appendingPathComponent("agents/big.bin")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(largeSwitchBytes) + 10)
        try handle.close()

        let log = TrashLog()
        do {
            try applySwitch(plan, running: false, confirm: false, remover: box.remover(log))
            Issue.record("expected confirmationRequired")
        } catch ShareError.confirmationRequired(let bytes) {
            #expect(bytes > largeSwitchBytes)
        }
        #expect(log.urls.isEmpty)
        #expect(!box.isSymlink(box.cli.appendingPathComponent("agents")))
    }

    @Test func aBrokenLinkThatChangedIsStale() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        let link = box.cli.appendingPathComponent("agents")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../gone1")
        let plan = planSwitch(.agents, to: .shared, copy: box.copy, main: box.mainCopy)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../gone2")
        #expect(throws: ShareError.stalePlan) {
            try applySwitch(plan, running: false, confirm: true, remover: box.remover())
        }
    }

    @Test func emptyFolderIsReplacedButNonEmptyKept() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("skills/alpha/SKILL.md")
        try box.mainFile("skills/beta/SKILL.md")
        try FileManager.default.createDirectory(
            at: box.cli.appendingPathComponent("skills/alpha"), withIntermediateDirectories: true
        )
        try box.copyFile("skills/beta/own.md")
        let result = repairSkillLinks(copy: box.copy, main: box.mainCopy)
        #expect(result.linked == 1)
        #expect(box.isSymlink(box.cli.appendingPathComponent("skills/alpha")))
        #expect(!box.isSymlink(box.cli.appendingPathComponent("skills/beta")))
        #expect(result.kept.count == 1)
    }

    @Test func freshCopyChecksFreeSpaceFirst() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md", "12345")
        try FileManager.default.createSymbolicLink(
            atPath: box.cli.appendingPathComponent("agents").path, withDestinationPath: "../main-cli/agents"
        )
        let gib: Int64 = 1024 * 1024 * 1024
        #expect(throws: ShareError.notEnoughSpace(needed: 5 + gib, available: gib)) {
            try box.apply(.agents, to: .fresh, space: { _ in gib })
        }
        #expect(box.isSymlink(box.cli.appendingPathComponent("agents")))
        #expect(box.names(in: box.cli) == ["agents"])

        try box.apply(.agents, to: .fresh, space: { _ in 5 + gib })
        #expect(!box.isSymlink(box.cli.appendingPathComponent("agents")))
        #expect(availableCapacity(at: box.cli) != nil)
    }

    @Test func unmeasurableSizeIsApproximateAndNeedsConfirmation() throws {
        let box = try ShareBox()
        defer { box.cleanUp() }
        try box.mainFile("agents/a.md")
        try box.copyFile("agents/own.md")
        let locked = box.cli.appendingPathComponent("agents/locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try "hidden".write(to: locked.appendingPathComponent("f"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let plan = planSwitch(.agents, to: .shared, copy: box.copy, main: box.mainCopy)
        #expect(plan.sizeIsApproximate)
        let log = TrashLog()
        #expect(throws: ShareError.self) {
            try applySwitch(plan, running: false, confirm: false, remover: box.remover(log))
        }
        #expect(log.urls.isEmpty)

        #expect(plan.bytes == 3)  // the lower bound: what could be read
    }
}
