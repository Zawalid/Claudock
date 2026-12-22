import Foundation
import Testing
import ClaudeAccountsCore
@testable import ClaudeAccountsUI

/// Carrying a conversation on in another account when one is at a limit, against temp folders only.
@MainActor
@Suite struct ContinueElsewhereTests {
    private func plan(_ now: Date, _ usage: [String: Double]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "version": 2,
            "samples": [["t": (now.timeIntervalSince1970 - 300) * 1000, "org": "o", "u": usage] as [String: Any]],
        ])
    }

    private func make(sharedHistory: Bool) async throws -> (UIBox, AppModel, Date) {
        let box = try UIBox()
        let cli = try box.writeCLIFolders()
        if sharedHistory {
            try FileManager.default.createSymbolicLink(
                atPath: cli.copy.appendingPathComponent("projects").path, withDestinationPath: "../.claude/projects"
            )
        }
        let project = box.home.appendingPathComponent("code/shop", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let record: [String: Any] = [
            "sessionId": "local_s1", "cliSessionId": "cli-s1", "cwd": project.path, "title": "Fix the cart total when a coupon is applied",
            "isArchived": false, "lastActivityAt": 1_799_999_000_000,
        ]
        try UIBox.writeJSON(record, to: box.alphaSessions.appendingPathComponent("local_s1.json"))
        try Data(#"{"type":"user","timestamp":"2027-01-15T07:00:00.000Z","message":{"content":"Fix the cart"}}"#.utf8 + [10])
            .write(to: cli.main.appendingPathComponent("projects/p/cli-s1.jsonl"))
        let dependencies = box.dependencies()
        let now = dependencies.now()
        let model = AppModel(dependencies: dependencies)
        await model.refresh()
        await model.sessionFiles.reload()
        return (box, model, now)
    }

    @Test func anAccountAtALimitOffersItsNewestConversationToTheOneWithRoom() async throws {
        let (box, model, now) = try await make(sharedHistory: true)
        defer { box.cleanup() }
        try plan(now, ["fh": 100, "sd": 20]).write(to: box.alphaData.appendingPathComponent("plan-usage-history.json"))
        try plan(now, ["fh": 10, "sd": 5]).write(to: box.betaData.appendingPathComponent("plan-usage-history.json"))
        await model.usageFiles.reload()

        let offer = try #require(model.continueOffer(from: "alpha"))
        #expect(offer.target.id == "beta" && !offer.bringsIn)
        #expect(offer.session.cliId == "cli-s1")
        #expect(offer.button == "Continue in Beta")
        #expect(offer.shortTitle == "Fix the cart total when a coupon is applied")
        // The one with room is not at a limit, so it offers nothing.
        #expect(model.continueOffer(from: "beta") == nil)
    }

    @Test func nothingIsOfferedWhenNoOtherAccountHasRoomOrCanResumeIt() async throws {
        let (box, model, now) = try await make(sharedHistory: true)
        defer { box.cleanup() }
        try plan(now, ["fh": 100, "sd": 20]).write(to: box.alphaData.appendingPathComponent("plan-usage-history.json"))
        try plan(now, ["fh": 100, "sd": 100]).write(to: box.betaData.appendingPathComponent("plan-usage-history.json"))
        await model.usageFiles.reload()
        #expect(model.continueOffer(from: "alpha") == nil)

        // Room, but its history folder does not hold the conversation, so it cannot pick it up.
        let (box2, model2, now2) = try await make(sharedHistory: false)
        defer { box2.cleanup() }
        try plan(now2, ["fh": 100, "sd": 20]).write(to: box2.alphaData.appendingPathComponent("plan-usage-history.json"))
        try plan(now2, ["fh": 10, "sd": 5]).write(to: box2.betaData.appendingPathComponent("plan-usage-history.json"))
        await model2.usageFiles.reload()
        #expect(model2.continueOffer(from: "alpha") == nil)
    }

    @Test func anAccountThatIsNotAtALimitOffersNothing() async throws {
        let (box, model, now) = try await make(sharedHistory: true)
        defer { box.cleanup() }
        try plan(now, ["fh": 40, "sd": 20]).write(to: box.alphaData.appendingPathComponent("plan-usage-history.json"))
        try plan(now, ["fh": 10, "sd": 5]).write(to: box.betaData.appendingPathComponent("plan-usage-history.json"))
        await model.usageFiles.reload()
        #expect(model.continueOffer(from: "alpha") == nil)
    }
}
