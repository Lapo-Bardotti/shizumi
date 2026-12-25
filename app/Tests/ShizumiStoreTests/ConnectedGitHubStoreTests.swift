import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

extension GitHubStoreTests {
    func connectedPull(cites task: TaskItem, cursor: Int64 = 1) -> ConnectedEvidence {
        ConnectedEvidence(
            cursor: cursor, installationId: 9500, repositoryId: 9001, kind: .pullRequest, externalId: "7128",
            sourceUpdatedAt: at(10), source: "api",
            fields: .object([
                "number": .number(128), "title": .string("\(reference(task)) login"), "state": .string("open"),
                "branch": .string("feat/login"), "baseBranch": .string("main"), "sha": .string("aaa111"),
                "author": .object(["id": .number(Double(me)), "login": .string("ana")]),
            ]))
    }

    @Test("connected mode: the service's evidence goes through the same rules, once, and leaves the local window alone")
    func connectedIngest() throws {
        let (_, task, repository) = try linked()
        let first = try database.ingestConnected([connectedPull(cites: task)], in: workspace.id, now: at(20))
        #expect(first.new == 1 && first.proposed == 1)
        #expect(try snapshot().evidence.first?.taskNumbers == [task.number])
        #expect(try pending().map(\.kind) == [.review])
        // The same page pulled again is a known delivery.
        #expect(
            try database.ingestConnected([connectedPull(cites: task)], in: workspace.id, now: at(21)) == IngestResult())
        // A delivery is not a read of the repository: the local read keeps its window.
        #expect(try self.repository().syncCursor == repository.syncCursor)

        // A repository this workspace does not read is dropped without a trace.
        var stranger = connectedPull(cites: task, cursor: 2)
        stranger.repositoryId = 4242
        #expect(try database.ingestConnected([stranger], in: workspace.id, now: at(22)) == IngestResult())
    }

    @Test("connected mode declares only monitored repositories that serve a project, with their installation")
    func connectedDeclaration() throws {
        try connect(access([remote(9001, "clinica/site")]))
        #expect(try database.connectedRepositories(in: workspace.id).isEmpty)
        _ = try linked()
        #expect(
            try database.connectedRepositories(in: workspace.id)
                == [ConnectedRepository(id: 9001, installationId: 9500, fullName: "clinica/site")])
    }
}
