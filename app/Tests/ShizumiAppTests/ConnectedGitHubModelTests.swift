import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

/// The connected service, scripted. Never touches the network.
final class FakeEvidenceSource: GitHubEvidenceSource, @unchecked Sendable {
    private let lock = NSLock()
    private var pages: [Int64: ConnectedEvidencePage] = [:]
    private var declared: [[ConnectedRepository]] = []
    private var asked: [Int64] = []
    var failure: PortalTransportError?
    let baseURL: URL?

    init(baseURL: URL? = URL(string: "https://portal.example.com")) {
        self.baseURL = baseURL
    }

    func serve(after cursor: Int64, _ page: ConnectedEvidencePage) { lock.withLock { pages[cursor] = page } }
    var declarations: [[ConnectedRepository]] { lock.withLock { declared } }
    var cursors: [Int64] { lock.withLock { asked } }

    func declare(_ repositories: [ConnectedRepository]) async throws(PortalTransportError) {
        if let failure { throw failure }
        lock.withLock { declared.append(repositories) }
    }

    func evidence(after cursor: Int64, limit: Int) async throws(PortalTransportError) -> ConnectedEvidencePage {
        if let failure { throw failure }
        return lock.withLock {
            asked.append(cursor)
            return pages[cursor] ?? ConnectedEvidencePage(items: [], nextCursor: cursor)
        }
    }

    func authorizationURL() async throws(PortalTransportError) -> URL {
        if let failure { throw failure }
        return URL(string: "https://github.com/login/oauth/authorize?client_id=Iv23x&state=abc")!
    }
}

extension GitHubModelTests {
    @Test(
        "connected mode: off by default; on, it declares, pulls by cursor and proposes here; off asks the service to forget"
    )
    func connectedMode() async throws {
        let source = FakeEvidenceSource()
        let (_, task, _) = try await connected()
        #expect(!model.isConnectedMode && !model.isServiceAvailable)
        await model.syncConnected()
        #expect(source.cursors.isEmpty)

        model.evidenceSource = { source }
        let pull = ConnectedEvidence(
            cursor: 5, installationId: 1, repositoryId: 9001, kind: .pullRequest, externalId: "555",
            sourceUpdatedAt: now.addingTimeInterval(600), source: "api",
            fields: .object([
                "number": .number(12), "title": .string("\(TaskReference.text(for: task.number)) login"),
                "state": .string("open"), "branch": .string("feat/login"), "baseBranch": .string("main"),
                "sha": .string("abc123"), "author": .object(["id": .number(101), "login": .string("ana")]),
            ]))
        source.serve(after: 0, ConnectedEvidencePage(items: [pull], nextCursor: 5, queue: .init(queued: 0, dead: 2)))

        await model.setConnectedMode(true)
        #expect(model.isConnectedMode)
        // A pasted token has no installation to name, so nothing is declared for monitoring.
        #expect(source.declarations == [[]])
        #expect(source.cursors == [0])
        #expect(model.snapshot.evidence.contains { $0.kind == .pullRequest && $0.number == 12 })
        #expect(model.snapshot.pendingProposals().count == 1)
        #expect(model.connectedStatus?.contains("2 eventos falharam") == true)

        // The next pull starts where the last one ended.
        await model.syncConnected()
        #expect(source.cursors == [0, 5])

        source.failure = .unauthorized
        await model.syncConnected()
        #expect(model.connectedStatus == "O portal recusou a chave deste Mac. Nada foi lido do serviço.")

        source.failure = nil
        await model.setConnectedMode(false)
        #expect(!model.isConnectedMode && source.declarations.last == [])
        await model.syncConnected()
        #expect(source.cursors == [0, 5])
    }

    @Test("the pull position belongs to one portal address: a new or restored portal is read from the start")
    func connectedCursorPerAddress() async throws {
        let (_, _, _) = try await connected()
        let first = FakeEvidenceSource(baseURL: URL(string: "https://a.example.com"))
        first.serve(after: 0, ConnectedEvidencePage(items: [], nextCursor: 7))
        model.evidenceSource = { first }
        await model.setConnectedMode(true)
        await model.syncConnected()
        #expect(first.cursors == [0, 7])

        let other = FakeEvidenceSource(baseURL: URL(string: "https://b.example.com"))
        model.evidenceSource = { other }
        await model.syncConnected()
        #expect(other.cursors == [0])

        // Back to the first address it resumes; a changed address or key clears every position.
        model.evidenceSource = { first }
        await model.syncConnected()
        #expect(first.cursors == [0, 7, 7])
        model.resetConnectedCursors()
        await model.syncConnected()
        #expect(first.cursors == [0, 7, 7, 0])
    }

    @Test(
        "authorising in the browser asks the service for GitHub's address; the Mac never sees the secret")
    func authorizeInBrowser() async throws {
        #expect(await model.authorizationURL() == nil)
        #expect(model.connectedStatus?.hasPrefix("Configure o endereço") == true)

        let source = FakeEvidenceSource()
        model.evidenceSource = { source }
        let url = try #require(await model.authorizationURL())
        #expect(url.host() == "github.com" && url.path() == "/login/oauth/authorize")
        #expect(model.connectedStatus == "Autorize a GitHub App no navegador. O link vale por 10 minutos e uma só vez.")

        source.failure = .rejected("not_configured")
        #expect(await model.authorizationURL() == nil)
        #expect(model.connectedStatus?.contains("não tem a GitHub App configurada") == true)
    }
}
