import Foundation

enum PanelGrouping: Sendable { case status, project }

/// What a run of rows is listed under.
enum PanelHeading: Hashable, Sendable {
    case state(PanelGroup)
    case project(String)

    var title: String {
        switch self {
        case .state(let group): return group.title
        case .project(let name): return name
        }
    }

    /// What needs you first, then the projects by name, and old conversations last.
    func comes(before other: PanelHeading) -> Bool {
        if case .project(let name) = self, case .project(let next) = other {
            let order = name.localizedStandardCompare(next)
            return order == .orderedSame ? name < next : order == .orderedAscending
        }
        return rank < other.rank
    }

    private var rank: Int {
        switch self {
        case .state(let group): return group.rawValue * 10
        // Under what needs you and what is pinned.
        case .project: return 15
        }
    }
}

/// The order of the panel's rows and which one is chosen. Rows are placed when the panel opens, or the search or
/// account changes, and then stay where they are: a list that moves under your finger opens the wrong session.
struct SessionPanel: Equatable {
    struct Entry: Equatable {
        var id: String
        var group: PanelGroup
        var heading: PanelHeading
    }

    var grouping = PanelGrouping.status
    var query = ""
    /// An account id, or nil for all.
    var account: String?
    private(set) var order: [Entry] = []
    var selected: String?

    /// How many of the conversations that are not running are listed without being searched for.
    static let recentRows = 10

    /// - Parameters:
    ///   - earlier: conversations that are not running, newest first. The pinned and the last few are listed with
    ///     what runs, and every one of them when something is typed.
    ///   - found: ids whose conversation holds the words typed.
    mutating func arrange(_ live: [PanelSession], earlier: [PanelSession] = [], found: Set<String> = []) {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let older = chosen(from: earlier)
        var list = chosen(from: live) + (words.isEmpty ? older.filter(\.pinned) + recent(older) : older)
        if !words.isEmpty {
            list = list.filter { session in
                found.contains(session.id)
                    || [session.title, session.project, session.branch, session.line, session.said].joined(separator: " ").lowercased().contains(words)
            }
        }
        list.sort { lhs, rhs in
            let (first, second) = (heading(of: lhs), heading(of: rhs))
            if first != second { return first.comes(before: second) }
            if lhs.state.group != rhs.state.group { return lhs.state.group.rawValue < rhs.state.group.rawValue }
            // What has waited longest for you first; elsewhere the newest first.
            if lhs.since != rhs.since { return lhs.state.needsYou ? lhs.since < rhs.since : lhs.since > rhs.since }
            return lhs.id < rhs.id
        }
        order = list.map(entry)
        if !order.contains(where: { $0.id == selected }) { selected = order.first?.id }
    }

    /// Those of the account chosen.
    private func chosen(from sessions: [PanelSession]) -> [PanelSession] {
        guard let account else { return sessions }
        return sessions.filter { $0.accountId == account }
    }

    private func recent(_ older: [PanelSession]) -> [PanelSession] {
        Array(older.filter { !$0.pinned }.prefix(Self.recentRows))
    }

    private func heading(of session: PanelSession) -> PanelHeading {
        let group = session.group
        guard grouping == .project, ![.needsYou, .pinned, .earlier].contains(group) else { return .state(group) }
        return .project(session.project)
    }

    private func entry(_ session: PanelSession) -> Entry {
        Entry(id: session.id, group: session.group, heading: heading(of: session))
    }

    /// Takes in a newer reading without moving anything that runs: what is gone leaves, what is new joins the end of
    /// its group. The ones not running are listed again as they are, so what stopped a moment ago is at their top.
    mutating func follow(_ live: [PanelSession], earlier: [PanelSession] = []) {
        // While searching, the list is what the words found.
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let shown = chosen(from: live)
        let present = Set(shown.map(\.id))
        let before = order.firstIndex { $0.id == selected }
        order.removeAll { $0.group == .earlier || !present.contains($0.id) }
        let known = Set(order.map(\.id))
        let older = chosen(from: earlier).filter { !present.contains($0.id) }
        for session in shown.filter({ !known.contains($0.id) }) + older.filter(\.pinned) {
            let new = entry(session)
            let at = order.lastIndex { !new.heading.comes(before: $0.heading) }.map { $0 + 1 } ?? 0
            order.insert(new, at: at)
        }
        order += recent(older).map(entry)
        if !order.contains(where: { $0.id == selected }) {
            selected = order.isEmpty ? nil : order[min(before ?? 0, order.count - 1)].id
        }
    }

    mutating func move(_ step: Int) {
        guard let at = order.firstIndex(where: { $0.id == selected }) else {
            selected = order.first?.id
            return
        }
        selected = order[max(0, min(order.count - 1, at + step))].id
    }

    /// The row a number key stands for, counted from 1.
    func row(_ number: Int) -> String? {
        order.indices.contains(number - 1) ? order[number - 1].id : nil
    }
}

/// What a key press means in the panel. Typing goes to the search field, so only these are taken.
enum PanelKey: Equatable {
    case up, down, run, terminal, continueElsewhere, back, actions, accounts, transcript, newSession, copy, group, pin
    /// Into the reply box, and out of it.
    case reply
    case jump(Int)

    /// The keys 1 to 9 by their place, since what they type depends on the keyboard.
    private static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    static func from(keyCode: UInt16, characters: String?, command: Bool, shift: Bool) -> PanelKey? {
        switch keyCode {
        case 126: return .up
        case 125: return .down
        case 36, 76: return !command ? .run : shift ? .continueElsewhere : .terminal
        case 53: return .back
        case 48: return command ? nil : .reply
        default: break
        }
        guard command else { return nil }
        if let at = digits.firstIndex(of: keyCode) { return .jump(at + 1) }
        switch characters?.lowercased() {
        case "g": return .group
        case "k": return .actions
        case "p": return shift ? .pin : .accounts
        case "y": return .transcript
        case "n": return .newSession
        case "c": return shift ? .copy : nil
        default: return nil
        }
    }
}
