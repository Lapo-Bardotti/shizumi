import Foundation
import OSLog
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// State and actions of the Clients tab. Everything here is private until a policy lets a field
/// out, the owner publishes, and the outbox delivers. The preview is built by the same code that builds
/// what would be sent, so what the owner reads is what the client would receive.
@MainActor
@Observable
public final class ClientsModel {
    public private(set) var snapshot = ClientsSnapshot()
    public var selectedClientID: ClientOrganization.ID?
    /// Invitation addresses confirmed by the server in this session, by membership public id. Memory only.
    public private(set) var inviteURLs: [String: String] = [:]
    /// What the last connection test found, in words.
    public private(set) var connectionText: String?
    public private(set) var isTestingConnection = false
    public private(set) var lastDelivery: DeliveryReport?
    public private(set) var isDelivering = false
    public var notice: String?
    public var errorMessage: String?
    @ObservationIgnored public weak var undoManager: UndoManager?
    /// Talks to the portal. Tests set a scripted one; otherwise it is built from the address and the token in
    /// the Keychain, and nothing is ever sent without both.
    @ObservationIgnored public var transport: (any PortalTransport)?
    /// The model that words a report for the client, when one can answer now. Wired to the assistant.
    @ObservationIgnored public var reporter: () -> (any ModelProvider)? = { nil }
    public private(set) var wordingReport: ClientReport.ID?
    /// Reads state, logs and previews back from the portal. Tests set a scripted one.
    @ObservationIgnored public var reader: (any PortalReader)?
    /// What the server said of each access, by public id, at the last check. Memory only.
    public private(set) var serverMemberships: [String: WireState.Membership] = [:]
    public private(set) var serverCheckedAt: Date?
    public private(set) var isRefreshingServer = false
    /// "Ver como esta pessoa": the portal's own answer for one person, while the sheet is open.
    public var memberPreview: WirePreview?
    /// Both portal logs of the selected client, newest first, as last loaded.
    public private(set) var accessLog: [AccessLogLine] = []
    public private(set) var isLoadingLog = false
    /// Filters of the Acessos log: a person's public id and a project.
    public var logPerson: String?
    public var logProject: Project.ID?
    /// Where the owner token lives. Nil keeps this model away from the Keychain (previews, snapshots, tests).
    @ObservationIgnored private let keychain: PortalKeychain?
    /// Mirrors whether a token is stored, without keeping the token.
    public private(set) var hasOwnerToken = false

    @ObservationIgnored private var token: ObservationToken?
    private let database: AppDatabase
    private let workspaceID: Workspace.ID
    private let now: () -> Date
    public let calendar: Calendar
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "clients")

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init, keychain: PortalKeychain? = nil
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.calendar = calendar
        self.now = now
        self.keychain = keychain
        hasOwnerToken = keychain?.hasToken ?? false
        token = database.observeClients(
            for: workspaceID, onError: { [weak self] in self?.report($0) },
            onChange: { [weak self] in self?.receive($0) })
        runSchedules()
    }

    // MARK: What is on screen

    public var clients: [ClientOrganization] { snapshot.clients }
    public var selectedClient: ClientOrganization? { snapshot.clients.first { $0.id == selectedClientID } }
    public var today: Day { Day(now(), in: calendar) }

    public func contacts(of client: ClientOrganization.ID) -> [ClientContact] {
        snapshot.contacts.filter { $0.clientId == client }
    }

    public func projects(of client: ClientOrganization.ID) -> [Project] {
        let linked = Set(snapshot.links.filter { $0.clientId == client }.map(\.projectId))
        return snapshot.projects.filter { linked.contains($0.id) }
    }

    /// Projects not linked to any client: a project belongs to one client at most.
    public var unlinkedProjects: [Project] {
        let linked = Set(snapshot.links.map(\.projectId))
        return snapshot.projects.filter { !linked.contains($0.id) }
    }

    public func link(of project: Project.ID) -> ClientProjectLink? { snapshot.links.first { $0.projectId == project } }

    /// Opens what the project's client sees, for "Compartilhar" from the project. False, and
    /// nothing changes, when the project has no client: sharing goes through the client's portal.
    @discardableResult
    public func showSharing(of project: Project.ID) -> Bool {
        guard let client = link(of: project)?.clientId else { return false }
        selectedClientID = client
        return true
    }

    public func activities(of client: ClientOrganization.ID) -> [WorkActivity] {
        snapshot.activities.filter { $0.clientId == client }
    }

    public func memberships(of client: ClientOrganization.ID) -> [PortalMembership] {
        snapshot.memberships.filter { $0.clientId == client }
    }

    public func reports(of client: ClientOrganization.ID) -> [ClientReport] {
        snapshot.reports.filter { $0.clientId == client }
    }

    /// The policy for everyone with access to the project, or for one person when given.
    public func policy(for project: Project.ID, member: PortalMembership.ID? = nil) -> PublicationPolicy? {
        snapshot.policies.first { $0.projectId == project && $0.membershipId == member }
    }

    /// Operations the server has not confirmed yet, oldest first.
    public var pendingOperations: [OutboxOperation] { snapshot.outbox.filter(\.isOpen) }

    /// A revocation written here and not yet heard by the server. Until then the person may still see
    /// what was out; the screen says so.
    public func isRevocationPending(_ membership: PortalMembership) -> Bool {
        membership.state == .revoked
            && snapshot.outbox.contains { $0.isOpen && $0.entity == EntityKey.membership(membership) }
    }

    public func status(of entity: String) -> PublicationStatus? { PublicationStatus.of(snapshot.latest(entity)) }

    public func status(of activity: WorkActivity) -> PublicationStatus? {
        status(of: EntityKey.activity(activity))
    }

    public func status(of report: ClientReport) -> PublicationStatus? { status(of: EntityKey.report(report)) }

    public var isPortalConfigured: Bool { snapshot.settings.url != nil && (transport != nil || hasOwnerToken) }

    /// The way to the portal right now: the scripted one, or one built from the address and the Keychain.
    private var currentTransport: (any PortalTransport)? {
        transport ?? URLSessionPortalTransport(settings: snapshot.settings, token: keychain?.token())
    }

    /// Called after the portal's address or key changes, so what reads from the portal starts over.
    @ObservationIgnored public var onPortalChange: @MainActor () -> Void = {}

    /// The same portal, for the connected GitHub mode. Nil until the address and the key are set.
    public var evidenceSource: (any GitHubEvidenceSource)? {
        guard isPortalConfigured else { return nil }
        return currentTransport as? any GitHubEvidenceSource
    }

    /// The latest operation about the project itself, for its publication badge.
    public func status(of link: ClientProjectLink) -> PublicationStatus? { status(of: EntityKey.project(link)) }

    // MARK: Clients and contacts

    @discardableResult
    public func createClient(named name: String) -> ClientOrganization? {
        let client = ClientOrganization(workspaceId: workspaceID, name: name, createdAt: now())
        var saved: ClientOrganization?
        attempt { saved = try database.saveClient(client, context: context()) }
        if let saved { selectedClientID = saved.id }
        return saved
    }

    public func save(_ client: ClientOrganization) {
        attempt { _ = try database.saveClient(client, context: context()) }
    }

    /// Sets the client's logo from an image file, shrunk on the way in.
    public func setLogo(from url: URL, of clientID: ClientOrganization.ID) {
        attempt {
            let data = try Data(contentsOf: url)
            _ = try database.setLogo(data, of: clientID, context: context())
        }
    }

    public func removeLogo(of clientID: ClientOrganization.ID) {
        attempt { _ = try database.setLogo(nil, of: clientID, context: context()) }
    }

    public func draftContact(for client: ClientOrganization.ID) -> ClientContact {
        ClientContact(clientId: client, name: "", createdAt: now())
    }

    @discardableResult
    public func save(_ contact: ClientContact) -> Bool {
        let isNew = !snapshot.contacts.contains { $0.id == contact.id }
        return attempt {
            let saved = try database.saveContact(contact, context: context())
            if isNew { registerUndo(L("Adicionar contato")) { $0.deleteContact(saved.id) } }
        }
    }

    public func deleteContact(_ id: ClientContact.ID) {
        attempt {
            let removed = try database.deleteContact(id, context: context())
            registerUndo(L("Remover contato")) { $0.save(removed) }
        }
    }

    public func link(_ project: Project.ID, to client: ClientOrganization.ID) {
        attempt { _ = try database.linkProject(project, to: client, context: context()) }
    }

    /// Unlinking withdraws whatever of the project was out and removes it from every person's scope.
    public func unlink(_ project: Project.ID) {
        attempt { try database.unlinkProject(project, context: context()) }
    }

    // MARK: Work log

    /// "Registrar atividade": the quick capture. Private by default; publishing is a separate act.
    @discardableResult
    public func registerActivity(
        title: String, project: Project.ID?, kind: WorkActivity.Kind = .implementation, minutes: Int? = nil
    ) -> WorkActivity? {
        var activity = newActivity()
        activity.title = title
        activity.kind = kind
        activity.clientId = project.flatMap(snapshot.client(of:)) ?? selectedClientID
        activity.projectId = project
        activity.durationMinutes = minutes
        return register(activity)
    }

    /// A blank activity for the "Registrar atividade" sheet: now, in this time zone, done, by the owner.
    public func newActivity(project: Project.ID? = nil) -> WorkActivity {
        var activity = WorkActivity(
            workspaceId: workspaceID, title: "", occurredAt: now(), timeZoneIdentifier: calendar.timeZone.identifier,
            createdAt: now())
        activity.projectId = project
        activity.clientId = project.flatMap(snapshot.client(of:))
        return activity
    }

    /// Saves a new activity from anywhere in the app, with one undo step.
    @discardableResult
    public func register(_ activity: WorkActivity) -> WorkActivity? {
        var saved: WorkActivity?
        attempt {
            saved = try database.saveActivity(activity, context: context())
            if let id = saved?.id { registerUndo(L("Registrar atividade")) { $0.deleteActivity(id) } }
        }
        return saved
    }

    /// Commitments that ended in the last days and were not drafted yet, as planned activities to confirm.
    public func calendarDrafts() -> [WorkActivity] {
        let since = now().addingTimeInterval(-Double(WorklogDrafts.days) * 86_400)
        let blocks = (try? database.timeBlocks(in: workspaceID, endingAfter: since)) ?? []
        return WorklogDrafts.fromCalendar(
            blocks: blocks, activities: snapshot.activities, workspace: workspaceID, now: now())
    }

    /// "Registrar atividade" from a calendar event: the draft of `WorklogDrafts.fromEvent`, with the task's
    /// project kept only when it is linked to a client, the only projects a work log can go to.
    public func newActivity(from block: TimeBlock, task: TaskItem?) -> WorkActivity? {
        guard var draft = WorklogDrafts.fromEvent(block, task: task, workspace: workspaceID, now: now()) else {
            return nil
        }
        if let project = draft.projectId, snapshot.client(of: project) == nil { draft.projectId = nil }
        draft.clientId = draft.projectId.flatMap(snapshot.client(of:))
        return draft
    }

    /// Activities logged from a calendar event, newest first, for the event's detail.
    public func activities(loggedFrom block: TimeBlock.ID) -> [WorkActivity] {
        snapshot.activities.filter { $0.timeBlockId == block }.sorted { $0.occurredAt > $1.occurredAt }
    }

    /// The client an activity counts for: its project's, or the one chosen for a loose activity.
    public func client(of activity: WorkActivity) -> ClientOrganization.ID? {
        activity.projectId.flatMap(snapshot.client(of:)) ?? activity.clientId
    }

    /// Projects linked to a client, the only ones whose work log has somewhere to go.
    public var clientProjects: [Project] {
        let linked = Set(snapshot.links.map(\.projectId))
        return snapshot.projects.filter { linked.contains($0.id) }
    }

    @discardableResult
    public func save(_ activity: WorkActivity) -> Bool {
        attempt { _ = try database.saveActivity(activity, context: context()) }
    }

    public func setEditorial(_ state: EditorialState, of activity: WorkActivity.ID) {
        attempt { _ = try database.setEditorial(state, of: activity, context: context()) }
    }

    /// Deleting a published activity withdraws it from the portal first.
    public func deleteActivity(_ id: WorkActivity.ID) {
        attempt {
            let removed = try database.deleteActivity(id, context: context())
            registerUndo(L("Excluir atividade")) { $0.save(removed) }
        }
    }

    public func withdraw(activity id: WorkActivity.ID) {
        attempt { _ = try database.withdrawActivity(id, context: context()) }
    }

    // MARK: Sharing

    /// A new policy for everyone lets nothing out: the owner adds fields one by one. A person's own policy
    /// starts as a copy of everyone's, to be narrowed: it can never let out more than that one.
    public func draftPolicy(for project: Project.ID, member: PortalMembership.ID? = nil) -> PublicationPolicy? {
        guard let client = snapshot.client(of: project) else { return nil }
        if let stored = policy(for: project, member: member) { return stored }
        if member != nil, var copy = policy(for: project, member: nil) {
            copy.id = PublicationPolicy.ID()
            copy.membershipId = member
            return copy
        }
        return PublicationPolicy(clientId: client, projectId: project, membershipId: member, updatedAt: now())
    }

    @discardableResult
    public func save(_ policy: PublicationPolicy) -> Bool {
        attempt { _ = try database.savePolicy(policy, context: context()) }
    }

    /// People a policy can be written for: everyone of the client whose access was not revoked.
    public func audiences(of client: ClientOrganization.ID) -> [PortalMembership] {
        memberships(of: client).filter { $0.state != .revoked }
    }

    /// Takes away a person's own policy: they see what everyone with access sees.
    public func resetPolicy(for project: Project.ID, member: PortalMembership.ID) {
        attempt { try database.deletePolicy(project: project, member: member, context: context()) }
    }

    /// The tasks and milestones of a project, for choosing them one by one.
    public func publicationItems(of project: Project.ID) -> PublicationItems {
        do { return try database.publicationItems(of: project) } catch {
            report(error)
            return PublicationItems()
        }
    }

    /// Keeps the owner's note about a changed forecast. It goes out with the next publication of the project.
    @discardableResult
    public func saveForecastNote(_ text: String, for itemKey: String, in project: Project.ID) -> Bool {
        attempt { try database.saveForecastNote(text, for: itemKey, in: project, context: context()) }
    }

    /// Adds or removes one task from the ones the policy lets out.
    public func setTask(_ task: TaskItem.ID, selected: Bool, in policy: PublicationPolicy) {
        var edited = policy
        if selected { edited.selectedTaskIds.insert(task) } else { edited.selectedTaskIds.remove(task) }
        save(edited)
    }

    /// Exactly what each audience would receive now, built by the code that builds the payload.
    public func preview(of project: Project.ID) -> [AudienceDocument] {
        do { return try database.previewDocuments(for: project, now: now()) } catch {
            report(error)
            return []
        }
    }

    /// The payloads that would go out, for the "como cliente" inspector. Each one is sent as it reads here.
    public func previewBytes(_ document: AudienceDocument) -> String {
        (try? PortalWire.encode(document.document)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Queues the current projection of the project for each audience. Sends nothing by itself.
    public func publish(_ project: Project.ID) {
        attempt {
            let queued = try database.publish(project, context: context())
            notice = queued == 0 ? L("Nada mudou desde a última publicação.") : nil
        }
    }

    public func withdraw(project: Project.ID) {
        attempt { try database.withdraw(project, context: context()) }
    }

    // MARK: Access

    public func draftMembership(for client: ClientOrganization.ID) -> PortalMembership {
        PortalMembership(clientId: client, name: "", email: "", createdAt: now())
    }

    @discardableResult
    public func save(_ membership: PortalMembership) -> Bool {
        attempt { _ = try database.saveMembership(membership, context: context()) }
    }

    public func invite(_ id: PortalMembership.ID) {
        attempt { _ = try database.invite(id, context: context()) }
    }

    public func setSuspended(_ suspended: Bool, _ id: PortalMembership.ID) {
        attempt { _ = try database.setSuspended(suspended, id, context: context()) }
    }

    /// Final. Takes effect here at once; the server hears it first in the next delivery.
    public func revoke(_ id: PortalMembership.ID) {
        attempt { _ = try database.revoke(id, context: context()) }
    }

    // MARK: What the portal says

    private var currentReader: (any PortalReader)? {
        reader ?? (isPortalConfigured ? currentTransport as? any PortalReader : nil)
    }

    /// The server's record of one access: acceptance, last access, pending invitation.
    public func serverState(of membership: PortalMembership) -> WireState.Membership? {
        serverMemberships[membership.publicId]
    }

    /// Asks the portal what it holds of each access. Nothing changes here: the Mac stays the record of what
    /// was authorized; this only shows what the server confirms.
    public func refreshServerState() async {
        guard let reader = currentReader else {
            notice =
                L(
                    "O portal não está configurado. Informe o endereço e a chave em Configurações > Portal para consultar o estado dos acessos."
                )
            return
        }
        guard !isRefreshingServer else { return }
        isRefreshingServer = true
        defer { isRefreshingServer = false }
        notice = nil
        do throws(PortalTransportError) {
            let state = try await reader.state(clientId: nil)
            serverMemberships = Dictionary(state.memberships.map { ($0.id, $0) }) { $1 }
            let checked = now()
            serverCheckedAt = checked
            notice = Self.serverSummary(
                known: snapshot.memberships.filter { serverMemberships[$0.publicId] != nil }.count,
                local: snapshot.memberships.filter { $0.state != .draft && $0.state != .revoked }.count,
                at: checked)
        } catch {
            notice = Self.describe(error)
        }
    }

    /// What a successful check found, in words, so the button never answers in silence.
    static func serverSummary(known: Int, local: Int, at date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let found: String
        switch (known, local) {
        case (0, 0): found = L("Nenhum acesso enviado ainda, nada a comparar.")
        case (0, _): found = L("O portal ainda não conhece nenhum dos acessos daqui. Envie as mudanças de acesso.")
        case (let k, let l) where k >= l:
            found = k == 1 ? L("O portal confirma o único acesso.") : L("O portal confirma os {1} acessos.", k)
        default: found = L("O portal confirma {1} de {2} acessos. Os demais esperam o próximo envio.", known, local)
        }
        return L("Portal consultado às {1}. ", time) + found
    }

    /// Opens what the portal itself would show this person now. Nothing is logged as a visit there.
    public func previewAsMember(_ id: PortalMembership.ID) async {
        guard let person = snapshot.memberships.first(where: { $0.id == id }) else { return }
        guard let reader = currentReader else {
            notice = L("O portal não está configurado. A prévia como esta pessoa vem do portal.")
            return
        }
        do throws(PortalTransportError) {
            memberPreview = try await reader.preview(membershipId: person.publicId)
        } catch {
            notice =
                if case .rejected("unknown_membership") = error {
                    L("O portal ainda não conhece este acesso, ou ele foi revogado. Envie a fila e tente de novo.")
                } else {
                    Self.describe(error)
                }
        }
    }

    /// Reads both logs of the client from the portal.
    public func loadAccessLog(for clientID: ClientOrganization.ID) async {
        guard let client = snapshot.clients.first(where: { $0.id == clientID }) else { return }
        guard let reader = currentReader else {
            notice = L("O portal não está configurado. O registro de acessos fica no portal.")
            return
        }
        isLoadingLog = true
        defer { isLoadingLog = false }
        do throws(PortalTransportError) {
            let access = try await reader.events(.access, clientId: client.publicId, limit: 500)
            let admin = try await reader.events(.admin, clientId: client.publicId, limit: 500)
            accessLog = AccessLog.lines(access: access, admin: admin, index: logIndex(of: clientID))
        } catch {
            notice = Self.describe(error)
        }
    }

    /// Forgets the loaded log and its filters, when another client is chosen.
    public func resetAccessLog() {
        accessLog = []
        logPerson = nil
        logProject = nil
    }

    /// The log with the chosen person and project.
    public var filteredAccessLog: [AccessLogLine] {
        AccessLog.filter(
            accessLog, person: logPerson, project: logProject.flatMap { link(of: $0)?.publicId })
    }

    /// Names and projects of the public ids this client's portal logs, from this Mac's own records.
    func logIndex(of clientID: ClientOrganization.ID) -> AccessLogIndex {
        var index = AccessLogIndex()
        let links = snapshot.links.filter { $0.clientId == clientID }
        let names = Dictionary(snapshot.projects.map { ($0.id, $0.name) }) { first, _ in first }
        for link in links {
            index.subjects[link.publicId] = .init(name: names[link.projectId], projects: [link.publicId])
        }
        for person in memberships(of: clientID) {
            index.subjects[person.publicId] = .init(name: person.name, person: person.publicId)
        }
        for report in reports(of: clientID) {
            index.subjects[report.publicId] = .init(
                name: report.title,
                projects: Set(links.filter { report.projectIds.contains($0.projectId) }.map(\.publicId)))
        }
        let people = Dictionary(memberships(of: clientID).map { ($0.publicId, $0.name) }) { first, _ in first }
        for operation in snapshot.outbox where operation.clientId == clientID {
            guard let wire = try? PortalWire.decode(WireOperation.self, from: operation.body),
                index.subjects[wire.id] == nil
            else { continue }
            switch wire.payload {
            case .task(let item): index.subjects[wire.id] = .init(name: item.title, projects: [item.projectId])
            case .activity(let item):
                index.subjects[wire.id] = .init(
                    name: item.title, projects: Set([item.projectId] + (item.additionalProjectIds ?? [])))
            case .scheduleItem(let item): index.subjects[wire.id] = .init(name: item.title, projects: [item.projectId])
            case .dependency(let edge): index.subjects[wire.id] = .init(projects: [edge.projectId])
            case .invitation(let invite):
                index.subjects[wire.id] = .init(name: people[invite.membershipId], person: invite.membershipId)
            default: break
            }
        }
        return index
    }

    // MARK: Reports

    /// Asks the assistant to word the report for the client. What comes back is kept as a draft
    /// to review; nothing is published or queued.
    public func wordReport(_ id: ClientReport.ID) async {
        guard let report = snapshot.reports.first(where: { $0.id == id }) else { return }
        guard let provider = reporter() else {
            notice = L("Nenhum modelo pode responder agora. Ligue a IA no Assistente para pedir a redação.")
            return
        }
        wordingReport = id
        defer { wordingReport = nil }
        var answer = ""
        do {
            for try await event in provider.stream(ClientReporter.request(for: report.document)) {
                if case .text(let text) = event { answer += text }
            }
        } catch {
            notice = L("O modelo não respondeu. Nada mudou no relatório.")
            return
        }
        guard let worded = ClientReporter.applying(answer, to: report.document, by: provider.descriptor.id) else {
            notice = L("O modelo não devolveu nenhuma linha utilizável. Nada mudou no relatório.")
            return
        }
        if attempt({ _ = try database.wordReport(id, as: worded, context: context()) }) {
            notice = L("Redação do assistente guardada como rascunho. Leia antes de aprovar; nada foi publicado.")
        }
    }

    @discardableResult
    public func draftReport(
        for client: ClientOrganization.ID, title: String, from start: Day, through end: Day,
        projects: Set<Project.ID>
    ) -> ClientReport? {
        var saved: ClientReport?
        attempt {
            saved = try database.draftReport(
                for: client, title: title, from: start, through: end, projects: projects, context: context())
        }
        return saved
    }

    public func recut(_ report: ClientReport.ID) {
        attempt { _ = try database.recutReport(report, context: context()) }
    }

    public func setEditorial(_ state: EditorialState, ofReport id: ClientReport.ID) {
        attempt { _ = try database.setEditorial(state, ofReport: id, context: context()) }
    }

    public func publish(report id: ClientReport.ID) {
        attempt { _ = try database.publishReport(id, context: context()) }
    }

    public func withdraw(report id: ClientReport.ID) {
        attempt { _ = try database.withdrawReport(id, context: context()) }
    }

    // MARK: Report attachments

    public func attachments(of report: ClientReport.ID) -> [ReportAttachment] {
        snapshot.reportAttachments.filter { $0.reportId == report }
    }

    /// Takes a copy of each file now. A file the person picked outside the sandbox is read inside its scope.
    public func attach(_ urls: [URL], to report: ClientReport.ID) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var added: ReportAttachment?
            guard attempt({ added = try database.attach(fileAt: url, toReport: report, context: context()) }) else {
                return
            }
            if let added { registerUndo(L("Anexar arquivo")) { $0.removeAttachment(added.id) } }
        }
    }

    /// Removes the copy. Undo puts the same copy back, held in memory meanwhile.
    public func removeAttachment(_ id: ReportAttachment.ID) {
        var removed: (attachment: ReportAttachment, data: Data)?
        guard attempt({ removed = try database.removeReportAttachment(id, context: context()) }), let removed else {
            return
        }
        registerUndo(L("Remover anexo")) { $0.restore(removed.attachment, data: removed.data) }
    }

    private func restore(_ attachment: ReportAttachment, data: Data) {
        guard attempt({ _ = try database.restore(attachment, data: data, context: context()) }) else { return }
        registerUndo(L("Anexar arquivo")) { $0.removeAttachment(attachment.id) }
    }

    /// The report as a PDF, with the client's name as shown on the portal at the top of each page.
    public func pdf(of report: ClientReport) -> Data {
        let client = snapshot.clients.first { $0.id == report.clientId }
        return ReportPDF.data(for: report, brand: client.map { $0.displayBrand ?? $0.name } ?? "")
    }

    // MARK: Scheduled reports

    public func schedules(of client: ClientOrganization.ID) -> [ReportSchedule] {
        snapshot.schedules.filter { $0.clientId == client }
    }

    @discardableResult
    public func save(_ schedule: ReportSchedule) -> Bool {
        attempt { _ = try database.saveReportSchedule(schedule, context: context()) }
    }

    public func deleteSchedule(_ id: ReportSchedule.ID) {
        attempt { try database.deleteReportSchedule(id, context: context()) }
    }

    /// Cuts the reports that came due. Runs at launch, when the tab appears and on `AppModel.reportTimer`: it is
    /// a local-first app, so with the Mac closed a period waits for the next opening, and is still cut once.
    public func runSchedules() {
        var runs: [ReportScheduleRun] = []
        guard
            attempt({ runs = try database.runReportSchedules(for: workspaceID, calendar: calendar, context: context()) }
            )
        else { return }
        let ready = runs.filter { if case .empty = $0.result { false } else { true } }
        guard !ready.isEmpty else { return }
        let published = ready.filter { if case .published = $0.result { true } else { false } }.count
        let waiting = ready.count - published
        var parts: [String] = []
        if published > 0 {
            parts.append(published == 1 ? L("1 relatório publicado") : L("{1} relatórios publicados", published))
        }
        if waiting > 0 {
            parts.append(
                waiting == 1 ? L("1 relatório aguardando revisão") : L("{1} relatórios aguardando revisão", waiting))
        }
        notice = L("Programação: ") + parts.joined(separator: ", ") + "."
    }

    // MARK: Portal

    public func savePortalAddress(_ address: String) {
        attempt { try database.savePortalSettings(PortalSettings(baseURL: address), for: workspaceID) }
        connectionText = nil
        onPortalChange()
    }

    /// Keeps the owner token in the Keychain. An empty one removes it. The token is never read back to screen.
    public func saveOwnerToken(_ token: String) {
        guard let keychain else { return }
        attempt { try keychain.save(token) }
        hasOwnerToken = keychain.hasToken
        connectionText = nil
        onPortalChange()
    }

    /// Asks the portal whether it is up, then whether it accepts this Mac's token, and says which failed.
    public func testConnection() async {
        guard let http = currentTransport as? URLSessionPortalTransport else {
            connectionText =
                snapshot.settings.url == nil
                ? L("Informe um endereço com https.") : L("Guarde a chave do portal antes de testar.")
            return
        }
        isTestingConnection = true
        defer { isTestingConnection = false }
        guard await http.health() else {
            connectionText = L("O portal não respondeu nesse endereço.")
            return
        }
        do throws(PortalTransportError) {
            let state = try await http.state()
            connectionText =
                L(
                    "Conectado. O portal guarda {1} clientes e {2} itens publicados.", state.clients.count,
                    state.entities.count)
        } catch {
            connectionText = Self.describe(error)
        }
    }

    /// The access operations Settings sends while the module is off: the client record they hang from and the
    /// accesses themselves. Content stays in the queue.
    public static let securityKinds: Set<WireKind> = [.client, .membership]

    /// Access changes still owed to the server, of every client.
    public var pendingAccessOperations: [OutboxOperation] {
        pendingOperations.filter { $0.entity.hasPrefix(WireKind.membership.rawValue + ":") }
    }

    /// Sends what is due. Without a configured portal nothing leaves and the queue keeps waiting.
    /// - Parameter securityOnly: sends only access changes, never content. Used from Settings.
    public func deliver(securityOnly: Bool = false) async {
        guard let transport = currentTransport, isPortalConfigured else {
            notice = L("O portal não está configurado. As publicações ficam na fila até lá.")
            return
        }
        guard !isDelivering else { return }
        isDelivering = true
        defer { isDelivering = false }
        // One instant for the whole run, so retries and acknowledgements line up with what the model shows.
        let instant = now()
        let report = await database.deliverOutbox(
            for: workspaceID, using: transport, kinds: securityOnly ? Self.securityKinds : nil, now: { instant })
        lastDelivery = report
        inviteURLs.merge(report.inviteURLs) { $1 }
        if let stop = report.stoppedBy { notice = Self.describe(stop) }
        refresh()
    }

    /// After a restore: asks the server what it holds, then queues again what it lacks or holds older.
    /// Without an answer, everything the server had confirmed is queued again.
    public func reconcile() async {
        var server: WireState?
        if let http = currentTransport as? URLSessionPortalTransport {
            do throws(PortalTransportError) { server = try await http.state() } catch {
                notice = Self.describe(error)
                return
            }
        }
        attempt {
            let queued = try database.reconcile(for: workspaceID, server: server, context: context())
            notice =
                queued == 0
                ? L("O servidor já está de acordo com este Mac.")
                : L("{1} operações entraram na fila para reconciliar.", queued)
        }
    }

    public func refresh() {
        do { receive(try database.clients(for: workspaceID)) } catch { report(error) }
    }

    // MARK: Plumbing

    private func receive(_ new: ClientsSnapshot) {
        snapshot = new
        if let id = selectedClientID, !new.clients.contains(where: { $0.id == id }) { selectedClientID = nil }
        if selectedClientID == nil { selectedClientID = new.clients.first?.id }
    }

    private func context() -> ChangeContext { ChangeContext(now: now(), source: "clients") }

    private func registerUndo(_ actionName: String, _ inverse: @escaping @MainActor (ClientsModel) -> Void) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { inverse(model) } }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }

    @discardableResult
    private func attempt(_ operation: () throws -> Void) -> Bool {
        do {
            try operation()
            refresh()
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func report(_ error: any Error) {
        Self.log.error("clients failed: \(String(describing: error), privacy: .public)")
        errorMessage = Self.describe(error)
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case ClientError.emptyName: L("Dê um nome antes de salvar.")
        case ClientError.clientNotFound: L("O cliente não existe mais.")
        case ClientError.contactNotFound: L("O contato não existe mais.")
        case ClientError.activityNotFound: L("A atividade não existe mais.")
        case ClientError.membershipNotFound: L("Esse acesso não existe mais.")
        case ClientError.reportNotFound: L("O relatório não existe mais.")
        case ClientError.projectAlreadyLinked: L("Esse projeto já pertence a um cliente.")
        case ClientError.projectNotLinked: L("Ligue o projeto a um cliente antes de compartilhar.")
        case ClientError.invalidEmail: L("O e-mail não parece válido.")
        case ClientError.invalidTransition(let from, let to):
            L("Não dá para passar de {1} para {2}.", from.title.lowercased(), to.title.lowercased())
        case ClientError.nothingToPublish: L("Nenhuma política deixa algo deste projeto sair. Nada foi enviado.")
        case ClientError.membershipRevoked: L("Esse acesso foi revogado e não volta. Crie um novo convite.")
        case ClientError.invalidDuration: L("Informe a duração em minutos, entre 1 e 1440.")
        case ClientError.attachmentUnreadable: L("Não deu para ler esse arquivo. Nada foi anexado.")
        case ClientError.attachmentUnsupported: L("Só PDF, PNG ou JPEG podem ser anexados a um relatório.")
        case ClientError.attachmentTooLarge: L("O arquivo passa de 10 MB, o limite do portal.")
        case ClientError.tooManyAttachments: L("Um relatório leva no máximo 10 anexos.")
        case ClientError.wordingChangedFacts: L("O relatório mudou enquanto o assistente escrevia. Peça de novo.")
        case ClientError.logoUnreadable: L("Não deu para ler essa imagem. Use um PNG ou JPEG.")
        case ClientError.logoTooLarge: L("Mesmo reduzido, o logo passa de 48 KB. Use uma imagem mais simples.")
        case ClientError.noteTooLong: L("A nota passa de {1} caracteres, o limite do portal.", ForecastNote.maxLength)
        case PortalTransportError.unreachable: L("O portal não respondeu. A fila tenta de novo sozinha.")
        case PortalTransportError.unauthorized:
            L("O portal recusou a chave deste Mac. Nada mais é enviado até corrigir.")
        case PortalTransportError.stale: L("O portal já tinha uma versão mais nova desse item.")
        case PortalTransportError.rejected: L("O portal recusou uma operação. Ela ficou marcada com erro na fila.")
        default: ShizumiApp.describe(error)
        }
    }
}

extension EditorialState {
    var title: String {
        switch self {
        case .private: L("Privado")
        case .draft: L("Rascunho")
        case .approved: L("Aprovado")
        case .published: L("Publicado")
        case .corrected: L("Corrigido")
        case .withdrawn: L("Retirado")
        }
    }
}
