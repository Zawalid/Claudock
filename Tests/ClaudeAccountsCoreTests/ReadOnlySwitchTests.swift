import Foundation
import Testing
@testable import ClaudeAccountsCore

@Suite struct ReadOnlySwitchTests {
    @Test func offWithoutASettingsFileOnWhenSetAndOnWhenTheFileCannotBeRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("readonly-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("window-settings.json")

        #expect(!windowReadOnly(supportDir: dir))
        try Data(#"{"readOnly":false}"#.utf8).write(to: file)
        #expect(!windowReadOnly(supportDir: dir))
        try Data(#"{"readOnly":true}"#.utf8).write(to: file)
        #expect(windowReadOnly(supportDir: dir))
        try Data("not json".utf8).write(to: file)
        #expect(windowReadOnly(supportDir: dir))
    }
}
