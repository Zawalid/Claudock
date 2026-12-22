import AppKit
import Foundation

public enum LauncherError: Error, Equatable, LocalizedError {
    case invalidLabel
    case invalidAccountId(String)
    /// The default copy runs without `--user-data-dir`, so the launcher's running check cannot protect it.
    case defaultCopy
    case templateMissing(String)
    case claudeAppMissing(String)
    case iconFailed(String)
    case toolFailed(tool: String, status: Int32, output: String)
    case cannotWrite(String)
    case cannotReplace(String)

    public var errorDescription: String? {
        switch self {
        case .invalidLabel:
            "The account label is empty, so no launcher can be named after it."
        case .invalidAccountId(let id):
            "\"\(id)\" cannot be used as an account id for a launcher."
        case .defaultCopy:
            "The default copy has no launcher: it is the normal Claude app, which a launcher cannot tell apart from itself."
        case .templateMissing(let path):
            "The launcher template is missing or not executable: \(path)"
        case .claudeAppMissing(let path):
            "Claude is not installed at \(path)."
        case .iconFailed(let reason):
            "Could not make the launcher icon: \(reason)"
        case .toolFailed(let tool, let status, let output):
            "\(tool) failed (exit \(status)): \(output)"
        case .cannotWrite(let reason):
            "Could not write the launcher: \(reason)"
        case .cannotReplace(let reason):
            "Could not replace the existing launcher, which was left as it was: \(reason)"
        }
    }
}

/// Names and constants shared by the builder and its tests.
public enum LauncherNaming {
    /// The executable inside every launcher bundle.
    public static let executableName = "launch"
    public static let iconFileName = "AppIcon"
    public static let bundleIdentifierPrefix = "com.claudeaccounts.launcher."
    /// The launcher template is built for the package's deployment target.
    public static let minimumSystemVersion = "26.0"
    public static let defaultClaudeAppPath = "/Applications/Claude.app"

    /// `/` and `:` (not allowed in names) and control characters become `-`; surrounding blanks are trimmed.
    /// Throws `LauncherError.invalidLabel` when nothing is left.
    public static func sanitizedLabel(_ label: String) throws -> String {
        let mapped = String(String.UnicodeScalarView(label.unicodeScalars.map { scalar -> Unicode.Scalar in
            if scalar == "/" || scalar == ":" || scalar.properties.generalCategory == .control { return "-" }
            return scalar
        }))
        let trimmed = mapped.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw LauncherError.invalidLabel }
        return trimmed
    }

    /// `Claude – <Label>`, with an en dash like the launcher the old scripts made.
    public static func displayName(label: String) throws -> String {
        "Claude – " + (try sanitizedLabel(label))
    }

    public static func bundleName(label: String) throws -> String {
        try displayName(label: label) + ".app"
    }

    /// `com.claudeaccounts.launcher.<id>` with every character outside letters, digits, `-` and `.` replaced by `-`.
    public static func bundleIdentifier(accountId: String) throws -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-.")
        let cleaned = String(accountId.lowercased().map { allowed.contains($0) ? $0 : "-" })
        guard !accountId.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw LauncherError.invalidAccountId(accountId)
        }
        return bundleIdentifierPrefix + cleaned
    }
}

// MARK: - Icon

/// The icon of the app at `app`. The icon file the app names in `CFBundleIconFile` is read directly when it exists,
/// which does not depend on Launch Services knowing the app (it hands back a placeholder for an app it has not
/// registered yet); otherwise the icon macOS shows for it. The app is only read.
func sourceIcon(of app: URL) -> NSImage {
    let infoURL = app.appendingPathComponent("Contents/Info.plist")
    if let data = try? Data(contentsOf: infoURL),
       let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
       var name = plist["CFBundleIconFile"] as? String, !name.isEmpty {
        if (name as NSString).pathExtension.isEmpty { name += ".icns" }
        let file = app.appendingPathComponent("Contents/Resources/\(name)")
        if let image = NSImage(contentsOf: file), !image.representations.isEmpty {
            return image
        }
    }
    return NSWorkspace.shared.icon(forFile: app.path)
}

/// The icon of the app at `source`, drawn square at `pixels` x `pixels`, with a round badge carrying `badge` at
/// the lower right unless `drawBadge` is false. Returns PNG data, or nil when drawing fails.
/// The source app is only read.
public func renderBadgeIcon(source: URL, badge: String, pixels: Int, drawBadge: Bool = true, color: BadgeColor? = nil) -> Data? {
    renderBadgeIcon(base: sourceIcon(of: source), badge: badge, pixels: pixels, drawBadge: drawBadge, color: color)
}

func renderBadgeIcon(base: NSImage, badge: String, pixels: Int, drawBadge: Bool = true, color: BadgeColor? = nil) -> Data? {
    guard pixels > 0,
          let rep = NSBitmapImageRep(
              bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
          ),
          let context = NSGraphicsContext(bitmapImageRep: rep)
    else { return nil }

    let size = CGFloat(pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high

    base.draw(in: NSRect(x: 0, y: 0, width: size, height: size))

    if drawBadge {
        // Badge: a filled circle with a white ring, sitting on the icon's lower right.
        let diameter = size * 0.40
        let badgeRect = NSRect(x: size - diameter - size * 0.04, y: size * 0.04, width: diameter, height: diameter)
        let circle = NSBezierPath(ovalIn: badgeRect)
        if let color {
            NSColor(calibratedRed: color.rgb.red, green: color.rgb.green, blue: color.rgb.blue, alpha: 1).setFill()
        } else {
            NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.95, alpha: 1).setFill()
        }
        circle.fill()
        NSColor.white.setStroke()
        circle.lineWidth = size * 0.022
        circle.stroke()

        // Fit the text inside the badge, shrinking for longer labels.
        let count = badge.count
        var fontSize = diameter * (count <= 1 ? 0.62 : count == 2 ? 0.48 : 0.34)
        let step = max(size / 256, 0.25)
        let floor = size * 20 / 1024
        var attributes: [NSAttributedString.Key: Any] = [:]
        var textSize = NSSize.zero
        repeat {
            attributes = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .heavy),
                .foregroundColor: NSColor.white,
            ]
            textSize = (badge as NSString).size(withAttributes: attributes)
            fontSize -= step
        } while textSize.width > diameter * 0.78 && fontSize > floor

        let origin = NSPoint(x: badgeRect.midX - textSize.width / 2, y: badgeRect.midY - textSize.height / 2)
        (badge as NSString).draw(at: origin, withAttributes: attributes)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

/// Writes the ten files of an `.iconset` (16, 32, 128, 256 and 512 points at 1x and 2x) into `iconset`.
/// Each distinct pixel size (16, 32, 64, 128, 256, 512, 1024) is drawn once from the source icon.
func writeIconset(source: URL, badge: String, color: BadgeColor? = nil, to iconset: URL) throws {
    let base = sourceIcon(of: source)
    let files: [(String, Int)] = [
        ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
    ]
    var rendered: [Int: Data] = [:]
    for (name, pixels) in files {
        if rendered[pixels] == nil {
            guard let png = renderBadgeIcon(base: base, badge: badge, pixels: pixels, color: color) else {
                throw LauncherError.iconFailed("could not draw the \(pixels) px image")
            }
            rendered[pixels] = png
        }
        do {
            try rendered[pixels]?.write(to: iconset.appendingPathComponent(name))
        } catch {
            throw LauncherError.iconFailed(error.localizedDescription)
        }
    }
}

// MARK: - Tools

/// Runs a system tool and returns its exit status and combined output.
private func runTool(_ path: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        throw LauncherError.toolFailed(tool: path, status: -1, output: error.localizedDescription)
    }
    // Read before waiting so a full pipe buffer cannot block the child.
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

private func requireTool(_ path: String, _ arguments: [String]) throws {
    let result = try runTool(path, arguments)
    guard result.status == 0 else {
        throw LauncherError.toolFailed(tool: URL(fileURLWithPath: path).lastPathComponent, status: result.status, output: result.output)
    }
}

// MARK: - Builder

/// Builds `Claude – <Label>.app` for `copy` inside `dir` and returns its URL.
///
/// The bundle is assembled under a temporary sibling name: the template binary is copied to
/// `Contents/MacOS/launch`, `Info.plist` is written, the badged icon set is generated and turned into
/// `AppIcon.icns` with `iconutil`, and the bundle is ad-hoc signed (`codesign --force --sign -`) and verified.
/// Only when all of that succeeded is an existing bundle of the same name renamed aside
/// (`.claude-launcher-old-<uuid>.app`), the new one renamed into place, and then the aside copy handed to
/// `remover` (the Trash by default). Any failure before or during the swap removes the temporary bundle and
/// leaves (or puts back) the old bundle exactly as it was. A `remover` failure is not an error, because the new
/// launcher is already in place: the hidden aside copy stays and `onWarning` gets a message naming it.
///
/// Bundle-name uniqueness is the caller's job: two accounts with the same label map to the same bundle name, and
/// the later build replaces the earlier one.
///
/// - Throws: `LauncherError.defaultCopy` for the default copy (no launcher is made for it).
/// - Parameters:
///   - templateBinary: the prebuilt `ClaudeLauncher` executable. The shipping packaging step must pass a
///     Release build, not the Debug binary `swift build` makes by default.
///   - engine: the `claude-accounts` tool the launcher runs for the sync (stored as `EnginePath`).
///   - claudeApp: the Claude app, read for its icon and stored as `ClaudeAppPath`.
@discardableResult
public func buildLauncher(
    for copy: AccountCopy,
    templateBinary: URL,
    engine: URL,
    claudeApp: URL,
    into dir: URL,
    remover: (URL) throws -> Void = trashItem,
    onWarning: (String) -> Void = { _ in }
) throws -> URL {
    guard !copy.isDefault else { throw LauncherError.defaultCopy }
    let fm = FileManager.default
    let displayName = try LauncherNaming.displayName(label: copy.label)
    let bundleIdentifier = try LauncherNaming.bundleIdentifier(accountId: copy.id)
    let bundleName = displayName + ".app"
    let dataDir = Paths.expandTilde(copy.dataDir)

    guard fm.isExecutableFile(atPath: templateBinary.path) else {
        throw LauncherError.templateMissing(templateBinary.path)
    }
    var isDirectory: ObjCBool = false
    guard fm.fileExists(atPath: claudeApp.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw LauncherError.claudeAppMissing(claudeApp.path)
    }

    do {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    } catch {
        throw LauncherError.cannotWrite(error.localizedDescription)
    }

    let final = dir.appendingPathComponent(bundleName, isDirectory: true)
    let temp = dir.appendingPathComponent(".claude-launcher-build-\(UUID().uuidString).app", isDirectory: true)
    let scratch = fm.temporaryDirectory.appendingPathComponent("launcher-icon-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: scratch) }

    do {
        let macOS = temp.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let resources = temp.appendingPathComponent("Contents/Resources", isDirectory: true)
        let iconset = scratch.appendingPathComponent("AppIcon.iconset", isDirectory: true)
        do {
            try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
            try fm.createDirectory(at: resources, withIntermediateDirectories: true)
            try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

            let executable = macOS.appendingPathComponent(LauncherNaming.executableName)
            try fm.copyItem(at: templateBinary, to: executable)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

            let plist: [String: Any] = [
                "CFBundleName": displayName,
                "CFBundleDisplayName": displayName,
                "CFBundleIdentifier": bundleIdentifier,
                "CFBundleExecutable": LauncherNaming.executableName,
                "CFBundlePackageType": "APPL",
                "CFBundleIconFile": LauncherNaming.iconFileName,
                "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": "1",
                "LSUIElement": true,
                "LSMinimumSystemVersion": LauncherNaming.minimumSystemVersion,
                "ClaudeAccountId": copy.id,
                "ClaudeDataDir": dataDir,
                "EnginePath": engine.path,
                "ClaudeAppPath": claudeApp.path,
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: temp.appendingPathComponent("Contents/Info.plist"))
        } catch let error as LauncherError {
            throw error
        } catch {
            throw LauncherError.cannotWrite(error.localizedDescription)
        }

        try writeIconset(source: claudeApp, badge: copy.badge, color: BadgeColor.resolve(for: copy), to: iconset)
        try requireTool("/usr/bin/iconutil", [
            "-c", "icns", iconset.path,
            "-o", resources.appendingPathComponent(LauncherNaming.iconFileName + ".icns").path,
        ])
        try requireTool("/usr/bin/codesign", ["--force", "--sign", "-", temp.path])
        try requireTool("/usr/bin/codesign", ["--verify", "--strict", temp.path])

        // Everything worked: now, and only now, the old bundle is touched. It is renamed aside first, so the
        // name is never without a working launcher: the swap either completes or the old bundle is put back.
        var aside: URL?
        if fm.fileExists(atPath: final.path) {
            let asideURL = dir.appendingPathComponent(".claude-launcher-old-\(UUID().uuidString).app", isDirectory: true)
            do {
                try fm.moveItem(at: final, to: asideURL)
            } catch {
                throw LauncherError.cannotReplace(error.localizedDescription)
            }
            aside = asideURL
        }
        do {
            try fm.moveItem(at: temp, to: final)
        } catch {
            if let aside { try? fm.moveItem(at: aside, to: final) }
            throw LauncherError.cannotWrite(error.localizedDescription)
        }
        if let aside {
            do {
                try remover(aside)
            } catch {
                onWarning("The new launcher is in place, but the old one could not be moved to the Trash (\(error.localizedDescription)). It was left at \(aside.path).")
            }
        }
    } catch {
        // Our own half-built bundle; the old bundle is never part of this.
        try? fm.removeItem(at: temp)
        throw error
    }
    return final
}

/// True when the launcher at `app` needs rebuilding: its `Info.plist` cannot be read, it has no `ClaudeDataDir`
/// or `ClaudeAccountId`, its `EnginePath` is missing or points at a file that no longer exists (the app moved),
/// or the executable named by `CFBundleExecutable` is missing from `Contents/MacOS`.
public func launcherNeedsRepair(_ app: URL) -> Bool {
    let plistURL = app.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plistURL),
          let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    else { return true }
    guard let dataDir = plist["ClaudeDataDir"] as? String, !dataDir.isEmpty else { return true }
    guard let accountId = plist["ClaudeAccountId"] as? String, !accountId.isEmpty else { return true }
    guard let engine = plist["EnginePath"] as? String, !engine.isEmpty,
          FileManager.default.fileExists(atPath: engine)
    else { return true }
    guard let executable = plist["CFBundleExecutable"] as? String, !executable.isEmpty,
          FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/\(executable)").path)
    else { return true }
    return false
}
