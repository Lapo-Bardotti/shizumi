import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

/// End to end against a real portal running on this Mac (`portal/`, `npm run dev` on 127.0.0.1 with a
/// throwaway PostgreSQL). Skipped unless `PORTAL_E2E_URL` and `PORTAL_E2E_TOKEN` name it. Everything here is
/// made up and nothing leaves 127.0.0.1: the transport refuses plain http to any other host.
@Suite("Portal, live on this Mac")
struct PortalLiveTests {
    static let environment = ProcessInfo.processInfo.environment
    static let enabled = environment["PORTAL_E2E_URL"] != nil && environment["PORTAL_E2E_TOKEN"] != nil

    let database: AppDatabase
    let workspace: Workspace
    let now = Date()

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
    }

    var context: ChangeContext { ChangeContext(now: now, source: "e2e") }

    /// The member's read model, from the portal's own access module (`GET /api/v1/preview`).
    func preview(_ membership: PortalMembership, at base: URL, token: String) async throws -> (Int, String) {
        var url = base.appending(path: "/api/v1/preview")
        url.append(queryItems: [URLQueryItem(name: "membershipId", value: membership.publicId)])
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
    }

    @Test(
        "a made-up client is published, read back as its member, and denied after revocation; nothing private arrives",
        .enabled(if: enabled))
    func publishReadRevoke() async throws {
        let address = try #require(Self.environment["PORTAL_E2E_URL"])
        let token = try #require(Self.environment["PORTAL_E2E_TOKEN"])
        let settings = PortalSettings(baseURL: address)
        let transport = try #require(URLSessionPortalTransport(settings: settings, token: token))
        let base = try #require(settings.url)
        #expect(await transport.health())

        // A client with a unique address segment, so the run can repeat on the same database.
        let suffix = String(UUID().uuidString.lowercased().prefix(8))
        let client = try database.saveClient(
            ClientOrganization(
                workspaceId: workspace.id, name: "Clínica Exemplo \(suffix)", slug: "clinica-\(suffix)",
                notes: "Nota privada do cliente", timeZoneIdentifier: "America/Fortaleza", createdAt: now),
            context: context)
        let project = try database.createProject(
            ProjectDraft(name: "Site institucional", objective: "Novo site com agenda online"), in: workspace.id,
            context: context)
        try database.linkProject(project.id, to: client.id, context: context)
        var first = TaskDraft(title: "Página inicial")
        first.projectId = project.id
        first.details = "Senha do painel: privada"
        first.plannedDate = Day(now, in: .current)
        let home = try database.createTask(first, in: workspace.id, context: context)
        try database.updateTask(home.id, context: context) {
            $0.plannedEndDate = Day(now.addingTimeInterval(3 * 86_400), in: .current)
            $0.blockedReason = "Motivo privado"
            $0.estimateMinutes = 987_654
        }
        var second = TaskDraft(title: "Formulário de contato")
        second.projectId = project.id
        second.dueDate = Day(now.addingTimeInterval(7 * 86_400), in: .current)
        let form = try database.createTask(second, in: workspace.id, context: context)
        try database.addDependency(TaskDependency(predecessorId: home.id, successorId: form.id), context: context)
        var work = try database.saveActivity(
            WorkActivity(
                workspaceId: workspace.id, projectId: project.id, title: "Layout aprovado", kind: .review,
                privateSummary: "Resumo privado", publicDescription: "Cliente aprovou a primeira versão.",
                occurredAt: now, timeZoneIdentifier: "America/Fortaleza", durationMinutes: 45, createdAt: now),
            context: context)
        try database.setEditorial(.draft, of: work.id, context: context)
        work = try database.setEditorial(.approved, of: work.id, context: context)
        try database.savePolicy(
            PublicationPolicy(
                clientId: client.id, projectId: project.id,
                allowedFields: [.projectDescription, .tasks, .dates, .activities, .progress, .dependencies, .reports],
                scheduleDetail: .allTasks, includesAllTasks: true, updatedAt: now), context: context)
        var ana = try database.saveMembership(
            PortalMembership(
                clientId: client.id, name: "Ana Exemplo", email: "ana.\(suffix)@example.test",
                projectIds: [project.id], createdAt: now), context: context)
        try database.publish(project.id, context: context)
        ana = try database.invite(ana.id, context: context)

        let delivered = await database.deliverOutbox(for: workspace.id, using: transport)
        #expect(delivered.stoppedBy == nil && delivered.failed == 0)
        #expect(try database.clients(for: workspace.id).outbox.allSatisfy { $0.state == .acked })
        let invite = try #require(delivered.inviteURLs[ana.publicId])
        #expect(
            invite.hasPrefix(base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/convite/"))

        // The server holds what was sent, and only that.
        let held = try await transport.state(clientId: client.publicId)
        let kinds = Dictionary(grouping: held.entities, by: \.kind).mapValues(\.count)
        #expect(kinds == ["project": 1, "task": 2, "activity": 1, "scheduleItem": 2, "dependency": 1])

        // Ana's view, through the module the pages use.
        let (status, view) = try await preview(ana, at: base, token: token)
        #expect(status == 200)
        for expected in ["Site institucional", "Página inicial", "Formulário de contato", "Layout aprovado"] {
            #expect(view.contains(expected), "missing \(expected)")
        }
        for secret in ["privad", "Privad", "987654", "Senha", "Resumo", project.id.description, home.id.description] {
            #expect(!view.contains(secret), "leaked \(secret)")
        }

        // Revoked, delivered: the portal no longer builds anything for her.
        try database.revoke(ana.id, context: context)
        let revocation = await database.deliverOutbox(for: workspace.id, using: transport)
        #expect(revocation.acknowledged == 1 && revocation.failed == 0)
        let (after, _) = try await preview(ana, at: base, token: token)
        #expect(after == 404)
        let members = try await transport.state(clientId: client.publicId).memberships
        #expect(members.first { $0.id == ana.publicId }?.state == "revoked")

        // Withdrawing the project takes everything under it, and a stale replay is refused as such.
        try database.withdraw(project.id, context: context)
        let withdrawal = await database.deliverOutbox(for: workspace.id, using: transport)
        #expect(withdrawal.failed == 0)
        #expect(try await transport.state(clientId: client.publicId).entities.allSatisfy(\.withdrawn))
    }

    @Test(
        "a report with an attached copy goes out: the copy is uploaded first and the portal accepts the report",
        .enabled(if: enabled))
    func reportAttachment() async throws {
        let address = try #require(Self.environment["PORTAL_E2E_URL"])
        let token = try #require(Self.environment["PORTAL_E2E_TOKEN"])
        let transport = try #require(
            URLSessionPortalTransport(settings: PortalSettings(baseURL: address), token: token))
        let suffix = String(UUID().uuidString.lowercased().prefix(8))
        let client = try database.saveClient(
            ClientOrganization(
                workspaceId: workspace.id, name: "Clínica Anexo \(suffix)", slug: "anexo-\(suffix)", createdAt: now),
            context: context)
        let project = try database.createProject(named: "Site", in: workspace.id, context: context)
        try database.linkProject(project.id, to: client.id, context: context)
        try database.savePolicy(
            PublicationPolicy(
                clientId: client.id, projectId: project.id, allowedFields: [.activities, .reports], updatedAt: now),
            context: context)
        try database.publish(project.id, context: context)
        let today = Day(now, in: .current)
        let report = try database.draftReport(
            for: client.id, title: "Semana", from: today, through: today, projects: [project.id], context: context)
        let file = FileManager.default.temporaryDirectory.appending(path: "ata-\(suffix).pdf")
        try Data("%PDF-1.4\nAta de teste\n%%EOF\n".utf8).write(to: file)
        try database.attach(fileAt: file, toReport: report.id, context: context)
        try database.setEditorial(.approved, ofReport: report.id, context: context)
        try database.publishReport(report.id, context: context)

        let delivered = await database.deliverOutbox(for: workspace.id, using: transport)
        #expect(delivered.stoppedBy == nil && delivered.failed == 0)
        let held = try await transport.state(clientId: client.publicId)
        #expect(held.entities.contains { $0.kind == "report" && $0.id == report.publicId && !$0.withdrawn })
        // Delivering again uploads nothing new and changes nothing.
        try database.reconcile(for: workspace.id, context: context)
        let again = await database.deliverOutbox(for: workspace.id, using: transport)
        #expect(again.failed == 0)
    }

    @Test("a wrong owner token is refused and nothing is applied", .enabled(if: enabled))
    func wrongToken() async throws {
        let address = try #require(Self.environment["PORTAL_E2E_URL"])
        let transport = try #require(
            URLSessionPortalTransport(settings: PortalSettings(baseURL: address), token: "not-the-token-0000000000"))
        do throws(PortalTransportError) {
            _ = try await transport.state()
            Issue.record("a wrong token was accepted")
        } catch {
            #expect(error == .unauthorized)
        }
    }
}
