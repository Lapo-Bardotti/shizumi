import Foundation
import ShizumiCore
import Testing

@Suite("Connected GitHub mode: evidence from the service")
struct ConnectedGitHubTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func item(
        _ kind: Evidence.Kind, _ id: String, cursor: Int64 = 1, source: String = "webhook", _ fields: JSONValue
    ) -> ConnectedEvidence {
        ConnectedEvidence(
            cursor: cursor, installationId: 7890, repositoryId: 9001, kind: kind, externalId: id,
            sourceUpdatedAt: now, source: source, needsReconcile: source == "webhook", fields: fields)
    }

    func pull(state: String = "open", source: String = "webhook") -> ConnectedEvidence {
        item(
            .pullRequest, "555", source: source,
            .object([
                "number": .number(12), "title": .string("TASK-3 login"), "state": .string(state),
                "branch": .string("feat/login"), "baseBranch": .string("main"), "sha": .string("abc123"),
                "author": .object(["id": .number(101), "login": .string("ana"), "isBot": .bool(false)]),
            ]))
    }

    func check(_ conclusion: String, id: String = "77") -> ConnectedEvidence {
        item(
            .checkRun, id,
            .object([
                "name": .string("testes"), "status": .string("completed"), "conclusion": .string(conclusion),
                "sha": .string("abc123"), "pullRequestNumbers": .array([.number(12)]),
            ]))
    }

    @Test("the service's page decodes, dates with milliseconds included")
    func decodes() throws {
        let json = """
            {"items":[{"cursor":41,"installationId":7890,"repositoryId":9001,"kind":"pullRequest","externalId":"555",
            "sourceUpdatedAt":"2026-12-04T10:00:00.123Z","ingestedAt":"2026-12-04T10:00:01.000Z","source":"webhook",
            "needsReconcile":true,"fields":{"number":12,"state":"open"}}],"nextCursor":41,"queue":{"queued":2,"dead":1}}
            """
        let page = try ConnectedEvidencePage.decode(Data(json.utf8))
        #expect(page.nextCursor == 41 && page.queue == .init(queued: 2, dead: 1))
        #expect(page.items.first?.kind == .pullRequest && page.items.first?.fields["number"]?.int == 12)
        #expect(page.items.first?.sourceUpdatedAt.timeIntervalSince1970.truncatingRemainder(dividingBy: 1) ?? 0 > 0.1)
    }

    @Test("a check of the same page goes onto its pull request; a webhook alone never says the checks are absent")
    func checksJoinTheirPull() throws {
        let alone = ConnectedBatch.make(from: [pull()], stored: [], readAt: now)
        #expect(EvidenceBuilder.summary(of: try #require(alone.pulls.first)) == .unreadable)

        let reconciled = ConnectedBatch.make(from: [pull(source: "api")], stored: [], readAt: now)
        #expect(EvidenceBuilder.summary(of: try #require(reconciled.pulls.first)) == .absent)

        let withCheck = ConnectedBatch.make(from: [pull(), check("success")], stored: [], readAt: now)
        let pull = try #require(withCheck.pulls.first)
        #expect(pull.number == 12 && pull.checks.map(\.id) == [77] && EvidenceBuilder.summary(of: pull) == .passing)
        #expect(pull.author.id == 101 && pull.headRef == "feat/login")
    }

    @Test("a check alone rebuilds its stored pull request, keeping its task reference and the other checks")
    func checkAloneUsesStoredPull() throws {
        let workspace = Workspace.ID()
        let readBefore = ConnectedBatch.make(from: [pull(), check("success")], stored: [], readAt: now)
        let stored = EvidenceBuilder.evidence(
            from: readBefore,
            repository: ExternalRepository(
                workspaceId: workspace, externalId: 9001, fullName: "ana/site", ownerAccountId: 101, isPrivate: true,
                defaultBranch: "main", createdAt: now),
            identities: [])
        #expect(stored.count == 2)

        let failing = ConnectedBatch.make(from: [check("failure", id: "78")], stored: stored, readAt: now)
        let pull = try #require(failing.pulls.first)
        #expect(Set(pull.checks.map(\.id)) == [77, 78])
        #expect(EvidenceBuilder.summary(of: pull) == .failing)
        #expect(TaskReference.numbers(in: pull.headRef, pull.title, pull.body) == [3])
    }

    @Test("commits and issues pass through; a push names no account, so the author has no id")
    func commitsAndIssues() {
        let commit = item(
            .commit, "a" + String(repeating: "0", count: 39),
            .object([
                "sha": .string("a" + String(repeating: "0", count: 39)), "branch": .string("main"),
                "message": .string("TASK-3 ajuste"), "author": .object(["login": .string("ana")]),
                "files": .array([.string("docs/a.md"), .string("src/b.swift")]),
            ]))
        let issue = item(
            .issue, "900", .object(["number": .number(4), "title": .string("Bug"), "state": .string("closed")]))
        let batch = ConnectedBatch.make(from: [commit, issue], stored: [], readAt: now)
        #expect(batch.commits.first?.author.id == nil && batch.commits.first?.author.login == "ana")
        // The push lists the files, so excluded paths apply in the connected mode too.
        #expect(batch.commits.first?.files == ["docs/a.md", "src/b.swift"])
        #expect(batch.issues.first?.isOpen == false && batch.issues.first?.number == 4)
    }
}
