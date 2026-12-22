// Standalone variant of the launcher badge drawing, for reference and command-line use.
//
//   swift scripts/make-badge-icon.swift <source.app> <badge text> <out.png>
//
// The app itself does NOT run this script: it calls renderBadgeIcon in
// Sources/ClaudeAccountsCore/LauncherBuilder.swift, which draws the same badge (same geometry and colours).
// This file is a copy of the old script and is kept only so a badge can be previewed without building the
// package. If the badge design changes, change both. One difference: the library reads the icon file named
// in the app's Info.plist first, while this script asks macOS for the icon (what the Dock shows).
//

import AppKit

let args = CommandLine.arguments
guard args.count == 4 else {
    FileHandle.standardError.write("usage: make-badge-icon <source.app> <badge text> <out.png>\n".data(using: .utf8)!)
    exit(1)
}
let sourceApp = args[1]
let badgeText = args[2]
let outPath = args[3]

let size: CGFloat = 1024
let base = NSWorkspace.shared.icon(forFile: sourceApp)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { exit(2) }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

base.draw(in: NSRect(x: 0, y: 0, width: size, height: size))

// Badge: a filled circle with a white ring, sitting on the icon's lower right.
let diameter = size * 0.40
let badgeRect = NSRect(x: size - diameter - size * 0.04, y: size * 0.04,
                       width: diameter, height: diameter)
let circle = NSBezierPath(ovalIn: badgeRect)
NSColor(calibratedRed: 0.16, green: 0.42, blue: 0.95, alpha: 1).setFill()
circle.fill()
NSColor.white.setStroke()
circle.lineWidth = size * 0.022
circle.stroke()

// Fit the text inside the badge, shrinking for longer labels.
var fontSize = diameter * (badgeText.count <= 1 ? 0.62 : badgeText.count == 2 ? 0.48 : 0.34)
var attrs: [NSAttributedString.Key: Any] = [:]
var textSize = NSSize.zero
repeat {
    attrs = [
        .font: NSFont.systemFont(ofSize: fontSize, weight: .heavy),
        .foregroundColor: NSColor.white,
    ]
    textSize = (badgeText as NSString).size(withAttributes: attrs)
    fontSize -= 4
} while textSize.width > diameter * 0.78 && fontSize > 20

let textOrigin = NSPoint(x: badgeRect.midX - textSize.width / 2,
                         y: badgeRect.midY - textSize.height / 2)
(badgeText as NSString).draw(at: textOrigin, withAttributes: attrs)

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { exit(3) }
do {
    try png.write(to: URL(fileURLWithPath: outPath))
} catch {
    FileHandle.standardError.write("could not write \(outPath): \(error)\n".data(using: .utf8)!)
    exit(4)
}
