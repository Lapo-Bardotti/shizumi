import AppKit
import Foundation
import PDFKit
import ShizumiCore
import ShizumiStore
import Testing

@testable import ShizumiApp

/// Answers every operation at once. Counts requests; opens no socket.
private final class AcceptingPortal: PortalTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var sent = 0
    private(set) var uploaded = 0

    func send(_ body: Data) async throws(PortalTransportError) -> WireAck {
        guard let operation = try? PortalWire.decode(WireOperation.self, from: body) else {
            throw .rejected("schema")
        }
        lock.withLock { sent += 1 }
        return WireAck.of(operation, at: Date(timeIntervalSince1970: 0))
    }

    func upload(_ attachment: WireAttachment, data: Data) async throws(PortalTransportError) {
        lock.withLock { uploaded += 1 }
    }
}

/// Answers the owner's read routes with prepared values. Records what it was asked; opens no socket.
private final class ScriptedReader: PortalReader, @unchecked Sendable {
    var state = WireState(clients: [], entities: [], memberships: [])
    var access: [WireEvent] = []
    var admin: [WireEvent] = []
    var preview: WirePreview?
    private(set) var asked: [String] = []

    func state(clientId: String?) async throws(PortalTransportError) -> WireState {
        asked.append("state")
        return state
    }

    func events(_ log: WireEvent.Log, clientId: String?, limit: Int) async throws(PortalTransportError) -> [WireEvent] {
        asked.append("events \(log.rawValue) \(clientId ?? "")")
        return log == .access ? access : admin
    }

    func preview(membershipId: String) async throws(PortalTransportError) -> WirePreview {
        asked.append("preview \(membershipId)")
        guard let preview else { throw .rejected("unknown_membership") }
        return preview
    }
}

@MainActor
@Suite("Clients model")
struct ClientsModelTests {
    let database: AppDatabase
    let workspace: Workspace
    let model: ClientsModel
    let undoManager = UndoManager()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
        model = ClientsModel(database: database, workspaceID: workspace.id, now: { [now] in now })
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
    }

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    func project(_ name: String) throws -> Project {
        let project = try database.createProject(named: name, in: workspace.id, context: context)
        model.refresh()
        return project
    }

    @Test("a new client is selected; a project linked to it leaves the unlinked list")
    func createAndLink() throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        #expect(model.selectedClientID == clinic.id)
        #expect(model.unlinkedProjects.map(\.id) == [site.id])
        model.link(site.id, to: clinic.id)
        #expect(model.projects(of: clinic.id).map(\.id) == [site.id])
        #expect(model.unlinkedProjects.isEmpty)
        #expect(model.pendingOperations.isEmpty)
    }

    @Test("sharing from a project opens its client's page; a project without a client opens nothing")
    func shareFromProject() throws {
        let site = try project("Site")
        let loose = try project("Interno")
        let clinic = try #require(model.createClient(named: "Clínica"))
        let office = try #require(model.createClient(named: "Escritório"))
        model.link(site.id, to: clinic.id)
        model.selectedClientID = office.id
        #expect(!model.showSharing(of: loose.id))
        #expect(model.selectedClientID == office.id)
        #expect(model.showSharing(of: site.id))
        #expect(model.selectedClientID == clinic.id)
    }

    @Test("registering an activity is private, takes the project's client, and undo removes it")
    func registerActivity() throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        let work = try #require(model.registerActivity(title: "Ajuste do formulário", project: site.id, minutes: 45))
        #expect(work.editorial == .private)
        #expect(model.activities(of: clinic.id).map(\.id) == [work.id])
        #expect(model.status(of: work) == nil)
        undoManager.undo()
        #expect(model.activities(of: clinic.id).isEmpty)
    }

    @Test(
        "the sheet's activity takes the project's client, keeps author and evidence; a calendar draft is offered once")
    func logFromAnywhere() throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        #expect(model.clientProjects.map(\.id) == [site.id])

        var activity = model.newActivity(project: site.id)
        #expect(model.client(of: activity) == clinic.id && activity.state == .done)
        activity.title = "Treinamento dos usuários"
        activity.kind = .training
        activity.author = "Bia"
        activity.evidence = "ata.pdf"
        let saved = try #require(model.register(activity))
        #expect(saved.author == "Bia" && saved.evidence == "ata.pdf" && saved.editorial == .private)

        try database.saveBlock(
            TimeBlock.timed(
                workspaceId: workspace.id, kind: .commitment, title: "Reunião de alinhamento",
                from: now.addingTimeInterval(-7200), to: now.addingTimeInterval(-3600),
                timeZoneIdentifier: "America/Sao_Paulo", createdAt: now), context: context)
        var draft = try #require(model.calendarDrafts().first)
        #expect(draft.state == .planned && draft.durationMinutes == nil && draft.timeBlockId != nil)
        draft.projectId = site.id
        #expect(model.register(draft) != nil)
        #expect(model.calendarDrafts().isEmpty)
        undoManager.undo()
        #expect(model.calendarDrafts().count == 1)
    }

    @Test("from a calendar event the activity is prefilled and linked, and the event lists it")
    func logFromEvent() async throws {
        let site = try project("Site")
        let office = try project("Interno")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)

        // An outside event brought in by the test calendar; no real calendar is read or written.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let source = FakeCalendarSource()
        source.events = [
            BusyInterval(
                key: "e|1", calendarTitle: "Trabalho", start: now.addingTimeInterval(-5400),
                end: now.addingTimeInterval(-1800), isAllDay: false)
        ]
        let links = CalendarLinkModel(
            database: database, workspaceID: workspace.id, calendar: calendar, now: { [now] in now })
        links.sources = [source]
        await links.setEnabled(true, source: "fake")
        let event = try #require(
            try database.timeBlocks(in: workspace.id, endingAfter: now.addingTimeInterval(-86_400)).first(
                where: \.isSynced))

        var fromEvent = try #require(model.newActivity(from: event, task: nil))
        #expect(fromEvent.title == "Ocupado · Trabalho" && fromEvent.durationMinutes == nil)
        #expect(fromEvent.projectId == nil && fromEvent.timeBlockId == event.id && fromEvent.state == .planned)
        #expect(model.activities(loggedFrom: event.id).isEmpty)
        fromEvent.projectId = site.id
        let saved = try #require(model.register(fromEvent))
        #expect(model.activities(loggedFrom: event.id).map(\.id) == [saved.id])
        #expect(model.client(of: saved) == clinic.id)

        // Time reserved for a task brings the task's project, but only when the project has a client.
        func reserved(_ title: String, in project: Project) throws -> (TimeBlock, TaskItem) {
            var draft = TaskDraft(title: title)
            draft.projectId = project.id
            let task = try database.createTask(draft, in: workspace.id, context: context)
            let block = try database.saveBlock(
                .timed(
                    workspaceId: workspace.id, kind: .execution, taskId: task.id, title: "",
                    from: now.addingTimeInterval(3600), to: now.addingTimeInterval(5400),
                    timeZoneIdentifier: "America/Sao_Paulo", createdAt: now), context: context)
            return (block, task)
        }
        let (siteBlock, siteTask) = try reserved("Migrar o cadastro", in: site)
        let linked = try #require(model.newActivity(from: siteBlock, task: siteTask))
        #expect(linked.title == "Migrar o cadastro" && linked.projectId == site.id && linked.durationMinutes == nil)
        #expect(model.client(of: linked) == clinic.id && linked.taskIds == [siteTask.id])
        let (internalBlock, internalTask) = try reserved("Arrumar a pasta", in: office)
        #expect(model.newActivity(from: internalBlock, task: internalTask)?.projectId == nil)
    }

    @Test("an empty name or a bad address is said in words, and nothing is saved")
    func errors() throws {
        #expect(model.createClient(named: "  ") == nil)
        #expect(model.errorMessage == "Dê um nome antes de salvar.")
        model.errorMessage = nil
        let clinic = try #require(model.createClient(named: "Clínica"))
        var ana = model.draftMembership(for: clinic.id)
        ana.name = "Ana"
        ana.email = "não é e-mail"
        #expect(!model.save(ana))
        #expect(model.errorMessage == "O e-mail não parece válido.")
        #expect(model.memberships(of: clinic.id).isEmpty)
    }

    @Test("without a portal nothing is sent and the queue waits; with one, it is delivered")
    func delivery() async throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        var policy = try #require(model.draftPolicy(for: site.id))
        policy.allowedFields = [.projectStatus]
        #expect(model.save(policy))
        model.publish(site.id)
        let queued = model.pendingOperations.count
        #expect(queued > 0)

        let portal = AcceptingPortal()
        model.transport = portal
        await model.deliver()
        #expect(portal.sent == 0)
        #expect(model.notice?.contains("não está configurado") == true)

        model.savePortalAddress("https://portal.example.com")
        await model.deliver()
        #expect(portal.sent == queued)
        #expect(model.pendingOperations.isEmpty)
        #expect(model.lastDelivery?.acknowledged == queued)
    }

    @Test("attaching takes a copy and undo removes it; redo brings back the same copy; a text file is refused")
    func reportAttachments() throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        var policy = try #require(model.draftPolicy(for: site.id))
        policy.allowedFields = [.activities, .reports]
        #expect(model.save(policy))
        let today = model.day(of: now)
        let report = try #require(
            model.draftReport(for: clinic.id, title: "Semana", from: today, through: today, projects: [site.id]))
        let folder = FileManager.default.temporaryDirectory.appending(path: "model-attachments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pdf = folder.appending(path: "ata.pdf")
        try Data("%PDF-1.4\nAta\n".utf8).write(to: pdf)
        let text = folder.appending(path: "nota.pdf")
        try Data("só texto".utf8).write(to: text)

        model.attach([pdf], to: report.id)
        let attached = try #require(model.attachments(of: report.id).first)
        undoManager.undo()
        #expect(model.attachments(of: report.id).isEmpty)
        undoManager.redo()
        #expect(model.attachments(of: report.id).map(\.publicId) == [attached.publicId])

        model.attach([text], to: report.id)
        #expect(model.errorMessage == "Só PDF, PNG ou JPEG podem ser anexados a um relatório.")
        #expect(model.attachments(of: report.id).count == 1)
    }

    @Test("a revocation made offline shows as pending until the server hears it")
    func pendingRevocation() async throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        var ana = model.draftMembership(for: clinic.id)
        ana.name = "Ana"
        ana.email = "ana@example.com"
        ana.projectIds = [site.id]
        #expect(model.save(ana))
        model.invite(ana.id)
        model.revoke(ana.id)
        let revoked = try #require(model.memberships(of: clinic.id).first)
        #expect(revoked.state == .revoked)
        #expect(model.isRevocationPending(revoked))

        model.savePortalAddress("https://portal.example.com")
        model.transport = AcceptingPortal()
        await model.deliver()
        let after = try #require(model.memberships(of: clinic.id).first)
        #expect(!model.isRevocationPending(after))
    }

    @Test("the preview shown is the bytes that would be sent")
    func previewBytes() throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        var policy = try #require(model.draftPolicy(for: site.id))
        policy.allowedFields = [.projectStatus]
        #expect(model.save(policy))
        let documents = model.preview(of: site.id)
        let document = try #require(documents.first)
        let expected = String(decoding: try PortalWire.encode(document.document), as: UTF8.self)
        #expect(model.previewBytes(document) == expected)
        #expect(model.previewBytes(document).contains("Site"))
    }

    @Test("a person's policy starts as a copy of everyone's; tasks are chosen one by one; reset goes back")
    func personalPolicy() throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        func task(_ title: String) throws -> TaskItem {
            var draft = TaskDraft(title: title)
            draft.projectId = site.id
            return try database.createTask(draft, in: workspace.id, context: context)
        }
        let first = try task("Página inicial")
        let second = try task("Formulário")
        var everyone = try #require(model.draftPolicy(for: site.id))
        everyone.allowedFields = [.projectStatus, .tasks]
        #expect(model.save(everyone))
        var ana = model.draftMembership(for: clinic.id)
        ana.name = "Ana"
        ana.email = "ana@example.com"
        ana.projectIds = [site.id]
        #expect(model.save(ana))
        #expect(model.audiences(of: clinic.id).map(\.id) == [ana.id])

        let draft = try #require(model.draftPolicy(for: site.id, member: ana.id))
        #expect(draft.allowedFields == [.projectStatus, .tasks] && draft.membershipId == ana.id)
        #expect(model.policy(for: site.id, member: ana.id) == nil)
        #expect(model.publicationItems(of: site.id).tasks.map(\.id) == [first.id, second.id])
        model.setTask(second.id, selected: true, in: draft)
        let personal = try #require(model.policy(for: site.id, member: ana.id))
        #expect(personal.selectedTaskIds == [second.id])
        #expect(model.policy(for: site.id)?.selectedTaskIds.isEmpty == true)

        model.resetPolicy(for: site.id, member: ana.id)
        #expect(model.policy(for: site.id, member: ana.id) == nil)
        model.revoke(ana.id)
        #expect(model.audiences(of: clinic.id).isEmpty)
    }

    @Test("acceptance, last access, the preview as one person and the log come from the portal, filtered here")
    func accessFromPortal() async throws {
        let site = try project("Site")
        let app = try project("App")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        model.link(app.id, to: clinic.id)
        var ana = model.draftMembership(for: clinic.id)
        ana.name = "Ana"
        ana.email = "ana@example.com"
        ana.projectIds = [site.id]
        #expect(model.save(ana))
        model.invite(ana.id)
        let person = try #require(model.memberships(of: clinic.id).first)

        // Without a portal nothing is asked.
        await model.refreshServerState()
        #expect(model.notice?.contains("não está configurado") == true && model.serverCheckedAt == nil)

        let reader = ScriptedReader()
        model.reader = reader
        let accepted = Date(timeIntervalSince1970: 1_800_000_100)
        reader.state = WireState(
            clients: [], entities: [],
            memberships: [
                .init(
                    id: person.publicId, clientId: clinic.publicId, state: "active", revision: 2, acceptedAt: accepted,
                    lastAccessAt: accepted.addingTimeInterval(60))
            ])
        await model.refreshServerState()
        let server = try #require(model.serverState(of: person))
        #expect(server.acceptedAt == accepted)
        #expect(AccessSection.serverText(server).hasPrefix("No portal: Aceito em"))

        await model.previewAsMember(person.id)
        #expect(model.memberPreview == nil && model.notice?.contains("ainda não conhece") == true)
        reader.preview = try PortalWire.decode(
            WirePreview.self,
            from: Data(
                """
                {"client":{"slug":"clinica","name":"Clínica"},"member":{"name":"Ana"},
                 "overview":{"lastPublishedAt":null,"projects":[],"counts":{},"today":[],"upcoming":[]},
                 "projects":[{"id":"p","name":"Site","status":"doing","nextSteps":[],"updatedAt":"2026-12-01T10:00:00.000Z"}],
                 "activities":[],"schedule":{"items":[],"edges":[],"lastPublishedAt":null},"reports":[]}
                """.utf8))
        await model.previewAsMember(person.id)
        #expect(model.memberPreview?.projects.map(\.name) == ["Site"])
        #expect(reader.asked.contains("preview \(person.publicId)"))

        let siteLink = try #require(model.link(of: site.id))
        reader.access = [
            WireEvent(
                id: 1, at: accepted, action: "view", resource: "projeto:\(siteLink.publicId)", result: "ok",
                membershipId: person.publicId),
            WireEvent(
                id: 2, at: accepted.addingTimeInterval(5), action: "sign_in", result: "ok", membershipId: "outra"),
        ]
        reader.admin = [
            WireEvent(
                id: 1, at: accepted.addingTimeInterval(-60), action: "upsert:membership", resource: person.publicId,
                result: "applied:invited")
        ]
        await model.loadAccessLog(for: clinic.id)
        #expect(reader.asked.contains("events access \(clinic.publicId)"))
        #expect(model.accessLog.count == 3)
        #expect(model.accessLog.contains { $0.text == "Abriu o projeto Site" })
        model.logPerson = person.publicId
        #expect(model.filteredAccessLog.count == 2)
        model.logProject = site.id
        #expect(model.filteredAccessLog.map(\.text) == ["Abriu o projeto Site"])
        model.logProject = app.id
        #expect(model.filteredAccessLog.isEmpty)
    }

    @Test("from Settings only access changes leave; content stays in the queue")
    func securityDelivery() async throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        var policy = try #require(model.draftPolicy(for: site.id))
        policy.allowedFields = [.projectStatus]
        #expect(model.save(policy))
        var ana = model.draftMembership(for: clinic.id)
        ana.name = "Ana"
        ana.email = "ana@example.com"
        ana.projectIds = [site.id]
        #expect(model.save(ana))
        model.invite(ana.id)
        model.publish(site.id)
        model.revoke(ana.id)
        #expect(!model.pendingAccessOperations.isEmpty)

        model.savePortalAddress("https://portal.example.com")
        let portal = AcceptingPortal()
        model.transport = portal
        await model.deliver(securityOnly: true)
        #expect(model.pendingAccessOperations.isEmpty)
        let left = model.pendingOperations.map { $0.entity.split(separator: ":")[0] }
        #expect(left.contains("project") && !left.contains("membership") && !left.contains("client"))
        #expect(!model.isRevocationPending(try #require(model.memberships(of: clinic.id).first)))
    }

    @Test("a logo is chosen from a file, said in words when unreadable, and removed")
    func logo() throws {
        let clinic = try #require(model.createClient(named: "Clínica"))
        let folder = FileManager.default.temporaryDirectory.appending(path: "pos-logo-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = NSImage(size: NSSize(width: 600, height: 300), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: folder.appending(path: "logo.png"))
        try Data("não é imagem".utf8).write(to: folder.appending(path: "texto.png"))

        model.setLogo(from: folder.appending(path: "logo.png"), of: clinic.id)
        #expect(model.clients.first?.logo.map { ClientLogo.contentType(of: $0) } == "image/png")
        model.setLogo(from: folder.appending(path: "texto.png"), of: clinic.id)
        #expect(model.errorMessage == "Não deu para ler essa imagem. Use um PNG ou JPEG.")
        #expect(model.clients.first?.logo != nil)
        model.removeLogo(of: clinic.id)
        #expect(model.clients.first?.logo == nil)
    }

    @Test("the assistant words a report as a draft to review; nothing is queued, and without a model it says so")
    func wordedReport() async throws {
        let site = try project("Site")
        let clinic = try #require(model.createClient(named: "Clínica"))
        model.link(site.id, to: clinic.id)
        var policy = try #require(model.draftPolicy(for: site.id))
        policy.allowedFields = [.activities, .reports]
        #expect(model.save(policy))
        let activity = try database.saveActivity(
            WorkActivity(
                workspaceId: workspace.id, projectId: site.id, title: "Cadastro", kind: .implementation,
                privateSummary: "Resumo privado", publicDescription: "Formulário de cadastro no ar", occurredAt: now,
                timeZoneIdentifier: "America/Sao_Paulo", createdAt: now), context: context)
        try database.setEditorial(.draft, of: activity.id, context: context)
        try database.setEditorial(.approved, of: activity.id, context: context)
        model.publish(site.id)
        let today = model.day(of: now)
        let report = try #require(
            model.draftReport(for: clinic.id, title: "Semana", from: today, through: today, projects: [site.id]))
        let queued = model.pendingOperations.count

        await model.wordReport(report.id)
        #expect(model.notice?.contains("Ligue a IA") == true)

        let provider = ScriptedProvider(turns: [
            .init(["L1: O formulário de cadastro ", "já está no ar.\nL9: inventada"])
        ])
        model.reporter = { provider }
        await model.wordReport(report.id)
        let worded = try #require(model.reports(of: clinic.id).first)
        #expect(worded.editorial == .draft && worded.document.wordedBy == "scripted")
        #expect(
            worded.document.days.first?.projects.first?.lines.map(\.wording) == [
                "O formulário de cadastro já está no ar."
            ])
        #expect(model.pendingOperations.count == queued)
        #expect(model.notice?.contains("nada foi publicado") == true)
        // What was sent is the client-facing text, never the private summary.
        let sent = try #require(provider.requests.first?.messages.first?.text)
        #expect(sent.contains("L1: Site: Cadastro. Formulário de cadastro no ar") && !sent.contains("Resumo privado"))
    }

    @Test("the connection test says what is missing before it tries anything")
    func connectionTest() async throws {
        await model.testConnection()
        #expect(model.connectionText == "Informe um endereço com https.")
        model.savePortalAddress("https://portal.example.com")
        await model.testConnection()
        // No Keychain in tests: the token is missing, and nothing was sent anywhere.
        #expect(model.connectionText == "Guarde a chave do portal antes de testar.")
        #expect(!model.hasOwnerToken && !model.isPortalConfigured)
    }
}

@Test("a report PDF has the client's brand on every page and spans pages when long")
func reportPDF() throws {
    let lines = (1...120).map {
        ReportLine(activityPublicId: "a\($0)", title: "Atividade \($0)", description: "Texto público", kind: "meeting")
    }
    let document = ReportDocument(
        title: "Resumo de novembro", periodStart: "2026-11-01", periodEnd: "2026-11-30", version: 2,
        cutoffAt: Date(timeIntervalSince1970: 1_800_000_000),
        days: [
            ReportDay(day: "2026-11-03", projects: [ReportProject(projectPublicId: "p", name: "Site", lines: lines)])
        ])
    let report = ClientReport(
        clientId: ClientOrganization.ID(), title: document.title, periodStart: Day(iso: "2026-11-01")!,
        periodEnd: Day(iso: "2026-11-30")!, projectIds: [], cutoffAt: document.cutoffAt, document: document,
        createdAt: document.cutoffAt)
    let pdf = try #require(PDFDocument(data: ReportPDF.data(for: report, brand: "Clínica Aurora")))
    #expect(pdf.pageCount > 1)
    for index in 0..<pdf.pageCount {
        #expect(pdf.page(at: index)?.string?.contains("Clínica Aurora · página \(index + 1)") == true)
    }
    #expect(pdf.string?.contains("Atividade 120") == true)
}
