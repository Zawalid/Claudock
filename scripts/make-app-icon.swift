// Turns assets/AppIcon.png into the app's .icns file.
//
//   swiftc -O scripts/make-app-icon.swift -o <tool> && <tool> <icon.png> <output.icns>
//
// Writes `<output>.iconset/` next to the output (the ten PNG sizes iconutil expects) and then runs
// `iconutil -c icns`. scripts/bundle.sh compiles and runs this into build/. The picture itself is a 1024 px render
// of the macOS icon grid, made by scripts/render-app-icon.py with Blender; here it only gets the soft shadow under it
// and is scaled down.

import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 3, arguments[2].hasSuffix(".icns") else {
    FileHandle.standardError.write(Data("usage: make-app-icon <icon.png> <output.icns>\n".utf8))
    exit(1)
}
let source = URL(fileURLWithPath: arguments[1])
let output = URL(fileURLWithPath: arguments[2])
let iconset = output.deletingPathExtension().appendingPathExtension("iconset")

guard let data = try? Data(contentsOf: source), let picture = NSBitmapImageRep(data: data)?.cgImage else {
    FileHandle.standardError.write(Data("could not read \(source.path)\n".utf8))
    exit(1)
}

/// The icon at `pixels` x `pixels`, on its shadow.
func render(pixels: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    let context = graphics.cgContext
    let scale: CGFloat = CGFloat(pixels) / 1024
    context.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    context.interpolationQuality = .high
    // Shadow values are in pixels, not scaled by the context, so they are scaled here.
    let drop: CGFloat = -12 * scale
    let blur: CGFloat = 30 * scale
    context.setShadow(offset: CGSize(width: 0, height: drop), blur: blur, color: CGColor(gray: 0, alpha: 0.32))
    context.draw(picture, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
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
