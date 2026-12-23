import AppKit
import Foundation
import Testing
@testable import ClaudeAccountsCore

private final class BundleMarker {}

/// A temp sandbox holding a fake Claude.app, an engine file, a template binary, an output folder and a
/// fake trash. Nothing of the real machine is read or written.
private struct LauncherBox {
    let root: URL
    let claudeApp: URL
    let engine: URL
    let template: URL
    let out: URL
    let trash: URL

    init() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("launcher-tests-\(UUID().uuidString)", isDirectory: true)
        claudeApp = root.appendingPathComponent("Claude.app", isDirectory: true)
        engine = root.appendingPathComponent("claude-accounts")
        template = root.appendingPathComponent("template-launch")
        out = root.appendingPathComponent("Applications", isDirectory: true)
        trash = root.appendingPathComponent("trash", isDirectory: true)
        for dir in [claudeApp.appendingPathComponent("Contents/Resources", isDirectory: true), trash] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: engine)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        // A copy of a small system binary stands in for the real launcher template.
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: template)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: template.path)
        try writeFakeClaudeApp()
    }

    /// A minimal app folder whose icon is a solid orange square.
    private func writeFakeClaudeApp() throws {
        let plist: [String: Any] = [
            "CFBundleName": "Claude",
            "CFBundleIdentifier": "test.fake.claude",
            "CFBundlePackageType": "APPL",
            "CFBundleIconFile": "fake.icns",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: claudeApp.appendingPathComponent("Contents/Info.plist"))

        let iconset = root.appendingPathComponent("fake.iconset", isDirectory: true)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        for (name, px) in [("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32),
                           ("icon_32x32@2x.png", 64), ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
                           ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512), ("icon_512x512.png", 512),
                           ("icon_512x512@2x.png", 1024)] {
            try solidPNG(px: px, red: 1.0, green: 0.5, blue: 0.0).write(to: iconset.appendingPathComponent(name))
        }
        let icns = claudeApp.appendingPathComponent("Contents/Resources/fake.icns")
        try run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", icns.path])
    }

    var copy: AccountCopy {
        AccountCopy(id: "second", label: "Second", badge: "2", isDefault: false, dataDir: root.appendingPathComponent("Claude-Second").path)
    }

    func build(
        _ copy: AccountCopy? = nil,
        remover: (URL) throws -> Void = { _ in },
        onWarning: (String) -> Void = { _ in }
    ) throws -> URL {
        try buildLauncher(
            for: copy ?? self.copy, templateBinary: template, engine: engine, claudeApp: claudeApp,
            into: out, remover: remover, onWarning: onWarning
        )
    }

    /// Moves to the fake trash, like `trashItem` does on the real one.
    func trashRemover(_ url: URL) throws {
        try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func solidPNG(px: Int, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
    let rep = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    for x in 0..<px {
        for y in 0..<px {
            rep.setColor(NSColor(deviceRed: red, green: green, blue: blue, alpha: 1), atX: x, y: y)
        }
    }
    return try #require(rep.representation(using: .png, properties: [:]))
}

@discardableResult
private func run(_ tool: String, _ args: [String]) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

private func infoPlist(of app: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
}

private func bitmap(_ png: URL) throws -> NSBitmapImageRep {
    try #require(NSBitmapImageRep(data: Data(contentsOf: png)))
}

private func pixel(_ rep: NSBitmapImageRep, x: Int, y: Int) throws -> NSColor {
    try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
}

private func differ(_ a: NSColor, _ b: NSColor) -> Bool {
    abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) > 0.1
}

/// Unpacks a built bundle's icon into an iconset folder and returns it.
private func unpackIcon(of app: URL, in box: LauncherBox) throws -> URL {
    let iconset = box.root.appendingPathComponent("unpacked-\(UUID().uuidString).iconset", isDirectory: true)
    let result = try run("/usr/bin/iconutil", ["-c", "iconset", app.appendingPathComponent("Contents/Resources/AppIcon.icns").path, "-o", iconset.path])
    try #require(result.status == 0, "iconutil failed: \(result.output)")
    return iconset
}

@Suite struct LauncherBuilderTests {
    @Test func bundleHasExpectedInfoPlistKeys() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let app = try box.build()

        #expect(app.lastPathComponent == "Claude – Second.app")
        #expect(app.lastPathComponent.contains("–"))
        let plist = try infoPlist(of: app)
        #expect(plist["CFBundleName"] as? String == "Claude – Second")
        #expect(plist["CFBundleDisplayName"] as? String == "Claude – Second")
        #expect(plist["CFBundleIdentifier"] as? String == "com.claudeaccounts.launcher.second")
        #expect(plist["CFBundleExecutable"] as? String == "launch")
        #expect(plist["CFBundlePackageType"] as? String == "APPL")
        #expect(plist["CFBundleIconFile"] as? String == "AppIcon")
        #expect(plist["LSUIElement"] as? Bool == true)
        #expect(plist["LSMinimumSystemVersion"] as? String != nil)
        #expect(plist["ClaudeAccountId"] as? String == "second")
        #expect(plist["ClaudeDataDir"] as? String == box.copy.dataDir)
        #expect(plist["EnginePath"] as? String == box.engine.path)
        #expect(plist["ClaudeAppPath"] as? String == box.claudeApp.path)
        #expect(plist["SyncScript"] == nil)
        #expect(plist["SyncTarget"] == nil)

        let executable = app.appendingPathComponent("Contents/MacOS/launch")
        #expect(FileManager.default.isExecutableFile(atPath: executable.path))
    }

    @Test func dataDirIsStoredAbsolute() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        var copy = box.copy
        copy.dataDir = "~/Library/Application Support/Claude-Second"
        let app = try box.build(copy)
        let stored = try #require(try infoPlist(of: app)["ClaudeDataDir"] as? String)
        #expect(stored == Paths.expandTilde(copy.dataDir))
        #expect(!stored.hasPrefix("~"))
        #expect(stored.hasPrefix("/"))
    }

    @Test func iconIsBadgedPNGSet() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let app = try box.build()

        let icns = app.appendingPathComponent("Contents/Resources/AppIcon.icns")
        #expect(FileManager.default.fileExists(atPath: icns.path))

        let iconset = try unpackIcon(of: app, in: box)
        let expected: [(String, Int)] = [
            ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256), ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512), ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
        ]
        for (name, px) in expected {
            let rep = try bitmap(iconset.appendingPathComponent(name))
            #expect(rep.pixelsWide == px && rep.pixelsHigh == px, "\(name) is \(rep.pixelsWide)x\(rep.pixelsHigh)")
        }

        // The badge sits at the lower right: that corner differs from the unbadged icon, the upper left does not.
        let badged = try bitmap(iconset.appendingPathComponent("icon_512x512@2x.png"))
        let basePNG = try #require(renderBadgeIcon(source: box.claudeApp, badge: "", pixels: 1024, drawBadge: false))
        let base = try #require(NSBitmapImageRep(data: basePNG))
        let cx = 1024 - Int(1024 * 0.04) - Int(1024 * 0.20)
        let cy = 1024 - Int(1024 * 0.04) - Int(1024 * 0.20)
        #expect(differ(try pixel(badged, x: cx, y: cy + 150), try pixel(base, x: cx, y: cy + 150)))
        let a = try pixel(badged, x: 512, y: 300), b = try pixel(base, x: 512, y: 300)
        #expect(!differ(a, b))
    }

    @Test func badgeTextAppearsInPNGs() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        var one = box.copy
        one.badge = "A"
        var two = box.copy
        two.id = "other"
        two.label = "Other"
        two.badge = "W7"
        let appOne = try box.build(one)
        let appTwo = try box.build(two)

        let first = try unpackIcon(of: appOne, in: box).appendingPathComponent("icon_512x512@2x.png")
        let second = try unpackIcon(of: appTwo, in: box).appendingPathComponent("icon_512x512@2x.png")
        #expect(try Data(contentsOf: first) != Data(contentsOf: second))

        // Text pixels are white inside the blue circle: a square around the circle's centre holds many of them.
        let rep = try bitmap(first)
        var whites = 0
        for x in 718..<838 {
            for y in 718..<838 {
                let c = try pixel(rep, x: x, y: y)
                if c.redComponent > 0.9 && c.greenComponent > 0.9 && c.blueComponent > 0.9 { whites += 1 }
            }
        }
        #expect(whites > 200)
    }

    @Test func codesignVerifies() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let app = try box.build()
        let result = try run("/usr/bin/codesign", ["--verify", "--strict", app.path])
        #expect(result.status == 0, "codesign: \(result.output)")
    }

    @Test func existingBundleGoesToTrash() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let first = try box.build()
        // Mark the old bundle so it can be recognised in the trash.
        try Data("old".utf8).write(to: first.appendingPathComponent("Contents/old-marker"))

        var trashed: [URL] = []
        var warnings: [String] = []
        let second = try box.build(remover: { url in
            trashed.append(url)
            // The old bundle is handed over under a hidden aside name, with its contents intact.
            #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/old-marker").path))
            try box.trashRemover(url)
        }, onWarning: { warnings.append($0) })

        #expect(trashed.count == 1)
        #expect(trashed.first?.lastPathComponent.hasPrefix(".claude-launcher-old-") == true)
        #expect(trashed.first?.deletingLastPathComponent().standardizedFileURL == box.out.standardizedFileURL)
        #expect(warnings.isEmpty)
        #expect(second == first)
        let inTrash = try FileManager.default.contentsOfDirectory(atPath: box.trash.path)
        #expect(inTrash.count == 1)
        #expect(FileManager.default.fileExists(atPath: box.trash.appendingPathComponent(inTrash[0] + "/Contents/old-marker").path))
        #expect(!FileManager.default.fileExists(atPath: second.appendingPathComponent("Contents/old-marker").path))
        #expect(FileManager.default.fileExists(atPath: second.appendingPathComponent("Contents/Info.plist").path))
    }

    @Test func rebuildReplacesInPlaceAndLeavesNoTemp() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let first = try box.build()
        let second = try box.build(remover: box.trashRemover)
        #expect(first == second)
        let entries = try FileManager.default.contentsOfDirectory(atPath: box.out.path)
        #expect(entries == ["Claude – Second.app"])
    }

    @Test func failureLeavesOldBundleUntouched() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let first = try box.build()
        let marker = first.appendingPathComponent("Contents/old-marker")
        try Data("old".utf8).write(to: marker)

        // A claude app that is missing makes the icon step fail after the bundle is partly built.
        let missing = box.root.appendingPathComponent("NoSuch.app")
        var removed = false
        #expect(throws: LauncherError.self) {
            _ = try buildLauncher(
                for: box.copy, templateBinary: box.template, engine: box.engine, claudeApp: missing,
                into: box.out, remover: { _ in removed = true }
            )
        }
        #expect(!removed)
        #expect(FileManager.default.fileExists(atPath: marker.path))
        let entries = try FileManager.default.contentsOfDirectory(atPath: box.out.path)
        #expect(entries == ["Claude – Second.app"])

        // A missing template also fails cleanly.
        #expect(throws: LauncherError.self) {
            _ = try buildLauncher(
                for: box.copy, templateBinary: box.root.appendingPathComponent("nope"), engine: box.engine,
                claudeApp: box.claudeApp, into: box.out, remover: { _ in removed = true }
            )
        }
        #expect(!removed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.out.path) == ["Claude – Second.app"])
    }

    @Test func failedTrashingKeepsNewLauncherAndWarns() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let first = try box.build()
        try Data("old".utf8).write(to: first.appendingPathComponent("Contents/old-marker"))
        struct Refused: Error {}
        var warnings: [String] = []
        let second = try box.build(remover: { _ in throw Refused() }, onWarning: { warnings.append($0) })

        // The new launcher is in place and valid; the old one stays as a hidden aside copy named in the warning.
        #expect(second == first)
        #expect(!FileManager.default.fileExists(atPath: second.appendingPathComponent("Contents/old-marker").path))
        #expect(!launcherNeedsRepair(second))
        let entries = try FileManager.default.contentsOfDirectory(atPath: box.out.path).sorted()
        #expect(entries.count == 2)
        let aside = try #require(entries.first { $0.hasPrefix(".claude-launcher-old-") })
        #expect(FileManager.default.fileExists(atPath: box.out.appendingPathComponent(aside + "/Contents/old-marker").path))
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains(aside) == true)
    }

    @Test func defaultCopyIsRejected() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        var copy = box.copy
        copy.isDefault = true
        #expect(throws: LauncherError.defaultCopy) {
            _ = try box.build(copy)
        }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: box.out.path)) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test func labelIsSanitisedForTheBundleName() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        var copy = box.copy
        copy.label = "Work/Pro: 2\u{0007}x"
        let app = try box.build(copy)
        #expect(app.lastPathComponent == "Claude – Work-Pro- 2-x.app")
        #expect(app.deletingLastPathComponent().standardizedFileURL == box.out.standardizedFileURL)
        #expect(try infoPlist(of: app)["CFBundleName"] as? String == "Claude – Work-Pro- 2-x")
    }

    @Test func emptyLabelIsRejected() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        for label in ["", "   "] {
            var copy = box.copy
            copy.label = label
            #expect(throws: LauncherError.invalidLabel) {
                _ = try box.build(copy)
            }
        }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: box.out.path)) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test func needsRepairWhenEnginePathGone() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let app = try box.build()
        #expect(!launcherNeedsRepair(app))

        try FileManager.default.removeItem(at: box.engine)
        #expect(launcherNeedsRepair(app))
    }

    @Test func needsRepairForBrokenPlists() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        // No bundle at all.
        #expect(launcherNeedsRepair(box.root.appendingPathComponent("Nothing.app")))

        func fake(_ name: String, _ plist: [String: Any]) throws -> URL {
            let app = box.root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
            return app
        }
        let complete: [String: Any] = [
            "ClaudeDataDir": "/x", "ClaudeAccountId": "second", "EnginePath": box.engine.path, "CFBundleExecutable": "launch",
        ]
        func without(_ key: String) -> [String: Any] {
            var copy = complete
            copy[key] = nil
            return copy
        }
        let noEngineKey = try fake("a.app", without("EnginePath"))
        let noDataDir = try fake("b.app", without("ClaudeDataDir"))
        let noAccountId = try fake("e.app", without("ClaudeAccountId"))
        let noExecutableKey = try fake("f.app", without("CFBundleExecutable"))
        let noExecutableFile = try fake("g.app", complete)
        let good = try fake("c.app", complete)
        let macOS = good.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: box.template, to: macOS.appendingPathComponent("launch"))
        #expect(launcherNeedsRepair(noEngineKey))
        #expect(launcherNeedsRepair(noDataDir))
        #expect(launcherNeedsRepair(noAccountId))
        #expect(launcherNeedsRepair(noExecutableKey))
        #expect(launcherNeedsRepair(noExecutableFile))
        #expect(!launcherNeedsRepair(good))

        let garbage = box.root.appendingPathComponent("d.app", isDirectory: true)
        try FileManager.default.createDirectory(at: garbage.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try Data("not a plist".utf8).write(to: garbage.appendingPathComponent("Contents/Info.plist"))
        #expect(launcherNeedsRepair(garbage))
    }
}

@Suite struct LauncherProcessMatchTests {
    private let claude = "/Applications/Claude.app"
    private let dir = "/Users/x/Library/Application Support/Claude-Second"

    private func pids(_ lines: [String], dir: String? = nil) -> [Int32] {
        launcherRunningPIDs(psOutput: lines.joined(separator: "\n"), claudeApp: claude, dataDir: dir ?? self.dir)
    }

    @Test func findsMainProcessWithExactFolder() {
        let main = "\(claude)/Contents/MacOS/Claude --user-data-dir=\(dir)"
        #expect(pids(["  12 /sbin/launchd", " 345 \(main)", "999 /usr/bin/true"]) == [345])
        #expect(pids(["345 \(main) --some-flag --other"]) == [345])
    }

    @Test func ignoresHelpersOtherFoldersAndDefaultCopy() {
        let main = "\(claude)/Contents/MacOS/Claude"
        #expect(pids(["1 \(main)"]).isEmpty)
        #expect(pids(["2 \(main) --user-data-dir=/Users/x/Library/Application Support/Claude"]).isEmpty)
        #expect(pids(["3 \(main) --user-data-dir=\(dir) Backup"]).isEmpty)
        #expect(pids(["4 \(main) --user-data-dir=\(dir)-old"]).isEmpty)
        let helper = "\(claude)/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper --type=renderer --user-data-dir=\(dir)"
        #expect(pids(["5 \(helper)"]).isEmpty)
        #expect(pids(["6 /Applications/Other.app/Contents/MacOS/Claude --user-data-dir=\(dir)"]).isEmpty)
        #expect(pids(["garbage", "", "x y z"]).isEmpty)
    }
}

/// Final review M4: the launcher uses the same matching as every other running check.
@Suite struct LauncherProcessMatchRobustnessTests {
    private let claude = "/Applications/Claude.app"
    private let dir = "/Users/x/Library/Application Support/Claude-Second"

    @Test func trailingSlashesReorderedArgumentsAndCaseStillMatch() {
        let main = "\(claude)/Contents/MacOS/Claude"
        for line in [
            "7 \(main) --user-data-dir=\(dir)/",
            "8 \(main) --enable-logging --user-data-dir=\(dir)",
            "9 \(main) --user-data-dir=\(dir.lowercased())",
        ] {
            #expect(launcherStartDecision(psOutput: line, claudeApp: claude, dataDir: dir) != .proceed, "\(line)")
        }
    }

    @Test func aLinkedFolderMatchesItsTarget() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-match-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("Real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = base.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let line = "10 \(claude)/Contents/MacOS/Claude --user-data-dir=\(link.path)"
        #expect(launcherStartDecision(psOutput: line, claudeApp: claude, dataDir: real.path) == .alreadyRunning(pid: 10))
        let copy = AccountCopy(id: "r", label: "R", badge: "R", isDefault: false, dataDir: real.path)
        #expect(RunningCopies(lister: FixedLister(output: [line])).isRunning(copy))
    }
}

@Suite struct LauncherDecisionTests {
    private let claude = "/Applications/Claude.app"
    private let dir = "/Users/x/Library/Application Support/Claude-Second"

    private func decide(_ output: String?) -> LauncherStartDecision {
        launcherStartDecision(psOutput: output, claudeApp: claude, dataDir: dir)
    }

    @Test func matchingProcessAlwaysWins() {
        let listing = "1 /sbin/launchd\n 77 \(claude)/Contents/MacOS/Claude --user-data-dir=\(dir)\n"
        #expect(decide(listing) == .alreadyRunning(pid: 77))
    }

    @Test func noMatchProceeds() {
        #expect(decide("1 /sbin/launchd\n2 /usr/bin/true\n") == .proceed)
        #expect(decide("1 \(claude)/Contents/MacOS/Claude\n") == .proceed)
    }

    @Test func unreadableListingBlocksTheLaunch() {
        #expect(decide(nil) == .cannotCheck)
        #expect(decide("") == .cannotCheck)
        #expect(decide("  \n \n") == .cannotCheck)
    }
}

@Suite struct LauncherLockTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lock-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func secondAcquireFailsUntilReleased() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try #require(LauncherLock.acquire(dataDir: "/a/b", directory: dir))
        #expect(LauncherLock.acquire(dataDir: "/a/b", directory: dir) == nil)
        // A different folder has its own lock.
        let other = LauncherLock.acquire(dataDir: "/a/c", directory: dir)
        #expect(other != nil)
        first.release()
        let again = LauncherLock.acquire(dataDir: "/a/b", directory: dir)
        #expect(again != nil)
        again?.release()
        other?.release()
    }

    @Test func lockIsDroppedWhenTheHolderIsDeallocated() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var held = LauncherLock.acquire(dataDir: "/a/b", directory: dir)
        #expect(held != nil)
        held = nil
        #expect(LauncherLock.acquire(dataDir: "/a/b", directory: dir) != nil)
    }

    @Test func lockFileNameIsAHashOfTheFolder() {
        let dir = URL(fileURLWithPath: "/tmp/x", isDirectory: true)
        let one = LauncherLock.lockURL(dataDir: "/a/b", directory: dir)
        let two = LauncherLock.lockURL(dataDir: "/a/c", directory: dir)
        #expect(one != two)
        #expect(one == LauncherLock.lockURL(dataDir: "/a/b", directory: dir))
        #expect(one.lastPathComponent.hasPrefix("claude-launcher-") && one.pathExtension == "lock")
        #expect(!one.lastPathComponent.contains("/"))
    }
}

@Suite struct LauncherSyncTests {
    /// A script written for one test. It is run once here first: macOS checks a new executable the first time it runs,
    /// which can take seconds on a busy Mac and would use up the time the test gives it.
    private func script(_ body: String) throws -> (dir: URL, file: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sync-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("engine")
        try Data(("#!/bin/sh\n[ \"$1\" = first-run ] && exit 0\n" + body + "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let first = Process()
        first.executableURL = file
        first.arguments = ["first-run"]
        try first.run()
        first.waitUntilExit()
        return (dir, file)
    }

    @Test func finishedSyncReportsItsStatus() throws {
        let (dir, file) = try script("exit 3")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(runLauncherSync(executable: file.path, arguments: [], timeout: 5) == .finished(status: 3))
        #expect(runLauncherSync(executable: dir.appendingPathComponent("missing").path, arguments: [], timeout: 5) == .couldNotStart)
    }

    @Test func syncThatIgnoresSigtermIsKilledWithItsChildren() throws {
        let childPidFile = FileManager.default.temporaryDirectory.appendingPathComponent("child-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: childPidFile) }
        let (dir, file) = try script("trap '' TERM\nsleep 60 &\necho $! > '\(childPidFile.path)'\nwait")
        defer { try? FileManager.default.removeItem(at: dir) }

        let started = Date()
        let outcome = runLauncherSync(executable: file.path, arguments: [], timeout: 2, grace: 0.5)
        #expect(outcome == .timedOut)
        #expect(Date().timeIntervalSince(started) < 5)

        // The sleep the script started was in the same group and must be gone too.
        let text = try String(contentsOf: childPidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let child = try #require(pid_t(text))
        var gone = false
        for _ in 0..<40 {
            if kill(child, 0) != 0 { gone = true; break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(gone)
    }

    @Test func discardsOutput() throws {
        let (dir, file) = try script("echo noise\necho more >&2")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(runLauncherSync(executable: file.path, arguments: [], timeout: 5) == .finished(status: 0))
    }
}

@Suite struct LauncherTemplateTests {
    @Test func templateBinaryIsBuiltAndRefusesToRunOutsideABundle() throws {
        let products = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
        let binary = products.appendingPathComponent("ClaudeLauncher")
        try #require(FileManager.default.isExecutableFile(atPath: binary.path), "no built binary at \(binary.path)")
        // Outside a bundle there is no ClaudeDataDir, so it must exit 1 without starting anything.
        let result = try run(binary.path, [])
        #expect(result.status == 1)
        #expect(result.output.contains("ClaudeDataDir"))
    }

    /// A bundle made from the real built template, pointed at a Claude app that does not exist, so the
    /// launcher can never start anything real: whatever it does, it ends with an error after the sync step.
    private func launcherWithMissingClaude(box: LauncherBox, engineScript: String, extraPlist: [String: Any] = [:]) throws -> URL {
        let products = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
        let binary = products.appendingPathComponent("ClaudeLauncher")
        try #require(FileManager.default.isExecutableFile(atPath: binary.path))
        try Data(("#!/bin/sh\n" + engineScript + "\n").utf8).write(to: box.engine)
        let app = try buildLauncher(
            for: box.copy, templateBinary: binary, engine: box.engine, claudeApp: box.claudeApp, into: box.out,
            remover: { _ in }
        )
        // A bundle edit invalidates the seal, which is fine here.
        var plist = try infoPlist(of: app)
        plist["ClaudeAppPath"] = box.root.appendingPathComponent("NoSuchClaude.app").path
        for (key, value) in extraPlist { plist[key] = value }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    @Test func builtLauncherRunsSyncWithAccountIdThenFailsOnMissingClaude() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let lockDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: LauncherLock.lockURL(dataDir: box.copy.dataDir, directory: lockDir)) }
        let record = box.root.appendingPathComponent("engine-args.txt")
        let app = try launcherWithMissingClaude(box: box, engineScript: "echo \"$@\" > '\(record.path)'")

        let result = try run(app.appendingPathComponent("Contents/MacOS/launch").path, [])
        #expect(result.status == 1)
        #expect(result.output.contains("could not open Claude"))
        let args = try String(contentsOf: record, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(args == "sync --quiet --target second")
    }

    @Test func builtLauncherKillsASyncThatIgnoresSigtermAndStillCarriesOn() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let lockDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: LauncherLock.lockURL(dataDir: box.copy.dataDir, directory: lockDir)) }
        let app = try launcherWithMissingClaude(
            box: box, engineScript: "trap '' TERM\nsleep 60 &\nwait", extraPlist: ["SyncTimeoutSeconds": 1]
        )

        let started = Date()
        let result = try run(app.appendingPathComponent("Contents/MacOS/launch").path, [])
        let elapsed = Date().timeIntervalSince(started)
        // 1 s timeout + 3 s grace, then it goes on to open Claude (which fails here by design).
        #expect(elapsed < 15, "took \(elapsed) s")
        #expect(result.status == 1)
        #expect(result.output.contains("could not open Claude"))
    }

    @Test func builtLauncherDoesNothingWhileAnotherLaunchHoldsTheLock() throws {
        let box = try LauncherBox()
        defer { box.cleanUp() }
        let lockDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: LauncherLock.lockURL(dataDir: box.copy.dataDir, directory: lockDir)) }
        let record = box.root.appendingPathComponent("engine-args.txt")
        let app = try launcherWithMissingClaude(box: box, engineScript: "echo ran > '\(record.path)'")

        let held = try #require(LauncherLock.acquire(dataDir: box.copy.dataDir))
        defer { held.release() }
        let result = try run(app.appendingPathComponent("Contents/MacOS/launch").path, [])
        #expect(result.status == 0)
        #expect(!FileManager.default.fileExists(atPath: record.path), "the sync must not run")
        #expect(!result.output.contains("could not open Claude"))
    }
}
