import Foundation
import GRDB
import ImageIO
import ShizumiCore
import Testing

@testable import ShizumiStore

/// Stands in for the portal's `/api/v1/operations`, with the rules of `docs/portal/api.md` the Mac relies on:
/// a repeated operation id returns the same acknowledgement and is applied once, a revision lower than or
/// equal to the stored one is refused, an older policy version is refused, a withdrawn item comes back only
/// with `republish`, and a revocation is final. No socket is opened.
final class ScriptedPortal: PortalTransport, @unchecked Sendable {
    enum Step {
        case answer
        /// The server applies the operation and the answer is lost on the way back.
        case loseAnswer
        case unreachable
        case unauthorized
        case reject(String)
    }

    let baseURL: URL? = URL(string: "https://portal.test/")
    private let lock = NSLock()
    private var script: [Step] = []
    private var acknowledged: [String: WireAck] = [:]
    private(set) var revisions: [String: Int] = [:]
    private(set) var removed: Set<String> = []
    private(set) var policies: [String: Int] = [:]
    /// What each entity holds now.
    private(set) var held: [String: WireOperation] = [:]
    /// Operations applied, in the order they were applied.
    private(set) var applied: [WireOperation] = []
    /// Every request that arrived.
    private(set) var requests: [WireOperation] = []
    /// Attachment copies held, by id, and every upload and operation in arrival order ("upload <id>", "<kind> <id>").
    private(set) var files: [String: (WireAttachment, Data)] = [:]
    private(set) var arrivals: [String] = []

    static func key(_ operation: WireOperation) -> String { EntityKey.of(operation.kind, operation.id) }

    static func isRemoval(_ operation: WireOperation) -> Bool {
        if operation.type == .withdraw { return true }
        if case .membership(let member) = operation.payload { return member.access == "revoked" }
        return false
    }

    func enqueue(_ steps: Step...) {
        lock.withLock { script += steps }
    }

    /// As if the server had been restored from a backup taken before `keep` operations were applied.
    func restore(keeping keep: Int) {
        lock.withLock {
            let kept = Array(applied.prefix(keep))
            applied = []
            acknowledged = [:]
            revisions = [:]
            removed = []
            policies = [:]
            held = [:]
            for operation in kept { apply(operation) }
        }
    }

    private func apply(_ operation: WireOperation) {
        let key = Self.key(operation)
        if operation.type != .invite { revisions[key] = operation.revision }
        if Self.isRemoval(operation) { removed.insert(key) } else { removed.remove(key) }
        if operation.kind == .client { policies[operation.clientId] = operation.policyVersion }
        held[key] = operation
        applied.append(operation)
    }

    /// What `GET /api/v1/state` would answer.
    func state() -> WireState {
        lock.withLock {
            WireState(
                clients: held.values.filter { $0.kind == .client }.map {
                    .init(id: $0.id, slug: "", revision: $0.revision, policyVersion: $0.policyVersion, withdrawn: false)
                },
                entities: held.values.filter { ![.client, .membership, .invitation].contains($0.kind) }.map {
                    .init(
                        kind: $0.kind.rawValue, id: $0.id, clientId: $0.clientId, revision: $0.revision,
                        withdrawn: $0.type == .withdraw)
                },
                memberships: held.values.filter { $0.kind == .membership }.map {
                    .init(id: $0.id, clientId: $0.clientId, state: "", revision: $0.revision)
                })
        }
    }

    /// Like the portal: the same id with other content is refused; the same content is accepted again.
    func upload(_ attachment: WireAttachment, data: Data) async throws(PortalTransportError) {
        let outcome: Result<Void, PortalTransportError> = lock.withLock {
            arrivals.append("upload \(attachment.id)")
            if let held = files[attachment.id], held.0 != attachment || held.1 != data {
                return .failure(.rejected("attachment_conflict"))
            }
            files[attachment.id] = (attachment, data)
            return .success(())
        }
        try outcome.get()
    }

    func send(_ body: Data) async throws(PortalTransportError) -> WireAck {
        let outcome: Result<WireAck, PortalTransportError> = lock.withLock {
            guard let operation = try? PortalWire.decode(WireOperation.self, from: body) else {
                return .failure(.rejected("invalid_schema"))
            }
            requests.append(operation)
            arrivals.append("\(operation.kind.rawValue) \(operation.id)")
            if case .report(let report) = operation.payload,
                !(report.attachments ?? []).allSatisfy({ files[$0.id]?.0.sha256 == $0.sha256 })
            {
                return .failure(.rejected("unknown_attachment"))
            }
            let step = script.isEmpty ? Step.answer : script.removeFirst()
            switch step {
            case .unreachable: return .failure(.unreachable("offline"))
            case .unauthorized: return .failure(.unauthorized)
            case .reject(let reason): return .failure(.rejected(reason))
            case .answer, .loseAnswer: break
            }
            let ack: WireAck
            if let known = acknowledged[operation.operationId] {
                ack = known
            } else {
                let key = Self.key(operation)
                if operation.kind != .client, operation.policyVersion < (policies[operation.clientId] ?? 0) {
                    return .failure(.stale(currentRevision: 0))
                }
                if operation.type != .invite, let current = revisions[key], operation.revision <= current {
                    return .failure(.stale(currentRevision: current))
                }
                if operation.kind == .membership, removed.contains(key) { return .failure(.rejected("revoked")) }
                if operation.type == .upsert, removed.contains(key), operation.republish != true {
                    return .failure(.rejected("withdrawn"))
                }
                apply(operation)
                ack = WireAck.of(operation, at: Date(timeIntervalSince1970: 0))
                acknowledged[operation.operationId] = ack
            }
            if case .loseAnswer = step { return .failure(.unreachable("timeout")) }
            return .success(ack)
        }
        return try outcome.get()
    }
}

@Suite("Client store")
struct ClientStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let portal = ScriptedPortal()

    var context: ChangeContext { ChangeContext(now: now, source: "test") }
    func after(_ seconds: TimeInterval) -> ChangeContext {
        ChangeContext(now: now.addingTimeInterval(seconds), source: "test")
    }

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
    }

    // MARK: Fixtures

    func client(_ name: String = "Clínica") throws -> ClientOrganization {
        try database.saveClient(
            ClientOrganization(workspaceId: workspace.id, name: name, createdAt: now), context: context)
    }

    func project(_ name: String, for client: ClientOrganization? = nil) throws -> Project {
        let project = try database.createProject(named: name, in: workspace.id, context: context)
        if let client { try database.linkProject(project.id, to: client.id, context: context) }
        return project
    }

    @discardableResult
    func task(_ title: String, in project: Project, details: String = "Descrição privada") throws -> TaskItem {
        var draft = TaskDraft(title: title)
        draft.projectId = project.id
        draft.details = details
        return try database.createTask(draft, in: workspace.id, context: context)
    }

    @discardableResult
    func activity(
        _ title: String, in project: Project, approved: Bool = true, kind: WorkActivity.Kind = .implementation
    ) throws -> WorkActivity {
        var new = WorkActivity(
            workspaceId: workspace.id, projectId: project.id, title: title, kind: kind,
            privateSummary: "Resumo privado", publicDescription: "Texto de \(title)", occurredAt: now,
            timeZoneIdentifier: "America/Sao_Paulo", durationMinutes: 60, createdAt: now)
        new.author = "Autora externa"
        new.evidence = "Evidência interna"
        var saved = try database.saveActivity(new, context: context)
        if approved {
            try database.setEditorial(.draft, of: saved.id, context: context)
            saved = try database.setEditorial(.approved, of: saved.id, context: context)
        }
        return saved
    }

    @discardableResult
    func policy(
        _ fields: Set<PublishableField>, for project: Project, client: ClientOrganization,
        member: PortalMembership? = nil, schedule: ScheduleDetail? = nil, all: Bool = true
    ) throws -> PublicationPolicy {
        try database.savePolicy(
            PublicationPolicy(
                clientId: client.id, projectId: project.id, membershipId: member?.id, allowedFields: fields,
                scheduleDetail: schedule, includesAllTasks: all, updatedAt: now), context: context)
    }

    func member(_ name: String, of client: ClientOrganization, projects: [Project], invited: Bool = true) throws
        -> PortalMembership
    {
        let saved = try database.saveMembership(
            PortalMembership(
                clientId: client.id, name: name, email: "\(name.lowercased())@example.com",
                projectIds: Set(projects.map(\.id)), createdAt: now), context: context)
        return invited ? try database.invite(saved.id, context: context) : saved
    }

    func snapshot() throws -> ClientsSnapshot { try database.clients(for: workspace.id) }
    func outbox() throws -> [OutboxOperation] { try snapshot().outbox }
    func open() throws -> [OutboxOperation] { try outbox().filter(\.isOpen) }
    func wire(_ operation: OutboxOperation) throws -> WireOperation {
        try PortalWire.decode(WireOperation.self, from: operation.body)
    }
    /// "upsert task", "withdraw activity", "revoke membership"...
    func types(_ operations: [OutboxOperation]) -> [String] {
        operations.map { "\($0.type.rawValue) \($0.entity.split(separator: ":")[0])" }
    }
    func operations(_ kind: WireKind) throws -> [OutboxOperation] {
        try outbox().filter { $0.entity.hasPrefix(kind.rawValue + ":") }
    }
    /// The bytes a payload has inside the envelope: same encoder, same sorted keys.
    func bytes(_ payload: WirePayload) throws -> Data {
        switch payload {
        case .client(let value): try PortalWire.encode(value)
        case .project(let value): try PortalWire.encode(value)
        case .task(let value): try PortalWire.encode(value)
        case .activity(let value): try PortalWire.encode(value)
        case .scheduleItem(let value): try PortalWire.encode(value)
        case .dependency(let value): try PortalWire.encode(value)
        case .report(let value): try PortalWire.encode(value)
        case .membership(let value): try PortalWire.encode(value)
        case .invitation(let value): try PortalWire.encode(value)
        }
    }
    func stored(_ id: WorkActivity.ID) throws -> WorkActivity {
        try #require(try snapshot().activities.first { $0.id == id })
    }

    @discardableResult
    func deliver(at seconds: TimeInterval = 0) async -> DeliveryReport {
        let moment = now.addingTimeInterval(seconds)
        return await database.deliverOutbox(for: workspace.id, using: portal, now: { moment })
    }

    // MARK: Clients and links

    @Test("existing projects have no client; linking one publishes nothing and a project has one client")
    func linking() throws {
        let orphan = try project("Pessoal")
        let clinic = try client()
        let other = try client("Outra")
        let site = try project("Site", for: clinic)
        let state = try snapshot()
        #expect(state.client(of: orphan.id) == nil)
        #expect(state.links.map(\.state) == [.private])
        #expect(state.outbox.isEmpty)
        #expect(state.links[0].publicId != site.id.description.lowercased())
        #expect(throws: ClientError.projectAlreadyLinked) {
            try database.linkProject(site.id, to: other.id, context: context)
        }
        #expect(throws: ClientError.emptyName) {
            try database.saveClient(
                ClientOrganization(workspaceId: workspace.id, name: "  ", createdAt: now), context: context)
        }
        #expect(clinic.slug == "clinica")
    }

    // MARK: Work log

    @Test("author and evidence are kept trimmed, blank ones as none; ended blocks are read for drafts")
    func authorAndEvidence() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        var new = WorkActivity(
            workspaceId: workspace.id, projectId: site.id, title: "Treinamento", occurredAt: now,
            timeZoneIdentifier: "America/Sao_Paulo", createdAt: now)
        new.author = "  Bia "
        new.evidence = "   "
        let saved = try database.saveActivity(new, context: context)
        #expect(saved.author == "Bia" && saved.evidence == nil)
        #expect(try stored(saved.id).author == "Bia")

        let block = try database.saveBlock(
            TimeBlock.timed(
                workspaceId: workspace.id, kind: .commitment, title: "Reunião", from: now.addingTimeInterval(-7200),
                to: now.addingTimeInterval(-3600), timeZoneIdentifier: "America/Sao_Paulo", createdAt: now),
            context: context)
        #expect(
            try database.timeBlocks(in: workspace.id, endingAfter: now.addingTimeInterval(-86_400)).map(\.id) == [
                block.id
            ])
        #expect(try database.timeBlocks(in: workspace.id, endingAfter: now).isEmpty)
    }

    @Test("an activity keeps the event it was logged from; deleting the event clears the link and keeps it")
    func eventLink() throws {
        let site = try project("Site", for: try client())
        let meeting = try database.saveBlock(
            TimeBlock.timed(
                workspaceId: workspace.id, kind: .commitment, title: "Reunião", from: now.addingTimeInterval(-3600),
                to: now, timeZoneIdentifier: "America/Sao_Paulo", createdAt: now),
            context: context)
        var new = WorkActivity(
            workspaceId: workspace.id, projectId: site.id, title: "Reunião", occurredAt: now,
            timeZoneIdentifier: "America/Sao_Paulo", createdAt: now)
        new.timeBlockId = meeting.id
        let saved = try database.saveActivity(new, context: context)
        #expect(try stored(saved.id).timeBlockId == meeting.id)

        _ = try database.deleteBlock(meeting.id, context: context)
        let kept = try stored(saved.id)
        #expect(kept.timeBlockId == nil && kept.title == "Reunião")
    }

    @Test("an activity is private at birth, takes the client of its project, and counts once across projects")
    func activities() throws {
        let clinic = try client()
        let other = try client("Outra")
        let site = try project("Site", for: clinic)
        let app = try project("App", for: clinic)
        let foreign = try project("Alheio", for: other)
        let saved = try database.saveActivity(
            WorkActivity(
                workspaceId: workspace.id, clientId: other.id, projectId: site.id,
                additionalProjectIds: [app.id, foreign.id, site.id, app.id], title: " Treinamento ", kind: .training,
                occurredAt: now, timeZoneIdentifier: "America/Sao_Paulo", editorial: .published, createdAt: now),
            context: context)
        #expect(saved.title == "Treinamento")
        #expect(saved.clientId == clinic.id)
        #expect(saved.additionalProjectIds == [app.id])
        #expect(saved.editorial == .private)
        #expect(saved.publishedRevision == 0)
        #expect(try snapshot().activities.count == 1)

        var bad = saved
        bad.durationMinutes = 0
        #expect(throws: ClientError.invalidDuration) { try database.saveActivity(bad, context: context) }
        #expect(throws: ClientError.invalidTransition(from: .private, to: .published)) {
            try database.setEditorial(.published, of: saved.id, context: context)
        }
        // An activity with no project and no task is a fact of its own (a meeting, a training).
        let loose = try database.saveActivity(
            WorkActivity(
                workspaceId: workspace.id, clientId: clinic.id, title: "Reunião", kind: .meeting, occurredAt: now,
                timeZoneIdentifier: "America/Sao_Paulo", createdAt: now), context: context)
        #expect(loose.projectId == nil && loose.clientId == clinic.id)
        try database.deleteActivity(loose.id, context: context)
        #expect(try snapshot().activities.count == 1)
    }

    // MARK: Publication

    @Test("nothing leaves without a policy; publishing queues the client and each item once")
    func publishing() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        try task("Cadastro", in: site)
        let approved = try activity("Cadastro de usuários", in: site)
        let draft = try activity("Ainda rascunho", in: site, approved: false)

        #expect(throws: ClientError.nothingToPublish) { try database.publish(site.id, context: context) }
        #expect(try outbox().isEmpty)
        #expect(try stored(approved.id).editorial == .approved)

        try policy([.tasks, .activities], for: site, client: clinic)
        #expect(try outbox().isEmpty)
        #expect(try database.publish(site.id, context: context) == 3)
        let queued = try outbox()
        #expect(types(queued) == ["upsert client", "upsert project", "upsert task", "upsert activity"])
        #expect(queued.map(\.revision) == [1, 1, 1, 1])
        guard case .activity(let out) = try wire(queued[3]).payload else {
            Issue.record("no activity payload")
            return
        }
        #expect(out.title == "Cadastro de usuários")
        #expect(try wire(queued[3]).id == approved.publicId)
        #expect(try stored(approved.id).editorial == .published)
        #expect(try stored(approved.id).publishedRevision == 1)
        #expect(try stored(draft.id).editorial == .private)
        #expect(try snapshot().links.first?.state == .published)
        // Every operation names the client by its public id and carries its current policy version.
        let current = try #require(try snapshot().clients.first)
        let clientIDs = try Set(queued.map { try wire($0).clientId })
        #expect(clientIDs == [current.publicId])
        #expect(queued.allSatisfy { $0.policyVersion == current.policyVersion })

        // Publishing again with nothing new queues nothing: no duplicate revision.
        #expect(try database.publish(site.id, context: after(60)) == 0)
        #expect(try outbox().count == 4)
    }

    @Test("the preview is the payload, byte for byte, and what was not published does not show")
    func previewIsThePayload() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let first = try task("Cadastro", in: site)
        try activity("Cadastro de usuários", in: site)
        try policy(
            [.projectDescription, .tasks, .dates, .activities, .nextSteps], for: site, client: clinic,
            schedule: .allTasks)

        let preview = try #require(try database.previewDocuments(for: site.id, now: now).first)
        #expect(preview.audience == Audience.everyone)
        // Previewing changes nothing and sends nothing.
        #expect(try outbox().isEmpty)
        #expect(try snapshot().activities.allSatisfy { $0.publishedRevision == 0 })

        try database.publish(site.id, context: context)
        for item in preview.document.items {
            let operation = try #require(
                try snapshot().latest(EntityKey.of(item.payload.kind, item.id)), "no operation for \(item.id)")
            #expect(try wire(operation).payload == item.payload)
            #expect(operation.body.range(of: try bytes(item.payload)) != nil)
        }

        // An internal change stays in until the next publication, which is a new revision of the same item.
        try database.updateTask(first.id, context: context) { $0.title = "Cadastro revisado" }
        let before = try outbox().count
        // The task, and the project whose next steps list it by title.
        #expect(try database.publish(site.id, context: after(60)) == 2)
        let tasks = try operations(.task)
        #expect(tasks.map(\.revision) == [1, 2])
        guard case .task(let renamed) = try wire(tasks[1]).payload else {
            Issue.record("no task payload")
            return
        }
        #expect(renamed.title == "Cadastro revisado")
        #expect(try outbox().count == before + 2)
        // The first one, not yet sent, is no longer worth sending.
        #expect(tasks[0].state == .superseded && tasks[1].state == .pending)
    }

    @Test("private fields of the records are in no queued byte")
    func nothingPrivateIsQueued() throws {
        let clinic = try database.saveClient(
            ClientOrganization(
                workspaceId: workspace.id, name: "Clínica", notes: "Nota privada do cliente", createdAt: now),
            context: context)
        let site = try project("Site", for: clinic)
        let secret = try task("Cadastro", in: site, details: "Senha do banco: privada")
        try database.updateTask(secret.id, context: context) {
            $0.blockedReason = "Motivo privado"
            $0.estimateMinutes = 987_654
        }
        let work = try activity("Cadastro de usuários", in: site)
        // The calendar event it was logged from stays on the Mac.
        let meeting = try database.saveBlock(
            TimeBlock.timed(
                workspaceId: workspace.id, kind: .commitment, title: "Reunião", from: now.addingTimeInterval(-3600),
                to: now, timeZoneIdentifier: "America/Sao_Paulo", createdAt: now),
            context: context)
        var linked = try stored(work.id)
        linked.timeBlockId = meeting.id
        _ = try database.saveActivity(linked, context: context)
        let invited = try member("Rafael", of: clinic, projects: [site])
        try policy(Set(PublishableField.allCases), for: site, client: clinic, schedule: .allTasks)
        try database.publish(site.id, context: context)
        let all = try outbox().map { String(decoding: $0.body, as: UTF8.self) }.joined(separator: "\n")
        for text in ["privad", "987654", "Senha", "Resumo", "null", "Autora", "Evidência"] {
            #expect(!all.contains(text))
        }
        let internalIDs: [String] = [
            workspace.id.description, clinic.id.description, site.id.description, secret.id.description,
            work.id.description, invited.id.description, meeting.id.description,
        ]
        for id in internalIDs { #expect(!all.localizedCaseInsensitiveContains(id)) }
    }

    @Test("a correction waits for approval and goes out as a new revision; what is out never changes silently")
    func corrections() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let work = try activity("Cadastro", in: site)
        try policy([.activities], for: site, client: clinic)
        try database.publish(site.id, context: context)

        var edited = try stored(work.id)
        edited.publicDescription = "Texto corrigido"
        edited = try database.saveActivity(edited, context: after(10))
        #expect(edited.editorial == .draft)
        // Under review: publishing now sends nothing new, because what is out is still the first text.
        #expect(try database.publish(site.id, context: after(20)) == 0)
        let out = try #require(try database.previewDocuments(for: site.id, now: now).first)
        #expect(out.document.activities.first?.payload.description == "Texto de Cadastro")

        try database.setEditorial(.approved, of: work.id, context: after(30))
        #expect(try database.publish(site.id, context: after(40)) == 1)
        let latest = try #require(try outbox().last)
        #expect(latest.revision == 2 && latest.entity == EntityKey.activity(work))
        guard case .activity(let corrected) = try wire(latest).payload else {
            Issue.record("no activity payload")
            return
        }
        #expect(corrected.description == "Texto corrigido" && corrected.corrected == true)
        #expect(try stored(work.id).editorial == .corrected)

        // A private edit is not a correction.
        var noted = try stored(work.id)
        noted.privateSummary = "Só para mim"
        #expect(try database.saveActivity(noted, context: after(50)).editorial == .corrected)
    }

    @Test("withdrawing leaves a removal, sent first, that only a republication undoes; it cannot be hidden by a flag")
    func withdrawal() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let kept = try activity("Fica", in: site)
        let gone = try activity("Sai", in: site)
        try policy([.activities], for: site, client: clinic)
        try database.publish(site.id, context: context)

        #expect(throws: ClientError.invalidTransition(from: .published, to: .private)) {
            try database.setEditorial(.private, of: gone.id, context: context)
        }
        #expect(throws: ClientError.invalidTransition(from: .published, to: .private)) {
            try database.deleteActivity(gone.id, context: context)
        }
        try database.withdrawActivity(gone.id, context: after(10))
        let queued = try outbox()
        #expect(
            types(queued) == [
                "upsert client", "upsert project", "upsert activity", "upsert activity", "withdraw activity",
            ])
        let removal = try wire(queued[4])
        #expect(removal.id == gone.publicId && removal.payload == nil && removal.revision == 2)
        #expect(try stored(gone.id).editorial == .withdrawn)
        #expect(try stored(kept.id).editorial == .published)
        // The removal is sent before anything else that is waiting.
        #expect(try database.dueOperations(for: workspace.id, at: now.addingTimeInterval(60)).first?.type == .withdraw)
        #expect(throws: ClientError.invalidTransition(from: .withdrawn, to: .withdrawn)) {
            try database.withdrawActivity(gone.id, context: context)
        }

        // The whole project: everything under it goes, the project last.
        try database.withdraw(site.id, context: after(20))
        #expect(Array(types(try outbox()).suffix(2)) == ["withdraw activity", "withdraw project"])
        #expect(try snapshot().links.first?.state == .withdrawn)
        let projectRemoval = try #require(try outbox().last)
        #expect(PublicationStatus.of(try snapshot().latest(projectRemoval.entity)) == .withdrawalPending)

        // Publishing it again is a republication, at a higher revision, of everything it holds.
        try database.publish(site.id, context: after(30))
        let back = try #require(try snapshot().latest(projectRemoval.entity))
        #expect(back.type == .upsert && back.revision == 3)
        #expect(try wire(back).republish == true)
        #expect(try wire(try #require(try snapshot().latest(EntityKey.activity(kept)))).republish == true)
    }

    @Test("a policy change raises the client's policy version; what is queued after it carries the new one")
    func policyVersion() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let page = try task("Página", in: site)
        try policy([.tasks], for: site, client: clinic)
        try database.publish(site.id, context: context)
        let first = try #require(try snapshot().clients.first).policyVersion

        try policy([.tasks, .projectDescription], for: site, client: clinic)
        let raised = try #require(try snapshot().clients.first).policyVersion
        #expect(raised == first + 1)
        // The portal hears the new version with the client record, so older queued content is refused there.
        let clientOperations = try operations(.client)
        #expect(clientOperations.map(\.policyVersion) == [first, raised])
        try database.updateTask(page.id, context: context) { $0.title = "Página nova" }
        try database.publish(site.id, context: after(10))
        #expect(try #require(try operations(.task).last).policyVersion == raised)
    }

    // MARK: Access

    @Test("each person's scope lists their published projects; content is published once, cut by the project's policy")
    func scopes() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let app = try project("App", for: clinic)
        try task("Página", in: site)
        try task("Tela", in: app)
        let ana = try member("Ana", of: clinic, projects: [site])
        let rafael = try member("Rafael", of: clinic, projects: [site, app])
        try policy([.tasks, .activities], for: site, client: clinic)
        try policy([.tasks], for: app, client: clinic)
        // Ana's own policy keeps activities out of her sections.
        try policy([.tasks], for: site, client: clinic, member: ana)
        try database.publish(site.id, context: context)
        try database.publish(app.id, context: context)

        let state = try snapshot()
        let links = Dictionary(uniqueKeysWithValues: state.links.map { ($0.projectId, $0) })
        let siteLink = try #require(links[site.id])
        let appLink = try #require(links[app.id])
        // One task per project, whoever sees it.
        #expect(try operations(.task).count == 2)

        func scope(_ person: PortalMembership) throws -> MembershipPayload? {
            guard let operation = state.latest(EntityKey.membership(person)),
                case .membership(let payload) = try wire(operation).payload
            else { return nil }
            return payload
        }
        let anaScope = try #require(try scope(ana))
        let rafaelScope = try #require(try scope(rafael))
        #expect(anaScope.scope.projects == [siteLink.publicId])
        #expect(Set(rafaelScope.scope.projects) == [siteLink.publicId, appLink.publicId])
        #expect(!anaScope.scope.sections.activities && rafaelScope.scope.sections.activities)
        #expect(anaScope.access == "enabled" && anaScope.email == "ana@example.com")
    }

    @Test("a person's policy never opens more than the project's; changing it sends their scope at once")
    func personalPolicy() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let ana = try member("Ana", of: clinic, projects: [site])
        try policy([.tasks], for: site, client: clinic, schedule: .milestones)
        try database.publish(site.id, context: context)
        func anaScope() throws -> MemberScope {
            let operation = try #require(try snapshot().latest(EntityKey.membership(ana)))
            guard case .membership(let payload) = try wire(operation).payload else {
                throw ClientError.membershipNotFound
            }
            return payload.scope
        }
        // Wider than the project's: activities and reports stay closed, the level stays at milestones.
        try policy(
            [.tasks, .activities, .reports, .dates], for: site, client: clinic, member: ana, schedule: .allTasks)
        var scope = try anaScope()
        #expect(scope.sections == ScopeSections(activities: false, schedule: true, reports: false))
        #expect(scope.scheduleDetail == "milestones" && !scope.show.estimatedDates)
        // Narrower: her schedule closes, without waiting for the project to be published again.
        try policy([.tasks], for: site, client: clinic, member: ana)
        scope = try anaScope()
        #expect(!scope.sections.schedule)
        #expect(try open().contains { $0.entity == EntityKey.membership(ana) })
        // Back on the project's policy.
        try database.deletePolicy(project: site.id, member: ana.id, context: context)
        #expect(try snapshot().policies.allSatisfy { $0.membershipId == nil })
        #expect(try anaScope().sections.schedule)
    }

    @Test("a forecast note is kept per item of the project and goes out on its schedule item when allowed")
    func forecastNotes() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let other = try project("Livro")
        let launch = try database.saveMilestone(
            Milestone(
                workspaceId: workspace.id, projectId: site.id, title: "Lançamento", day: Day(iso: "2026-12-20")!,
                createdAt: now), context: context)
        let elsewhere = try task("Capítulo", in: other)
        let key = ItemKey.milestone(launch.id)
        try database.saveForecastNote("Mudou porque o conteúdo chegou depois.", for: key, in: site.id, context: context)
        #expect(throws: WorkError.taskNotFound) {
            try database.saveForecastNote("Nota", for: ItemKey.task(elsewhere.id), in: site.id, context: context)
        }
        #expect(throws: ClientError.noteTooLong) {
            try database.saveForecastNote(String(repeating: "x", count: 501), for: key, in: site.id, context: context)
        }
        #expect(try database.publicationItems(of: site.id).notes == [key: "Mudou porque o conteúdo chegou depois."])

        func notes() throws -> [String] {
            try operations(.scheduleItem).compactMap {
                guard case .scheduleItem(let item) = try wire($0).payload else { return nil }
                return item.note
            }
        }
        try policy([.tasks], for: site, client: clinic, schedule: .milestones)
        try database.publish(site.id, context: context)
        #expect(try notes().isEmpty)
        try policy([.forecastNotes], for: site, client: clinic, schedule: .milestones)
        try database.publish(site.id, context: after(60))
        #expect(try notes() == ["Mudou porque o conteúdo chegou depois."])
        // Emptying the note removes it, and the next publication sends the item without it.
        try database.saveForecastNote("  ", for: key, in: site.id, context: context)
        #expect(try database.publicationItems(of: site.id).notes.isEmpty)
        try database.publish(site.id, context: after(120))
        let latest = try #require(try operations(.scheduleItem).last)
        guard case .scheduleItem(let item) = try wire(latest).payload else { throw ClientError.nothingToPublish }
        #expect(item.note == nil && item.title == "Lançamento")
    }

    /// A plain square image of `side` pixels, encoded as PNG.
    static func image(side: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.36, blue: 0.53, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @Test("a logo is shrunk on the way in, refused when unreadable, and goes out with the client")
    func logo() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let big = try Self.image(side: 1200)
        let saved = try database.setLogo(big, of: clinic.id, context: context)
        let logo = try #require(saved.logo)
        #expect(ClientLogo.contentType(of: logo) == "image/png" && logo.count <= ClientLogo.maxBytes)
        let source = try #require(CGImageSourceCreateWithData(logo as CFData, nil))
        let size = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(size[kCGImagePropertyPixelWidth] as? Int == ClientLogo.maxSide)
        #expect(throws: ClientError.logoUnreadable) {
            try database.setLogo(Data("%PDF-1.4 não é imagem".utf8), of: clinic.id, context: context)
        }
        #expect(try snapshot().clients.first?.logo == logo)

        try policy([.projectStatus], for: site, client: clinic)
        try database.publish(site.id, context: context)
        let sent = try #require(try operations(.client).last)
        guard case .client(let payload) = try wire(sent).payload else { throw ClientError.nothingToPublish }
        #expect(payload.logo?.contentType == "image/png" && Data(base64Encoded: payload.logo?.data ?? "") == logo)

        try database.setLogo(nil, of: clinic.id, context: after(60))
        try database.publish(site.id, context: after(120))
        guard case .client(let cleared) = try wire(try #require(try operations(.client).last)).payload else {
            throw ClientError.nothingToPublish
        }
        #expect(cleared.logo == nil)
    }

    @Test("archiving a published project keeps it on the portal marked archived, or withdraws it")
    func archiveOnPortal() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let app = try project("App", for: clinic)
        let quiet = try project("Livro", for: clinic)
        for item in [site, app] {
            try policy([.projectStatus], for: item, client: clinic)
            try database.publish(item.id, context: context)
        }
        func last(_ project: Project) throws -> WireOperation {
            let link = try #require(try snapshot().links.first { $0.projectId == project.id })
            return try wire(try #require(try operations(.project).last { $0.entity.hasSuffix(link.publicId) }))
        }

        try database.archiveProject(site.id, keepOnPortal: true, context: after(60))
        let kept = try last(site)
        guard case .project(let payload) = kept.payload else { throw ClientError.nothingToPublish }
        #expect(kept.type == .upsert && payload.archived == true && payload.status == "done")
        #expect(try snapshot().links.first { $0.projectId == site.id }?.state == .published)

        try database.archiveProject(app.id, keepOnPortal: false, context: after(60))
        #expect(try last(app).type == .withdraw)
        #expect(try snapshot().links.first { $0.projectId == app.id }?.state == .withdrawn)

        // Never published: only the status changes, nothing is queued.
        let before = try outbox().count
        try database.archiveProject(quiet.id, keepOnPortal: false, context: after(60))
        #expect(try outbox().count == before)
        #expect(try database.projects(for: workspace.id).projects.allSatisfy { $0.status == .archived })
    }

    @Test("inviting queues the access and an invitation with a token minted here; inviting again replaces it")
    func invitations() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let draft = try member("Ana", of: clinic, projects: [site], invited: false)
        #expect(try outbox().isEmpty)
        #expect(throws: ClientError.invalidEmail) {
            try database.saveMembership(
                PortalMembership(clientId: clinic.id, name: "X", email: "sem-arroba", createdAt: now), context: context)
        }
        let invited = try database.invite(draft.id, context: context)
        #expect(invited.state == .invited)
        #expect(invited.inviteExpiresAt == now.addingTimeInterval(72 * 3600))
        #expect(types(try outbox()) == ["upsert client", "upsert membership", "invite invitation"])
        let sent = try wire(try outbox()[2])
        guard case .invitation(let invitation) = sent.payload else {
            Issue.record("no invitation payload")
            return
        }
        #expect(invitation.membershipId == draft.publicId && invitation.sendEmail)
        #expect(invitation.token.count == 43 && sent.type == .invite && sent.id.hasPrefix("inv-"))

        try database.invite(draft.id, context: after(60))
        let invitations = try operations(.invitation)
        #expect(invitations.map(\.revision) == [1, 2])
        #expect(invitations.map(\.state) == [.superseded, .pending])
        let ids = try invitations.map { try wire($0).id }
        #expect(ids[0] != ids[1])

        // The address cannot change under an invitation that was sent to another one.
        var moved = invited
        moved.email = "outra@example.com"
        #expect(throws: ClientError.invalidEmail) { try database.saveMembership(moved, context: context) }
    }

    @Test("a revocation made offline blocks that person at once and shows as pending until the server confirms")
    func revocationOffline() async throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        try task("Página", in: site)
        let ana = try member("Ana", of: clinic, projects: [site])
        let rafael = try member("Rafael", of: clinic, projects: [site])
        try policy([.tasks], for: site, client: clinic)
        try database.publish(site.id, context: context)

        // Offline: nothing was delivered yet.
        let revoked = try database.revoke(ana.id, context: after(10))
        #expect(revoked.state == .revoked && !revoked.receivesPublications)
        let state = try snapshot()
        // Her invitation, still waiting, will never be sent; her access goes out as revoked, first.
        #expect(state.outbox.filter { $0.entity == EntityKey.invitation(ana) }.map(\.state) == [.superseded])
        let revocation = try #require(state.latest(EntityKey.membership(ana)))
        #expect(revocation.type == .revoke)
        guard case .membership(let payload) = try wire(revocation).payload else {
            Issue.record("no membership payload")
            return
        }
        #expect(payload.access == "revoked")
        #expect(PublicationStatus.of(revocation) == .withdrawalPending)

        // Publishing again prepares nothing for her, and still serves the others.
        try task("Nova página", in: site)
        try database.publish(site.id, context: after(20))
        #expect(try snapshot().latest(EntityKey.membership(ana))?.id == revocation.id)
        #expect(throws: ClientError.membershipRevoked) { try database.invite(ana.id, context: context) }
        #expect(throws: ClientError.membershipRevoked) { try database.saveMembership(revoked, context: context) }

        // Still offline: the revocation stays pending, never shown as done.
        portal.enqueue(.unreachable)
        let failed = await deliver(at: 30)
        #expect(failed.stoppedBy == .unreachable("offline") && failed.acknowledged == 0)
        let waiting = try #require(try snapshot().latest(EntityKey.membership(ana)))
        #expect(PublicationStatus.of(waiting) == .withdrawalPending)
        #expect(waiting.lastError == "unreachable" && waiting.attempts == 1)
        #expect(try snapshot().memberships.first { $0.id == rafael.id }?.state == .invited)

        // Back online: the revocation is the first thing the server hears.
        let sent = await deliver(at: 3600)
        #expect(sent.stoppedBy == nil && sent.failed == 0)
        #expect(portal.applied.first.map(ScriptedPortal.isRemoval) == true)
        #expect(portal.removed.contains(EntityKey.membership(ana)))
        #expect(PublicationStatus.of(try snapshot().latest(EntityKey.membership(ana))) == .withdrawn)
        let invitedAna = portal.requests.contains { request in
            if case .invitation(let invitation) = request.payload { return invitation.membershipId == ana.publicId }
            return false
        }
        #expect(!invitedAna)
    }

    @Test("suspending keeps the link and tells the server; unlinking a project withdraws it and narrows scopes")
    func suspendAndUnlink() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        try task("Página", in: site)
        let ana = try member("Ana", of: clinic, projects: [site])
        try policy([.tasks], for: site, client: clinic)
        try database.publish(site.id, context: context)
        let suspended = try database.setSuspended(true, ana.id, context: after(10))
        #expect(suspended.state == .suspended)
        guard case .membership(let suspension) = try wire(try #require(try outbox().last)).payload else {
            Issue.record("no membership payload")
            return
        }
        #expect(suspension.access == "suspended")
        #expect(try database.setSuspended(false, ana.id, context: after(20)).state == .invited)

        try database.unlinkProject(site.id, context: after(30))
        let state = try snapshot()
        #expect(state.links.isEmpty && state.policies.isEmpty)
        #expect(state.memberships.first?.projectIds.isEmpty == true)
        #expect(state.outbox.contains { $0.type == .withdraw && $0.entity.hasPrefix("project:") && $0.isOpen })
        let narrowed = try #require(state.outbox.last { $0.entity == EntityKey.membership(ana) })
        guard case .membership(let scope) = try wire(narrowed).payload else {
            Issue.record("no membership payload")
            return
        }
        #expect(scope.scope.projects.isEmpty)
    }

    // MARK: Delivery

    @Test("each operation is applied once under retries, a lost answer and a crash before the acknowledgement")
    func deliveredOnce() async throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        try task("Página", in: site)
        try policy([.tasks], for: site, client: clinic)
        try database.publish(site.id, context: context)

        // 1. No answer: nothing applied, the operation waits five seconds before trying again.
        portal.enqueue(.unreachable)
        let offline = await deliver()
        #expect(offline.retrying == 1 && offline.acknowledged == 0)
        #expect(try outbox().map(\.attempts) == [1, 0, 0])
        #expect(try database.dueOperations(for: workspace.id, at: now.addingTimeInterval(4)).isEmpty)
        #expect(try database.dueOperations(for: workspace.id, at: now.addingTimeInterval(5)).count == 3)

        // 2. The server applies the first operation and its answer is lost.
        portal.enqueue(.loseAnswer)
        let lost = await deliver(at: 5)
        #expect(lost.acknowledged == 0 && lost.stoppedBy == .unreachable("timeout"))
        #expect(portal.applied.count == 1)
        #expect(try outbox()[0].state == .pending)

        // 3. Online again: the first is answered from the stored acknowledgement, the others are applied.
        let third = await deliver(at: 60)
        #expect(third.acknowledged == 3)
        #expect(portal.applied.count == 3)

        // Same ids on every attempt; the server saw the first operation three times and applied it once.
        let firstID = try outbox()[0].id.description
        #expect(portal.requests.filter { $0.operationId == firstID }.count == 3)
        #expect(portal.applied.filter { $0.operationId == firstID }.count == 1)
        #expect(try outbox().map(\.state) == [.acked, .acked, .acked])
        #expect(try outbox().allSatisfy { $0.lastError == nil })
        #expect(
            PublicationStatus.of(try snapshot().latest(try outbox()[1].entity))
                == .published(at: now.addingTimeInterval(60)))
        // Nothing left: another run sends nothing.
        let idle = await deliver(at: 120)
        #expect(idle == DeliveryReport())
        #expect(portal.requests.count == 5)
    }

    @Test("an operation left as 'being sent' by a crash is sent again and acknowledged once; the token is not kept")
    func crashBetweenSendAndAck() async throws {
        let clinic = try client()
        let ana = try member("Ana", of: clinic, projects: [])
        let first = try #require(try outbox().first)
        let token: String = try {
            guard case .invitation(let invitation) = try wire(try #require(try outbox().last)).payload else {
                return ""
            }
            return invitation.token
        }()
        #expect(token.count == 43)
        // The request left, the process died before the answer was written down.
        let sending = try #require(try database.beginSending(first.id))
        _ = try await portal.send(sending.body)
        #expect(try outbox()[0].state == .sending)

        let report = await deliver()
        #expect(report.acknowledged == 3)
        #expect(portal.applied.filter { $0.operationId == first.id.description }.count == 1)
        #expect(try outbox().allSatisfy { $0.state == .acked })
        // The invitation address comes back in memory; the token is in no stored byte any more.
        #expect(report.inviteURLs == [ana.publicId: "https://portal.test/convite/\(token)"])
        let everything = try outbox().map { String(decoding: $0.body, as: UTF8.self) }.joined()
        #expect(!everything.contains(token))
    }

    @Test(
        "an older revision the server no longer wants is dropped; a refusal is kept with its reason; a bad token stops the run"
    )
    func staleRejectedUnauthorized() async throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        try task("Página", in: site)
        try policy([.tasks], for: site, client: clinic)
        try database.publish(site.id, context: context)
        let task = try #require(try operations(.task).last)

        portal.enqueue(.unauthorized)
        let refused = await deliver()
        #expect(refused.stoppedBy == .unauthorized && refused.acknowledged == 0)
        #expect(try outbox()[0].lastError == "unauthorized")
        #expect(portal.applied.isEmpty)

        // The server already holds revision 5 of the task (another run, a reordered delivery).
        var other = try wire(task)
        other.operationId = "other-operation-0001"
        other.revision = 5
        _ = try await portal.send(try PortalWire.encode(other))
        portal.enqueue(.reject("invalid_schema"))
        let report = await deliver(at: 3600)
        #expect(report.failed == 1 && report.acknowledged == 1 && report.stoppedBy == nil)
        let state = try outbox()
        #expect(state[0].state == .failed && state[0].lastError == "rejected:invalid_schema")
        #expect(state[2].state == .superseded && state[2].lastError == "stale")
        #expect(PublicationStatus.of(try snapshot().latest(state[0].entity)) == .error("rejected:invalid_schema"))
        // The next publication of the same thing continues from the local revision, above what failed.
        try database.saveClient(
            {
                var c = clinic
                c.displayBrand = "Clínica Nova"
                return c
            }(), context: after(10))
        try database.publish(site.id, context: after(20))
        #expect(try operations(.client).last?.revision == 2)
    }

    @Test(
        "after a server restore, reconciling sends again what it lacks: removals first, no invitation, no new content")
    func reconcileAfterRestore() async throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let page = try task("Página", in: site)
        let work = try activity("Cadastro", in: site)
        let ana = try member("Ana", of: clinic, projects: [site])
        try policy([.tasks, .activities], for: site, client: clinic)
        try database.publish(site.id, context: context)
        await deliver()
        let appliedBefore = portal.applied.count
        try database.revoke(ana.id, context: after(10))
        try database.withdrawActivity(work.id, context: after(20))
        await deliver(at: 30)
        #expect(portal.removed == [EntityKey.membership(ana), EntityKey.activity(work)])
        #expect(try open().isEmpty)

        // The backup is from before the revocation and the withdrawal: both are back on the server.
        portal.restore(keeping: appliedBefore)
        #expect(portal.removed.isEmpty)
        // A private change made since then must not ride along with the reconciliation.
        try database.updateTask(page.id, context: context) { $0.title = "Título ainda não publicado" }

        // What the server says it holds: only what it lacks or holds older is queued.
        let queued = try database.reconcile(for: workspace.id, server: portal.state(), context: after(40))
        #expect(queued == 2)
        #expect(Set(types(try open())) == ["revoke membership", "withdraw activity"])
        await deliver(at: 50)
        let resent = Array(portal.applied.dropFirst(appliedBefore))
        #expect(resent.count == 2 && resent.allSatisfy(ScriptedPortal.isRemoval))
        #expect(portal.removed == [EntityKey.membership(ana), EntityKey.activity(work)])
        let taskOperation = try #require(try operations(.task).last)
        let taskID = try wire(taskOperation).id
        guard case .task(let held) = portal.held[EntityKey.of(.task, taskID)]?.payload else {
            Issue.record("no task on the server")
            return
        }
        #expect(held.title == "Página")
        #expect(try open().isEmpty)

        // Without an answer from the server, everything confirmed goes again; what it holds is refused as old.
        try database.reconcile(for: workspace.id, context: after(60))
        await deliver(at: 70)
        #expect(portal.removed == [EntityKey.membership(ana), EntityKey.activity(work)])
        #expect(try open().isEmpty)
    }

    // MARK: Reports

    @Test("the assistant's wording is kept as a draft, never queued, and only over the report's own facts")
    func wordReport() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        try activity("Cadastro", in: site)
        try policy([.activities, .reports], for: site, client: clinic)
        try database.publish(site.id, context: context)
        let day = try #require(try snapshot().activities.first).day
        var report = try database.draftReport(
            for: clinic.id, title: "Semana", from: day, through: day, projects: [site.id], context: context)
        report = try database.setEditorial(.approved, ofReport: report.id, context: context)
        let queued = try outbox().count

        let worded = try #require(ClientReporter.applying("L1: Cadastro pronto.", to: report.document, by: "local"))
        let saved = try database.wordReport(report.id, as: worded, context: after(60))
        #expect(saved.editorial == .draft && saved.document.wordedBy == "local")
        #expect(try outbox().count == queued)

        var forged = worded
        forged.days[0].projects[0].lines[0].title = "Outro fato"
        #expect(throws: ClientError.wordingChangedFacts) {
            try database.wordReport(report.id, as: forged, context: context)
        }

        try database.setEditorial(.approved, ofReport: report.id, context: context)
        try database.publishReport(report.id, context: context)
        #expect(throws: ClientError.invalidTransition(from: .published, to: .draft)) {
            try database.wordReport(report.id, as: worded, context: context)
        }
        // What went out is the reviewed wording.
        let sent = try #require(try operations(.report).last)
        guard case .report(let payload) = try wire(sent).payload else { throw ClientError.nothingToPublish }
        #expect(payload.sections.first?.items == ["Site: Cadastro pronto."])
    }

    @Test("a report is cut from what is out, with period, version and cut-off; recutting makes a new version")
    func reports() throws {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let hidden = try project("Sem relatório", for: clinic)
        try activity("Cadastro", in: site)
        try activity("Não aprovada", in: site, approved: false)
        try activity("Outro projeto", in: hidden)
        try policy([.activities, .reports], for: site, client: clinic)
        try policy([.activities], for: hidden, client: clinic)
        let day = try #require(try snapshot().activities.first).day

        // Nothing is out yet, so there is nothing to report on; approved is not published.
        var report = try database.draftReport(
            for: clinic.id, title: "Semana", from: day, through: day, projects: [site.id, hidden.id], context: context)
        #expect(report.document.days.isEmpty)
        #expect(report.projectIds == [site.id])

        try database.publish(site.id, context: context)
        try database.publish(hidden.id, context: context)
        report = try database.recutReport(report.id, context: after(60))
        #expect(report.version == 2 && report.cutoffAt == now.addingTimeInterval(60))
        let lines: [String] = report.document.days.flatMap { $0.projects.flatMap { $0.lines.map(\.title) } }
        #expect(lines == ["Cadastro"])
        #expect(report.document.version == 2)
        // Duration was not allowed by the policy.
        #expect(report.document.days.first?.projects.first?.lines.first?.durationMinutes == nil)

        #expect(throws: ClientError.invalidTransition(from: .draft, to: .published)) {
            try database.publishReport(report.id, context: context)
        }
        try database.setEditorial(.approved, ofReport: report.id, context: context)
        let published = try database.publishReport(report.id, context: after(120))
        #expect(published.editorial == .published && published.publishedRevision == 1)
        let operation = try #require(try outbox().last)
        #expect(operation.type == .upsert && operation.entity == EntityKey.report(report))
        guard case .report(let payload) = try wire(operation).payload else {
            Issue.record("no report payload")
            return
        }
        #expect(payload == report.document.payload(projectIds: payload.projectIds))
        let siteLink = try #require(try snapshot().links.first { $0.projectId == site.id })
        #expect(payload.projectIds == [siteLink.publicId])
        #expect(payload.version == 2 && payload.sections.first?.items.count == 1)

        let withdrawn = try database.withdrawReport(report.id, context: after(180))
        #expect(withdrawn.editorial == .withdrawn)
        #expect(try outbox().last?.type == .withdraw)
        #expect(throws: ClientError.nothingToPublish) {
            try database.draftReport(
                for: clinic.id, title: "Vazio", from: day, through: day, projects: [hidden.id], context: context)
        }
    }

    /// A file outside the store, as if picked in Finder.
    func file(_ name: String, _ bytes: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "report-attachments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try bytes.write(to: url)
        return url
    }

    /// An approved report of a published project, ready to go out.
    func approvedReport() throws -> (ClientReport, ClientOrganization) {
        let clinic = try client()
        let site = try project("Site", for: clinic)
        try activity("Cadastro", in: site)
        try policy([.activities, .reports], for: site, client: clinic)
        try database.publish(site.id, context: context)
        let day = try #require(try snapshot().activities.first).day
        let report = try database.draftReport(
            for: clinic.id, title: "Semana", from: day, through: day, projects: [site.id], context: context)
        try database.setEditorial(.approved, ofReport: report.id, context: context)
        return (report, clinic)
    }

    @Test("an attachment is a copy checked by content; it goes out before the report that lists it, never alone")
    func reportAttachments() async throws {
        let (report, _) = try approvedReport()
        let pdf = Data("%PDF-1.4\nAta\n%%EOF\n".utf8)
        let original = try file("Ata da reunião.pdf", pdf)

        #expect(throws: ClientError.attachmentUnsupported) {
            try database.attach(
                fileAt: try file("nota.pdf", Data("<html></html>".utf8)), toReport: report.id, context: context)
        }
        #expect(throws: ClientError.attachmentTooLarge) {
            try database.attach(
                fileAt: try file("grande.pdf", pdf + Data(count: ReportAttachmentRules.maxBytes)), toReport: report.id,
                context: context)
        }
        #expect(throws: ClientError.attachmentUnreadable) {
            try database.attach(fileAt: URL(filePath: "/nao/existe.pdf"), toReport: report.id, context: context)
        }

        let attached = try database.attach(fileAt: original, toReport: report.id, context: after(10))
        #expect(attached.contentType == "application/pdf" && attached.byteCount == pdf.count)
        // The copy is taken now: changing the original afterwards changes nothing that goes out.
        try Data("%PDF-1.4\noutra\n".utf8).write(to: original)
        #expect(try Data(contentsOf: database.reportAttachmentURL(of: attached)) == pdf)
        // Attaching sends an approved report back to review.
        #expect(try snapshot().reports.first { $0.id == report.id }?.editorial == .draft)
        #expect(try snapshot().reportAttachments.map(\.id) == [attached.id])
        // Nothing is queued by attaching: a copy leaves only with a published report.
        #expect(try operations(.report).isEmpty)

        try database.setEditorial(.approved, ofReport: report.id, context: context)
        try database.publishReport(report.id, context: after(20))
        let operation = try #require(try operations(.report).last)
        guard case .report(let payload) = try wire(operation).payload else {
            Issue.record("no report payload")
            return
        }
        #expect(payload.attachments == [ReportAttachmentRef(id: attached.publicId, sha256: attached.checksum)])

        let delivered = await deliver(at: 60)
        #expect(delivered.failed == 0)
        let uploaded = try #require(portal.files[attached.publicId])
        #expect(
            uploaded.1 == pdf && uploaded.0.reportId == report.publicId && uploaded.0.fileName == "Ata da reunião.pdf")
        let order = portal.arrivals.filter { $0.hasPrefix("upload") || $0.hasPrefix("report") }
        #expect(order == ["upload \(attached.publicId)", "report \(report.publicId)"])
    }

    @Test("a copy that vanished from disk keeps the report from going out; removing a copy can be put back")
    func reportAttachmentLossAndRemoval() async throws {
        let (report, _) = try approvedReport()
        let pdf = Data("%PDF-1.4\nAta\n%%EOF\n".utf8)
        let first = try database.attach(fileAt: try file("ata.pdf", pdf), toReport: report.id, context: context)
        try database.setEditorial(.approved, ofReport: report.id, context: context)
        try database.publishReport(report.id, context: after(10))
        try FileManager.default.removeItem(at: database.reportAttachmentURL(of: first))
        let report1 = await deliver(at: 60)
        #expect(report1.failed == 1)
        #expect(try operations(.report).last?.lastError == "rejected:attachment_missing")
        #expect(!portal.arrivals.contains { $0.hasPrefix("report") })

        // Removing returns the bytes; restoring brings back the same public id and hash.
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        let second = try database.attach(fileAt: try file("tela.png", png), toReport: report.id, context: context)
        let removed = try #require(try database.removeReportAttachment(second.id, context: context))
        #expect(removed.data == png)
        #expect(!FileManager.default.fileExists(atPath: database.reportAttachmentURL(of: second).path))
        let back = try database.restore(removed.attachment, data: removed.data, context: context)
        #expect(back.publicId == second.publicId)
        #expect(throws: ClientError.attachmentUnreadable) {
            try database.restore(removed.attachment, data: Data("x".utf8), context: context)
        }

        // At most ten per report.
        for index in 0..<8 {
            try database.attach(fileAt: try file("\(index).png", png), toReport: report.id, context: context)
        }
        #expect(throws: ClientError.tooManyAttachments) {
            try database.attach(fileAt: try file("demais.png", png), toReport: report.id, context: context)
        }
    }

    @Test("the address of the portal is kept; the token is not in the database")
    func settings() throws {
        try database.savePortalSettings(PortalSettings(baseURL: "https://portal.example.com"), for: workspace.id)
        #expect(try snapshot().settings.url?.host == "portal.example.com")
        #expect(PortalSettings(baseURL: "http://portal.example.com").url == nil)
        #expect(PortalSettings(baseURL: "http://127.0.0.1:3100").url != nil)
        #expect(PortalSettings().url == nil)
        let stored = try database.read { db in try String.fetchAll(db, sql: "SELECT value FROM setting") }
        #expect(!stored.joined().localizedCaseInsensitiveContains("token"))
    }

    // MARK: Scheduled reports

    @Test("a schedule cuts each closed period once; automatic publication waits unless every gate holds")
    func scheduledReports() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let hidden = try project("Sem relatório", for: clinic)
        let outsider = try project("Fora")
        try activity("Cadastro", in: site)
        try policy([.activities, .reports], for: site, client: clinic)
        try policy([.activities], for: hidden, client: clinic)
        try database.publish(site.id, context: context)
        #expect(throws: ClientError.projectNotLinked) {
            try database.saveReportSchedule(
                ReportSchedule(clientId: clinic.id, title: "Resumo", projectIds: [outsider.id], createdAt: now),
                context: context)
        }
        let weekly = try database.saveReportSchedule(
            ReportSchedule(
                clientId: clinic.id, title: "Resumo", projectIds: [site.id], delivery: .automatic, createdAt: now),
            context: context)
        let widened = try database.saveReportSchedule(
            ReportSchedule(
                clientId: clinic.id, title: "Amplo", projectIds: [site.id, hidden.id], delivery: .automatic,
                createdAt: now), context: context)

        // Nobody has access yet: the automatic report waits for review, with the reason.
        let monday = after(3 * 86400)
        let first = try database.runReportSchedules(for: workspace.id, calendar: calendar, context: monday)
        #expect(first.count == 2)
        guard case .held(let held, let reasons) = try #require(first.first { $0.scheduleId == weekly.id }).result
        else {
            Issue.record("expected the report to be held")
            return
        }
        #expect(reasons == ["Ninguém com acesso ativo veria este relatório."])
        #expect(try snapshot().reports.first { $0.id == held }?.editorial == .draft)
        // The same period is never cut twice.
        #expect(try database.runReportSchedules(for: workspace.id, calendar: calendar, context: monday).isEmpty)

        // With an audience, a monthly schedule publishes by itself; the widened one stays held for its scope.
        try member("Ana", of: clinic, projects: [site])
        let monthly = try database.saveReportSchedule(
            ReportSchedule(
                clientId: clinic.id, title: "Mês", projectIds: [site.id], cadence: .monthly, delivery: .automatic,
                createdAt: now), context: context)
        let february = after(20 * 86400)
        let second = try database.runReportSchedules(for: workspace.id, calendar: calendar, context: february)
        guard case .published(let published) = try #require(second.first { $0.scheduleId == monthly.id }).result
        else {
            Issue.record("expected the monthly report to be published")
            return
        }
        let report = try #require(try snapshot().reports.first { $0.id == published })
        #expect(report.editorial == .published && report.publishedRevision == 1)
        #expect(try outbox().last?.entity == EntityKey.report(report))
        // The weeks after the first had nothing published: no report, and the outcome says so.
        #expect(second.filter { $0.scheduleId == widened.id }.allSatisfy { $0.result == .empty })
        let stored = try #require(try snapshot().schedules.first { $0.id == weekly.id })
        #expect(stored.lastOutcome?.hasPrefix("Nada publicado") == true)
        // The first run of the widened schedule was held because a project no longer allows reports.
        _ = first.first { $0.scheduleId == widened.id }.map { run in
            if case .held(_, let reasons) = run.result {
                #expect(reasons.contains("Um projeto da programação não permite mais relatórios. Revise o escopo."))
            } else {
                Issue.record("expected the widened report to be held")
            }
        }
    }

    @Test("before each automatic send the audience is read again: removed or narrowed people do not count")
    func scheduledAudienceIsCurrent() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let clinic = try client()
        let site = try project("Site", for: clinic)
        let app = try project("Aplicativo", for: clinic)
        try activity("Cadastro", in: site)
        try policy([.activities, .reports], for: site, client: clinic)
        try policy([.activities, .reports], for: app, client: clinic)
        try database.publish(site.id, context: context)
        try database.publish(app.id, context: context)
        // Everyone could read the site report when the schedule was written.
        let ana = try member("Ana", of: clinic, projects: [site])
        let bruno = try member("Bruno", of: clinic, projects: [site])
        let carla = try member("Carla", of: clinic, projects: [site, app])
        let weekly = try database.saveReportSchedule(
            ReportSchedule(
                clientId: clinic.id, title: "Resumo", projectIds: [site.id], delivery: .automatic, createdAt: now),
            context: context)
        let reads = { (person: PortalMembership, report: ClientReport) throws -> Bool in
            let snapshot = try self.snapshot()
            return ReportAutoPublish.reads(
                report, try #require(snapshot.memberships.first { $0.id == person.id }), client: clinic,
                policies: snapshot.policies, now: self.after(3 * 86400).now)
        }

        // Since then: Ana is revoked, Bruno suspended, and Carla's own policy closes reports on the site while
        // the app stays open to her. The intersection rule keeps her out of a site report.
        _ = try database.revoke(ana.id, context: context)
        _ = try database.setSuspended(true, bruno.id, context: context)
        try policy([.activities], for: site, client: clinic, member: carla)
        let run = try #require(
            try database.runReportSchedules(for: workspace.id, calendar: calendar, context: after(3 * 86400)).first {
                $0.scheduleId == weekly.id
            })
        guard case .held(let held, let reasons) = run.result else {
            Issue.record("expected the report to be held, got \(run.result)")
            return
        }
        #expect(reasons == ["Ninguém com acesso ativo veria este relatório."])
        let report = try #require(try snapshot().reports.first { $0.id == held })
        #expect(report.editorial == .draft)
        #expect(try !outbox().contains { $0.entity == EntityKey.report(report) })
        for person in [ana, bruno, carla] { #expect(try !reads(person, report)) }

        // Dropping Carla's own policy gives her the project's again, and she is the audience.
        try database.deletePolicy(project: site.id, member: carla.id, context: context)
        #expect(try reads(carla, report))
    }
}
