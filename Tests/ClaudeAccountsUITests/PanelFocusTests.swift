import AppKit
import SwiftUI
import Testing
@testable import ClaudeAccountsUI

/// Where typing lands in the panel. The windows here are never shown: a test must not take the keyboard from
/// whoever is at the Mac.
@MainActor
@Suite struct PanelFocusTests {
    private func window(showing view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }

    private func model() async throws -> (UIBox, SessionPanelModel) {
        _ = NSApplication.shared
        let box = try UIBox()
        _ = try box.writeCLIFolders()
        let app = AppModel(dependencies: box.dependencies())
        await app.refresh()
        return (box, SessionPanelModel(app: app))
    }

    /// Types one letter at a time into whatever has the keyboard, until it arrives where it is wanted.
    private func types(in window: NSWindow, until arrived: () -> Bool) async throws -> Bool {
        for _ in 0..<40 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            (window.firstResponder as? NSTextView)?.insertText("z", replacementRange: NSRange(location: NSNotFound, length: 0))
            if arrived() { return true }
        }
        return false
    }

    @Test func typingGoesToTheSearchAsSoonAsThePanelOpens() async throws {
        let (box, state) = try await model()
        defer { box.cleanup() }
        let window = window(showing: SessionPanelController.content(state))
        state.opened()

        #expect(try await types(in: window) { !state.query.isEmpty })
    }

    @Test func typingGoesToTheTaskWhenANewSessionIsStarted() async throws {
        let (box, state) = try await model()
        defer { box.cleanup() }
        let host = NSHostingView(rootView: SessionPanelView(state: state))
        host.frame = CGRect(origin: .zero, size: SessionPanelView.size)
        let window = window(showing: host)
        state.opened()
        #expect(try await types(in: window) { !state.query.isEmpty })

        state.compose()

        #expect(try await types(in: window) { !state.task.isEmpty })
    }
}
