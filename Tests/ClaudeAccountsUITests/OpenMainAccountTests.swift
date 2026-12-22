import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

private final class Opened: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func add(_ url: URL) { lock.withLock { urls.append(url) } }
    var all: [URL] { lock.withLock { urls } }
}

@MainActor
@Suite struct OpenMainAccountTests {
    private func model(_ box: UIBox, lister: ProbeLister = ProbeLister(), opened: Opened) -> AppModel {
        var deps = box.dependencies(lister: lister)
        deps.openApplication = { url in opened.add(url) }
        deps.claudeApp = box.root.appendingPathComponent("Claude.app", isDirectory: true)
        return AppModel(dependencies: deps)
    }

    @Test func theKeyIsOnWhenNothingIsOpenAndOpensTheNormalApp() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let opened = Opened()
        let model = model(box, opened: opened)
        await model.refresh()
        let main = try #require(model.account(id: "alpha"))

        #expect(model.openKey(for: main).isEnabled)
        await model.openMain(main)

        #expect(opened.all == [box.root.appendingPathComponent("Claude.app", isDirectory: true)])
    }

    @Test func itBringsWaitingConversationsInBeforeOpening() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        try box.addSession("new1", to: box.betaSessions)
        let opened = Opened()
        let model = model(box, opened: opened)
        await model.refresh()
        let main = try #require(model.account(id: "alpha"))
        #expect(model.summary(for: main).waitingCount == 1)

        await model.openMain(main)

        let landed = try FileManager.default.contentsOfDirectory(atPath: box.alphaSessions.path).filter { $0.hasPrefix("local_") }
        #expect(landed == ["local_new1.json"])
        #expect(opened.all.count == 1)
    }

    @Test func anotherOpenCopyTurnsTheKeyOffWithAReason() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let opened = Opened()
        let model = model(box, lister: ProbeLister(["1 /usr/sbin/cfprefsd", box.processLine(for: box.beta)]), opened: opened)
        await model.refresh()
        let main = try #require(model.account(id: "alpha"))

        let key = model.openKey(for: main)
        #expect(!key.isEnabled)
        #expect(key.disabledReason?.contains("Another copy of Claude is open") == true)
        model.open(accountId: "alpha")
        #expect(opened.all.isEmpty)
    }

    @Test func anOpenMainAccountIsNotOpenedAgain() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let opened = Opened()
        let model = model(box, lister: ProbeLister(["1 /usr/sbin/cfprefsd", box.processLine(for: box.alpha)]), opened: opened)
        await model.refresh()
        let main = try #require(model.account(id: "alpha"))
        #expect(model.openKey(for: main).disabledReason?.contains("already open") == true)
    }

    @Test func aProcessListThatCannotBeReadOpensNothing() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let opened = Opened()
        var deps = box.dependencies(lister: FailingLister())
        deps.openApplication = { url in opened.add(url) }
        let model = AppModel(dependencies: deps)
        await model.refresh()
        let main = try #require(model.account(id: "alpha"))

        #expect(!model.openKey(for: main).isEnabled)
        await model.openMain(main)
        #expect(opened.all.isEmpty)
    }
}
