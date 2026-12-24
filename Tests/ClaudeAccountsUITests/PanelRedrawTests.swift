import AppKit
import SwiftUI
import Testing
@testable import ClaudeAccountsUI

/// The panel drawn without a window on screen, to catch what the model's state cannot: rows SwiftUI kept as they were.
@MainActor
struct PanelDrawing {
    private let host: NSHostingView<AnyView>
    private let window: NSWindow

    init(_ state: SessionPanelModel) {
        _ = NSApplication.shared
        host = NSHostingView(rootView: AnyView(SessionPanelView(state: state).environment(\.colorScheme, .dark)))
        host.frame = CGRect(origin: .zero, size: SessionPanelView.size)
        window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
    }

    /// The pixels of the list column below the search row, once SwiftUI has settled.
    func list() async throws -> Data {
        for _ in 0..<6 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = try #require(rep.cgImage)
        let scale = CGFloat(image.width) / SessionPanelView.size.width
        let column = CGRect(x: 0, y: 64 * scale, width: SessionPanelView.listWidth * scale, height: 440 * scale)
        let cropped = try #require(image.cropping(to: column))
        return try #require(NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:]))
    }
}
