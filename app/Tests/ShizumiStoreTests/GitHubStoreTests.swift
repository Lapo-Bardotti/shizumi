import Foundation
import GRDB
import ShizumiCore
import Testing

@testable import ShizumiStore

/// Answers requests from canned responses and remembers what was asked. No test opens a socket.
final class FixtureTransport: GitHubTransport, @unchecked Sendable {
    struct Canned {
        var status = 200
        var headers: [String: String] = [:]
        var body = "{}"
    }

    private let lock = NSLock()
    private var routes: [String: Canned] = [:]
    private var seen: [URLRequest] = []

    /// `key` is the method and the URL after the host, query included: "GET /user".
    func on(_ key: String, status: Int = 200, headers: [String: String] = [:], _ body: String = "{}") {
        lock.withLock { routes[key] = Canned(status: status, headers: headers, body: body) }
    }

    var requests: [URLRequest] { lock.withLock { seen } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let path = url.path() + (url.query().map { "?\($0)" } ?? "")
        let key = "\(request.httpMethod ?? "GET") \(path)"
        let canned = lock.withLock {
            seen.append(request)
            return routes[key]
        }
        guard let canned else { throw GitHubAPIError.http(599) }
        let response = HTTPURLResponse(
            url: url, statusCode: canned.status, httpVersion: nil, headerFields: canned.headers)!
        return (Data(canned.body.utf8), response)
    }
}

@Suite("GitHub store")
struct GitHubStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let me: Int64 = 101
    let colleague: Int64 = 202

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
    }

    func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
    func context(at minutes: Double) -> ChangeContext { ChangeContext(now: at(minutes), source: "test") }

    func project(_ name: String = "Site da clínica") throws -> Project {
        try database.createProject(named: name, in: workspace.id, context: context)
    }

    func task(_ title: String, in project: Project?) throws -> TaskItem {
        var draft = TaskDraft(title: title)
        draft.projectId = project?.id
        return try database.createTask(draft, in: workspace.id, context: context)
    }

    func stored(_ id: TaskItem.ID) throws -> TaskItem { try #require(try database.taskDetail(id)).task }

    func columns() throws -> [WorkflowColumn] {
        try database.read { db in
            let workflow = try AppDatabase.defaultWorkflow(db, workspaceID: workspace.id, now: now)
            return try AppDatabase.columns(db, of: workflow.id)
        }
    }

    func column(of task: TaskItem.ID) throws -> WorkflowColumn {
        let id = try stored(task).columnId
        return try #require(try columns().first { $0.id == id })
    }

    func remote(_ id: Int64, _ name: String, owner: Int64 = 500) -> RemoteAccess.Repository {
        RemoteAccess.Repository(
            externalId: id, fullName: name, ownerAccountId: owner, isPrivate: true, defaultBranch: "main")
    }

    /// One account that reaches the given repositories through one organisation.
    func access(user: Int64 = 101, login: String = "ana", owner: Int64 = 500, _ repositories: [RemoteAccess.Repository])
        -> RemoteAccess
    {
        RemoteAccess(
            userId: user, login: login,
            grants: [
                RemoteAccess.Grant(
                    installationId: 9000 + owner, ownerAccountId: owner, ownerLogin: "clinica",
                    ownerType: .organization,
                    permissions: ["contents": "read", "pull_requests": "read"], repositories: repositories)
            ])
    }

    @discardableResult
    func connect(_ access: RemoteAccess) throws -> IntegrationConnection {
        try database.saveConnection(access, method: .deviceFlow, in: workspace.id, context: context)
    }

    func snapshot() throws -> GitHubSnapshot { try database.github(for: workspace.id) }

    func repository(_ name: String = "clinica/site") throws -> ExternalRepository {
        try #require(try snapshot().repositories.first { $0.fullName == name })
    }

    /// A connection, a project that reads `clinica/site`, and a task in it.
    func linked() throws -> (project: Project, task: TaskItem, repository: ExternalRepository) {
        try connect(access([remote(9001, "clinica/site")]))
        let project = try project()
        let task = try task("Login por passkey", in: project)
        let repository = try repository()
        try database.saveBinding(
            RepositoryBinding(repositoryId: repository.id, projectId: project.id, createdAt: now), context: context)
        return (project, task, try self.repository())
    }

    func commit(_ sha: String, _ message: String, author: Int64? = 101, branch: String = "main", at minutes: Double = 5)
        -> RemoteCommit
    {
        RemoteCommit(
            sha: sha, message: message, authoredAt: at(minutes), author: RemoteActor(id: author), branch: branch)
    }

    func pull(
        _ number: Int, cites: String, open: Bool = true, merged: Bool = false, base: String = "main",
        checks: [RemoteCheck] = [], updated: Double = 10
    ) -> RemotePull {
        RemotePull(
            id: Int64(7000 + number), number: number, title: "\(cites) login", isOpen: open, isMerged: merged,
            headRef: "feat/login", headSha: "aaa111", baseRef: base, author: RemoteActor(id: me), createdAt: at(1),
            updatedAt: at(updated), checks: checks)
    }

    func passing(at minutes: Double = 9) -> RemoteCheck {
        RemoteCheck(
            id: 1, name: "testes", status: "completed", conclusion: "success", headSha: "aaa111", updatedAt: at(minutes)
        )
    }

    @discardableResult
    func ingest(
        _ repository: ExternalRepository, commits: [RemoteCommit] = [], pulls: [RemotePull] = [],
        at minutes: Double = 20
    )
        throws -> IngestResult
    {
        try database.ingest(
            RemoteBatch(commits: commits, pulls: pulls, readAt: at(minutes)), into: repository.id, now: at(minutes))
    }

    func pending() throws -> [StatusProposal] { try snapshot().proposals.filter { $0.state == .pending } }

    func reference(_ task: TaskItem) -> String { TaskReference.text(for: task.number) }

    // MARK: Identities

    @Test("duplicate and replay: the same read twice stores one piece of evidence and proposes once")
    func duplicateAndReplay() throws {
        let (_, task, repository) = try linked()
        let batch = [pull(128, cites: reference(task))]
        let first = try ingest(repository, pulls: batch)
        #expect(first.new == 1 && first.proposed == 1)
        let again = try ingest(repository, pulls: batch, at: 30)
        #expect(again.new == 0 && again.updated == 0 && again.unchanged == 1 && again.proposed == 0)
        #expect(try snapshot().evidence.count == 1)
        #expect(try pending().map(\.kind) == [.review])

        // A rejected proposal is not made again by replaying what caused it.
        try database.rejectProposal(try #require(try pending().first).id, context: context)
        try ingest(repository, pulls: batch, at: 40)
        #expect(try pending().isEmpty)

        // The connected mode deduplicates deliveries by their ID before anything else.
        let delivery = RemoteBatch(commits: [commit("c1", "\(reference(task)) ajuste")], readAt: at(50))
        #expect(try database.ingest(delivery, into: repository.id, deliveryID: "d-1", now: at(50)).new == 1)
        #expect(try database.ingest(delivery, into: repository.id, deliveryID: "d-1", now: at(51)) == IngestResult())
    }

    @Test("out of order: a read older than the stored one changes neither the evidence nor the proposals")
    func outOfOrder() throws {
        let (_, task, repository) = try linked()
        try ingest(
            repository,
            pulls: [pull(128, cites: reference(task), open: false, merged: true, checks: [passing()], updated: 40)],
            at: 41)
        try ingest(repository, pulls: [pull(128, cites: reference(task), updated: 10)], at: 60)
        let evidence = try snapshot().evidence.filter { $0.kind == .pullRequest }
        #expect(evidence.map(\.state) == [.merged])
        #expect(try pending().map(\.kind) == [.conclude])
    }

    @Test("partial merge and several tasks: each cited task is linked, and an open pull request holds the conclusion")
    func partialMergeAndSeveralTasks() throws {
        let (project, first, repository) = try linked()
        let second = try task("Tela de recuperação", in: project)
        let both = "\(reference(first)) \(reference(second))"
        try ingest(
            repository,
            pulls: [
                pull(1, cites: both, open: false, merged: true, checks: [passing()]), pull(2, cites: reference(first)),
            ])
        let stored = try snapshot()
        let merged = try #require(stored.evidence.first { $0.number == 1 && $0.kind == .pullRequest })
        #expect(stored.tasks(of: merged.id).map(\.number) == [first.number, second.number])
        #expect(stored.evidence(for: first.id).filter { $0.kind == .pullRequest }.count == 2)
        let conclusions = stored.proposals.filter { $0.kind == .conclude }
        #expect(conclusions.count == 2)
        #expect(conclusions.first { $0.taskId == first.id }?.missing == ["Outro PR desta tarefa ainda está aberto."])
        #expect(conclusions.first { $0.taskId == second.id }?.missing == [])
    }

    @Test("revert: reopening is proposed, never done alone, and applying it keeps the history")
    func revert() throws {
        let (project, task, repository) = try linked()
        try database.savePolicy(ProjectGitHubPolicy(mode: .autonomous), for: project.id, context: context)
        for trigger in AutomationRule.Trigger.allCases {
            try database.saveRule(
                AutomationRule(projectId: project.id, trigger: trigger, isEnabled: true, createdAt: now),
                context: context)
        }
        try ingest(repository, commits: [commit("abc1234", "\(reference(task)) entrega")])
        let done = try #require(try columns().first { $0.semanticStatus == .finished })
        try database.moveTasks([task.id], to: done.id, context: context(at: 30))

        try ingest(repository, commits: [commit("fff0000", "Revert\n\nThis reverts commit abc1234.", at: 60)], at: 61)
        let proposal = try #require(try pending().first)
        #expect(proposal.kind == .reopen)
        #expect(try column(of: task.id).semanticStatus == .finished)

        try database.applyProposal(proposal.id, context: context(at: 70))
        let reopened = try stored(task.id)
        #expect(try column(of: task.id).semanticStatus == .active)
        #expect(reopened.cycle == 2)
        let history = try #require(try database.taskDetail(task.id)).history
        #expect(history.count == 4)
    }

    @Test("criterion changed: a task closed by evidence gets a proposal to reopen it, and nothing moves by itself")
    func criterionChanged() throws {
        let (_, task, repository) = try linked()
        let criterion = AcceptanceCriterion(taskId: task.id, text: "Testes passam", isMet: true, position: 0)
        try database.setCriteria([criterion], for: task.id, context: context)
        try ingest(repository, pulls: [pull(1, cites: reference(task), open: false, merged: true, checks: [passing()])])
        let conclude = try #require(try pending().first)
        try database.applyProposal(conclude.id, context: context(at: 30))
        #expect(try column(of: task.id).semanticStatus == .finished)

        // Marking or rewriting nothing new proposes nothing.
        try database.setCriteria([criterion], for: task.id, context: context(at: 40))
        #expect(try pending().isEmpty)

        let added = AcceptanceCriterion(taskId: task.id, text: "Revisão de UX", position: 1)
        try database.setCriteria([criterion, added], for: task.id, context: context(at: 50))
        let reopen = try #require(try pending().first)
        #expect(reopen.kind == .reopen && reopen.reason.contains("critérios"))
        #expect(try column(of: task.id).semanticStatus == .finished)
        let log = try database.read { db in
            try ActionLogEntry.filter(Column("entityId") == task.id.description).fetchAll(db).map(\.action)
        }
        // The first criterion and the added one; saving the same list again was a plain edit.
        #expect(log.filter { $0 == "task.criteria.change" }.count == 2)

        // Refused, it stays refused; the next change asks again.
        try database.rejectProposal(reopen.id, context: context(at: 55))
        #expect(try pending().isEmpty)
        try database.setCriteria(
            [criterion, AcceptanceCriterion(taskId: task.id, text: "Revisão de UX e acessibilidade", position: 1)],
            for: task.id, context: context(at: 60))
        let again = try #require(try pending().first)
        try database.applyProposal(again.id, context: context(at: 70))
        #expect(try column(of: task.id).semanticStatus == .active)
    }

    @Test("wrong link: a citation of a task of another project links nothing; the person can link by hand")
    func wrongLink() throws {
        let (_, _, repository) = try linked()
        let other = try project("Livro")
        let foreign = try task("Capítulo 3", in: other)
        try ingest(repository, pulls: [pull(5, cites: reference(foreign)), pull(6, cites: "TASK-999")])
        var stored = try snapshot()
        #expect(stored.links.isEmpty)
        #expect(stored.unlinkedEvidence.count == 2)
        #expect(stored.proposals.isEmpty)

        let evidence = try #require(stored.unlinkedEvidence.first { $0.number == 5 })
        try database.linkEvidence(evidence.id, to: foreign.id, context: context)
        stored = try snapshot()
        #expect(stored.links.map(\.origin) == [.manual])
        #expect(stored.pendingProposals(for: foreign.id).map(\.kind) == [.review])
        try database.unlinkEvidence(evidence.id, from: foreign.id, context: context)
        #expect(try snapshot().links.isEmpty)
        #expect(try pending().isEmpty)
    }

    @Test("edit conflict: a card the person moved after the evidence is not moved by an older proposal")
    func editConflict() throws {
        let (_, task, repository) = try linked()
        try ingest(repository, pulls: [pull(128, cites: reference(task), updated: 10)])
        let proposal = try #require(try pending().first)
        let active = try #require(try columns().first { $0.semanticStatus == .active && !$0.isReviewStage })
        try database.moveTasks([task.id], to: active.id, context: context(at: 30))

        #expect(throws: GitHubError.proposalOutdated) {
            try database.applyProposal(proposal.id, context: context(at: 31))
        }
        #expect(try column(of: task.id).id == active.id)
        #expect(try snapshot().proposals.isEmpty)

        // Undo refuses once the task changed after the applied proposal.
        try ingest(repository, pulls: [pull(128, cites: reference(task), updated: 40)], at: 41)
        let fresh = try #require(try pending().first)
        try database.applyProposal(fresh.id, context: context(at: 42))
        #expect(try column(of: task.id).isReviewStage)
        try database.updateTask(task.id, context: context(at: 43)) { $0.title = "Login por passkey, revisado" }
        #expect(throws: GitHubError.cannotUndo) { try database.undoProposal(fresh.id, context: context(at: 44)) }
    }

    // MARK: Connected mode

    @Test("two personal accounts and two organisations at once, each with its own grants")
    func severalConnections() throws {
        func full(_ user: Int64, _ login: String, org: Int64, _ repositories: [RemoteAccess.Repository]) -> RemoteAccess
        {
            RemoteAccess(
                userId: user, login: login,
                grants: [
                    RemoteAccess.Grant(
                        ownerAccountId: user, ownerLogin: login, ownerType: .user,
                        repositories: [remote(user * 10, "\(login)/notas", owner: user)]),
                    RemoteAccess.Grant(
                        installationId: org, ownerAccountId: org, ownerLogin: "org\(org)", ownerType: .organization,
                        repositories: repositories),
                ])
        }
        try connect(full(101, "ana", org: 500, [remote(9001, "clinica/site")]))
        try connect(full(303, "ana-trabalho", org: 600, [remote(9002, "editora/livro", owner: 600)]))
        let stored = try snapshot()
        #expect(stored.connections.map(\.login) == ["ana", "ana-trabalho"])
        #expect(stored.grants.count == 4)
        #expect(stored.repositories.count == 4)
        #expect(stored.repositories.allSatisfy { $0.isAccessible })
        // Each authenticated account is an identity of the person, verified by that authentication.
        #expect(stored.identities.map(\.verification) == [.account, .account])
        // Connecting the same account again does not create a second connection.
        try connect(full(101, "ana", org: 500, [remote(9001, "clinica/site")]))
        #expect(try snapshot().connections.count == 2)
    }

    @Test("a grant waiting for an administrator, or suspended, gives no access; a token that can write is refused")
    func pendingApprovalAndScopes() throws {
        var waiting = access([])
        waiting.grants[0].status = .pendingApproval
        try connect(waiting)
        #expect(try snapshot().grants.map(\.status) == [.pendingApproval])
        #expect(try snapshot().repositories.isEmpty)

        var suspended = access([remote(9001, "clinica/site")])
        suspended.grants[0].status = .suspended
        try connect(suspended)
        let repository = try repository()
        #expect(!repository.isAccessible)
        let project = try project()
        #expect(throws: GitHubError.notAuthorized) {
            try database.saveBinding(
                RepositoryBinding(repositoryId: repository.id, projectId: project.id, createdAt: now), context: context)
        }

        var classic = access(user: 404, login: "antiga", [])
        classic.scopes = ["read:user", "repo"]
        #expect(throws: GitHubError.excessiveScope(["repo"])) { try connect(classic) }
        #expect(try snapshot().connections.count == 1)
    }

    @Test("the same repository serving two projects keeps one piece of evidence and routes it by task")
    func sameRepositoryTwoProjects() throws {
        let (_, first, repository) = try linked()
        let book = try project("Livro")
        let second = try task("Capa", in: book)
        try database.saveBinding(
            RepositoryBinding(repositoryId: repository.id, projectId: book.id, createdAt: now), context: context)
        // A second connection that reaches the same repository adds access, not a second repository.
        try connect(access(user: 303, login: "ana-trabalho", [remote(9001, "clinica/site")]))
        #expect(try snapshot().repositories.count == 1)

        try ingest(
            repository, commits: [commit("a1", "\(reference(first)) login"), commit("b2", "\(reference(second)) capa")])
        let stored = try snapshot()
        #expect(stored.evidence.count == 2)
        #expect(stored.evidence(for: first.id).map(\.externalId) == ["a1"])
        #expect(stored.evidence(for: second.id).map(\.externalId) == ["b2"])
        #expect(stored.evidence(in: book.id).map(\.externalId) == ["b2"])
    }

    @Test("a renamed or transferred repository keeps its row, its bindings and its evidence, by GitHub's ID")
    func renamedRepository() throws {
        let (_, task, repository) = try linked()
        try ingest(repository, commits: [commit("a1", "\(reference(task)) login")])
        try database.reconcile(
            try #require(try snapshot().connections.first).id, with: access([remote(9001, "clinica/site-novo")]),
            context: context)
        let stored = try snapshot()
        #expect(stored.repositories.map(\.fullName) == ["clinica/site-novo"])
        #expect(stored.repositories[0].id == repository.id)
        #expect(stored.bindings.count == 1)
        #expect(stored.evidence(for: task.id).count == 1)
        let renames = try database.read { db in
            try ActionLogEntry.filter(Column("action") == "github.repository.rename").fetchCount(db)
        }
        #expect(renames == 1)
    }

    @Test("revoking one connection withdraws only what depended on it, and a late read for it is refused")
    func revocationAndReplayAfterIt() throws {
        let (_, task, repository) = try linked()
        let work = try connect(
            access(user: 303, login: "ana-trabalho", owner: 600, [remote(9002, "editora/livro", owner: 600)]))
        try ingest(repository, pulls: [pull(128, cites: reference(task))])
        #expect(try pending().count == 1)
        let personal = try #require(try snapshot().connections.first { $0.login == "ana" })
        let impact = try database.disconnectImpact(personal.id)
        #expect(impact.repositories == 1 && impact.projects == 1)

        #expect(try database.disconnect(personal.id, context: context) == personal.credentialRef)
        let stored = try snapshot()
        #expect(stored.connections.first { $0.id == personal.id }?.status == .revoked)
        #expect(stored.connections.first { $0.id == work.id }?.status == .active)
        #expect(stored.repositories.first { $0.fullName == "editora/livro" }?.isAccessible == true)
        // Nothing read through the revoked connection is shown or left pending.
        #expect(stored.evidence.isEmpty)
        #expect(stored.links.isEmpty)
        #expect(stored.proposals.isEmpty)
        let canceled = try database.read { db in
            try StatusProposal.filter(Column("state") == StatusProposal.State.canceled.rawValue).fetchCount(db)
        }
        #expect(canceled == 1)
        #expect(throws: GitHubError.notAuthorized) {
            try ingest(repository, pulls: [pull(129, cites: reference(task))])
        }
    }

    @Test("an expired token keeps what was read and suspends changes; a removed installation ends its access")
    func expiredTokenAndRemovedInstallation() throws {
        let (_, task, repository) = try linked()
        try ingest(repository, pulls: [pull(128, cites: reference(task))])
        let connection = try #require(try snapshot().connections.first)
        try database.markConnection(connection.id, status: .needsReconnect, error: "Token expirado", context: context)
        #expect(try snapshot().evidence.count == 1)
        let proposal = try #require(try pending().first)
        #expect(throws: GitHubError.notAuthorized) { try database.applyProposal(proposal.id, context: context(at: 30)) }
        #expect(throws: GitHubError.notAuthorized) {
            try ingest(repository, pulls: [pull(129, cites: reference(task))])
        }

        // GitHub stops listing the installation: its grant is revoked here too.
        try database.reconcile(connection.id, with: RemoteAccess(userId: me, login: "ana"), context: context)
        let stored = try snapshot()
        #expect(stored.connections[0].status == .active)
        #expect(stored.grants.map(\.status) == [.revoked])
        #expect(!stored.repositories[0].isAccessible)
        #expect(stored.evidence.isEmpty)

        // A token that answers for another account is never accepted for this connection.
        #expect(throws: GitHubError.identityMismatch) {
            try database.reconcile(connection.id, with: RemoteAccess(userId: colleague, login: "bia"), context: context)
        }
    }

    @Test("identity: ambiguous authors are not attributed, a correction is audited, and scope by project holds")
    func identities() throws {
        let (project, task, repository) = try linked()
        let unknown = RemoteCommit(
            sha: "u1", message: "\(reference(task)) ajuste", authoredAt: at(5), author: RemoteActor(),
            authorEmail: "ana@pessoal.example", branch: "main")
        let bot = RemoteCommit(
            sha: "b1", message: "\(reference(task)) bump", authoredAt: at(6),
            author: RemoteActor(id: 9, login: "dependabot[bot]"), branch: "main")
        try ingest(
            repository, commits: [unknown, bot, commit("t1", "\(reference(task)) da equipe", author: colleague, at: 7)])
        func attribution(_ sha: String) throws -> Attribution? {
            try snapshot().evidence.first { $0.externalId == sha }?.attribution
        }
        #expect(try attribution("u1") == .ambiguous)
        #expect(try attribution("b1") == .bot)
        #expect(try attribution("t1") == .team)

        // An alias scoped to another project says nothing here; scoped to this one, it counts.
        let other = try self.project("Livro")
        var alias = DeveloperIdentity(
            workspaceId: workspace.id, projectId: other.id, emailAlias: "ana@pessoal.example", verification: .confirmed,
            createdAt: now)
        try database.saveIdentity(alias, context: context)
        #expect(try attribution("u1") == .ambiguous)
        alias.projectId = project.id
        try database.saveIdentity(alias, context: context)
        #expect(try attribution("u1") == .own)
        try database.removeIdentity(alias.id, context: context)
        #expect(try attribution("u1") == .ambiguous)
        #expect(throws: GitHubError.emptyIdentity) {
            try database.saveIdentity(
                DeveloperIdentity(workspaceId: workspace.id, verification: .confirmed, createdAt: now), context: context
            )
        }

        let evidence = try #require(try snapshot().evidence.first { $0.externalId == "t1" })
        try database.correctAttribution(evidence.id, to: .coauthored, context: context)
        try ingest(
            repository, commits: [commit("t1", "\(reference(task)) da equipe", author: colleague, at: 7)], at: 40)
        let corrected = try #require(try snapshot().evidence.first { $0.externalId == "t1" })
        #expect(corrected.attribution == .coauthored && corrected.attributionBasis == .corrected)
        let log = try database.read { db in
            try ActionLogEntry.filter(Column("action") == "github.attribution.correct").fetchAll(db)
        }
        #expect(log.map(\.diff) == [#"{"attribution":["team","coauthored"]}"#])
    }

    @Test("isolation: a repository of one workspace is never bound, linked or shown in another")
    func isolation() throws {
        let (_, task, repository) = try linked()
        try ingest(repository, commits: [commit("a1", "\(reference(task)) login")])
        // A second workspace, as a second client would have.
        let other = Workspace(createdAt: now)
        let foreign = try database.write("test.foreignWorkspace") { db -> (Project, TaskItem) in
            try other.insert(db)
            let workflow = try AppDatabase.defaultWorkflow(db, workspaceID: other.id, now: now)
            let project = Project(workspaceId: other.id, name: "Outro cliente", workflowId: workflow.id, createdAt: now)
            try project.insert(db)
            let column = try AppDatabase.columns(db, of: workflow.id)[0]
            let twin = TaskItem(
                workspaceId: other.id, number: task.number, projectId: project.id, columnId: column.id,
                title: "Mesmo número", createdAt: now)
            try twin.insert(db)
            return (project, twin)
        }
        #expect(throws: GitHubError.notAuthorized) {
            try database.saveBinding(
                RepositoryBinding(repositoryId: repository.id, projectId: foreign.0.id, createdAt: now),
                context: context)
        }
        let evidence = try #require(try snapshot().evidence.first)
        #expect(throws: GitHubError.notAuthorized) {
            try database.linkEvidence(evidence.id, to: foreign.1.id, context: context)
        }
        // The same task number in the other workspace was not linked by the reference.
        #expect(try snapshot().links.map(\.taskId) == [task.id])
        let theirs = try database.github(for: other.id)
        #expect(theirs.connections.isEmpty && theirs.repositories.isEmpty && theirs.evidence.isEmpty)
    }

    @Test("branch filters: commits count only on branches the project reads; a merge elsewhere is named as a gap")
    func branchFilters() throws {
        let (project, task, repository) = try linked()
        try ingest(repository, commits: [commit("d1", "\(reference(task)) experimento", branch: "develop")])
        #expect(try snapshot().links.isEmpty)
        #expect(try snapshot().unlinkedEvidence.count == 1)

        try database.saveBinding(
            RepositoryBinding(
                repositoryId: repository.id, projectId: project.id, branches: ["main", " develop "],
                targetBranches: ["release"], createdAt: now),
            context: context)
        #expect(try snapshot().bindings.map(\.branches) == [["main", "develop"]])
        #expect(try snapshot().links.count == 1)
        #expect(
            try database.syncTargets(for: try #require(try snapshot().connections.first).id).map(\.branches) == [
                ["develop", "main"]
            ])

        try ingest(
            repository, pulls: [pull(1, cites: reference(task), open: false, merged: true, checks: [passing()])], at: 30
        )
        let conclusion = try #require(try pending().first { $0.kind == .conclude })
        #expect(conclusion.missing == ["O merge foi para main, que não é um branch de destino do projeto."])

        try database.removeBinding(try #require(try snapshot().bindings.first).id, context: context)
        #expect(try snapshot().links.isEmpty)
        #expect(try pending().isEmpty)
    }

    // MARK: Policy and automation

    @Test("project modes: off links nothing, observer keeps evidence only, assisted proposes")
    func projectModes() throws {
        let (project, task, repository) = try linked()
        try database.savePolicy(ProjectGitHubPolicy(mode: .off), for: project.id, context: context)
        try ingest(repository, commits: [commit("a1", "\(reference(task)) login")])
        #expect(try snapshot().links.isEmpty)
        try database.savePolicy(ProjectGitHubPolicy(mode: .observer), for: project.id, context: context)
        #expect(try snapshot().links.count == 1)
        #expect(try pending().isEmpty)
        try database.savePolicy(ProjectGitHubPolicy(mode: .assisted), for: project.id, context: context)
        #expect(try pending().map(\.kind) == [.start])
        #expect(try snapshot().policies[project.id]?.mode == .assisted)
    }

    @Test("an active rule of an autonomous project applies a non-terminal change, records it and can be undone")
    func automationAppliesAndUndoes() throws {
        let (project, task, repository) = try linked()
        try database.savePolicy(ProjectGitHubPolicy(mode: .autonomous), for: project.id, context: context)
        var rule = try database.saveRule(
            AutomationRule(projectId: project.id, name: "Commit inicia", trigger: .commitReferenced, createdAt: now),
            context: context)
        // Written but not enabled: the preview says what it would do, and nothing happens.
        try ingest(repository, commits: [commit("a1", "\(reference(task)) login")])
        #expect(try pending().map(\.kind) == [.start])
        #expect(try database.previewRule(rule).map(\.taskId) == [task.id])
        #expect(try column(of: task.id).semanticStatus == .notStarted)

        rule.isEnabled = true
        rule = try database.saveRule(rule, context: context)
        #expect(rule.version == 2)
        let second = try self.task("Recuperar senha", in: project)
        let result = try ingest(repository, commits: [commit("b2", "\(reference(second)) começa")], at: 30)
        #expect(result.applied == 1)
        #expect(try column(of: second.id).semanticStatus == .active)
        let applied = try #require(try snapshot().proposals.first { $0.taskId == second.id })
        #expect(applied.state == .applied && applied.ruleId == rule.id && applied.decidedBy == .automation)
        // The responsible policy stays as it was when the rule acted, even after the rule changes or goes.
        #expect(applied.policy?.mode == .autonomous && applied.policy?.rule?.name == "Commit inicia")
        #expect(applied.policy?.rule?.version == 2)
        #expect(try pending().first { $0.taskId == task.id }?.policy?.rule == nil)
        let moves = try #require(try database.taskDetail(second.id)).history
        #expect(moves.first?.actor == .automation)
        // What was already decided is not in the preview any more.
        #expect(try database.previewRule(rule).map(\.taskId) == [task.id])

        try database.undoProposal(applied.id, context: context(at: 40))
        #expect(try column(of: second.id).semanticStatus == .notStarted)
        // Replaying the same evidence does not apply the undone change again.
        #expect(try ingest(repository, commits: [commit("b2", "\(reference(second)) começa")], at: 50).applied == 0)
        #expect(try column(of: second.id).semanticStatus == .notStarted)

        try database.deleteRule(rule.id, context: context)
        #expect(try snapshot().proposals.first { $0.id == applied.id }?.policy?.rule?.name == "Commit inicia")
    }

    @Test("a rule filtered by task state leaves the other states to the person; states are stored in order")
    func automationStateFilter() throws {
        let (project, task, repository) = try linked()
        try database.savePolicy(ProjectGitHubPolicy(mode: .autonomous), for: project.id, context: context)
        let rule = try database.saveRule(
            AutomationRule(
                projectId: project.id, trigger: .pullRequestOpened, taskStates: [.inProgress, .done, .inProgress],
                isEnabled: true, createdAt: now), context: context)
        #expect(rule.taskStates == [.inProgress])
        #expect(try snapshot().rules.first?.taskStates == [.inProgress])

        // Pending, not in progress: the rule does not act and the proposal waits.
        try ingest(repository, pulls: [pull(1, cites: reference(task))])
        #expect(try column(of: task.id).semanticStatus == .notStarted)
        let waiting = try #require(try pending().first)
        #expect(
            waiting.kind == .review && waiting.policy == StatusProposal.Policy(ProjectGitHubPolicy(mode: .autonomous)))

        let started = try self.task("Em andamento", in: project)
        let active = try #require(try columns().first { $0.semanticStatus == .active && !$0.isReviewStage })
        try database.moveTasks([started.id], to: active.id, context: context(at: 1))
        #expect(try ingest(repository, pulls: [pull(2, cites: reference(started), updated: 12)], at: 25).applied == 1)
        #expect(try column(of: started.id).isReviewStage)
    }

    @Test("no rule concludes a task, a paused rule waits, and a workflow without a review stage keeps the proposal")
    func automationLimits() throws {
        let (project, task, repository) = try linked()
        try database.savePolicy(ProjectGitHubPolicy(mode: .autonomous), for: project.id, context: context)
        let review = try database.saveRule(
            AutomationRule(projectId: project.id, trigger: .pullRequestOpened, isEnabled: true, createdAt: now),
            context: context)
        // A merge with every gate met still waits for the person.
        try ingest(repository, pulls: [pull(1, cites: reference(task), open: false, merged: true, checks: [passing()])])
        #expect(try pending().map(\.kind) == [.conclude])
        #expect(try column(of: task.id).semanticStatus == .notStarted)

        // The project's own workflow, with its review stage turned into a plain column.
        let custom = try database.customWorkflow(for: project.id, context: context)
        let plain = try database.read { db in try AppDatabase.columns(db, of: custom.id) }.map { column in
            var column = column
            column.isReviewStage = false
            return column
        }
        try database.saveColumns(plain, of: custom.id, context: context)
        let second = try self.task("Sem etapa de revisão", in: project)
        #expect(try ingest(repository, pulls: [pull(2, cites: reference(second))], at: 30).applied == 0)
        #expect(try pending().contains { $0.taskId == second.id && $0.kind == .review })
        #expect(throws: GitHubError.noMatchingStage) {
            try database.applyProposal(
                try #require(try pending().first { $0.taskId == second.id }).id, context: context(at: 31))
        }

        // A rule can only name a repository its project reads.
        #expect(throws: GitHubError.invalidRule) {
            try database.saveRule(
                AutomationRule(
                    projectId: project.id, trigger: .checkFailed, repositoryId: ExternalRepository.ID(), createdAt: now),
                context: context)
        }
        try database.deleteRule(review.id, context: context)
        #expect(try snapshot().rules.isEmpty)
    }

    // MARK: Client, with fixtures in GitHub's documented shapes

    static let user = #"{"id": 101, "login": "ana", "type": "User"}"#
    static let org = #"{"id": 500, "login": "clinica", "type": "Organization"}"#
    static let repo =
        #"{"id": 9001, "full_name": "clinica/site", "private": true, "default_branch": "main", "owner": \#(org)}"#

    func client(_ transport: FixtureTransport) -> GitHubClient {
        GitHubClient(transport: transport, token: "ghu_teste")
    }

    @Test("access: installations and their repositories become grants; a suspended one lists nothing")
    func clientAccess() async throws {
        let transport = FixtureTransport()
        transport.on("GET /user", Self.user)
        transport.on(
            "GET /user/installations",
            #"{"total_count": 2, "installations": [{"id": 77, "account": \#(Self.org), "suspended_at": null, "permissions": {"contents": "read", "pull_requests": "read"}}, {"id": 78, "account": {"id": 600, "login": "editora", "type": "Organization"}, "suspended_at": "2026-11-01T10:00:00Z", "permissions": {}}]}"#
        )
        transport.on("GET /user/installations/77/repositories", #"{"total_count": 1, "repositories": [\#(Self.repo)]}"#)
        let access = try await client(transport).access(method: .deviceFlow)
        #expect(access.userId == 101 && access.login == "ana")
        #expect(access.scopes == nil)
        #expect(access.grants.map(\.status) == [.active, .suspended])
        #expect(access.grants[0].repositories == [remote(9001, "clinica/site")])
        #expect(access.grants[0].permissions == ["contents": "read", "pull_requests": "read"])
        // Read-only towards GitHub: every request is a GET to the API host, with the token as a bearer.
        #expect(transport.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.host() == "api.github.com" })
        #expect(transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer ghu_teste" })

        // A pasted token lists repositories directly, and a classic one reports its scopes.
        let pasted = FixtureTransport()
        pasted.on("GET /user", headers: ["x-oauth-scopes": "read:user, repo"], Self.user)
        pasted.on("GET /user/repos?per_page=100", "[\(Self.repo)]")
        let classic = try await client(pasted).access(method: .pastedToken)
        #expect(classic.excessiveScopes == ["repo"])
        #expect(classic.grants.map(\.ownerAccountId) == [500])
        #expect(classic.grants[0].installationId == nil)
    }

    @Test(
        "a read of a repository decodes commits, pull requests, reviews and checks, following pages on the API host only"
    )
    func clientBatch() async throws {
        let transport = FixtureTransport()
        let target = SyncTarget(
            repository: ExternalRepository(
                workspaceId: workspace.id, externalId: 9001, fullName: "clinica/site", ownerAccountId: 500,
                isPrivate: true, defaultBranch: "main", createdAt: now),
            branches: ["main"], paths: [])
        transport.on("GET /repos/clinica/site", Self.repo)
        transport.on(
            "GET /repos/clinica/site/commits?sha=main&per_page=100",
            headers: [
                "link":
                    #"<https://api.github.com/repositories/9001/commits?page=2>; rel="next", <https://api.github.com/x>; rel="last""#
            ],
            #"[{"sha": "AAA111", "html_url": "https://github.com/clinica/site/commit/aaa111", "commit": {"message": "TASK-7 login\n\nCo-authored-by: Bia <bia@clinica.example>", "author": {"name": "Ana", "email": "ana@clinica.example", "date": "2026-12-01T12:00:00Z"}}, "author": \#(Self.user), "committer": {"id": 19864447, "login": "web-flow", "type": "User"}}]"#
        )
        transport.on(
            "GET /repositories/9001/commits?page=2",
            headers: ["link": #"<https://evil.example/steal>; rel="next""#],
            #"[{"sha": "bbb222", "commit": {"message": "sem conta", "author": {"email": "x@y.example", "date": "2026-12-01T13:00:00Z"}}, "author": null, "committer": null}]"#
        )
        let pullJSON =
            #"{"id": 7128, "number": 128, "title": "Login TASK-7", "body": null, "state": "closed", "draft": false, "merged_at": "2026-12-02T10:00:00Z", "merge_commit_sha": "ccc333", "html_url": "https://github.com/clinica/site/pull/128", "created_at": "2026-12-01T09:00:00Z", "updated_at": "2026-12-02T10:00:00Z", "user": \#(Self.user), "head": {"ref": "feat/login", "sha": "aaa111"}, "base": {"ref": "main"}"#
        transport.on(
            "GET /repos/clinica/site/pulls?state=all&sort=updated&direction=desc&per_page=50", "[\(pullJSON)}]")
        transport.on(
            "GET /repos/clinica/site/pulls/128",
            #"\#(pullJSON), "merged": true, "merged_by": {"id": 202, "login": "bia", "type": "User"}}"#)
        transport.on(
            "GET /repos/clinica/site/pulls/128/reviews",
            #"[{"id": 1, "user": {"id": 202, "login": "bia", "type": "User"}, "state": "APPROVED", "submitted_at": "2026-12-02T09:00:00Z"}, {"id": 2, "user": null, "state": "PENDING"}]"#
        )
        transport.on(
            "GET /repos/clinica/site/commits/aaa111/check-runs",
            #"{"total_count": 1, "check_runs": [{"id": 5, "name": "testes", "status": "completed", "conclusion": "success", "head_sha": "aaa111", "started_at": "2026-12-01T12:01:00Z", "completed_at": "2026-12-01T12:05:00Z"}]}"#
        )
        transport.on(
            "GET /repos/clinica/site/issues?state=all&per_page=100",
            #"[{"id": 31, "number": 12, "title": "Erro no login TASK-7", "state": "open", "created_at": "2026-12-01T08:00:00Z", "updated_at": "2026-12-01T08:00:00Z", "user": \#(Self.user)}, {"id": 32, "number": 128, "title": "Login", "state": "closed", "created_at": "2026-12-01T09:00:00Z", "updated_at": "2026-12-02T10:00:00Z", "user": \#(Self.user), "pull_request": {"url": "x"}}]"#
        )

        let batch = try await client(transport).batch(for: target, since: nil, now: now)
        #expect(batch.commits.map(\.sha) == ["AAA111", "bbb222"])
        #expect(batch.commits[0].author.id == 101)
        #expect(batch.commits[1].author.id == nil)
        let pull = try #require(batch.pulls.first)
        #expect(pull.isMerged && !pull.isOpen && pull.mergedBy?.id == 202)
        #expect(pull.reviews.map(\.state) == ["APPROVED"])
        #expect(pull.checks.map(\.conclusion) == ["success"])
        #expect(batch.issues.map(\.number) == [12])
        // The link to another host was not followed, and nothing but GETs left the client.
        #expect(transport.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.host() == "api.github.com" })

        let evidence = EvidenceBuilder.evidence(from: batch, repository: target.repository, identities: [])
        let kinds: [Evidence.Kind] = evidence.map(\.kind)
        #expect(kinds == [.commit, .commit, .pullRequest, .review, .checkRun, .issue])
        #expect(evidence[2].checkSummary == .passing)
        #expect(evidence[0].taskNumbers == [7] && evidence[0].coAuthors == ["bia@clinica.example"])
    }

    @Test("excluded paths: a commit that only changes excluded files is not stored; files are read only when needed")
    func excludedPaths() async throws {
        let (_, task, repository) = try linked()
        var binding = try #require(try snapshot().bindings.first)
        #expect(try database.syncTargets(for: try #require(try snapshot().connections.first).id)[0].needsFiles == false)
        binding.excludePaths = [" docs/ ", "docs/ ", ""]
        try database.saveBinding(binding, context: context)
        #expect(try snapshot().bindings.first?.excludePaths == ["docs/"])
        let connection = try #require(try snapshot().connections.first)
        #expect(try database.syncTargets(for: connection.id)[0].needsFiles)

        let cite = reference(task)
        var onlyDocs = commit("d1", "\(cite) docs")
        onlyDocs.files = ["docs/a.md", "docs/guia/b.md"]
        var mixed = commit("d2", "\(cite) código e docs")
        mixed.files = ["src/login.swift", "docs/a.md"]
        let unknown = commit("d3", "\(cite) sem lista")
        try ingest(repository, commits: [onlyDocs, mixed, unknown])
        let shas = try snapshot().evidence.compactMap(\.sha).sorted()
        #expect(shas == ["d2", "d3"])

        // The client asks for each commit's files only when a binding excludes paths.
        let transport = FixtureTransport()
        transport.on("GET /repos/clinica/site", Self.repo)
        transport.on(
            "GET /repos/clinica/site/commits?sha=main&per_page=100",
            #"[{"sha": "e1", "commit": {"message": "x", "author": {"date": "2026-12-01T12:00:00Z"}}}]"#)
        transport.on(
            "GET /repos/clinica/site/commits/e1",
            #"{"sha": "e1", "commit": {"message": "x", "author": {"date": "2026-12-01T12:00:00Z"}}, "files": [{"filename": "docs/x.md"}]}"#
        )
        transport.on("GET /repos/clinica/site/pulls?state=all&sort=updated&direction=desc&per_page=50", "[]")
        transport.on("GET /repos/clinica/site/issues?state=all&per_page=100", "[]")
        var target = try #require(try database.syncTargets(for: connection.id).first)
        let read = try await client(transport).batch(for: target, since: nil, now: now)
        #expect(read.commits.first?.files == ["docs/x.md"])
        let before = transport.requests.count
        target.needsFiles = false
        let unread = try await client(transport).batch(for: target, since: nil, now: now)
        #expect(unread.commits.first?.files == nil)
        #expect(!transport.requests.dropFirst(before).contains { $0.url?.path() == "/repos/clinica/site/commits/e1" })
    }

    @Test("rate limits follow GitHub's order: retry-after, then the reset of a spent quota, then a minute")
    func clientRateLimits() async throws {
        func refusal(_ status: Int, _ headers: [String: String], _ body: String = "{}") async -> GitHubAPIError? {
            let transport = FixtureTransport()
            transport.on("GET /user", status: status, headers: headers, body)
            do {
                _ = try await client(transport).access(method: .pastedToken)
                return nil
            } catch {
                return error as? GitHubAPIError
            }
        }
        // retry-after wins over a reset GitHub also sent.
        #expect(
            await refusal(429, ["retry-after": "30", "x-ratelimit-remaining": "0", "x-ratelimit-reset": "1800003600"])
                == .rateLimited(retryAfter: 30, reset: Date(timeIntervalSince1970: 1_800_003_600)))
        #expect(await refusal(429, [:]) == .rateLimited(retryAfter: nil, reset: nil))
        #expect(
            await refusal(403, [:], #"{"message": "You have exceeded a secondary rate limit."}"#)
                == .rateLimited(retryAfter: nil, reset: nil))
        // A reset with quota left is not a rate limit: the 403 is a missing permission.
        #expect(
            await refusal(
                403, ["x-ratelimit-remaining": "12", "x-ratelimit-reset": "1800003600"],
                #"{"message": "Resource not accessible by integration"}"#) == .forbidden)

        let resume = GitHubAPIError.resume
        #expect(resume(30, now.addingTimeInterval(900), now) == now.addingTimeInterval(30))
        #expect(resume(nil, now.addingTimeInterval(900), now) == now.addingTimeInterval(900))
        // A reset already past, or no time at all: never sooner than now, and at least a minute without one.
        #expect(resume(nil, now.addingTimeInterval(-5), now) == now)
        #expect(resume(nil, nil, now) == now.addingTimeInterval(60))
    }

    @Test(
        "failures are named, never presumed away: expired token, rate limit, missing permission, a name that changed hands"
    )
    func clientFailures() async throws {
        let target = SyncTarget(
            repository: ExternalRepository(
                workspaceId: workspace.id, externalId: 9001, fullName: "clinica/site", ownerAccountId: 500,
                isPrivate: true, defaultBranch: "main", createdAt: now),
            branches: ["main"], paths: ["docs"])
        let expired = FixtureTransport()
        expired.on("GET /user", status: 401, #"{"message": "Bad credentials"}"#)
        await #expect(throws: GitHubAPIError.unauthorized) { try await client(expired).access(method: .pastedToken) }

        let limited = FixtureTransport()
        limited.on(
            "GET /user", status: 403, headers: ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "1800003600"])
        await #expect(
            throws: GitHubAPIError.rateLimited(retryAfter: nil, reset: Date(timeIntervalSince1970: 1_800_003_600))
        ) {
            try await client(limited).access(method: .pastedToken)
        }

        let swapped = FixtureTransport()
        swapped.on(
            "GET /repos/clinica/site",
            #"{"id": 4242, "full_name": "clinica/site", "private": false, "default_branch": "main", "owner": \#(Self.org)}"#
        )
        await #expect(throws: GitHubAPIError.repositoryChanged) {
            try await client(swapped).batch(for: target, since: nil, now: now)
        }
        #expect(swapped.requests.count == 1)

        // Checks that cannot be read are reported as unreadable, and the path filter goes to GitHub.
        let partial = FixtureTransport()
        partial.on("GET /repos/clinica/site", Self.repo)
        partial.on("GET /repos/clinica/site/commits?since=2026-12-01T00:00:00Z&sha=main&per_page=100&path=docs", "[]")
        partial.on(
            "GET /repos/clinica/site/pulls?state=all&sort=updated&direction=desc&per_page=50",
            #"[{"id": 7001, "number": 1, "title": "TASK-7", "state": "open", "created_at": "2026-12-01T09:00:00Z", "updated_at": "2026-12-01T09:00:00Z", "user": \#(Self.user), "head": {"ref": "feat/x", "sha": "abc"}, "base": {"ref": "main"}}, {"id": 7000, "number": 0, "title": "antigo", "state": "closed", "created_at": "2026-10-01T09:00:00Z", "updated_at": "2026-10-01T09:00:00Z", "user": \#(Self.user), "head": {"ref": "old", "sha": "old"}, "base": {"ref": "main"}}]"#
        )
        partial.on("GET /repos/clinica/site/pulls/1/reviews", "[]")
        partial.on(
            "GET /repos/clinica/site/commits/abc/check-runs", status: 403,
            #"{"message": "Resource not accessible by integration"}"#)
        partial.on("GET /repos/clinica/site/issues?since=2026-12-01T00:00:00Z&state=all&per_page=100", "[]")
        let since = try Date("2026-12-01T00:00:00Z", strategy: .iso8601)
        let batch = try await client(partial).batch(for: target, since: since, now: now)
        #expect(batch.pulls.map(\.number) == [1])
        #expect(batch.pulls[0].checksReadable == false)
        #expect(EvidenceBuilder.summary(of: batch.pulls[0]) == .unreadable)
    }

    @Test("device flow: a code to type at GitHub, polled until a token, with no client secret anywhere")
    func deviceFlow() async throws {
        let transport = FixtureTransport()
        transport.on(
            "POST /login/device/code",
            #"{"device_code": "dev-1", "user_code": "WDJB-MJHT", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 5}"#
        )
        let code = try await DeviceFlow.start(clientID: "Iv1.teste", transport: transport, now: now)
        #expect(code.userCode == "WDJB-MJHT" && code.interval == 5)
        #expect(code.expiresAt == now.addingTimeInterval(900))
        #expect(code.verificationURL.absoluteString == "https://github.com/login/device")

        transport.on("POST /login/oauth/access_token", #"{"error": "authorization_pending"}"#)
        #expect(
            try await DeviceFlow.poll(clientID: "Iv1.teste", deviceCode: code.deviceCode, transport: transport)
                == .pending)
        transport.on("POST /login/oauth/access_token", #"{"error": "slow_down", "interval": 10}"#)
        #expect(
            try await DeviceFlow.poll(clientID: "Iv1.teste", deviceCode: code.deviceCode, transport: transport)
                == .slowDown)
        transport.on(
            "POST /login/oauth/access_token", #"{"access_token": "ghu_novo", "token_type": "bearer", "scope": ""}"#)
        #expect(
            try await DeviceFlow.poll(clientID: "Iv1.teste", deviceCode: code.deviceCode, transport: transport)
                == .token("ghu_novo"))
        let bodies: [String] = transport.requests.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
        #expect(bodies.allSatisfy { !$0.contains("client_secret") })
        #expect(bodies[0] == "client_id=Iv1.teste")

        // The page the person is sent to must be GitHub's own.
        transport.on(
            "POST /login/device/code",
            #"{"device_code": "d", "user_code": "u", "verification_uri": "https://github.com.evil.example/login", "expires_in": 900}"#
        )
        await #expect(throws: GitHubAPIError.malformed) {
            try await DeviceFlow.start(clientID: "Iv1.teste", transport: transport, now: now)
        }
    }
}

// MARK: Automatic conclusion

extension GitHubStoreTests {
    /// A task with one acceptance criterion already accepted, and a merged pull request with passing checks.
    func deliveredTask(_ title: String, in project: Project, _ repository: ExternalRepository, number: Int)
        throws -> TaskItem
    {
        let task = try self.task(title, in: project)
        try database.setCriteria(
            [AcceptanceCriterion(taskId: task.id, text: "Revisado", isMet: true, position: 0)], for: task.id,
            context: context)
        let check = RemoteCheck(
            id: Int64(number), name: "testes", status: "completed", conclusion: "success", headSha: "aaa111",
            updatedAt: at(9))
        try ingest(
            repository, pulls: [pull(number, cites: reference(task), open: false, merged: true, checks: [check])],
            at: Double(20 + number))
        return task
    }

    @Test("automatic conclusion: shadow only marks, activation needs agreement, active concludes and undo disagrees")
    func autoConclusion() throws {
        let (project, _, repository) = try linked()
        try database.savePolicy(ProjectGitHubPolicy(autoConclusion: .shadow), for: project.id, context: context)

        // Shadow: the conclusion is marked and left to the person.
        let first = try deliveredTask("Tarefa 1", in: project, repository, number: 1)
        let marked = try #require(try pending().first { $0.taskId == first.id })
        #expect(marked.kind == .conclude && marked.wouldAutoConclude)
        #expect(try column(of: first.id).semanticStatus == .notStarted)

        // Without criteria nothing proves the delivery, so the verdict is not even marked.
        let bare = try task("Sem critérios", in: project)
        try ingest(repository, pulls: [pull(90, cites: reference(bare), open: false, merged: true)], at: 95)
        #expect(try pending().first { $0.taskId == bare.id }?.wouldAutoConclude == false)

        // Turning it on before the shadow mode measured agreement is refused.
        let active = ProjectGitHubPolicy(mode: .autonomous, autoConclusion: .active)
        #expect(throws: GitHubError.autoConclusionNotEvaluated) {
            try database.savePolicy(active, for: project.id, context: context)
        }
        try database.applyProposal(marked.id, context: context)
        for number in 2...AutoConclusionEvaluation.requiredAgreements {
            let task = try deliveredTask("Tarefa \(number)", in: project, repository, number: number)
            let proposal = try #require(try pending().first { $0.taskId == task.id })
            try database.applyProposal(proposal.id, context: context)
        }
        #expect(try snapshot().evaluation(for: project.id).allowsActivation)
        try database.savePolicy(active, for: project.id, context: context)

        // Active: a conclusion that passes every gate is applied, by the automation, and can be undone.
        let auto = try deliveredTask("Tarefa automática", in: project, repository, number: 40)
        #expect(try column(of: auto.id).semanticStatus == .finished)
        let applied = try #require(try snapshot().proposals.first { $0.taskId == auto.id })
        #expect(applied.state == .applied && applied.decidedBy == .automation)
        try database.undoProposal(applied.id, context: context(at: 80))
        #expect(try column(of: auto.id).semanticStatus == .notStarted)
        let evaluation = try snapshot().evaluation(for: project.id)
        #expect(evaluation.disagreed == 1 && !evaluation.allowsActivation)
        #expect(try snapshot().policy(for: project.id).autoConclusion == .shadow)
    }

    @Test("the labelled set holds the conclusions proposed with automatic conclusion on, and only they take a label")
    func labelledSet() throws {
        let (project, _, repository) = try linked()
        let before = try deliveredTask("Antes do modo sombra", in: project, repository, number: 1)
        let outside = try #require(try pending().first { $0.taskId == before.id })
        try database.savePolicy(ProjectGitHubPolicy(autoConclusion: .shadow), for: project.id, context: context)
        let delivered = try deliveredTask("Entregue", in: project, repository, number: 2)
        let bare = try task("Sem critérios", in: project)
        try ingest(repository, pulls: [pull(90, cites: reference(bare), open: false, merged: true)], at: 95)

        let verdicts = try snapshot().shadowVerdicts(in: project.id)
        #expect(Set(verdicts.map(\.taskId)) == [delivered.id, bare.id])
        #expect(throws: GitHubError.proposalNotFound) {
            try database.labelVerdict(outside.id, as: .done, context: context)
        }
        let concludes = try #require(verdicts.first { $0.wouldAutoConclude })
        let abstains = try #require(verdicts.first { !$0.wouldAutoConclude })
        try database.labelVerdict(concludes.id, as: .done, context: context)
        try database.labelVerdict(abstains.id, as: .notDone, context: context)
        let report = AutoConclusionReport(try snapshot().shadowVerdicts(in: project.id))
        #expect(report.labeled == 2 && report.precision == 1 && report.abstentionRate == 0.5)
        #expect(report.wrongfulCompletionRate == 0)

        // Nil takes the label back.
        try database.labelVerdict(concludes.id, as: nil, context: context)
        #expect(AutoConclusionReport(try snapshot().shadowVerdicts(in: project.id)).labeled == 1)
    }
}
