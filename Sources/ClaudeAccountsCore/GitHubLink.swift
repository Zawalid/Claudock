import Foundation

/// A repository on GitHub, or one folder of it, as read from a pasted link.
public struct GitHubLink: Equatable, Sendable {
    public var owner: String
    public var repo: String
    /// The branch, tag or commit, when the link names one.
    public var ref: String?
    /// The folder inside the repository, empty for all of it.
    public var path: String

    public var slug: String { "\(owner)/\(repo)" }
    /// What `claude plugin marketplace add` takes.
    public var marketplaceSource: String { ref.map { "\(slug)#\($0)" } ?? slug }
    /// Where the files are downloaded from. It needs no sign-in for a public repository.
    public var archiveURL: URL {
        // Every part was checked to hold only characters an address may hold.
        URL(string: "https://github.com/\(slug)/archive/\(ref ?? "HEAD").tar.gz") ?? URL(fileURLWithPath: "/")
    }
    /// The page it came from, as people write it.
    public var page: String {
        guard let ref else { return "github.com/\(slug)" }
        return "github.com/\(slug)/tree/\(ref)" + (path.isEmpty ? "" : "/\(path)")
    }

    /// The same link with the branch name taking in more of the folder, for branches with slashes in them.
    public var candidates: [GitHubLink] {
        guard let ref else { return [self] }
        let parts = ([ref] + path.split(separator: "/").map(String.init))
        return (1...max(1, min(3, parts.count))).map { count in
            var link = self
            link.ref = parts.prefix(count).joined(separator: "/")
            link.path = parts.dropFirst(count).joined(separator: "/")
            return link
        }
    }

    public init?(_ text: String) {
        var rest = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`\"'")))
        for command in ["/plugin marketplace add ", "claude plugin marketplace add "] where rest.hasPrefix(command) {
            rest = String(rest.dropFirst(command.count)).trimmingCharacters(in: .whitespaces)
        }
        var isAddress = false
        for prefix in ["git@github.com:", "ssh://git@github.com/", "https://", "http://"] where rest.lowercased().hasPrefix(prefix) {
            rest = String(rest.dropFirst(prefix.count))
            isAddress = prefix.hasPrefix("git@") || prefix.hasPrefix("ssh")
            break
        }
        for host in ["www.github.com/", "github.com/"] where rest.lowercased().hasPrefix(host) {
            rest = String(rest.dropFirst(host.count))
            isAddress = true
            break
        }
        // In an address, what follows ? or # belongs to the page. In owner/repo, #name and @name pick a branch.
        var ref: String?
        if isAddress {
            rest = String(rest.prefix { $0 != "?" && $0 != "#" })
        } else if let mark = rest.firstIndex(where: { $0 == "#" || $0 == "@" }) {
            ref = String(rest[rest.index(after: mark)...])
            rest = String(rest[..<mark])
        }
        while rest.hasSuffix("/") { rest.removeLast() }
        var parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        owner = parts.removeFirst()
        var name = parts.removeFirst()
        if name.hasSuffix(".git") { name.removeLast(4) }
        repo = name
        var folder: [String] = []
        if !parts.isEmpty {
            let kind = parts.removeFirst()
            guard isAddress, ref == nil, kind == "tree" || kind == "blob", !parts.isEmpty else { return nil }
            ref = parts.removeFirst()
            folder = parts
            if kind == "blob" {
                guard folder.last?.lowercased() == "skill.md" else { return nil }
                folder.removeLast()
            }
        }
        self.ref = ref
        path = folder.joined(separator: "/")

        let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        func only(_ text: String, _ others: String) -> Bool { !text.isEmpty && text.allSatisfy { letters.contains($0) || others.contains($0) } }
        // GitHub names have no dots in the owner, which also turns away other hosts written without https.
        guard only(owner, "-"), !owner.hasPrefix("-"), only(repo, "-_."), repo != ".", repo != ".." else { return nil }
        if let ref, !only(ref, "-_./+") || ref.hasPrefix("-") || ref.contains("..") { return nil }
        guard folder.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
    }
}
