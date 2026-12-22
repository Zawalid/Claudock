import Foundation
import Observation
import ClaudeAccountsCore

/// What the account pages show beyond the account list: who is signed in, which plan, what is shared. Only what was
/// read from this Mac, and empty where nothing says.
struct AccountExtra: Equatable, Sendable {
    var plan: String?
    var email: String?
    var appVersion: String?
    var appPath: String?
    var minutesSinceUsed: Int?
    var shares: Set<ShareKind> = []
    /// "Its own" or "Main's" for CLAUDE.md.
    var readsMainInstructions = false
}

enum ShareKind: String, CaseIterable, Sendable {
    case history, instructions, agents, skills

    var label: String {
        switch self {
        case .history: return "conversation history"
        case .instructions: return "instructions"
        case .agents: return "agents"
        case .skills: return "skills"
        }
    }
}

@MainActor
@Observable
final class AccountExtrasStore {
    var items: [String: AccountExtra] = [:]

    subscript(id: String) -> AccountExtra { items[id] ?? AccountExtra() }
}
