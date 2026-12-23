import Foundation
import Observation

/// One conversation, as the Sessions page shows it, read from each account's session files.
struct WorkSession: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    /// The last folder name of its working folder, or empty.
    var project: String
    /// The account it was made in.
    var account: String
    var minutesAgo: Int
    var minutes: Int
    var messages: Int
    var tokensK: Int
    var files: Int
    var commits: Int
    var model: String
    var branch: String
    var prompt: String
    var changed: [String]
    /// Every account that holds a copy.
    var holders: [String]
    /// A copy in `newerIn` is older than the one in `newerBy`.
    var newerIn: String?
    var newerBy: String?
    var pinned: Bool
    /// The Claude Code conversation id that `--resume` takes.
    var cliId = ""
    /// The working folder, absolute.
    var cwd = ""
    /// Main's copy can be brought into another account (its transcript and folder exist).
    var bringable = true
    /// Every account whose copy is older than Main's; `newerIn` is the first of them.
    var stale: Set<String> = []
    /// The accounts that hold the newest copy. Empty means `account` alone.
    var latest: [String] = []
    /// The transcript is on this Mac, so the numbers were read from it.
    var hasTranscript = true
    /// Its transcript is here and still being read, so its numbers are not known yet.
    var reading = false

    var latestAccounts: [String] { latest.isEmpty ? [account] : latest }
    func isStale(in account: String) -> Bool { newerIn == account || stale.contains(account) }

    func date(now: Date = Date()) -> Date { now.addingTimeInterval(-Double(minutesAgo) * 60) }
}

struct WorkProject: Identifiable, Hashable, Sendable {
    var id: String
    var path: String
    var branch: String
    var dirty: Int
    var hasInstructions: Bool
    var language: String
    /// The account suggested when opening it.
    var defaultAccount: String?
    /// The absolute folder, when `path` is the shortened form shown.
    var full: String?
    /// CLAUDE.md as read from the folder, and when it was last edited. Nil when it could not be read.
    var instructionsText: String?
    var instructionsAgeDays: Int?
    /// The folder is still on this Mac.
    var exists = true
}

extension WorkProject {
    init(id: String, path: String, branch: String, dirty: Int, hasInstructions: Bool, language: String) {
        self.init(id: id, path: path, branch: branch, dirty: dirty, hasInstructions: hasInstructions, language: language, defaultAccount: nil)
    }
}

/// How the Sessions list is sorted.
enum SessionSort: String, CaseIterable, Identifiable {
    case recent, longest, tokens
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recent: return "Most recent"
        case .longest: return "Longest"
        case .tokens: return "Most tokens"
        }
    }
}

/// What the Sessions toolbar has chosen. Kept in the store so it survives leaving the page.
struct SessionFilter: Equatable {
    var query = ""
    /// An account id, or "all".
    var account = "all"
    /// A project name, or "all".
    var project = "all"
    var sort: SessionSort = .recent
    var pinnedOnly = false

    var isDefault: Bool { self == SessionFilter() }
}

enum ProjectSort: String, CaseIterable, Identifiable {
    case recent, name, sessions, dirty
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recent: return "Last session"
        case .name: return "Name"
        case .sessions: return "Most sessions"
        case .dirty: return "Most changes"
        }
    }
}

enum ProjectScope: String, CaseIterable, Identifiable {
    case all, dirty, noInstructions
    var id: String { rawValue }
}

/// What the Projects toolbar has chosen.
struct ProjectFilter: Equatable {
    var query = ""
    var sort: ProjectSort = .recent
    var scope: ProjectScope = .all

    var isDefault: Bool { self == ProjectFilter() }
}

/// A server written in a project's `.mcp.json`.
struct ProjectServer: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var transport: String
    var project: String
}

/// Conversations and project folders across all accounts.
@MainActor
@Observable
final class SessionStore {
    var sessions: [WorkSession] = []
    var projects: [WorkProject] = []
    var projectServers: [ProjectServer] = []

    /// The conversation the Sessions page shows in its panel. Other pages set it, then go to Sessions.
    var selectedId: String?
    var filter = SessionFilter()
    var projectFilter = ProjectFilter()
    /// Per project: the account chosen on its Sessions tab ("all" when absent).
    var projectAccountFilter: [String: String] = [:]
    /// The account conversations are brought in from: Main, whatever its id.
    var mainId = "main"
    /// Told after a pin or a default account changes, so it can be kept between launches.
    @ObservationIgnored var pinsChanged: (@MainActor ([String]) -> Void)?
    @ObservationIgnored var defaultAccountsChanged: (@MainActor ([String: String]) -> Void)?

    func session(id: String) -> WorkSession? { sessions.first { $0.id == id } }

    func project(id: String) -> WorkProject? { projects.first { $0.id == id } }

    /// Conversations in `account`.
    func held(by account: String) -> [WorkSession] { sessions.filter { $0.holders.contains(account) } }

    func togglePin(_ id: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].pinned.toggle()
        pinsChanged?(sessions.filter(\.pinned).map(\.id))
    }

    // MARK: The Sessions list

    /// The conversations the toolbar lets through, in the chosen order. `found` are those a search inside them matched.
    func visible(also found: Set<String> = []) -> [WorkSession] {
        var list = sessions
        if filter.account != "all" { list = list.filter { $0.holders.contains(filter.account) } }
        if filter.project != "all" { list = list.filter { $0.project == filter.project } }
        if filter.pinnedOnly { list = list.filter(\.pinned) }
        let query = filter.query.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            list = list.filter { found.contains($0.id) || "\($0.title) \($0.project) \($0.prompt)".lowercased().contains(query) }
        }
        switch filter.sort {
        case .recent: list.sort { $0.minutesAgo < $1.minutesAgo }
        case .longest: list.sort { $0.minutes > $1.minutes }
        case .tokens: list.sort { $0.tokensK > $1.tokensK }
        }
        return list
    }

    /// Every project name that has a conversation, in alphabetical order.
    var projectNames: [String] {
        Array(Set(sessions.map(\.project).filter { !$0.isEmpty })).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: Projects

    /// A project's conversations, newest first.
    func sessions(in project: String) -> [WorkSession] {
        sessions.filter { $0.project == project }.sorted { $0.minutesAgo < $1.minutesAgo }
    }

    /// Sessions per account in a project.
    func counts(in project: String) -> [String: Int] {
        var result: [String: Int] = [:]
        for session in sessions(in: project) { for account in session.latestAccounts { result[account, default: 0] += 1 } }
        return result
    }

    /// The accounts that worked in a project, in the order of `order`.
    func accounts(in project: String, order: [String]) -> [String] {
        let used = Set(sessions(in: project).flatMap(\.latestAccounts))
        return order.filter(used.contains)
    }

    /// The account chosen in Settings for projects with no sessions yet.
    var fallbackAccount: String?

    /// The account a project opens with: the one chosen, else the one with most sessions there, else the one of
    /// Settings, else Main.
    func defaultAccount(of project: WorkProject) -> String {
        if let chosen = project.defaultAccount { return chosen }
        let counts = counts(in: project.id)
        var best: String?
        var bestCount = 0
        for session in sessions(in: project.id) {
            let count = counts[session.account] ?? 0
            if count > bestCount { best = session.account; bestCount = count }
        }
        return best ?? fallbackAccount ?? mainId
    }

    /// Minutes since the newest conversation in a project, or nil when it has none.
    func lastActivity(in project: String) -> Int? { sessions(in: project).first?.minutesAgo }

    /// The projects the toolbar lets through, in the chosen order.
    func visibleProjects() -> [WorkProject] {
        var list = projects
        let query = projectFilter.query.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            list = list.filter { "\($0.id) \($0.path) \($0.branch) \($0.language)".lowercased().contains(query) }
        }
        switch projectFilter.scope {
        case .all: break
        case .dirty: list = list.filter { $0.dirty > 0 }
        case .noInstructions: list = list.filter { !$0.hasInstructions }
        }
        let last: (WorkProject) -> Int = { self.lastActivity(in: $0.id) ?? Int.max }
        switch projectFilter.sort {
        case .recent: list.sort { last($0) < last($1) }
        case .name: list.sort { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
        case .sessions:
            var totals: [String: Int] = [:]
            for session in sessions { totals[session.project, default: 0] += 1 }
            list.sort { totals[$0.id, default: 0] > totals[$1.id, default: 0] }
        case .dirty: list.sort { $0.dirty != $1.dirty ? $0.dirty > $1.dirty : last($0) < last($1) }
        }
        return list
    }

    func setDefaultAccount(_ account: String, for project: String) {
        guard let index = projects.firstIndex(where: { $0.id == project }) else { return }
        projects[index].defaultAccount = account
        defaultAccountsChanged?(Dictionary(uniqueKeysWithValues: projects.compactMap { project in project.defaultAccount.map { (project.full ?? project.path, $0) } }))
    }

    func servers(of project: String) -> [ProjectServer] { projectServers.filter { $0.project == project } }
}
