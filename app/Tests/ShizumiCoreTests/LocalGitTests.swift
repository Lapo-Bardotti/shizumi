import Foundation
import Testing

@testable import ShizumiCore

@Suite("Local Git repositories (O4)")
struct LocalGitTests {
    static let first = String(repeating: "a1", count: 20)
    static let merge = String(repeating: "b2", count: 20)

    /// What `git log` prints for `LocalGit.logArguments`: a record mark, fields split by the unit mark,
    /// then the files of `--name-only`. A merge lists no files.
    static let fixture =
        "\u{1e}\(first)\u{1f}1800000000\u{1f}Ana@Example.com\u{1f}TASK-12 login por passkey\n\nCo-authored-by: Bia <bia@example.com>\n\u{1f}\n\nSources/Login.swift\ndocs/notas sobre login.md\n"
        + "\u{1e}\(merge)\u{1f}1799990000\u{1f}\u{1f}Merge branch 'feat'\n\u{1f}\n"
        + "\u{1e}nao-e-sha\u{1f}1799990000\u{1f}x@y\u{1f}lixo\u{1f}\n"

    @Test("the log output becomes commits with message, author e-mail, date and files")
    func parsesLog() throws {
        let commits = LocalGit.commits(fromLog: Self.fixture, branch: "main")
        #expect(commits.map(\.sha) == [Self.first, Self.merge])
        let commit = try #require(commits.first)
        #expect(commit.message == "TASK-12 login por passkey\n\nCo-authored-by: Bia <bia@example.com>")
        #expect(commit.authorEmail == "Ana@Example.com")
        #expect(commit.authoredAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(commit.files == ["Sources/Login.swift", "docs/notas sobre login.md"])
        #expect(commit.branch == "main")
        // No account behind a local commit: attribution rests on the e-mail, as for an unlinked GitHub one.
        #expect(commit.author == RemoteActor())
        #expect(commits[1].authorEmail == nil && commits[1].files == [])
    }

    @Test("a message holding the field mark keeps its text and its files")
    func separatorInMessage() {
        let output = "\u{1e}\(Self.first)\u{1f}1800000000\u{1f}a@b\u{1f}um\u{1f}dois\n\u{1f}\n\nREADME.md\n"
        let commit = LocalGit.commits(fromLog: output, branch: "main").first
        #expect(commit?.message == "um\u{1f}dois")
        #expect(commit?.files == ["README.md"])
    }

    @Test("the commands only read, and a branch name can never become an option")
    func arguments() {
        let log = LocalGit.logArguments(branch: "--output=/tmp/x", since: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(log.firstIndex(of: "log") == LocalGit.safety.count)
        #expect(log.suffix(3) == ["--end-of-options", "refs/heads/--output=/tmp/x", "--"])
        #expect(log.contains("--since=2027-01-15T08:00:00Z"))
        #expect(log.contains("--no-show-signature") && log.contains("--no-ext-diff"))
        #expect(!LocalGit.logArguments(branch: "main", since: nil).contains { $0.hasPrefix("--since") })
        #expect(LocalGit.currentBranchArguments.suffix(4) == ["symbolic-ref", "--quiet", "--short", "HEAD"])
        let subcommands = Set(["push", "fetch", "pull", "checkout", "commit", "config", "reset", "gc"])
        #expect(subcommands.isDisjoint(with: log) && subcommands.isDisjoint(with: LocalGit.currentBranchArguments))
    }

    @Test("a commit read locally first moves to the GitHub repository that reads it too")
    func mergedMovesRepository() {
        let workspace = Workspace.ID()
        let local = Evidence(
            workspaceId: workspace, repositoryId: ExternalRepository.ID(), kind: .commit, externalId: Self.first,
            title: "TASK-12", sha: Self.first, occurredAt: .distantPast, ingestedAt: .distantPast)
        var github = local
        github.id = Evidence.ID()
        github.repositoryId = ExternalRepository.ID()
        github.url = "https://github.com/a/b/commit/\(Self.first)"
        let moved = EvidenceBuilder.merged(stored: local, incoming: github)
        #expect(moved?.id == local.id && moved?.repositoryId == github.repositoryId && moved?.url == github.url)
        #expect(EvidenceBuilder.merged(stored: github, incoming: github) == nil)
    }
}
