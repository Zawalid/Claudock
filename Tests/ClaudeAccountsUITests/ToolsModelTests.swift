import Foundation
import Testing
@testable import ClaudeAccountsUI

@MainActor
@Suite struct ToolsModelTests {
    @Test func healthCheckReportsWithoutWriting() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let tools = ToolsModel(dependencies: box.dependencies(), helper: nil)
        let before = try FileManager.default.contentsOfDirectory(atPath: box.home.path).sorted()

        await tools.runHealthCheck()

        guard case .health(let lines) = tools.report else {
            Issue.record("no health report")
            return
        }
        #expect(lines.contains { $0.hasPrefix("config:") })
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.home.path).sorted() == before)
        tools.dismiss()
        #expect(tools.report == nil)
    }

    @Test func installIsOffWithAReasonWhenThereIsNoPackagedHelper() throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let tools = ToolsModel(dependencies: box.dependencies(), helper: nil)
        #expect(tools.installDisabledReason != nil)
    }

    @Test func installPreviewWritesNothingAndInstallMakesTheLink() async throws {
        let box = try UIBox()
        defer { box.cleanup() }
        let helper = box.home.appendingPathComponent("App.app/Contents/Helpers/claude-accounts")
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let tools = ToolsModel(dependencies: box.dependencies(), helper: helper)
        #expect(tools.installDisabledReason == nil)
        let link = box.home.appendingPathComponent(".local/bin/claude-accounts")

        await tools.previewInstall()
        guard case .installPreview(_, let refused) = tools.report else {
            Issue.record("no preview")
            return
        }
        #expect(!refused)
        #expect(!FileManager.default.fileExists(atPath: link.path))

        await tools.confirmInstall()
        guard case .installed = tools.report else {
            Issue.record("not installed")
            return
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == helper.path)
    }
}
