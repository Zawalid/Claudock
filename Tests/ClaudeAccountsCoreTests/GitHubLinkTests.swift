import Foundation
import Testing
@testable import ClaudeAccountsCore

/// What a pasted line is read as.
struct GitHubLinkTests {
    private func read(_ text: String) -> String? {
        guard let link = GitHubLink(text) else { return nil }
        return [link.slug, link.ref.map { "#" + $0 } ?? "", link.path.isEmpty ? "" : " " + link.path].joined()
    }

    @Test(arguments: [
        "acme/claude-kit",
        "  github.com/acme/claude-kit  ",
        "https://github.com/acme/claude-kit",
        "https://github.com/acme/claude-kit.git",
        "http://www.github.com/acme/claude-kit/",
        "https://github.com/acme/claude-kit?tab=readme-ov-file#install",
        "git@github.com:acme/claude-kit.git",
        "`/plugin marketplace add acme/claude-kit`",
        "claude plugin marketplace add https://github.com/acme/claude-kit",
    ])
    func theUsualWaysOfWritingARepository(_ text: String) {
        #expect(read(text) == "acme/claude-kit")
    }

    @Test func aBranchATagAndAFolderAreKept() {
        #expect(read("acme/claude-kit#v2") == "acme/claude-kit#v2")
        #expect(read("acme/claude-kit@main") == "acme/claude-kit#main")
        #expect(read("https://github.com/acme/skills/tree/main/skills/pdf-reports") == "acme/skills#main skills/pdf-reports")
        #expect(read("https://github.com/acme/skills/tree/main") == "acme/skills#main")
        // A link to the file itself means its folder.
        #expect(read("https://github.com/acme/skills/blob/main/skills/pdf-reports/SKILL.md") == "acme/skills#main skills/pdf-reports")
    }

    @Test(arguments: [
        "", "acme", "https://gitlab.com/acme/kit", "gitlab.com/acme/kit", "a b/c", "acme/..", "-acme/kit", "acme/kit/tree/main/../..",
        "acme/kit#-x", "/plugin install helper@kit", "https://github.com/acme/kit/issues/4", "https://github.com/acme",
    ])
    func whatIsNotAGitHubRepositoryIsRefused(_ text: String) {
        #expect(read(text) == nil)
    }

    @Test func theAddressesItIsReadFrom() throws {
        let plain = try #require(GitHubLink("acme/claude-kit"))
        #expect(plain.archiveURL.absoluteString == "https://github.com/acme/claude-kit/archive/HEAD.tar.gz")
        #expect(plain.page == "github.com/acme/claude-kit" && plain.marketplaceSource == "acme/claude-kit")
        let folder = try #require(GitHubLink("https://github.com/acme/skills/tree/v1.2/skills/pdf"))
        #expect(folder.archiveURL.absoluteString == "https://github.com/acme/skills/archive/v1.2.tar.gz")
        #expect(folder.page == "github.com/acme/skills/tree/v1.2/skills/pdf" && folder.marketplaceSource == "acme/skills#v1.2")
    }

    @Test func aBranchNameWithSlashesIsTriedAtEachSplit() throws {
        let link = try #require(GitHubLink("https://github.com/acme/skills/tree/feature/new/skills/pdf"))
        #expect(link.candidates.map { "\($0.ref ?? "") \($0.path)" } == ["feature new/skills/pdf", "feature/new skills/pdf", "feature/new/skills pdf"])
        #expect(try #require(GitHubLink("acme/kit")).candidates.count == 1)
    }
}
