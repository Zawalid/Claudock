import Foundation

/// Whether limit notifications are on. Read by the app delegate too: with them on, closing the window does not quit.
public enum LimitAlertPreference {
    static let key = "limitAlerts"
    public static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? false }
}

/// How full a limit has to be to count as nearly full.
public enum LimitAlertLevel {
    static let key = "limitWarnAt"
    static let choices = [75, 80, 90, 95]
    static let standard = 90

    static var current: Int {
        let stored = UserDefaults.standard.integer(forKey: key)
        return choices.contains(stored) ? stored : standard
    }
}

/// Whether automatic backups are on, copied here from the app settings so the app delegate can read it: with them
/// on, closing the window does not quit, because the backup runs while the app is open.
public enum AutomaticBackupPreference {
    static let key = "automaticBackups"
    public static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? false }
    static func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: key) }
}

/// Decides when a limit is worth a notification: when a window is nearly full, and when a full one has room again.
/// The first look at an account only records where it stands, so starting the app says nothing about what was already so.
struct LimitAlertTracker {
    enum Phase: Equatable { case low, near, full }

    struct Seen: Equatable {
        var phase: Phase
        /// When a full window starts over, if known.
        var endsAt: Date?
    }

    /// A nearly full window is only announced again after it has fallen this far under the level.
    static let rearmMargin = 10

    private var seen: [String: [String: Seen]] = [:]
    /// Accounts already said to be out, until they are seen with room again.
    private var told: Set<String> = []

    mutating func reset() {
        seen = [:]
        told = []
    }

    mutating func alerts(for cards: [AppModel.PlanCard], warnAt: Int = LimitAlertLevel.standard, now: Date) -> [LimitAlert] {
        var out: [LimitAlert] = []
        for card in cards {
            let id = card.account.id
            let windows = Array(card.meters.prefix(2))
            let before = seen[id]
            var after: [String: Seen] = [:]
            var near: [String] = []
            var back: [String] = []
            for meter in windows {
                let previous = before?[meter.label]
                // A number too old to use says nothing either way: what was known stands.
                if card.alert == nil, meter.percent == nil, meter.last != nil, let previous, previous.phase != .full {
                    after[meter.label] = previous
                    continue
                }
                let phase: Phase
                if card.alert != nil || (meter.percent ?? 0) >= 100 {
                    phase = .full
                } else if let percent = meter.percent {
                    phase = percent >= warnAt ? .near : percent < warnAt - Self.rearmMargin ? .low : (previous?.phase == .near ? .near : .low)
                } else {
                    phase = .low
                }
                after[meter.label] = Seen(phase: phase, endsAt: phase == .full ? (meter.endsAt ?? previous?.endsAt) : nil)
                guard let previous else { continue }
                if previous.phase != .near, phase == .near, let percent = meter.percent {
                    near.append("\(meter.label) is at \(percent)%")
                }
                if previous.phase == .full, phase != .full {
                    if let percent = meter.percent {
                        back.append("\(meter.label) is at \(percent)% again")
                    } else if let end = previous.endsAt, now >= end {
                        // Its end has passed and no number says otherwise.
                        back.append("\(meter.label) should have started over")
                    } else {
                        // No number and no known end: this may only be an old reading, so say nothing and keep waiting.
                        after[meter.label] = previous
                    }
                }
            }
            seen[id] = after
            if card.room == 0 {
                if before != nil, !told.contains(id) {
                    let used = windows.filter { ($0.percent ?? 0) >= 100 }
                        .map { "\($0.label) is used up\($0.note.isEmpty ? "" : ", \($0.note)")." }
                    // A limit message that did not say which window has only the card's own sentence.
                    let body = used.isEmpty ? card.alert?.replacingOccurrences(of: "Out of usage. ", with: "") ?? "" : used.joined(separator: " ")
                    var alert = LimitAlert(
                        id: "limit-out-\(id)-\(Int(now.timeIntervalSince1970))", title: "\(card.account.label) is out of usage", body: body
                    )
                    alert.ranOut = id
                    out.append(alert)
                }
                told.insert(id)
            } else if !after.values.contains(where: { $0.phase == .full }) {
                told.remove(id)
            }
            let others = cards.filter { $0.id != id }.compactMap { other in other.room.map { (other.account.label, $0) } }
                .filter { $0.1 >= 20 }.max { $0.1 < $1.1 }
            if !near.isEmpty {
                let hint = others.map { " \($0.0) has \($0.1)% left." } ?? ""
                let title = "\(card.account.label) is \(warnAt < 90 ? "getting" : "nearly") full"
                out.append(LimitAlert(id: "limit-near-\(id)", title: title, body: near.joined(separator: ". ") + "." + hint))
            }
            if !back.isEmpty {
                out.append(LimitAlert(id: "limit-back-\(id)", title: "\(card.account.label) has room again", body: back.joined(separator: ". ") + "."))
            }
        }
        return out
    }
}
