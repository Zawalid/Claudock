import Foundation

/// Which sessions are worth a notification.
enum SessionAlertChoice: String, CaseIterable, Sendable { case off, needs, all }

/// The choice, kept where the app delegate can read it too: with it on, closing the window does not quit.
public enum SessionAlertPreference {
    static let key = "sessionAlerts"
    static var choice: SessionAlertChoice { SessionAlertChoice(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .off }
    public static var isOn: Bool { choice != .off }
}

/// Decides when a session is worth a notification: when it starts to need you, and when it finishes. The first look
/// only records where each one stands, so turning this on says nothing about what was already so.
struct SessionAlertTracker {
    private struct Seen {
        /// What it was asking, when it needed you.
        var asked: String?
        var since: Date
        var state: PanelState
        /// It has been at work, or waiting for you, since it last finished.
        var busy: Bool
    }

    private var seen: [String: Seen] = [:]
    private var begun = false

    mutating func reset() {
        seen = [:]
        begun = false
    }

    mutating func alerts(for sessions: [PanelSession], choice: SessionAlertChoice) -> [LimitAlert] {
        guard choice != .off else {
            reset()
            return []
        }
        var out: [LimitAlert] = []
        var now: [String: Seen] = [:]
        for session in sessions {
            let before = seen[session.id]
            let asked = session.state.needsYou ? "\(session.lead) \(session.line) \(session.command)" : nil
            var busy = (before?.busy ?? false) || session.state.isRunning || session.state.needsYou
            if begun, let asked, asked != before?.asked {
                out.append(Self.alert(session, "needs you", "\(session.lead) \(session.line)"))
            }
            if session.state == .finished {
                // A whole turn can go by between two readings; the time it has been this way shows it.
                let turned = before.map { !$0.state.isRunning && $0.since != session.since } ?? false
                if begun, choice == .all, before != nil, busy || turned {
                    out.append(Self.alert(session, "finished", PanelText.plain(session.said)))
                }
                busy = false
            }
            now[session.id] = Seen(asked: asked, since: session.since, state: session.state, busy: busy)
        }
        seen = now
        begun = true
        return out
    }

    private static func alert(_ session: PanelSession, _ happened: String, _ text: String) -> LimitAlert {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return LimitAlert(
            id: "session-\(session.id)", title: "\(session.title) \(happened)",
            body: "\(session.project): \(words.prefix(180))",
            // Clicking it opens the panel on the session.
            carry: LimitCarry(conversation: session.id, from: session.accountId ?? "")
        )
    }
}

extension AppModel {
    /// Turns session notifications on or off. Turning them on asks macOS first; when it says no, they stay off.
    func setSessionAlerts(_ choice: SessionAlertChoice) async {
        guard choice != .off else {
            workspace.settings.sessionAlerts = .off
            sessionAlertTracker.reset()
            return
        }
        if await dependencies.notifier.authorize() {
            workspace.settings.sessionAlerts = choice
        } else {
            workspace.settings.sessionAlerts = .off
            notify("Allow notifications for \(Brand.productName) in System Settings, then turn this on again.")
        }
    }

    /// Told of each reading of what runs.
    func noteSessions(_ sessions: [PanelSession]) {
        let alerts = sessionAlertTracker.alerts(for: sessions, choice: workspace.settings.sessionAlerts)
        // With the panel open it is all in front of you.
        guard !alerts.isEmpty, sessionPanel?.isOpen != true else { return }
        let post = dependencies.notifier.post
        Task {
            for alert in alerts { await post(alert) }
        }
    }
}
