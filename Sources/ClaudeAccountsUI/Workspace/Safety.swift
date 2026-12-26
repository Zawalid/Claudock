import Foundation
import Observation

// Activity and health. The Backups page reads `BackupsModel` instead.

/// What kind of change an entry of the log is.
enum ActivityKind: String, CaseIterable, Identifiable, Sendable {
    case bring, share, launcher, backup, layout, add, instructions, plugin, mcp, terminal, settings, library, project

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bring: return "Conversations"
        case .share: return "Sharing"
        case .launcher: return "Apps"
        case .backup: return "Backups"
        case .layout: return "Sidebar"
        case .add: return "Accounts"
        case .instructions: return "Instructions"
        case .plugin: return "Plugins"
        case .mcp: return "MCP servers"
        case .terminal: return "Terminal"
        case .settings: return "Settings"
        case .library: return "Library"
        case .project: return "Projects"
        }
    }

    var symbol: String {
        switch self {
        case .bring: return "bubble.left"
        case .share: return "square.and.arrow.up"
        case .launcher: return "app.badge"
        case .backup: return "externaldrive"
        case .layout: return "sidebar.left"
        case .add: return "person.2"
        case .instructions: return "text.alignleft"
        case .plugin: return "shippingbox"
        case .mcp: return "point.3.connected.trianglepath.dotted"
        case .terminal: return "terminal"
        case .settings: return "gearshape"
        case .library: return "books.vertical"
        case .project: return "folder"
        }
    }
}

/// One thing this app changed on the Mac.
struct ActivityEntry: Identifiable, Hashable, Sendable {
    var id: String
    var date: Date
    var account: String?
    var what: String
    var detail: String
    var kind: ActivityKind
    var canUndo: Bool
    var undone = false
    /// The backup folder of the change; undoing it restores from there.
    var journal: String?
    /// What undoing this very change does, read from its backup. Nil when it cannot be undone.
    var undoText: String?
    /// The record of a project rename: those are undone from their own record, not from a backup.
    var rename: String?
    /// The rename stopped part way, so what it offers is putting things back.
    var interrupted = false
}

struct ActivityFilter: Equatable, Sendable {
    var account: String?
    var kind: ActivityKind?
    var query = ""

    var isClear: Bool { account == nil && kind == nil && query.trimmingCharacters(in: .whitespaces).isEmpty }
}

enum CheckStatus: String, Sendable {
    case ok, warn, fail
}

/// Where a check is fixed, and what to do there. The app only points to it: nothing on the Health page changes anything.
struct HealthFix: Hashable, Sendable {
    var does: String
    var seeTitle: String
    var seeRoute: Selection
}

struct HealthCheck: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var status: CheckStatus
    var text: String
    var fix: HealthFix?
}

/// A line of the versions table.
struct VersionRow: Identifiable, Hashable, Sendable {
    var id: String
    var component: String
    var account: String?
    var version: String
    var location: String
}

/// Activity and health.
@MainActor
@Observable
final class SafetyStore {
    var entries: [ActivityEntry] = []
    var filter = ActivityFilter()

    var checks: [HealthCheck] = []
    var isChecking = false
    var checkedAt = Date()

    var versions: [VersionRow] = []
    /// The log or the checks have been read from this Mac.
    var loaded = false
    /// One line about the backups for the support report.
    var backupLine = ""

    /// Only the newest changes were read: there are older ones than the list shows.
    var capped = false
    /// What went wrong in the last undo, shown until it is dismissed.
    var problem: String?

    func load(entries: [ActivityEntry], capped: Bool = false) {
        loaded = true
        self.capped = capped
        self.entries = entries
    }

    func load(checks: [HealthCheck], versions: [VersionRow], backupLine: String, at date: Date) {
        loaded = true
        self.checks = checks
        self.versions = versions
        self.backupLine = backupLine
        checkedAt = date
    }

    // MARK: Activity

    var undoableCount: Int { entries.filter { $0.canUndo && !$0.undone }.count }

    var usedKinds: [ActivityKind] { ActivityKind.allCases.filter { kind in entries.contains { $0.kind == kind } } }

    func entries(of kind: ActivityKind) -> Int { entries.filter { $0.kind == kind }.count }

    func filtered(accountName: (String) -> String) -> [ActivityEntry] {
        let query = filter.query.trimmingCharacters(in: .whitespaces).lowercased()
        return entries.filter { entry in
            if let account = filter.account, entry.account != account { return false }
            if let kind = filter.kind, entry.kind != kind { return false }
            guard !query.isEmpty else { return true }
            let who = entry.account.map(accountName) ?? ""
            return "\(entry.what) \(entry.detail) \(who)".lowercased().contains(query)
        }
    }

    func clearFilters() { filter = ActivityFilter() }

    // MARK: Health

    var problems: [HealthCheck] { checks.filter { $0.status != .ok } }
    var working: [HealthCheck] { checks.filter { $0.status == .ok } }

    /// The report for support: versions and the result of each check, never conversations, files, e-mails or sign-ins.
    func supportReport(accountCount: Int) -> String {
        let problems = self.problems.count
        let system = ProcessInfo.processInfo.operatingSystemVersion
        var lines = ["macOS \(system.majorVersion).\(system.minorVersion)"]
        lines += versions.map { "\($0.component)\($0.account.map { " (\($0))" } ?? ""): \($0.version)" }
        lines.append("Accounts: \(accountCount)")
        lines.append("Checks: \(checks.count - problems) ok, \(problems) need a look")
        lines += checks.map { "  [\($0.status.rawValue)] \($0.name): \($0.text)" }
        if !backupLine.isEmpty { lines.append(backupLine) }
        lines.append("Not included: conversations, file contents, sign-ins, email addresses.")
        return lines.joined(separator: "\n")
    }
}
