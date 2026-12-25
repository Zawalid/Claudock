import AppKit
import ClaudeAccountsCore

/// The Claude desktop app's own links: a conversation from the command line picked up, and a new session in a folder.
public enum ClaudeLink {
    /// Nil when the id is not one the desktop app takes.
    public static func resume(_ sessionId: String) -> URL? {
        guard UUID(uuidString: sessionId) != nil else { return nil }
        return link(host: "resume", path: "", query: [("session", sessionId)])
    }

    public static func newSession(folder: String?, prompt: String = "") -> URL? {
        // The app fills the words in and waits for Return; it does not send them by itself.
        let words = prompt.isEmpty ? [] : [("q", prompt)]
        return link(host: "code", path: "/new", query: words + (folder.map { [("folder", $0)] } ?? []))
    }

    private static func link(host: String, path: String, query: [(String, String)]) -> URL? {
        var parts = URLComponents()
        parts.scheme = "claude"
        parts.host = host
        parts.path = path
        // The app reads the query as a form, where a bare "+" would be a space, so it is encoded too.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#?")
        if !query.isEmpty {
            parts.percentEncodedQueryItems = query.map {
                URLQueryItem(name: $0.0, value: $0.1.addingPercentEncoding(withAllowedCharacters: allowed))
            }
        }
        return parts.url
    }
}

/// How a link reaches the desktop app. Every account's copy is the same app to macOS, so with more than one open a
/// link has to be sent to the one process. Tests pass a recorder; the app passes `.system`.
public struct DesktopLinker: Sendable {
    /// Whether the desktop app is on this Mac.
    public var installed: @Sendable (_ app: URL) -> Bool
    /// Opens the link with the app: right when only one copy is open.
    public var openOnly: @MainActor @Sendable (_ link: URL, _ app: URL) -> Void
    /// Sends the link to the copy with this process id.
    public var send: @Sendable (_ link: URL, _ pid: Int32) async throws -> Void
    /// Whether the copy has finished starting.
    public var isReady: @MainActor @Sendable (_ pid: Int32) -> Bool
    public var activate: @MainActor @Sendable (_ pid: Int32) -> Void

    public init(
        installed: @escaping @Sendable (URL) -> Bool,
        openOnly: @escaping @MainActor @Sendable (URL, URL) -> Void,
        send: @escaping @Sendable (URL, Int32) async throws -> Void,
        isReady: @escaping @MainActor @Sendable (Int32) -> Bool,
        activate: @escaping @MainActor @Sendable (Int32) -> Void
    ) {
        self.installed = installed
        self.openOnly = openOnly
        self.send = send
        self.isReady = isReady
        self.activate = activate
    }

    /// No desktop app: everything stays in Terminal and nothing is ever sent.
    public static let none = DesktopLinker(
        installed: { _ in false }, openOnly: { _, _ in }, send: { _, _ in }, isReady: { _ in false }, activate: { _ in }
    )

    public static let system = DesktopLinker(
        installed: { FileManager.default.fileExists(atPath: $0.path) },
        openOnly: { link, app in
            NSWorkspace.shared.open([link], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        },
        send: { link, pid in try await AppleEventLink.send(link, to: pid) },
        isReady: { NSRunningApplication(processIdentifier: $0)?.isFinishedLaunching == true },
        activate: { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return }
            NSApp?.yieldActivation(to: app)
            // macOS may refuse an app that is not in front; opening it again brings it forward then.
            if !app.activate(options: [.activateAllWindows]), let url = app.bundleURL {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    )
}

private enum AppleEventLink {
    /// The same "open this address" event macOS sends for a link, addressed to one process. macOS asks the person
    /// once to allow this app to control Claude; off the main thread, because that question holds the send.
    @concurrent
    static func send(_ link: URL, to pid: Int32) async throws {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: link.absoluteString), forKeyword: AEKeyword(keyDirectObject))
        _ = try event.sendEvent(options: [.waitForReply], timeout: 60)
    }
}

extension AppModel {
    var desktopLinksAvailable: Bool { dependencies.desktop.installed(dependencies.claudeApp) }

    /// Why the desktop app of `account` cannot be reached, or nil.
    func desktopBlockedReason(in account: String) -> String? {
        guard let copy = self.account(id: account) else { return "That account is not in the list any more." }
        guard desktopLinksAvailable else { return "The Claude desktop app is not in Applications." }
        if status[account]?.desktopRunning == true, status[account]?.runningUnverified == false { return nil }
        return openKey(for: copy).disabledReason
    }

    /// Why the desktop app of `account` cannot pick this conversation up, or nil.
    func desktopBlockedReason(_ session: WorkSession, in account: String) -> String? {
        if ClaudeLink.resume(session.cliId) == nil { return "This conversation has no id the desktop app can pick up." }
        if let folder = folder(of: session), !folderExists(folder) {
            return "The folder of this conversation is not on this Mac any more: \(folder)"
        }
        guard let main = accounts.first(where: \.isDefault) ?? accounts.first,
              accountHoldsTranscript(cliId: session.cliId, account: main, home: dependencies.context.home)
        else { return "The desktop app reads conversations from Main's history, which does not hold this one." }
        return desktopBlockedReason(in: account)
    }

    func resumeInDesktop(_ session: WorkSession, in account: String) {
        if let reason = desktopBlockedReason(session, in: account) {
            notify(reason)
            return
        }
        guard let link = ClaudeLink.resume(session.cliId) else { return }
        openInDesktop(link, account: account)
    }

    /// Conversations open in the Claude app unless Settings says Terminal, or there is no Claude app at all.
    var opensSessionsInTerminal: Bool { workspace.settings.sessionsIn == .terminal || !desktopLinksAvailable }

    /// Carries a conversation on the way Settings says. When that way cannot take it, says why; it never changes to
    /// the other one by itself.
    func resumePreferred(_ session: WorkSession, in account: String) {
        if opensSessionsInTerminal {
            resume(session, in: account)
        } else {
            resumeInDesktop(session, in: account)
        }
    }

    func newDesktopSession(in account: String, folder: String? = nil, prompt: String = "") {
        if let reason = desktopBlockedReason(in: account) {
            notify(reason)
            return
        }
        guard let link = ClaudeLink.newSession(folder: folder.map { resolvedPath($0) }, prompt: prompt) else { return }
        openInDesktop(link, account: account)
    }

    /// A newer link replaces one still waiting for its copy to start.
    func openInDesktop(_ link: URL, account id: String) {
        desktopLinkTask?.cancel()
        desktopLinkTask = Task { await deliver(link, to: id) }
    }

    /// Opens the account's desktop app when it is closed, then hands it the link. Nothing is sent when what is open
    /// cannot be read, so a link never lands in another account.
    func deliver(_ link: URL, to id: String) async {
        guard let copy = account(id: id) else { return }
        let lister = dependencies.context.lister
        guard var running = await Self.desktopProcesses(of: copy, lister: lister) else {
            notify("What is open could not be read, so nothing was sent to Claude.")
            return
        }
        if running.own.isEmpty {
            if let reason = openKey(for: copy).disabledReason {
                notify(reason)
                return
            }
            open(accountId: id)
            notify("Opening \(copy.label)")
            // A launcher brings the account up to date before it starts Claude, so this can take a while.
            for _ in 0..<240 {
                do { try await dependencies.sleep(.milliseconds(500)) } catch { return }
                guard let now = await Self.desktopProcesses(of: copy, lister: lister) else { continue }
                running = now
                if let pid = running.own.first, dependencies.desktop.isReady(pid) { break }
            }
            // A copy that has only just started needs a moment before it takes links.
            do { try await dependencies.sleep(.seconds(4)) } catch { return }
            running = await Self.desktopProcesses(of: copy, lister: lister) ?? DesktopProcesses(own: [], all: 0)
        }
        guard !Task.isCancelled else { return }
        guard let pid = running.own.first else {
            notify("\(copy.label) did not open, so nothing was sent to it.")
            return
        }
        if let problem = await hand(link, to: pid, alone: running.all == 1, label: copy.label) {
            notify(problem)
            return
        }
        dependencies.desktop.activate(pid)
    }

    /// Gives the link to the copy with this process id. Says why it could not, or nil.
    func hand(_ link: URL, to pid: Int32, alone: Bool, label: String) async -> String? {
        if alone {
            dependencies.desktop.openOnly(link, dependencies.claudeApp)
            return nil
        }
        do {
            try await dependencies.desktop.send(link, pid)
            return nil
        } catch {
            if (error as NSError).code == Int(errAEEventNotPermitted) {
                return "macOS did not let \(Brand.productName) reach Claude. Allow it in System Settings, Privacy & Security, Automation, then try again."
            }
            return "\(label) did not take it: \(error.localizedDescription)"
        }
    }

    struct DesktopProcesses: Sendable {
        /// The main processes of the account's copy.
        var own: [Int32]
        /// The main processes of every copy of the desktop app.
        var all: Int
    }

    @concurrent
    nonisolated static func desktopProcesses(of copy: AccountCopy, lister: any ProcessLister) async -> DesktopProcesses? {
        let running = RunningCopies(lister: lister)
        guard let own = try? running.pids(of: copy), let all = try? running.mainProcessCount() else { return nil }
        return DesktopProcesses(own: own, all: all)
    }
}
