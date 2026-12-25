import CryptoKit
import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

/// The connected mode end to end: a portal running on this Mac (`portal/`, `next dev -H 127.0.0.1` with a throwaway
/// PostgreSQL) plays the service, and this test plays GitHub by signing webhooks with the portal's secret.
/// Skipped unless `PORTAL_E2E_URL`, `PORTAL_E2E_TOKEN`, `PORTAL_E2E_WEBHOOK_SECRET` and `PORTAL_E2E_CRON_SECRET`
/// are set. Every id is made up per run, and nothing leaves 127.0.0.1.
@MainActor
@Suite("GitHub connected mode, live on this Mac")
struct GitHubConnectedLiveTests {
    nonisolated static let environment = ProcessInfo.processInfo.environment
    nonisolated static let enabled = [
        "PORTAL_E2E_URL", "PORTAL_E2E_TOKEN", "PORTAL_E2E_WEBHOOK_SECRET", "PORTAL_E2E_CRON_SECRET",
    ]
    .allSatisfy { environment[$0] != nil }

    /// Posts to the portal as GitHub or as the scheduler would. Returns the status and the JSON answer.
    func post(_ base: URL, _ path: String, headers: [String: String], body: Data = Data("{}".utf8)) async throws
        -> (Int, JSONValue?)
    {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, JSONValue(text: String(decoding: data, as: UTF8.self)))
    }

    /// A webhook delivery signed like GitHub signs it (HMAC SHA-256 of the raw body).
    func deliver(_ base: URL, event: String, id: String, _ payload: String, secret: String) async throws
        -> (Int, JSONValue?)
    {
        let body = Data(payload.utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: body, using: SymmetricKey(data: Data(secret.utf8)))
        let signature = "sha256=" + mac.map { String(format: "%02x", $0) }.joined()
        return try await post(
            base, "/api/github/webhook",
            headers: ["X-GitHub-Event": event, "X-GitHub-Delivery": id, "X-Hub-Signature-256": signature], body: body)
    }

    @Test(
        "a webhook is queued and processed, the Mac pulls it by cursor and proposes; the task itself does not change",
        .enabled(if: enabled))
    func webhookToProposal() async throws {
        let address = try #require(Self.environment["PORTAL_E2E_URL"])
        let token = try #require(Self.environment["PORTAL_E2E_TOKEN"])
        let secret = try #require(Self.environment["PORTAL_E2E_WEBHOOK_SECRET"])
        let cron = try #require(Self.environment["PORTAL_E2E_CRON_SECRET"])
        let settings = PortalSettings(baseURL: address)
        let base = try #require(settings.url)
        let portal = try #require(URLSessionPortalTransport(settings: settings, token: token))

        // This Mac: an account reaching one repository through a made-up installation, bound to a project.
        let database = try AppDatabase.inMemory()
        let now = Date()
        let workspace = try database.loadOrCreateWorkspace(now: now)
        let context = ChangeContext(now: now, source: "e2e")
        let run = Int64.random(in: 1_000_000..<9_000_000)
        let (installation, repositoryID, other) = (run, run + 1, run + 2)
        let fullName = "exemplo/live-\(run)"
        _ = try database.saveConnection(
            RemoteAccess(
                userId: 101, login: "ana",
                grants: [
                    RemoteAccess.Grant(
                        installationId: installation, ownerAccountId: 500, ownerLogin: "exemplo",
                        ownerType: .organization, permissions: ["contents": "read", "pull_requests": "read"],
                        repositories: [
                            RemoteAccess.Repository(
                                externalId: repositoryID, fullName: fullName, ownerAccountId: 500, isPrivate: true,
                                defaultBranch: "main")
                        ])
                ]), method: .deviceFlow, in: workspace.id, context: context)
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        var draft = TaskDraft(title: "Login")
        draft.projectId = project.id
        let task = try database.createTask(draft, in: workspace.id, context: context)
        let repository = try #require(try database.github(for: workspace.id).repositories.first)
        try database.setMonitored(repository.id, true)
        try database.saveBinding(
            RepositoryBinding(repositoryId: repository.id, projectId: project.id, createdAt: now), context: context)

        // GitHub itself is never called: the local transport answers nothing.
        let model = GitHubModel(
            database: database, workspaceID: workspace.id, transport: CannedGitHub(),
            credentials: MemoryCredentialStore(),
            defaults: nil, now: { Date() })
        model.evidenceSource = { portal }
        await model.setConnectedMode(true)
        #expect(model.connectedStatus?.contains("1 repositório monitorado") == true)

        // GitHub delivers: a merged pull request citing the task, the same delivery again, and one for a
        // repository nobody declared.
        let stamp = Date().addingTimeInterval(60).formatted(.iso8601)
        func merged(_ repo: Int64, _ name: String) -> String {
            #"{"action":"closed","installation":{"id":\#(installation)},"repository":{"id":\#(repo),"full_name":"\#(name)"},"pull_request":{"id":\#(repo * 10),"number":12,"title":"\#(TaskReference.text(for: task.number)) login","body":"","state":"closed","draft":false,"merged":true,"merged_at":"\#(stamp)","merged_by":{"id":101,"login":"ana","type":"User"},"head":{"ref":"feat/login","sha":"\#(String(repeating: "c", count: 40))"},"base":{"ref":"main"},"html_url":"https://github.com/\#(name)/pull/12","user":{"id":101,"login":"ana","type":"User"},"created_at":"\#(stamp)","updated_at":"\#(stamp)"}}"#
        }
        let delivery = UUID().uuidString
        let first = try await deliver(
            base, event: "pull_request", id: delivery, merged(repositoryID, fullName), secret: secret)
        #expect(first.0 == 202 && first.1?["outcome"]?.string == "queued")
        let replay = try await deliver(
            base, event: "pull_request", id: delivery, merged(repositoryID, fullName), secret: secret)
        #expect(replay.0 == 200 && replay.1?["outcome"]?.string == "duplicate")
        let stranger = try await deliver(
            base, event: "pull_request", id: UUID().uuidString, merged(other, "exemplo/outro-\(run)"), secret: secret)
        #expect(stranger.1?["outcome"]?.string == "ignored")
        let forged = try await deliver(
            base, event: "pull_request", id: UUID().uuidString, merged(repositoryID, fullName),
            secret: "guessed-secret-guessed-secret-guessed")
        #expect(forged.0 == 401)

        // The scheduler works the queue.
        let worked = try await post(base, "/api/cron/github", headers: ["Authorization": "Bearer \(cron)"])
        #expect(worked.0 == 200)
        #expect((worked.1?["queue"]?["done"]?.int ?? 0) >= 1)

        // The Mac pulls by cursor and passes it through the same rules: a proposal, never a move.
        let before = try #require(try database.taskDetail(task.id)?.task)
        await model.syncConnected()
        let evidence = model.snapshot.evidence.filter { $0.kind == .pullRequest }
        #expect(evidence.map(\.number) == [12])
        #expect(evidence.first?.state == .merged)
        let proposals = model.snapshot.pendingProposals()
        #expect(proposals.count == 1 && proposals.first?.taskId == task.id)
        let after = try #require(try database.taskDetail(task.id)?.task)
        #expect(after.columnId == before.columnId && after.finishedAt == nil)

        // Pulling again brings nothing new and changes nothing.
        await model.syncConnected()
        #expect(model.snapshot.evidence.count(where: { $0.kind == .pullRequest }) == 1)
        #expect(model.snapshot.pendingProposals().count == 1)

        // Off: the service is asked to forget these repositories.
        await model.setConnectedMode(false)
        #expect(model.connectedStatus == nil)
    }
}
