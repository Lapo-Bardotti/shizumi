import Foundation
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

/// Answers from a table of canned GitHub responses. Never touches the network.
final class CannedGitHub: GitHubTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: (Int, String)] = [:]
    private var seen: [URLRequest] = []

    func on(_ key: String, status: Int = 200, _ body: String = "{}") {
        lock.withLock { routes[key] = (status, body) }
    }

    var requests: [URLRequest] { lock.withLock { seen } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let key = "\(request.httpMethod ?? "GET") \(url.path())\(url.query().map { "?\($0)" } ?? "")"
        let canned = lock.withLock {
            seen.append(request)
            return routes[key]
        }
        guard let (status, body) = canned else { throw GitHubAPIError.http(599) }
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: [:]))
        return (Data(body.utf8), response)
    }
}

@MainActor
@Suite("GitHub model")
struct GitHubModelTests {
    let database: AppDatabase
    let workspace: Workspace
    let transport = CannedGitHub()
    let credentials = MemoryCredentialStore()
    let model: GitHubModel
    let undoManager = UndoManager()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    static let user = #"{"id": 101, "login": "ana", "type": "User"}"#
    static let repo =
        #"{"id": 9001, "full_name": "ana/site", "private": true, "default_branch": "main", "owner": {"id": 101, "login": "ana", "type": "User"}}"#

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
        model = GitHubModel(
            database: database, workspaceID: workspace.id, transport: transport, credentials: credentials,
            defaults: nil, now: { [now] in now })
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
        transport.on("GET /user", Self.user)
        transport.on("GET /user/repos?per_page=100", "[\(Self.repo)]")
    }

    /// A connection by pasted token, a project reading `ana/site` and a task in it.
    func connected() async throws -> (project: Project, task: TaskItem, repository: ExternalRepository) {
        await model.connect(pastedToken: "  github_pat_teste \n")
        let context = ChangeContext(now: now, source: "test")
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        var draft = TaskDraft(title: "Login")
        draft.projectId = project.id
        let task = try database.createTask(draft, in: workspace.id, context: context)
        model.refresh()
        let repository = try #require(model.snapshot.repositories.first)
        model.setMonitored(repository.id, true)
        model.bind(repository.id, to: project.id)
        return (project, task, repository)
    }

    /// Dates after `now`: evidence older than the task's last manual change says nothing new to the rules.
    func serve(pull number: Int, cites task: TaskItem) {
        transport.on("GET /repos/ana/site", Self.repo)
        transport.on("GET /repos/ana/site/commits?sha=main&per_page=100", "[]")
        transport.on(
            "GET /repos/ana/site/pulls?state=all&sort=updated&direction=desc&per_page=50",
            #"[{"id": \#(7000 + number), "number": \#(number), "title": "\#(TaskReference.text(for: task.number)) login", "state": "open", "created_at": "2027-02-01T09:00:00Z", "updated_at": "2027-02-01T09:00:00Z", "user": \#(Self.user), "head": {"ref": "feat/login", "sha": "aaa111"}, "base": {"ref": "main"}}]"#
        )
        transport.on("GET /repos/ana/site/pulls/\(number)/reviews", "[]")
        transport.on("GET /repos/ana/site/commits/aaa111/check-runs", #"{"total_count": 0, "check_runs": []}"#)
        transport.on("GET /repos/ana/site/issues?state=all&per_page=100", "[]")
    }

    @Test("a pasted token connects the account, lists its repositories and goes to the Keychain, not the database")
    func connectWithToken() async throws {
        await model.connect(pastedToken: "  github_pat_teste \n")
        let connection = try #require(model.snapshot.connections.first)
        #expect(connection.login == "ana" && connection.method == .pastedToken)
        #expect(try credentials.token(for: connection.credentialRef) == "github_pat_teste")
        let names: [String] = model.snapshot.repositories.map(\.fullName)
        #expect(names == ["ana/site"])
        #expect(model.errorMessage == nil)
        // Every request was a read.
        #expect(transport.requests.allSatisfy { $0.httpMethod == "GET" })

        await model.connect(pastedToken: "   ")
        #expect(model.errorMessage == "Cole o token antes de conectar.")
    }

    @Test("a token that can write is refused, and nothing is stored")
    func excessiveScope() async throws {
        let classic = CannedGitHub()
        classic.on("GET /user", Self.user)
        classic.on("GET /user/repos?per_page=100", "[\(Self.repo)]")
        let refusing = GitHubModel(
            database: database, workspaceID: workspace.id, transport: ScopedTransport(base: classic, scopes: "repo"),
            credentials: credentials, defaults: nil, now: { [now] in now })
        await refusing.connect(pastedToken: "ghp_classico")
        #expect(refusing.snapshot.connections.isEmpty)
        #expect(refusing.errorMessage?.contains("repo") == true)
    }

    @Test(
        "reading a project's repository records evidence and proposes; applying moves the card and undo takes it back")
    func syncAndPropose() async throws {
        let (_, task, _) = try await connected()
        serve(pull: 12, cites: task)
        await model.syncAll()
        #expect(model.snapshot.evidence(for: task.id).map(\.kind) == [.pullRequest])
        let proposal = try #require(model.snapshot.pendingProposals(for: task.id).first)
        #expect(proposal.kind == .review)
        #expect(model.snapshot.connections.first?.lastSyncAt == now)

        let before = try #require(try database.taskDetail(task.id)).task.columnId
        model.apply(proposal.id)
        #expect(try #require(try database.taskDetail(task.id)).task.columnId != before)
        undoManager.undo()
        #expect(try #require(try database.taskDetail(task.id)).task.columnId == before)
    }

    @Test("a criterion edited after a conclusion by evidence shows a proposal to reopen, and the card stays")
    func criterionChangedProposesReopen() async throws {
        let (_, task, _) = try await connected()
        serve(pull: 12, cites: task)
        let merged =
            #"{"id": 7012, "number": 12, "title": "\#(TaskReference.text(for: task.number)) login", "state": "closed", "merged_at": "2027-02-01T10:00:00Z", "merged_by": \#(Self.user), "created_at": "2027-02-01T09:00:00Z", "updated_at": "2027-02-01T10:00:00Z", "user": \#(Self.user), "head": {"ref": "feat/login", "sha": "aaa111"}, "base": {"ref": "main"}}"#
        transport.on("GET /repos/ana/site/pulls?state=all&sort=updated&direction=desc&per_page=50", "[\(merged)]")
        transport.on("GET /repos/ana/site/pulls/12", merged)
        await model.syncAll()
        let conclude = try #require(model.snapshot.pendingProposals(for: task.id).first)
        #expect(conclude.kind == .conclude)
        model.apply(conclude.id)
        let finished = try #require(try database.taskDetail(task.id)).task.columnId

        let activities = ActivitiesModel(
            database: database, workspaceID: workspace.id, defaults: nil, now: { [now] in now.addingTimeInterval(3600) }
        )
        activities.setCriteria([AcceptanceCriterion(taskId: task.id, text: "Revisão de UX", position: 0)], for: task.id)
        model.refresh()
        let reopen = try #require(model.snapshot.pendingProposals(for: task.id).first)
        #expect(reopen.kind == .reopen)
        #expect(reopen.reason == "Os critérios de aceite mudaram depois da conclusão pelo PR #12.")
        #expect(try #require(try database.taskDetail(task.id)).task.columnId == finished)
    }

    @Test("an expired token asks to reconnect and reads nothing; a missing Keychain item says so")
    func failuresAreNamed() async throws {
        _ = try await connected()
        transport.on("GET /user", status: 401, #"{"message": "Bad credentials"}"#)
        await model.syncAll()
        let connection = try #require(model.snapshot.connections.first)
        #expect(connection.status == .needsReconnect)
        #expect(connection.lastError == "O GitHub recusou o token. Conecte de novo.")

        try database.reconcile(
            connection.id, with: RemoteAccess(userId: 101, login: "ana"), context: ChangeContext(now: now, source: "t"))
        try credentials.delete(connection.credentialRef)
        model.refresh()
        await model.sync(connection.id)
        #expect(model.snapshot.connections.first?.lastError == "O token não está mais no Keychain deste Mac.")
    }

    @Test("disconnecting forgets the token and stops reading the account's repositories")
    func disconnect() async throws {
        let (project, _, _) = try await connected()
        let connection = try #require(model.snapshot.connections.first)
        #expect(model.disconnectImpact(connection.id) == (repositories: 1, projects: 1))
        model.disconnect(connection.id)
        #expect(try credentials.token(for: connection.credentialRef) == nil)
        #expect(model.snapshot.repositories.allSatisfy { !$0.isAccessible })
        #expect(model.bindableRepositories.isEmpty)
        #expect(model.policy(of: project.id).mode == .assisted)
    }

    @Test("the device flow needs the person's own client ID and never a secret")
    func deviceFlowNeedsClientID() async throws {
        await model.startDeviceFlow()
        #expect(model.device == nil)
        #expect(model.errorMessage == "Informe o Client ID do seu GitHub App para entrar pelo navegador.")

        let flow = CannedGitHub()
        flow.on(
            "POST /login/device/code",
            #"{"device_code": "d1", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 5}"#
        )
        let device = GitHubModel(
            database: database, workspaceID: workspace.id, transport: flow, credentials: credentials, defaults: nil,
            now: { [now] in now })
        device.clientID = "Iv1.exemplo"
        await device.startDeviceFlow()
        #expect(device.device?.code.userCode == "ABCD-1234")
        device.cancelDeviceFlow()
        #expect(device.device == nil)
        let body = flow.requests.compactMap(\.httpBody).map { String(decoding: $0, as: UTF8.self) }.joined()
        #expect(!body.contains("client_secret"))
    }

    @Test("a rule is previewed without effect, saved paused, and the policy is per project")
    func rulesAndPolicy() async throws {
        let (project, task, _) = try await connected()
        serve(pull: 12, cites: task)
        model.setPolicy(ProjectGitHubPolicy(mode: .observer), for: project.id)
        await model.syncAll()
        #expect(model.snapshot.pendingProposals(for: task.id).isEmpty)

        model.setPolicy(ProjectGitHubPolicy(mode: .autonomous), for: project.id)
        var rule = model.draftRule(for: project.id)
        rule.name = "PR aberto vai para revisão"
        let preview = model.preview(rule)
        #expect(preview.map(\.kind) == [.review])
        let column = try #require(try database.taskDetail(task.id)).task.columnId
        #expect(column == (try #require(try database.taskDetail(task.id)).task.columnId))
        #expect(model.save(rule))
        #expect(model.rules(of: project.id).map(\.isEnabled) == [false])
        // Filtered to tasks in progress, the preview leaves out this pending task.
        rule.taskStates = [.inProgress]
        #expect(model.preview(rule).isEmpty)
        #expect(model.save(rule))
        #expect(model.rules(of: project.id).map(\.taskStates) == [[.inProgress]])
        model.deleteRule(rule.id)
        #expect(model.rules(of: project.id).isEmpty)
    }

    @Test("a rate limit stops the sync, and nothing is asked of GitHub again before the pause ends")
    func rateLimitPauses() async throws {
        let (_, task, _) = try await connected()
        serve(pull: 12, cites: task)
        // A bare 429: no time from GitHub, so at least a minute.
        transport.on("GET /repos/ana/site", status: 429, #"{"message": "You have exceeded a secondary rate limit."}"#)
        await model.syncAll()
        let paused = try #require(model.snapshot.connections.first)
        #expect(paused.rateLimitedUntil == now.addingTimeInterval(60))
        #expect(paused.lastError == "Limite de leituras do GitHub atingido.")
        #expect(model.snapshot.evidence.isEmpty)

        let asked = transport.requests.count
        await model.syncAll()
        #expect(transport.requests.count == asked)
        #expect(model.notice?.hasPrefix("O GitHub pediu uma pausa até") == true)

        // After the pause the next sync reads, and a sync that goes through clears it.
        transport.on("GET /repos/ana/site", Self.repo)
        let later = GitHubModel(
            database: database, workspaceID: workspace.id, transport: transport, credentials: credentials,
            defaults: nil, now: { [now] in now.addingTimeInterval(61) })
        await later.syncAll()
        #expect(later.snapshot.connections.first?.rateLimitedUntil == nil)
        #expect(later.snapshot.evidence.contains { $0.number == 12 })
    }

    @Test("a binding keeps the paths it excludes, and a commit only in them is not read")
    func excludedPaths() async throws {
        let (project, task, _) = try await connected()
        var binding = try #require(model.bindings(of: project.id).first)
        binding.excludePaths = ["docs", " docs "]
        model.save(binding)
        #expect(model.bindings(of: project.id).first?.excludePaths == ["docs"])

        serve(pull: 12, cites: task)
        let cite = TaskReference.text(for: task.number)
        transport.on(
            "GET /repos/ana/site/commits?sha=main&per_page=100",
            #"[{"sha": "d1", "commit": {"message": "\#(cite) docs", "author": {"date": "2027-02-01T09:00:00Z"}}}, {"sha": "c2", "commit": {"message": "\#(cite) código", "author": {"date": "2027-02-01T09:00:00Z"}}}]"#
        )
        transport.on(
            "GET /repos/ana/site/commits/d1",
            #"{"sha": "d1", "commit": {"message": "x", "author": {}}, "files": [{"filename": "docs/a.md"}]}"#)
        transport.on(
            "GET /repos/ana/site/commits/c2",
            #"{"sha": "c2", "commit": {"message": "x", "author": {}}, "files": [{"filename": "src/a.swift"}]}"#)
        await model.syncAll()
        #expect(model.snapshot.evidence.filter { $0.kind == .commit }.compactMap(\.sha) == ["c2"])
    }

    @Test("each proposal names the policy responsible for it")
    func responsiblePolicy() async throws {
        let (project, task, _) = try await connected()
        serve(pull: 12, cites: task)
        await model.syncAll()
        let proposal = try #require(model.snapshot.pendingProposals(for: task.id).first)
        #expect(proposal.policy?.summary == "Política: modo Assistido.")

        var autonomous = ProjectGitHubPolicy(mode: .autonomous, autoConclusion: .shadow)
        #expect(
            StatusProposal.Policy(autonomous).summary == "Política: modo Autônomo; conclusão automática em modo sombra."
        )
        autonomous.autoConclusion = .off
        let rule = AutomationRule(projectId: project.id, trigger: .pullRequestOpened, version: 3, createdAt: now)
        #expect(
            StatusProposal.Policy(autonomous, rule: rule).summary
                == "Política: modo Autônomo; regra “PR aberto para a tarefa”, versão 3.")
    }

    @Test("the labelled set says what it measured and how far the threshold is")
    func labelledSetSummary() {
        func verdict(_ label: StatusProposal.Label) -> StatusProposal {
            var proposal = StatusProposal(
                workspaceId: Workspace.ID(), taskId: TaskItem.ID(), kind: .conclude, reason: "PR", evidenceIds: [],
                expectedTaskVersion: 1, idempotencyKey: UUID().uuidString, createdAt: now)
            proposal.wouldAutoConclude = true
            proposal.label = label
            return proposal
        }
        #expect(AutoConclusionReport([]).summary == "Nenhuma conclusão rotulada ainda.")
        let one = AutoConclusionReport([verdict(.done)]).summary
        #expect(one.hasPrefix("1 rotulada: ") && one.contains("Limiar pelo conjunto: 59 conclusões certas"))
        #expect(one.hasSuffix("Faltam 58."))
        #expect(AutoConclusionReport([verdict(.done), verdict(.notDone)]).summary.contains("não é atingido"))
        let enough = (1...59).map { _ in verdict(.done) }
        #expect(AutoConclusionReport(enough).summary.contains("Atingido."))
    }
}

/// Adds the classic-token scopes header to every answer of another transport.
struct ScopedTransport: GitHubTransport {
    let base: CannedGitHub
    let scopes: String

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await base.send(request)
        let url = try #require(response.url)
        let scoped = try #require(
            HTTPURLResponse(
                url: url, statusCode: response.statusCode, httpVersion: nil, headerFields: ["x-oauth-scopes": scopes]))
        return (data, scoped)
    }
}
