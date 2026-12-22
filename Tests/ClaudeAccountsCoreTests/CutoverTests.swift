import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A lister whose listing cannot be read, so every copy counts as running.
private struct BrokenLister: ProcessLister {
    struct Failure: Error {}
    func lines() throws -> [String] { throw Failure() }
}

/// A temp sandbox for the cutover commands: a fake home with `~/.local/bin` and `~/Applications`, a support
/// folder, an old `copies.json`, a stub engine, a stub launcher template and a fake Claude.app.
/// Nothing of the real machine is read or written.
private struct CutoverBox {
    let root: URL
    let home: URL
    let support: URL
    let binDir: URL
    let launcherDir: URL
    let copies: URL
    let engine: URL
    let template: URL
    let claudeApp: URL
    let trash: URL

    var config: URL { support.appendingPathComponent("config.json") }
    var backups: URL { support.appendingPathComponent("backups", isDirectory: true) }
    var secondLauncher: URL { launcherDir.appendingPathComponent("Claude – Second.app", isDirectory: true) }
    var zshrc: URL { home.appendingPathComponent(".zshrc") }

    init() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("cutover-tests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        support = root.appendingPathComponent("support", isDirectory: true)
        binDir = home.appendingPathComponent(".local/bin", isDirectory: true)
        launcherDir = home.appendingPathComponent("Applications", isDirectory: true)
        copies = root.appendingPathComponent("legacy/copies.json")
        engine = root.appendingPathComponent("App.app/Contents/Helpers/claude-accounts")
        template = root.appendingPathComponent("App.app/Contents/Resources/ClaudeLauncher")
        claudeApp = root.appendingPathComponent("Claude.app", isDirectory: true)
        trash = root.appendingPathComponent("trash", isDirectory: true)
        for dir in [home, support, trash, claudeApp.appendingPathComponent("Contents", isDirectory: true),
                    copies.deletingLastPathComponent(), engine.deletingLastPathComponent(),
                    template.deletingLastPathComponent(),
                    home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true),
                    home.appendingPathComponent("Library/Application Support/Claude-Second", isDirectory: true)] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: engine)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: template)
        let plist: [String: Any] = ["CFBundleName": "Claude", "CFBundleIdentifier": "test.fake.claude", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: claudeApp.appendingPathComponent("Contents/Info.plist"))
        let legacy = """
            {"copies":[
              {"name":"Main","default":true,"data":"~/Library/Application Support/Claude"},
              {"name":"Second","default":false,"layoutFrom":"Main","layoutAuto":true,
               "data":"~/Library/Application Support/Claude-Second"}
            ]}
            """
        try Data(legacy.utf8).write(to: copies)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func context(lister: ProcessLister = idleLister) -> RunnerContext {
        let trashFolder = trash
        return RunnerContext(
            supportDir: support,
            home: home,
            lister: lister,
            eligibility: .live(home: home),
            claudeAppPlist: root.appendingPathComponent("no-such-Info.plist"),
            remover: { url in
                try FileManager.default.moveItem(at: url, to: trashFolder.appendingPathComponent(UUID().uuidString))
            },
            launcherDir: launcherDir,
            binDir: binDir,
            ownExecutable: engine,
            launcherTemplate: template,
            claudeApp: claudeApp
        )
    }

    func run(_ command: Command, lister: ProcessLister = idleLister) -> (status: Int32, out: String, err: String) {
        let collected = Collected()
        let status = runCommand(command, context: context(lister: lister), output: collected.output)
        return (status, collected.outText, collected.errText)
    }

    /// Every path under the root with its kind and content, for "nothing changed" checks.
    func tree() -> [String] {
        var lines: [String] = []
        let fm = FileManager.default
        guard let walker = fm.enumerator(atPath: root.path) else { return [] }
        while let relative = walker.nextObject() as? String {
            // The write lock file appears with the first write attempt and carries no data; not a change.
            if (relative as NSString).lastPathComponent == writeLockFileName { continue }
            let path = root.appendingPathComponent(relative).path
            if let destination = try? fm.destinationOfSymbolicLink(atPath: path) {
                lines.append("L \(relative) -> \(destination)")
            } else if let data = fm.contents(atPath: path) {
                lines.append("F \(relative) \(data.count) \(data.hashValue)")
            } else {
                lines.append("D \(relative)")
            }
        }
        return lines.sorted()
    }

    func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}

private func secondRunningLister(_ box: CutoverBox) -> FixedLister {
    let data = box.home.appendingPathComponent("Library/Application Support/Claude-Second").path
    return FixedLister(output: [
        "1 /usr/sbin/cfprefsd",
        "4242 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(data)",
    ])
}

// MARK: - Parsing

@Suite struct CutoverParseTests {
    @Test func parsesNewCommands() throws {
        #expect(try parseArguments(["import-legacy"]) == .importLegacy(copies: nil, dryRun: false))
        #expect(try parseArguments(["import-legacy", "--copies", "/x/copies.json", "--dry-run"])
            == .importLegacy(copies: "/x/copies.json", dryRun: true))
        #expect(try parseArguments(["install-shim"]) == .installShim(binDir: nil, force: false, dryRun: false))
        #expect(try parseArguments(["install-shim", "--bin-dir", "/b", "--force", "--dry-run"])
            == .installShim(binDir: "/b", force: true, dryRun: true))
        #expect(try parseArguments(["install-cli", "--bin-dir", "/b"]) == .installCLI(binDir: "/b", force: false, dryRun: false))
        #expect(try parseArguments(["doctor"]) == .doctor)
        #expect(throws: UsageError.self) { try parseArguments(["import-legacy", "--copies"]) }
        #expect(throws: UsageError.self) { try parseArguments(["install-shim", "--bogus"]) }
        #expect(throws: UsageError.self) { try parseArguments(["doctor", "extra"]) }
    }
}

// MARK: - Engine resolution

@Suite struct EngineResolutionTests {
    @Test func engineResolutionOrder() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let fm = FileManager.default
        let app = box.root.appendingPathComponent("App.app", isDirectory: true)
        let configured = box.root.appendingPathComponent("configured/claude-accounts")
        try fm.createDirectory(at: configured.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: configured)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: configured.path)

        // 1. The configured engine wins when it exists and is executable.
        #expect(resolveEngineURL(configured: configured.path, appBundle: app, home: box.home)?.path == configured.path)
        // A configured engine that is not executable is skipped.
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: configured.path)
        #expect(resolveEngineURL(configured: configured.path, appBundle: app, home: box.home)?.path == box.engine.path)
        // 2. A configured engine that is gone falls back to the helper inside the running app bundle.
        #expect(resolveEngineURL(configured: "/no/such/claude-accounts", appBundle: app, home: box.home)?.path == box.engine.path)
        // 3. No app bundle: the stable link in ~/.local/bin.
        #expect(resolveEngineURL(configured: nil, appBundle: nil, home: box.home) == nil)
        try fm.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: box.binDir.appendingPathComponent("claude-accounts"), withDestinationURL: box.engine)
        #expect(resolveEngineURL(configured: nil, appBundle: nil, home: box.home)?.path
            == box.binDir.appendingPathComponent("claude-accounts").path)
        // An app bundle without the helper also falls through to the link.
        #expect(resolveEngineURL(configured: nil, appBundle: box.root.appendingPathComponent("Other.app"), home: box.home)?.path
            == box.binDir.appendingPathComponent("claude-accounts").path)
    }

    @Test func referencePathPrefersTheStableLink() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let app = box.root.appendingPathComponent("App.app", isDirectory: true)
        // No link yet: the helper in the bundle.
        #expect(engineReferenceURL(appBundle: app, home: box.home)?.path == box.engine.path)
        // With the link: the link path itself (not resolved), so a moved app only needs the link updated.
        try FileManager.default.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.binDir.appendingPathComponent("claude-accounts"), withDestinationURL: box.engine)
        #expect(engineReferenceURL(appBundle: app, home: box.home)?.path == box.binDir.appendingPathComponent("claude-accounts").path)
        // A dangling link is not used.
        try FileManager.default.removeItem(at: box.engine)
        #expect(engineReferenceURL(appBundle: app, home: box.home) == nil)
    }

    @Test func appBundleOfAHelper() {
        let helper = URL(fileURLWithPath: "/Applications/Claude Accounts.app/Contents/Helpers/claude-accounts")
        #expect(enclosingAppBundle(of: helper)?.path == "/Applications/Claude Accounts.app")
        #expect(enclosingAppBundle(of: URL(fileURLWithPath: "/usr/local/bin/claude-accounts")) == nil)
    }
}

// MARK: - import-legacy

@Suite struct ImportLegacyTests {
    @Test func importLegacyIsIdempotent() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let first = box.run(.importLegacy(copies: box.copies.path, dryRun: false))
        #expect(first.status == 0, "\(first.out)\n\(first.err)")

        let config = try loadConfig(at: box.config)
        #expect(config.accounts.map(\.id) == ["main", "second"])
        #expect(config.accounts[1].dataDir == box.home.appendingPathComponent("Library/Application Support/Claude-Second").path)
        #expect(config.enginePath == box.engine.path)
        #expect(FileManager.default.fileExists(atPath: box.secondLauncher.path))
        #expect(!FileManager.default.fileExists(atPath: box.launcherDir.appendingPathComponent("Claude – Main.app").path))
        let plist = try #require(NSDictionary(contentsOf: box.secondLauncher.appendingPathComponent("Contents/Info.plist")))
        #expect(plist["EnginePath"] as? String == box.engine.path)
        #expect(plist["ClaudeAccountId"] as? String == "second")
        #expect(first.out.contains("Undo with: claude-accounts undo "))

        let before = box.tree()
        let second = box.run(.importLegacy(copies: box.copies.path, dryRun: false))
        #expect(second.status == 0)
        #expect(second.out.contains("already imported"))
        #expect(box.tree() == before)
    }

    @Test func importLegacyPrefersTheStableLinkAsEngine() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        let link = box.binDir.appendingPathComponent("claude-accounts")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.engine)
        let result = box.run(.importLegacy(copies: box.copies.path, dryRun: false))
        #expect(result.status == 0, "\(result.out)\n\(result.err)")
        #expect(try loadConfig(at: box.config).enginePath == link.path)
        let plist = try #require(NSDictionary(contentsOf: box.secondLauncher.appendingPathComponent("Contents/Info.plist")))
        #expect(plist["EnginePath"] as? String == link.path)
    }

    @Test func importLegacyDryRunWritesNothing() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let before = box.tree()
        let result = box.run(.importLegacy(copies: box.copies.path, dryRun: true))
        #expect(result.status == 0, "\(result.out)\n\(result.err)")
        #expect(result.out.contains("would create \(box.config.path)"))
        #expect(result.out.contains("would build \(box.secondLauncher.path)"))
        #expect(result.out.contains("dry run: nothing written"))
        #expect(box.tree() == before)
    }

    @Test func importLegacyReplacesAnOldLauncherThroughTheRemover() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let old = box.secondLauncher.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old.appendingPathComponent("launch"))
        let dry = box.run(.importLegacy(copies: box.copies.path, dryRun: true))
        #expect(dry.out.contains("would rebuild \(box.secondLauncher.path)"))
        let result = box.run(.importLegacy(copies: box.copies.path, dryRun: false))
        #expect(result.status == 0, "\(result.out)\n\(result.err)")
        // The old bundle went through the remover (the fake trash), it was never deleted.
        let trashed = try FileManager.default.contentsOfDirectory(atPath: box.trash.path)
        #expect(trashed.count == 1)
        let plist = try #require(NSDictionary(contentsOf: box.secondLauncher.appendingPathComponent("Contents/Info.plist")))
        #expect(plist["ClaudeAccountId"] as? String == "second")
    }

    @Test func importLegacyRefusesWhileACopyRuns() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let before = box.tree()
        let running = box.run(.importLegacy(copies: box.copies.path, dryRun: false), lister: secondRunningLister(box))
        #expect(running.status == 2)
        #expect(running.err.contains("Second is running"))
        #expect(box.tree() == before)

        // A listing that cannot be read fails closed.
        let broken = box.run(.importLegacy(copies: box.copies.path, dryRun: false), lister: BrokenLister())
        #expect(broken.status == 2)
        #expect(box.tree() == before)
    }

    /// Final review I3: a config.json written without an engine path (the app's old first run) is finished.
    @Test func importLegacyFinishesAConfigThatHasNoEnginePath() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try saveConfig(try importLegacyCopies(from: box.copies, home: box.home), to: box.config)
        let configBefore = try Data(contentsOf: box.config)

        let before = box.tree()
        let dry = box.run(.importLegacy(copies: box.copies.path, dryRun: true))
        #expect(dry.status == 0, "\(dry.out)\n\(dry.err)")
        #expect(dry.out.contains("would finish the import"))
        #expect(dry.out.contains("would build \(box.secondLauncher.path)"))
        #expect(box.tree() == before)

        let running = box.run(.importLegacy(copies: box.copies.path, dryRun: false), lister: secondRunningLister(box))
        #expect(running.status == 2)
        #expect(box.tree() == before)

        let result = box.run(.importLegacy(copies: box.copies.path, dryRun: false))
        #expect(result.status == 0, "\(result.out)\n\(result.err)")
        let config = try loadConfig(at: box.config)
        #expect(config.enginePath == box.engine.path)
        #expect(config.accounts.map(\.id) == ["main", "second"])
        #expect(FileManager.default.fileExists(atPath: box.secondLauncher.path))
        // The config it rewrote was backed up first, so the undo puts it back.
        let stamp = try #require(result.out.components(separatedBy: "Undo with: claude-accounts undo ").last?
            .split(separator: "\n").first.map(String.init))
        let manifest = try JSONDecoder().decode(
            BackupManifest.self, from: Data(contentsOf: box.backups.appendingPathComponent("\(stamp)/manifest.json"))
        )
        #expect(manifest.refreshed.map(\.path) == [box.config.path])

        let after = box.tree()
        let again = box.run(.importLegacy(copies: box.copies.path, dryRun: false))
        #expect(again.out.contains("already imported"))
        #expect(box.tree() == after)

        let undone = box.run(.undo(stamp: stamp))
        #expect(undone.status == 0, "\(undone.out)\n\(undone.err)")
        #expect(try Data(contentsOf: box.config) == configBefore)
    }

    @Test func importLegacyNeedsTheCopiesFile() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let result = box.run(.importLegacy(copies: box.root.appendingPathComponent("none.json").path, dryRun: false))
        #expect(result.status == 1)
        #expect(!FileManager.default.fileExists(atPath: box.config.path))
    }

    @Test func importLegacyDefaultsToTheOldScriptsFolder() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let defaultCopies = box.home.appendingPathComponent("Personal/Projects/ClaudeAccounts/copies.json")
        try FileManager.default.createDirectory(at: defaultCopies.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: box.copies, to: defaultCopies)
        let result = box.run(.importLegacy(copies: nil, dryRun: true))
        #expect(result.status == 0, "\(result.out)\n\(result.err)")
        #expect(result.out.contains(defaultCopies.path))
    }
}

// MARK: - install-shim

@Suite struct InstallShimTests {
    @Test func shimForwardsArguments() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        // A stub engine inside an app bundle in a folder whose name has a space and a single quote, recording each
        // argument. (Only a bundle helper or the stable link is accepted as the engine.)
        let dir = box.root.appendingPathComponent("eng ine's dir/Odd \"App\".app/Contents/Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let record = box.root.appendingPathComponent("args.bin")
        let stub = dir.appendingPathComponent("claude-accounts")
        try Data("#!/bin/sh\nprintf '%s\\0' \"$@\" > '\(record.path)'\n".utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        var context = box.context()
        context.ownExecutable = stub
        let collected = Collected()
        let status = runCommand(.installShim(binDir: box.binDir.path, force: false, dryRun: false), context: context, output: collected.output)
        #expect(status == 0, "\(collected.outText)\n\(collected.errText)")

        let shim = box.binDir.appendingPathComponent("claude-sync")
        let text = try String(contentsOf: shim, encoding: .utf8)
        #expect(text.hasPrefix("#!/bin/sh\n"))
        #expect(FileManager.default.isExecutableFile(atPath: shim.path))

        let arguments = ["--dry-run", "two words", "it's", "say \"hi\"", "", "$HOME", "a\\b", "*"]
        let process = Process()
        process.executableURL = shim
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin"]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let data = try Data(contentsOf: record)
        var received = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        #expect(received.last == "")
        received.removeLast()
        #expect(received == ["sync"] + arguments)
    }

    @Test func shimTextQuotesTheEngine() throws {
        #expect(try shimScript(engine: "/a/it's here/claude-accounts").contains("exec '/a/it'\\''s here/claude-accounts' sync \"$@\""))
        #expect(throws: CutoverError.self) { try shimScript(engine: "relative/claude-accounts") }
        #expect(throws: CutoverError.self) { try shimScript(engine: "/a/b\nc") }
    }

    @Test func installShimRefusesADifferentFileWithoutForceAndBacksUpWithForce() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let fm = FileManager.default
        try fm.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        // The old command: a link to the old script, which must never be touched.
        let oldScript = box.root.appendingPathComponent("legacy/claude-sync")
        try Data("#!/usr/bin/env python3\nprint('old')\n".utf8).write(to: oldScript)
        let shim = box.binDir.appendingPathComponent("claude-sync")
        try fm.createSymbolicLink(at: shim, withDestinationURL: oldScript)

        let before = box.tree()
        let refused = box.run(.installShim(binDir: box.binDir.path, force: false, dryRun: false))
        #expect(refused.status == 2)
        #expect(refused.err.contains("--force"))
        #expect(box.tree() == before)

        let dry = box.run(.installShim(binDir: box.binDir.path, force: true, dryRun: true))
        #expect(dry.status == 0)
        #expect(dry.out.contains("would replace"))
        #expect(box.tree() == before)

        let forced = box.run(.installShim(binDir: box.binDir.path, force: true, dryRun: false))
        #expect(forced.status == 0, "\(forced.out)\n\(forced.err)")
        #expect(!box.isLink(shim))
        #expect(try String(contentsOf: shim, encoding: .utf8) == shimScript(engine: box.engine.path))
        // The old script itself is untouched.
        #expect(try String(contentsOf: oldScript, encoding: .utf8) == "#!/usr/bin/env python3\nprint('old')\n")
        // The old link was copied into <support>/legacy/ first.
        let legacy = box.support.appendingPathComponent("legacy", isDirectory: true)
        let saved = try fm.contentsOfDirectory(atPath: legacy.path)
        #expect(saved.count == 1)
        #expect(try fm.destinationOfSymbolicLink(atPath: legacy.appendingPathComponent(saved[0]).path) == oldScript.path)
        #expect(forced.out.contains("Undo with: claude-accounts undo "))

        // Running it again changes nothing.
        let after = box.tree()
        let again = box.run(.installShim(binDir: box.binDir.path, force: false, dryRun: false))
        #expect(again.status == 0)
        #expect(again.out.contains("already installed"))
        #expect(box.tree() == after)
    }

    @Test func installShimDryRunWritesNothing() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let before = box.tree()
        let result = box.run(.installShim(binDir: box.binDir.path, force: false, dryRun: true))
        #expect(result.status == 0)
        #expect(result.out.contains("would create \(box.binDir.appendingPathComponent("claude-sync").path)"))
        #expect(box.tree() == before)
    }

    @Test func installShimUsesTheStableLinkWhenPresent() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        let link = box.binDir.appendingPathComponent("claude-accounts")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.engine)
        let result = box.run(.installShim(binDir: nil, force: false, dryRun: false))
        #expect(result.status == 0, "\(result.out)\n\(result.err)")
        let text = try String(contentsOf: box.binDir.appendingPathComponent("claude-sync"), encoding: .utf8)
        #expect(text.contains("exec \(link.path.contains(" ") ? "'" : "")"))
        #expect(text.contains(link.path))
    }
}

// MARK: - install-cli

@Suite struct InstallCLITests {
    private func link(_ box: CutoverBox) -> URL { box.binDir.appendingPathComponent("claude-accounts") }

    @Test func installCLICreatesTheLinkAndIsIdempotent() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let result = box.run(.installCLI(binDir: box.binDir.path, force: false, dryRun: false))
        #expect(result.status == 0, "\(result.out)\n\(result.err)")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link(box).path) == box.engine.path)

        let before = box.tree()
        let again = box.run(.installCLI(binDir: box.binDir.path, force: false, dryRun: false))
        #expect(again.status == 0)
        #expect(again.out.contains("already installed"))
        #expect(box.tree() == before)
    }

    @Test func installCLIRefusesARegularFileUnlessForced() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho mine\n".utf8).write(to: link(box))
        let before = box.tree()
        let refused = box.run(.installCLI(binDir: box.binDir.path, force: false, dryRun: false))
        #expect(refused.status == 2)
        #expect(refused.err.contains("--force"))
        #expect(box.tree() == before)

        let forced = box.run(.installCLI(binDir: box.binDir.path, force: true, dryRun: false))
        #expect(forced.status == 0, "\(forced.out)\n\(forced.err)")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link(box).path) == box.engine.path)
        // The replaced file was backed up into a backup session first.
        let stamp = try #require(try FileManager.default.contentsOfDirectory(atPath: box.backups.path).first)
        let files = box.backups.appendingPathComponent(stamp).appendingPathComponent("files")
        let saved = try FileManager.default.contentsOfDirectory(atPath: files.path)
        #expect(saved == ["claude-accounts"])
        #expect(try String(contentsOf: files.appendingPathComponent("claude-accounts"), encoding: .utf8) == "#!/bin/sh\necho mine\n")
    }

    @Test func installCLIRefusesAnUnrelatedLinkUnlessForced() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link(box).path, withDestinationPath: "/usr/bin/true")
        let before = box.tree()
        let refused = box.run(.installCLI(binDir: box.binDir.path, force: false, dryRun: false))
        #expect(refused.status == 2)
        #expect(box.tree() == before)
        let forced = box.run(.installCLI(binDir: box.binDir.path, force: true, dryRun: false))
        #expect(forced.status == 0)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link(box).path) == box.engine.path)
    }

    @Test func installCLIUpdatesALinkToAnOlderHelperWithoutForce() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        // The app moved: the link points at the helper of a bundle that is gone.
        try FileManager.default.createSymbolicLink(
            atPath: link(box).path, withDestinationPath: "/Old/Place/Claude Accounts.app/Contents/Helpers/claude-accounts"
        )
        let result = box.run(.installCLI(binDir: box.binDir.path, force: false, dryRun: false))
        #expect(result.status == 0, "\(result.out)\n\(result.err)")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link(box).path) == box.engine.path)
    }

    @Test func installCLIDryRunWritesNothing() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let before = box.tree()
        let result = box.run(.installCLI(binDir: box.binDir.path, force: false, dryRun: true))
        #expect(result.status == 0)
        #expect(result.out.contains("would create \(link(box).path) -> \(box.engine.path)"))
        #expect(box.tree() == before)
    }

    @Test func installCLINeverReplacesAFolder() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: link(box), withIntermediateDirectories: true)
        let result = box.run(.installCLI(binDir: box.binDir.path, force: true, dryRun: false))
        #expect(result.status == 2)
    }
}

// MARK: - doctor

@Suite struct DoctorTests {
    private let handWritten = "alias claude2='claude-add-account 2 --quiet; CLAUDE_CONFIG_DIR=$HOME/.claude-account2 claude'"

    private func writeConfig(_ box: CutoverBox, secondCLI: String?) throws {
        let main = AccountCopy(id: "main", label: "Main", badge: "M", isDefault: true, dataDir: box.home.appendingPathComponent("Main").path)
        let second = AccountCopy(
            id: "second", label: "Second", badge: "2", isDefault: false,
            dataDir: box.home.appendingPathComponent("Second").path, cliConfigDir: secondCLI
        )
        try saveConfig(AppConfig(accounts: [main, second]), to: box.config)
    }

    @Test func doctorFindsAHandWrittenAliasTheManagedBlockShadows() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try writeConfig(box, secondCLI: box.home.appendingPathComponent(".claude-account2").path)
        let block = try previewAliasBlock(
            accounts: try loadConfig(at: box.config).accounts, enginePath: "/x/claude-accounts", home: box.home
        )
        let text = "export PATH=$HOME/bin:$PATH\n\(handWritten)\n\n\(block)"
        try Data(text.utf8).write(to: box.zshrc)
        let before = box.tree()
        let result = box.run(.doctor)
        #expect(result.status == 0, "\(result.err)")
        #expect(result.out.contains("line 2: \(handWritten)"))
        #expect(result.out.contains("delete this line by hand"))
        #expect(result.out.contains("later definition wins"))
        #expect(box.tree() == before)
    }

    @Test func doctorFlagsAConflictTheBlockWouldCreate() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        // No block in the file yet, but the config gives Second the claude2 alias.
        try writeConfig(box, secondCLI: "~/.claude-account2")
        try Data("\(handWritten)\n".utf8).write(to: box.zshrc)
        let result = box.run(.doctor)
        #expect(result.out.contains("line 1: \(handWritten)"))
        // Deleting the line before the block is in the file would leave claude2 undefined.
        #expect(result.out.contains("keep this line for now"))
        #expect(result.out.contains("Once the block has been applied"))
        #expect(result.out.contains("`type claude2`"))
        #expect(!result.out.contains("delete this line by hand:"))
    }

    @Test func doctorReportsAnUnmanagedHandWrittenAlias() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try writeConfig(box, secondCLI: nil)
        try Data("\(handWritten)\n".utf8).write(to: box.zshrc)
        let result = box.run(.doctor)
        #expect(result.status == 0)
        #expect(result.out.contains("line 1: \(handWritten)"))
        #expect(result.out.contains("not managed"))
        #expect(!result.out.contains("delete this line by hand:"))
    }

    @Test func handWrittenAliasScan() {
        let text = """
            alias claude3='x'
            # >>> claude-accounts >>>
            alias claude3='y'
            # <<< claude-accounts <<<
              alias claude-work="z"
            alias ll='ls -l'
            alias claude='nope'
            """
        let found = findHandWrittenClaudeAliases(in: text)
        #expect(found.map(\.name) == ["claude3", "claude-work"])
        #expect(found.map(\.line) == [1, 5])
        #expect(managedBlockRange(in: text) == 2...4)
    }
}

// MARK: - Bundle script

@Suite struct BundleScriptTests {
    @Test func bundleScriptCheckOnlyValidatesThePlan() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = repo.appendingPathComponent("scripts/bundle.sh")
        try #require(FileManager.default.isExecutableFile(atPath: script.path))
        let process = Process()
        process.executableURL = script
        process.arguments = ["--check-only"]
        process.currentDirectoryURL = repo
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        #expect(process.terminationStatus == 0, "\(output)")
        #expect(output.contains("Claudock.app/Contents/Helpers/claude-accounts"))
        #expect(output.contains("Claudock.app/Contents/Resources/ClaudeLauncher"))
        #expect(output.contains("com.zawalid.claude-accounts"))
        #expect(output.contains("check only: nothing built"))
    }
}

// MARK: - Undo of the cutover steps

@Suite struct CutoverUndoTests {
    private func stamp(of output: String) throws -> String {
        let marker = "Undo with: claude-accounts undo "
        let range = try #require(output.range(of: marker))
        return String(output[range.upperBound...].prefix { !$0.isWhitespace })
    }

    @Test func undoPutsTheOldClaudeSyncLinkBack() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let fm = FileManager.default
        #expect(box.run(.importLegacy(copies: box.copies.path, dryRun: false)).status == 0)
        try fm.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        let oldScript = box.root.appendingPathComponent("legacy/claude-sync")
        try Data("old\n".utf8).write(to: oldScript)
        let shim = box.binDir.appendingPathComponent("claude-sync")
        try fm.createSymbolicLink(at: shim, withDestinationURL: oldScript)

        let forced = box.run(.installShim(binDir: box.binDir.path, force: true, dryRun: false))
        #expect(forced.status == 0, "\(forced.out)\n\(forced.err)")
        #expect(!box.isLink(shim))

        let undone = box.run(.undo(stamp: try stamp(of: forced.out)))
        #expect(undone.status == 0, "\(undone.out)\n\(undone.err)")
        #expect(try fm.destinationOfSymbolicLink(atPath: shim.path) == oldScript.path)
        #expect(try String(contentsOf: oldScript, encoding: .utf8) == "old\n")
    }

    @Test func undoPutsADanglingCLILinkBack() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let fm = FileManager.default
        #expect(box.run(.importLegacy(copies: box.copies.path, dryRun: false)).status == 0)
        try fm.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        let link = box.binDir.appendingPathComponent("claude-accounts")
        let old = "/Old/Place/Claude Accounts.app/Contents/Helpers/claude-accounts"
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: old)

        let result = box.run(.installCLI(binDir: box.binDir.path, force: false, dryRun: false))
        #expect(result.status == 0, "\(result.out)\n\(result.err)")
        let undone = box.run(.undo(stamp: try stamp(of: result.out)))
        #expect(undone.status == 0, "\(undone.out)\n\(undone.err)")
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == old)
    }

    @Test func undoOfImportLegacyMovesTheNewFilesAway() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let imported = box.run(.importLegacy(copies: box.copies.path, dryRun: false))
        #expect(imported.status == 0)
        let undone = box.run(.undo(stamp: try stamp(of: imported.out)))
        #expect(undone.status == 0, "\(undone.out)\n\(undone.err)")
        #expect(!FileManager.default.fileExists(atPath: box.config.path))
        #expect(!FileManager.default.fileExists(atPath: box.secondLauncher.path))
        // Both went through the remover (the fake trash), nothing was deleted.
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).count == 2)
    }
}

// MARK: - Fix round 1

@Suite struct CutoverFixRoundTests {
    private func stamp(of output: String) throws -> String {
        let marker = "Undo with: claude-accounts undo "
        let range = try #require(output.range(of: marker))
        return String(output[range.upperBound...].prefix { !$0.isWhitespace })
    }

    /// The documented reverse order: shim, then import-legacy, then install-cli; the last one runs with no config.
    @Test func fullReverseUndoOrderWorks() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let fm = FileManager.default
        // The machine before the cutover: the old claude-sync link in ~/.local/bin.
        try fm.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        let oldScript = box.root.appendingPathComponent("legacy/claude-sync")
        try Data("old\n".utf8).write(to: oldScript)
        let shim = box.binDir.appendingPathComponent("claude-sync")
        try fm.createSymbolicLink(at: shim, withDestinationURL: oldScript)
        let before = filesAndLinks(box)

        let cli = box.run(.installCLI(binDir: nil, force: false, dryRun: false))
        #expect(cli.status == 0, "\(cli.out)\n\(cli.err)")
        let imported = box.run(.importLegacy(copies: box.copies.path, dryRun: false))
        #expect(imported.status == 0, "\(imported.out)\n\(imported.err)")
        let shimmed = box.run(.installShim(binDir: nil, force: true, dryRun: false))
        #expect(shimmed.status == 0, "\(shimmed.out)\n\(shimmed.err)")
        #expect(filesAndLinks(box) != before)

        for output in [shimmed.out, imported.out, cli.out] {
            let undone = box.run(.undo(stamp: try stamp(of: output)))
            #expect(undone.status == 0, "\(undone.out)\n\(undone.err)")
        }
        // Every file and link is back as it was; what the cutover left is only its own record (the backups, the
        // legacy copy) and what undo moved to the (fake) trash.
        #expect(filesAndLinks(box) == before)
    }

    /// Files and links under the box, without the backups, the legacy copies and the trash.
    private func filesAndLinks(_ box: CutoverBox) -> [String] {
        box.tree().filter { line in
            guard !line.hasPrefix("D ") else { return false }
            let path = line.dropFirst(2)
            return !path.hasPrefix("trash") && !path.hasPrefix("support/backups") && !path.hasPrefix("support/legacy")
        }
    }

    @Test func undoOfInstallCLIAndInstallShimWorksWithoutAnyConfig() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let fm = FileManager.default
        try fm.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        let oldScript = box.root.appendingPathComponent("legacy/claude-sync")
        try Data("old\n".utf8).write(to: oldScript)
        let shim = box.binDir.appendingPathComponent("claude-sync")
        try fm.createSymbolicLink(at: shim, withDestinationURL: oldScript)

        let cli = box.run(.installCLI(binDir: nil, force: false, dryRun: false))
        let shimmed = box.run(.installShim(binDir: nil, force: true, dryRun: false))
        #expect(cli.status == 0 && shimmed.status == 0)
        #expect(!fm.fileExists(atPath: box.config.path))

        let undoShim = box.run(.undo(stamp: try stamp(of: shimmed.out)))
        #expect(undoShim.status == 0, "\(undoShim.out)\n\(undoShim.err)")
        #expect(try fm.destinationOfSymbolicLink(atPath: shim.path) == oldScript.path)
        let undoCLI = box.run(.undo(stamp: try stamp(of: cli.out)))
        #expect(undoCLI.status == 0, "\(undoCLI.out)\n\(undoCLI.err)")
        #expect(pathItem(box.binDir.appendingPathComponent("claude-accounts")) == .none)
    }

    /// Without a config the running-copy refusal still holds, derived from the machine, and fails closed.
    @Test func undoWithoutConfigStillRefusesRunningCopies() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let secondData = box.home.appendingPathComponent("Library/Application Support/Claude-Second")
        let added = secondData.appendingPathComponent("local_new.json")
        try Data("{}".utf8).write(to: added)
        let session = try BackupSession(root: box.backups, label: "test")
        session.recordAdded(added)
        try session.finish()

        let running = box.run(.undo(stamp: session.stamp), lister: secondRunningLister(box))
        #expect(running.status == 1)
        #expect(running.err.contains("running"))
        let broken = box.run(.undo(stamp: session.stamp), lister: BrokenLister())
        #expect(broken.status == 1)
        #expect(FileManager.default.fileExists(atPath: added.path))

        let idle = box.run(.undo(stamp: session.stamp))
        #expect(idle.status == 0, "\(idle.out)\n\(idle.err)")
        #expect(!FileManager.default.fileExists(atPath: added.path))
    }

    @Test func undoWithoutConfigUsesTheOldCopiesFile() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let legacy = defaultLegacyCopiesURL(home: box.home)
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: box.copies, to: legacy)
        let accounts = try accountsForUndo(box.context())
        #expect(accounts.map(\.id) == ["main", "second"])
    }

    /// A tool outside any app bundle, with no stable link: nothing stable to write, so both commands refuse.
    @Test func cutoverRefusesABuildFolderEngine() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let buildTool = box.root.appendingPathComponent(".build/release/claude-accounts")
        try FileManager.default.createDirectory(at: buildTool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: box.engine, to: buildTool)
        var context = box.context()
        context.ownExecutable = buildTool
        let before = box.tree()
        for command in [
            Command.importLegacy(copies: box.copies.path, dryRun: true),
            .importLegacy(copies: box.copies.path, dryRun: false),
            .installShim(binDir: nil, force: false, dryRun: true),
            .installShim(binDir: nil, force: false, dryRun: false),
        ] {
            let collected = Collected()
            #expect(runCommand(command, context: context, output: collected.output) == 2)
            #expect(collected.errText.contains("refused: no stable claude-accounts"))
            #expect(collected.errText.contains("Nothing was written"))
        }
        #expect(box.tree() == before)
    }

    @Test func installCLIReplacesOnlyABundleHelperLinkWithoutForce() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.binDir, withIntermediateDirectories: true)
        let link = box.binDir.appendingPathComponent("claude-accounts")
        // Named claude-accounts but not a bundle helper (for example another install): needs --force.
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/opt/tools/claude-accounts")
        let before = box.tree()
        let refused = box.run(.installCLI(binDir: nil, force: false, dryRun: false))
        #expect(refused.status == 2)
        #expect(refused.err.contains("--force"))
        #expect(box.tree() == before)
        let forced = box.run(.installCLI(binDir: nil, force: true, dryRun: false))
        #expect(forced.status == 0)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == box.engine.path)
    }

    /// copies.json present (the owner's machine): a running copy it does not list is still guarded.
    @Test func undoWithCopiesFileStillGuardsUnlistedRunningCopies() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let legacy = defaultLegacyCopiesURL(home: box.home)
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: box.copies, to: legacy)
        let work = box.home.appendingPathComponent("Library/Application Support/Claude-Work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let added = work.appendingPathComponent("local_new.json")
        try Data("{}".utf8).write(to: added)
        let session = try BackupSession(root: box.backups, label: "test")
        session.recordAdded(added)
        try session.finish()

        let workRunning = FixedLister(output: [
            "1 /usr/sbin/cfprefsd",
            "77 /Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(work.path)",
        ])
        let refused = box.run(.undo(stamp: session.stamp), lister: workRunning)
        #expect(refused.status == 1)
        #expect(refused.err.contains("running"))
        #expect(FileManager.default.fileExists(atPath: added.path))

        let idle = box.run(.undo(stamp: session.stamp))
        #expect(idle.status == 0, "\(idle.out)\n\(idle.err)")
        #expect(!FileManager.default.fileExists(atPath: added.path))
    }

    /// copies.json present and an unreadable process list: anything under Application Support is refused, a path
    /// outside it (the shim) stays undoable.
    @Test func undoWithCopiesFileAndBrokenListerFailsClosedUnderApplicationSupport() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        let legacy = defaultLegacyCopiesURL(home: box.home)
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: box.copies, to: legacy)
        let other = box.home.appendingPathComponent("Library/Application Support/Claude-Work/local_new.json")
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: other)
        let session = try BackupSession(root: box.backups, label: "test")
        session.recordAdded(other)
        try session.finish()

        let refused = box.run(.undo(stamp: session.stamp), lister: BrokenLister())
        #expect(refused.status == 1)
        #expect(FileManager.default.fileExists(atPath: other.path))

        let shimmed = box.run(.installShim(binDir: nil, force: false, dryRun: false))
        #expect(shimmed.status == 0, "\(shimmed.out)\n\(shimmed.err)")
        let undone = box.run(.undo(stamp: try stamp(of: shimmed.out)), lister: BrokenLister())
        #expect(undone.status == 0, "\(undone.out)\n\(undone.err)")
        #expect(pathItem(box.binDir.appendingPathComponent("claude-sync")) == .none)
    }
}

/// Final review I6: `rebuild-launcher <id>` repairs an incomplete launcher.
@Suite struct RebuildLauncherTests {
    private func imported(_ box: CutoverBox) throws {
        let result = box.run(.importLegacy(copies: box.copies.path, dryRun: false))
        try #require(result.status == 0, "\(result.out)\n\(result.err)")
    }

    @Test func parses() throws {
        #expect(try parseArguments(["rebuild-launcher", "second"]) == .rebuildLauncher(id: "second", dryRun: false))
        #expect(try parseArguments(["rebuild-launcher", "--dry-run", "second"]) == .rebuildLauncher(id: "second", dryRun: true))
        #expect(throws: UsageError.self) { try parseArguments(["rebuild-launcher"]) }
        #expect(throws: UsageError.self) { try parseArguments(["rebuild-launcher", "a", "b"]) }
    }

    @Test func rebuildsAnIncompleteLauncherThroughTheRemover() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try imported(box)
        try FileManager.default.removeItem(at: box.secondLauncher.appendingPathComponent("Contents/MacOS/launch"))
        #expect(launcherNeedsRepair(box.secondLauncher))

        let before = box.tree()
        let dry = box.run(.rebuildLauncher(id: "second", dryRun: true))
        #expect(dry.status == 0, "\(dry.out)\n\(dry.err)")
        #expect(dry.out.contains("would rebuild \(box.secondLauncher.path)"))
        #expect(box.tree() == before)

        let real = box.run(.rebuildLauncher(id: "second", dryRun: false))
        #expect(real.status == 0, "\(real.out)\n\(real.err)")
        #expect(!launcherNeedsRepair(box.secondLauncher))
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.trash.path).count == 1)
    }

    @Test func buildsAMissingLauncher() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try imported(box)
        try FileManager.default.moveItem(at: box.secondLauncher, to: box.trash.appendingPathComponent("gone.app"))
        let real = box.run(.rebuildLauncher(id: "Second", dryRun: false))
        #expect(real.status == 0, "\(real.out)\n\(real.err)")
        #expect(!launcherNeedsRepair(box.secondLauncher))
    }

    @Test func refusesTheDefaultCopyARunningCopyAndAnUnreadableList() throws {
        let box = try CutoverBox()
        defer { box.cleanup() }
        try imported(box)
        try FileManager.default.removeItem(at: box.secondLauncher.appendingPathComponent("Contents/MacOS/launch"))
        let before = box.tree()
        #expect(box.run(.rebuildLauncher(id: "main", dryRun: false)).status == 1)
        let running = box.run(.rebuildLauncher(id: "second", dryRun: false), lister: secondRunningLister(box))
        #expect(running.status == 2)
        #expect(running.err.contains("Second is running"))
        #expect(box.run(.rebuildLauncher(id: "second", dryRun: false), lister: BrokenLister()).status == 2)
        #expect(box.tree() == before)
    }
}
