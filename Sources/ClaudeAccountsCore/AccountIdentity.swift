import Foundation

// Who the command line of an account is signed in as, read from its `.claude.json`. Only the address and the kind of
// plan are read; the sign-in itself is kept by macOS and is never looked at. Nothing is written.

public struct AccountIdentity: Equatable, Sendable {
    public var email: String?
    /// "Max 20x", "Pro", "Team" and the like, or nil when the file does not say.
    public var plan: String?

    public init(email: String? = nil, plan: String? = nil) {
        self.email = email
        self.plan = plan
    }
}

/// The identity in the account's own folder, and for the main account also the one in the home folder. An account with
/// no command line folder of its own has none: the main account's is not borrowed.
public func readAccountIdentity(for account: AccountCopy, home: URL = Paths.home) -> AccountIdentity {
    var files: [URL] = []
    if let dir = account.cliConfigDir, !dir.isEmpty {
        files.append(URL(fileURLWithPath: Paths.expandTilde(dir, home: home), isDirectory: true).appendingPathComponent(".claude.json"))
    }
    if account.isDefault { files.append(home.appendingPathComponent(".claude.json")) }
    for file in files {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              (attributes[.size] as? Int ?? 0) <= 20_000_000,
              let data = FileManager.default.contents(atPath: file.path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = object["oauthAccount"] as? [String: Any]
        else { continue }
        let email = (oauth["emailAddress"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return AccountIdentity(email: email, plan: planName(type: oauth["organizationType"] as? String, tier: oauth["organizationRateLimitTier"] as? String))
    }
    return AccountIdentity()
}

private func planName(type: String?, tier: String?) -> String? {
    let tier = tier ?? ""
    if tier.contains("max_20x") { return "Max 20x" }
    if tier.contains("max_5x") { return "Max 5x" }
    switch type {
    case "claude_max": return "Max"
    case "claude_pro": return "Pro"
    case "claude_team": return "Team"
    case "claude_enterprise": return "Enterprise"
    default: return nil
    }
}
