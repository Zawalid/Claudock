// Draws the Claudock app icon and turns it into an .icns file.
//
//   swiftc -O scripts/make-app-icon.swift -o <tool> && <tool> <output.icns>
//
// Writes `<output>.iconset/` next to the output (the ten PNG sizes iconutil expects, each drawn as vectors at its
// own size) and then runs `iconutil -c icns`. scripts/bundle.sh compiles and runs this into build/; nothing
// generated is kept in git.
//
// The design: the macOS icon grid (an 824 pt rounded square centred on a 1024 pt canvas, with a soft shadow), a
// light neutral background, and two overlapping round account badges, each with a simple person shape. No text.
//
// Every geometry value is computed on its own line with an explicit CGFloat type: long mixed literal expressions
// make the Swift type checker very slow.

import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 2, arguments[1].hasSuffix(".icns") else {
    FileHandle.standardError.write(Data("usage: make-app-icon <output.icns>\n".utf8))
    exit(1)
}
let output = URL(fileURLWithPath: arguments[1])
let iconset = output.deletingPathExtension().appendingPathExtension("iconset")

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    let red = CGFloat((hex >> 16) & 0xFF) / 255
    let green = CGFloat((hex >> 8) & 0xFF) / 255
    let blue = CGFloat(hex & 0xFF) / 255
    return CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

func circle(center: CGPoint, radius: CGFloat) -> CGRect {
    let diameter: CGFloat = radius * 2
    return CGRect(x: center.x - radius, y: center.y - radius, width: diameter, height: diameter)
}

/// Fills `path` with a vertical gradient from `top` (at y = `from`) to `bottom` (at y = `to`).
func fillGradient(_ context: CGContext, path: CGPath, top: CGColor, bottom: CGColor, from: CGFloat, to: CGFloat) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let space = CGColorSpace(name: CGColorSpace.sRGB)
    let locations: [CGFloat] = [0, 1]
    if let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: locations) {
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
    }
    context.restoreGState()
}

/// One account badge: a ring in the background colour (so the front badge reads as lying on the back one), a
/// disc with a vertical gradient, and a white person shape (head and shoulders, cut by the disc).
func drawBadge(_ context: CGContext, center: CGPoint, radius: CGFloat, top: CGColor, bottom: CGColor, ring: CGColor) {
    let ringRadius: CGFloat = radius + 18
    context.setFillColor(ring)
    context.fillEllipse(in: circle(center: center, radius: ringRadius))

    let discRect = circle(center: center, radius: radius)
    let disc = CGPath(ellipseIn: discRect, transform: nil)
    fillGradient(context, path: disc, top: top, bottom: bottom, from: discRect.maxY, to: discRect.minY)

    context.saveGState()
    context.addPath(disc)
    context.clip()
    // Opaque, so head and shoulders show no seam.
    context.setFillColor(color(0xFFFFFF))
    let head: CGFloat = radius * 0.34
    let headCenterY: CGFloat = center.y + radius * 0.30
    context.fillEllipse(in: circle(center: CGPoint(x: center.x, y: headCenterY), radius: head))
    let shoulderHalfWidth: CGFloat = radius * 0.66
    let shoulderBottom: CGFloat = center.y - radius * 1.20
    let shoulderHeight: CGFloat = radius * 1.08
    let shoulderWidth: CGFloat = shoulderHalfWidth * 2
    context.fillEllipse(in: CGRect(x: center.x - shoulderHalfWidth, y: shoulderBottom, width: shoulderWidth, height: shoulderHeight))
    context.restoreGState()
}

/// The whole icon at `pixels` x `pixels`, drawn in 1024-unit coordinates.
func render(pixels: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    let context = graphics.cgContext
    let scale: CGFloat = CGFloat(pixels) / 1024
    context.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    context.scaleBy(x: scale, y: scale)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    // The macOS icon grid: 824 x 824 body, 100 pt margin, corner radius about 185.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let corner: CGFloat = 185
    let shape = CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner, transform: nil)

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, alpha: 0.28))
    context.addPath(shape)
    context.setFillColor(color(0xF2F2F5))
    context.fillPath()
    context.restoreGState()
    fillGradient(context, path: shape, top: color(0xFBFBFD), bottom: color(0xE4E5EA), from: body.maxY, to: body.minY)

    // A hairline edge, as on the system icons.
    context.addPath(shape)
    context.setStrokeColor(color(0x000000, alpha: 0.08))
    context.setLineWidth(3)
    context.strokePath()

    // Back badge (warm, the Claude colour family), then the front badge (system blue) overlapping it.
    let ring = color(0xEEEFF2)
    let badgeRadius: CGFloat = 200
    drawBadge(context, center: CGPoint(x: 412, y: 572), radius: badgeRadius, top: color(0xE58A66), bottom: color(0xC9603C), ring: ring)
    drawBadge(context, center: CGPoint(x: 622, y: 444), radius: badgeRadius, top: color(0x3D8BFF), bottom: color(0x1F5FD6), ring: ring)

    return rep.representation(using: .png, properties: [:])
}

let files: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256), ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512), ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
do {
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for (name, pixels) in files {
        guard let png = render(pixels: pixels) else {
            FileHandle.standardError.write(Data("could not draw the \(pixels) px icon\n".utf8))
            exit(1)
        }
        try png.write(to: iconset.appendingPathComponent(name))
    }
} catch {
    FileHandle.standardError.write(Data("could not write \(iconset.path): \(error.localizedDescription)\n".utf8))
    exit(1)
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
do {
    try iconutil.run()
} catch {
    FileHandle.standardError.write(Data("could not run iconutil: \(error.localizedDescription)\n".utf8))
    exit(1)
}
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(iconutil.terminationStatus) }
print(output.path)
