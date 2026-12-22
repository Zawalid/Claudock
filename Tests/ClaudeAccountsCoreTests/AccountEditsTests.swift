import Foundation
import Testing
@testable import ClaudeAccountsCore

private struct EditBox {
    let root: URL
    let context: RunnerContext

    init(accounts: [AccountCopy]) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("edits-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        context = RunnerContext(supportDir: support, home: root, eligibility: .live(home: root))
        try saveConfig(AppConfig(accounts: accounts), to: context.configURL)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    var accounts: [AccountCopy] { (try? loadConfig(at: context.configURL).accounts) ?? [] }
}

private func copy(_ id: String, main: Bool = false, color: String? = nil) -> AccountCopy {
    AccountCopy(id: id, label: id.capitalized, badge: String(id.prefix(1)).uppercased(), isDefault: main, dataDir: "/tmp/\(id)", color: color)
}

@Suite struct AccountColorEditTests {
    @Test func theMainAccountIsCobaltAndOthersAreStable() {
        #expect(BadgeColor.resolve(for: copy("personal", main: true)) == .cobalt)
        for id in ["work", "client", "second", ""] {
            #expect(BadgeColor.resolve(for: copy(id)) == BadgeColor.resolve(for: copy(id)))
            #expect(BadgeColor.resolve(for: copy(id)) != .cobalt)
        }
    }

    @Test func aStoredColourWinsAndAnUnknownNameIsIgnored() {
        #expect(BadgeColor.resolve(for: copy("work", color: "rose")) == .rose)
        #expect(BadgeColor.resolve(for: copy("work", color: "teal")) == BadgeColor.resolve(for: copy("work")))
    }

    @Test func settingAColourSavesItAndBacksUpTheOldFile() throws {
        let box = try EditBox(accounts: [copy("personal", main: true), copy("work")])
        defer { box.cleanup() }

        let changed = try setAccountColor(id: "work", to: .violet, context: box.context)

        #expect(changed.color == "violet")
        #expect(box.accounts.first { $0.id == "work" }?.color == "violet")
        #expect(box.accounts.first { $0.id == "personal" }?.color == nil)
        let backups = box.context.supportDir.appendingPathComponent("config-backups")
        let saved = try FileManager.default.contentsOfDirectory(atPath: backups.path)
        #expect(saved.count == 1)
        let old = try loadConfig(at: backups.appendingPathComponent(saved[0]))
        #expect(old.accounts.first { $0.id == "work" }?.color == nil)
    }

    @Test func anUnknownAccountChangesNothing() throws {
        let box = try EditBox(accounts: [copy("personal", main: true)])
        defer { box.cleanup() }
        #expect(throws: AccountEditError.self) { try setAccountColor(id: "nope", to: .rose, context: box.context) }
        #expect(box.accounts == [copy("personal", main: true)])
    }

    @Test func aColourFieldInTheFileSurvivesALoad() throws {
        let box = try EditBox(accounts: [copy("personal", main: true), copy("work", color: "jade")])
        defer { box.cleanup() }
        #expect(box.accounts.last?.color == "jade")
    }

    @Test func theLauncherBadgeIsDrawnInTheAccountColour() throws {
        let box = try LauncherColourBox()
        defer { box.cleanup() }
        func badgePixel(_ color: BadgeColor?) throws -> (Double, Double, Double) {
            let png = try #require(renderBadgeIcon(base: box.base, badge: "", pixels: 256, color: color))
            let rep = try #require(NSBitmapImageRep(data: png))
            let c = try #require(rep.colorAt(x: 256 - 40, y: 256 - 40)?.usingColorSpace(.deviceRGB))
            return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
        }
        let rose = try badgePixel(.rose)
        let jade = try badgePixel(.jade)
        // Colour management shifts the values a little, so compare with a margin and against the other colour.
        #expect(abs(rose.0 - BadgeColor.rose.rgb.red) < 0.12, "rose \(rose)")
        #expect(abs(jade.1 - BadgeColor.jade.rgb.green) < 0.12, "jade \(jade)")
        #expect(rose.0 - jade.0 > 0.3)
    }
}

@Suite struct AccountRenameTests {
    @Test func renamesAndKeepsTheIdAndDataFolder() throws {
        let box = try EditBox(accounts: [copy("personal", main: true), copy("work")])
        defer { box.cleanup() }

        let changed = try updateAccountDetails(id: "work", label: "Studio", badge: "st", color: .rose, context: box.context)

        #expect(changed.label == "Studio")
        #expect(changed.badge == "ST")
        #expect(changed.color == "rose")
        let saved = try #require(box.accounts.first { $0.id == "work" })
        #expect(saved.id == "work")
        #expect(saved.dataDir == "/tmp/work")
    }

    @Test func refusesABadNameOrBadgeAndWritesNothing() throws {
        let box = try EditBox(accounts: [copy("personal", main: true), copy("work"), copy("client")])
        defer { box.cleanup() }
        let before = box.accounts
        #expect(throws: AccountEditError.self) { try updateAccountDetails(id: "work", label: "  ", badge: "W", color: .jade, context: box.context) }
        #expect(throws: AccountEditError.self) { try updateAccountDetails(id: "work", label: "client", badge: "W", color: .jade, context: box.context) }
        #expect(throws: AccountEditError.self) { try updateAccountDetails(id: "work", label: "Work", badge: "TOOL", color: .jade, context: box.context) }
        #expect(throws: AccountEditError.self) { try updateAccountDetails(id: "work", label: "Work", badge: "", color: .jade, context: box.context) }
        #expect(box.accounts == before)
        #expect(!FileManager.default.fileExists(atPath: box.context.supportDir.appendingPathComponent("config-backups").path))
    }

    @Test func theMainAccountKeepsItsNameButCanChangeBadgeAndColour() throws {
        let box = try EditBox(accounts: [copy("personal", main: true), copy("work")])
        defer { box.cleanup() }
        #expect(throws: AccountEditError.self) { try updateAccountDetails(id: "personal", label: "Home", badge: "P", color: .cobalt, context: box.context) }
        let changed = try updateAccountDetails(id: "personal", label: "Personal", badge: "PE", color: .violet, context: box.context)
        #expect(changed.badge == "PE")
    }

    @Test func anAccountThatReadsLayoutFromTheRenamedOneFollowsIt() throws {
        var client = copy("client")
        client.layoutFrom = "Work"
        let box = try EditBox(accounts: [copy("personal", main: true), copy("work"), client])
        defer { box.cleanup() }

        try updateAccountDetails(id: "work", label: "Studio", badge: "S", color: .jade, context: box.context)

        #expect(box.accounts.first { $0.id == "client" }?.layoutFrom == "Studio")
    }

    @Test func aCaseOnlyChangeOfTheOwnNameIsAllowed() throws {
        let box = try EditBox(accounts: [copy("personal", main: true), copy("work")])
        defer { box.cleanup() }
        let changed = try updateAccountDetails(id: "work", label: "WORK", badge: "W", color: .jade, context: box.context)
        #expect(changed.label == "WORK")
    }
}

@Suite struct SidebarSectionsEditTests {
    @Test func theThreeModesMapToTheConfigFields() throws {
        let box = try EditBox(accounts: [copy("personal", main: true), copy("work")])
        defer { box.cleanup() }

        var work = try setSidebarSections(id: "work", to: .always, context: box.context)
        #expect(work.layoutFrom == "Personal" && work.layoutAuto)
        #expect(SidebarSectionsMode(for: work) == .always)

        work = try setSidebarSections(id: "work", to: .ask, context: box.context, now: Date().addingTimeInterval(2))
        #expect(work.layoutFrom == "Personal" && !work.layoutAuto)
        #expect(SidebarSectionsMode(for: work) == .ask)

        work = try setSidebarSections(id: "work", to: .never, context: box.context, now: Date().addingTimeInterval(4))
        #expect(work.layoutFrom == nil && !work.layoutAuto)
        #expect(SidebarSectionsMode(for: work) == .never)
        #expect(box.accounts.first { $0.id == "work" }?.layoutFrom == nil)
    }

    @Test func anExistingSourceIsKept() throws {
        var work = copy("work")
        work.layoutFrom = "Client"
        let box = try EditBox(accounts: [copy("personal", main: true), work, copy("client")])
        defer { box.cleanup() }
        let changed = try setSidebarSections(id: "work", to: .always, context: box.context)
        #expect(changed.layoutFrom == "Client")
    }

    @Test func theMainAccountIsRefusedAndNothingIsWritten() throws {
        let box = try EditBox(accounts: [copy("personal", main: true), copy("work")])
        defer { box.cleanup() }
        #expect(throws: AccountEditError.self) { try setSidebarSections(id: "personal", to: .always, context: box.context) }
        #expect(!FileManager.default.fileExists(atPath: box.context.supportDir.appendingPathComponent("config-backups").path))
    }

    @Test func noMainAccountMeansNoSourceToCopyFrom() throws {
        let box = try EditBox(accounts: [copy("work")])
        defer { box.cleanup() }
        #expect(throws: AccountEditError.self) { try setSidebarSections(id: "work", to: .always, context: box.context) }
    }
}

import AppKit

private struct LauncherColourBox {
    let base: NSImage
    init() throws {
        base = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.black.setFill()
            rect.fill()
            return true
        }
    }
    func cleanup() {}
}
