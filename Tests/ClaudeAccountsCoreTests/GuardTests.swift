import Foundation
import Testing
@testable import ClaudeAccountsCore

/// Creates a fresh temporary directory and removes it when `cleanup` is called.
private struct TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-accounts-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: url)
    }
}

private let account = "account-1"
private let org = "org-1"

private func makeCopy(dataDir: URL) -> AccountCopy {
    AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: dataDir.path)
}

private func writeJSON(_ object: Any, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    try data.write(to: url)
}

private func writeConfig(in dataDir: URL, withEpitaxyPrefs: Bool = true) throws {
    var preferences: [String: Any] = ["theme": "dark"]
    if withEpitaxyPrefs {
        preferences["epitaxyPrefs"] = [
            "dframe-code-sections": [String: Any](),
            "dframe-group-scopes": [String: Any](),
            "dframe-local-slice": [String: Any](),
            "code-projects-order.\(account)": [String](),
        ] as [String: Any]
    }
    try writeJSON(
        ["preferences": preferences],
        to: dataDir.appendingPathComponent("claude_desktop_config.json")
    )
}

private func sessionsDir(in dataDir: URL) -> URL {
    dataDir.appendingPathComponent("claude-code-sessions/\(account)/\(org)", isDirectory: true)
}

private func writeRecord(in dataDir: URL, name: String = UUID().uuidString, overrides: [String: Any?] = [:]) throws {
    var record: [String: Any] = [
        "sessionId": "local_\(name)",
        "cliSessionId": "cli-\(name)",
        "cwd": "/work/project",
        "lastActivityAt": 1_765_000_000_000,
        "title": "Anonymised title",
    ]
    for (key, value) in overrides {
        if let value { record[key] = value } else { record.removeValue(forKey: key) }
    }
    try writeJSON(record, to: sessionsDir(in: dataDir).appendingPathComponent("local_\(name).json"))
}

private func writePlist(version: String, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let data = try PropertyListSerialization.data(
        fromPropertyList: ["CFBundleShortVersionString": version, "CFBundleName": "Claude"],
        format: .xml,
        options: 0
    )
    try data.write(to: url)
}

private func missingPlist(in tmp: TempDir) -> URL {
    tmp.url.appendingPathComponent("no-such/Info.plist")
}

@Suite struct GuardTests {
    @Test func acceptsKnownLayout() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        try writeRecord(in: data, name: "a")
        try writeRecord(in: data, name: "b", overrides: ["title": nil, "isArchived": true, "worktreePath": "/work/wt"])

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(report.ok)
        #expect(report.problems.isEmpty)
        #expect(report.sessionsOK)
        #expect(report.layoutOK)
        #expect(report.hasIdentity)
    }

    @Test func rejectsMissingEpitaxyPrefsForLayoutOnly() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data, withEpitaxyPrefs: false)
        try writeRecord(in: data)

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(report.sessionsOK)
        #expect(!report.layoutOK)
        #expect(!report.ok)
        #expect(report.problems.contains { $0.contains("epitaxyPrefs") })
    }

    @Test func rejectsUnparsableConfigForLayout() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: data.appendingPathComponent("claude_desktop_config.json"))
        try writeRecord(in: data)

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(report.sessionsOK)
        #expect(!report.layoutOK)
        #expect(!report.ok)
    }

    @Test func rejectsEpitaxyPrefsThatIsNotAnObject() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeJSON(
            ["preferences": ["epitaxyPrefs": "oops"]],
            to: data.appendingPathComponent("claude_desktop_config.json")
        )
        try writeRecord(in: data)

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(!report.layoutOK)
        #expect(report.sessionsOK)
    }

    @Test func rejectsRecordsWithoutSessionId() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        try writeRecord(in: data, name: "good")
        try writeRecord(in: data, name: "bad", overrides: ["sessionId": nil])

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(!report.sessionsOK)
        #expect(report.layoutOK)
        #expect(!report.ok)
        #expect(report.problems.contains { $0.contains("local_bad.json") && $0.contains("sessionId") })
    }

    @Test func rejectsRecordsWithoutCliSessionId() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        try writeRecord(in: data, name: "bad", overrides: ["cliSessionId": ""])

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(!report.sessionsOK)
        #expect(report.problems.contains { $0.contains("cliSessionId") })
    }

    @Test func emptySignedInFolderIsNeutral() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        try FileManager.default.createDirectory(at: sessionsDir(in: data), withIntermediateDirectories: true)

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(report.hasIdentity)
        #expect(report.sessionsOK)
        #expect(report.ok)
        #expect(report.problems.isEmpty)
        #expect(report.sessionCount == 0)
        #expect(report.warnings.count == 1)
    }

    @Test func nonStringSessionIdIsAProblem() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        try writeRecord(in: data, name: "bad", overrides: ["sessionId": 42])

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(!report.sessionsOK)
        #expect(report.problems.contains { $0.contains("sessionId") })
        #expect(report.sessionCount == 1)
    }

    @Test func accountFolderWithoutOrgFolderHasNoIdentity() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try FileManager.default.createDirectory(
            at: data.appendingPathComponent("claude-code-sessions/\(account)", isDirectory: true),
            withIntermediateDirectories: true
        )

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(!report.hasIdentity)
        #expect(report.ok)
        #expect(report.sessionsOK)
        #expect(report.layoutOK)
    }

    @Test func emptyOrgFolderNextToPopulatedOrgFolderPasses() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        try writeRecord(in: data, name: "good")
        try FileManager.default.createDirectory(
            at: data.appendingPathComponent("claude-code-sessions/\(account)/org-empty", isDirectory: true),
            withIntermediateDirectories: true
        )

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(report.ok)
        #expect(report.sessionsOK)
        #expect(report.sessionCount == 1)
        #expect(report.warnings.isEmpty)
    }

    @Test func unreadableRecordIsReportedButDoesNotFail() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        try writeRecord(in: data, name: "good")
        try Data("{ truncated".utf8).write(to: sessionsDir(in: data).appendingPathComponent("local_broken.json"))

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(report.sessionsOK)
        #expect(report.ok)
        #expect(report.problems.isEmpty)
        #expect(report.warnings.contains { $0.contains("local_broken.json") })
    }

    @Test func failsWhenAllRecordsAreUnreadable() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        let dir = sessionsDir(in: data)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{ truncated".utf8).write(to: dir.appendingPathComponent("local_one.json"))
        try Data("[]".utf8).write(to: dir.appendingPathComponent("local_two.json"))

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(!report.sessionsOK)
        #expect(!report.ok)
    }

    @Test func ignoresFilesThatAreNotSessionRecords() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        try writeRecord(in: data, name: "good")
        try Data("junk".utf8).write(to: sessionsDir(in: data).appendingPathComponent("notes.json"))

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(report.ok)
        #expect(report.warnings.isEmpty)
    }

    @Test func copyWithoutSignedInFolderIsNotAProblem() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude-New", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(report.ok)
        #expect(report.problems.isEmpty)
        #expect(report.sessionsOK)
        #expect(report.layoutOK)
        #expect(!report.hasIdentity)
    }

    @Test func missingDataDirIsNotAProblem() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Does-Not-Exist", isDirectory: true)

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))

        #expect(report.ok)
        #expect(!report.hasIdentity)
    }

    @Test func readsVersionFromAppInfoPlist() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let plist = tmp.url.appendingPathComponent("Claude.app/Contents/Info.plist")
        try writePlist(version: "1.2.3", to: plist)

        let report = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: plist)

        #expect(report.claudeVersion == "1.2.3")
    }

    @Test func versionIsNilWhenPlistIsUnreadable() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)

        let missing = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))
        #expect(missing.claudeVersion == nil)

        let garbage = tmp.url.appendingPathComponent("garbage.plist")
        try Data("not a plist".utf8).write(to: garbage)
        let broken = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: garbage)
        #expect(broken.claudeVersion == nil)
    }

    @Test func neverWritesToTheCopy() throws {
        let tmp = try TempDir()
        defer { tmp.cleanup() }
        let data = tmp.url.appendingPathComponent("Claude", isDirectory: true)
        try writeConfig(in: data)
        try writeRecord(in: data, name: "a")

        func snapshot() throws -> [String: Data] {
            var result: [String: Data] = [:]
            let enumerator = FileManager.default.enumerator(at: data, includingPropertiesForKeys: [.isDirectoryKey])
            while let url = enumerator?.nextObject() as? URL {
                if (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
                    result[url.path] = Data()
                } else {
                    result[url.path] = try Data(contentsOf: url)
                }
            }
            return result
        }

        let before = try snapshot()
        _ = checkCompatibility(copy: makeCopy(dataDir: data), claudeAppPlist: missingPlist(in: tmp))
        #expect(try snapshot() == before)
    }
}
