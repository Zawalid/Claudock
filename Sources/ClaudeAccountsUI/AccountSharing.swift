import Foundation
import ClaudeAccountsCore

/// What one extra account shares with the main account, for the overview and the tiles of the Sharing tab.
public struct AccountSharing: Equatable, Sendable {
    public var transcripts: ShareState
    public var claudeMD: ShareState
    public var agents: ShareState
    /// Skills of the main account that this account reads from there, and all skills it can see.
    public var skillsShared: Int
    public var skillsTotal: Int
    /// The account has its own command line folder, so there is something to switch. False means it uses the main one itself.
    public var hasOwnFolder: Bool

    public init(
        transcripts: ShareState = .absent, claudeMD: ShareState = .absent, agents: ShareState = .absent,
        skillsShared: Int = 0, skillsTotal: Int = 0, hasOwnFolder: Bool = false
    ) {
        self.transcripts = transcripts
        self.claudeMD = claudeMD
        self.agents = agents
        self.skillsShared = skillsShared
        self.skillsTotal = skillsTotal
        self.hasOwnFolder = hasOwnFolder
    }

    /// Skills this account keeps its own copy of (or has a broken link for).
    public var skillsApart: Int { skillsTotal - skillsShared }

    public func state(of item: ShareItem) -> ShareState {
        switch item {
        case .projects: return transcripts
        case .claudeMD: return claudeMD
        case .agents: return agents
        case .skill: return .absent
        }
    }

    /// Reads the states from disk. Reads only.
    static func read(copy: AccountCopy, main: AccountCopy) -> AccountSharing {
        let states = shareState(for: copy, main: main)
        guard !states.isEmpty else { return AccountSharing(transcripts: .shared, claudeMD: .shared, agents: .shared, hasOwnFolder: false) }
        let skills = states.filter { if case .skill = $0.key { return true } else { return false } }
        return AccountSharing(
            transcripts: states[.projects] ?? .absent,
            claudeMD: states[.claudeMD] ?? .absent,
            agents: states[.agents] ?? .absent,
            skillsShared: skills.values.filter { $0 == .shared }.count,
            skillsTotal: skills.count,
            hasOwnFolder: true
        )
    }
}
