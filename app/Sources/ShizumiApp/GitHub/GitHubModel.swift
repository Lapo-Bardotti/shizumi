import Foundation
import OSLog
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// What the device flow is showing while the person authorises on github.com.
public struct DeviceAuthorization: Equatable, Sendable {
    public var code: DeviceCode
    public var isWaiting: Bool
}

/// State and actions of the GitHub integration in local mode: the token stays in the Keychain of
/// this Mac, GitHub is read only when the person asks or when the app opens, and nothing is written there.
@MainActor
@Observable
public final class GitHubModel {
    public private(set) var snapshot = GitHubSnapshot()
    /// Connections being read right now.
    public private(set) var syncing: Set<IntegrationConnection.ID> = []
    public var device: DeviceAuthorization?
    public var notice: String?
    public var errorMessage: String?
    @ObservationIgnored public weak var undoManager: UndoManager?
    /// The connected service when the portal is configured. AppModel sets it; nil means none.
    @ObservationIgnored public var evidenceSource: @MainActor () -> (any GitHubEvidenceSource)? = { nil }
    /// Off by default. On, this Mac declares its repositories to the service and pulls what the service saw.
    public internal(set) var isConnectedMode: Bool
    /// What the last exchange with the service said, in words.
    public private(set) var connectedStatus: String?

    /// Client ID of the person's own GitHub App, needed only for the device flow. Public by design: the
    /// device flow has no client secret, and none is ever stored.
    public var clientID: String {
        didSet { defaults?.set(clientID.trimmingCharacters(in: .whitespaces), forKey: Self.clientIDKey) }
    }

    @ObservationIgnored private var token: ObservationToken?
    @ObservationIgnored private var devicePolling: Task<Void, Never>?
    private let database: AppDatabase
    private let workspaceID: Workspace.ID
    private let transport: any GitHubTransport
    private let credentials: any CredentialStore
    private let gitRunner: any GitRunner
    @ObservationIgnored private var isSyncingLocal = false
    private let defaults: UserDefaults?
    private let now: () -> Date
    private static let clientIDKey = "github.clientID"
    private static let connectedKey = "github.connected"
    private static let cursorsKey = "github.connected.cursors"
    /// Where the next pull starts, per data profile and portal address: another or a restored portal starts
    /// from zero. Kept in memory when there are no defaults (tests).
    private var connectedCursors: [String: Int64] {
        didSet { defaults?.set(connectedCursors, forKey: Self.cursorsKey) }
    }
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "github")

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, transport: any GitHubTransport = URLSessionTransport(),
        credentials: any CredentialStore = KeychainCredentialStore(), gitRunner: any GitRunner = ProcessGitRunner(),
        defaults: UserDefaults? = .standard, now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.transport = transport
        self.credentials = credentials
        self.gitRunner = gitRunner
        self.defaults = defaults
        self.now = now
        clientID = defaults?.string(forKey: Self.clientIDKey) ?? ""
        isConnectedMode = defaults?.bool(forKey: Self.connectedKey) ?? false
        connectedCursors =
            (defaults?.dictionary(forKey: Self.cursorsKey) as? [String: NSNumber])?.mapValues(\.int64Value) ?? [:]
        token = database.observeGitHub(
            for: workspaceID, onError: { [weak self] in self?.report($0) },
            onChange: { [weak self] in self?.snapshot = $0 })
    }

    private var context: ChangeContext { ChangeContext(now: now(), source: "github") }

    /// Reads now instead of waiting for the observation, after the model's own writes.
    public func refresh() {
        do { snapshot = try database.github(for: workspaceID) } catch { report(error) }
    }

    // MARK: Reading

    public var projects: [Project] { snapshot.projects }

    public func repositories(of connection: IntegrationConnection.ID) -> [ExternalRepository] {
        let grants = Set(snapshot.grants.filter { $0.connectionId == connection }.map(\.id))
        return snapshot.repositories.filter { repository in
            snapshot.access[repository.id, default: []].contains { grants.contains($0) }
        }
    }

    public func grants(of connection: IntegrationConnection.ID) -> [InstallationGrant] {
        snapshot.grants.filter { $0.connectionId == connection }
    }

    public func bindings(of project: Project.ID) -> [RepositoryBinding] {
        snapshot.bindings.filter { $0.projectId == project }
    }

    public func rules(of project: Project.ID) -> [AutomationRule] {
        snapshot.rules.filter { $0.projectId == project }
    }

    /// Repositories a project can bind: reachable and chosen to be read.
    public var bindableRepositories: [ExternalRepository] {
        snapshot.repositories.filter { $0.isAccessible && $0.isMonitored }
    }

    public func task(_ id: TaskItem.ID) -> GitHubTaskRef? { snapshot.tasks[id] }

    /// The development panel over what is stored now.
    public func dashboard(_ filter: DevDashboardFilter, calendar: Calendar = .current) -> DevDashboard {
        DevDashboard.build(snapshot: snapshot, filter: filter, now: now(), calendar: calendar)
    }

    // MARK: Connecting

    /// A fine-grained token the person created on github.com with read-only permissions.
    public func connect(pastedToken raw: String) async {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            errorMessage = L("Cole o token antes de conectar.")
            return
        }
        await connect(token: token, method: .pastedToken)
    }

    /// Asks GitHub for a code the person types at github.com, then waits for the authorisation.
    public func startDeviceFlow() async {
        let clientID = clientID.trimmingCharacters(in: .whitespaces)
        guard !clientID.isEmpty else {
            errorMessage = L("Informe o Client ID do seu GitHub App para entrar pelo navegador.")
            return
        }
        do {
            let code = try await DeviceFlow.start(clientID: clientID, transport: transport, now: now())
            device = DeviceAuthorization(code: code, isWaiting: true)
            devicePolling?.cancel()
            devicePolling = Task { [weak self] in await self?.pollDevice(code, clientID: clientID) }
        } catch {
            report(error)
        }
    }

    public func cancelDeviceFlow() {
        devicePolling?.cancel()
        devicePolling = nil
        device = nil
    }

    private func pollDevice(_ code: DeviceCode, clientID: String) async {
        var interval = code.interval
        while !Task.isCancelled, now() < code.expiresAt {
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled else { return }
            do {
                switch try await DeviceFlow.poll(clientID: clientID, deviceCode: code.deviceCode, transport: transport)
                {
                case .token(let token):
                    device = nil
                    await connect(token: token, method: .deviceFlow)
                    return
                case .pending: continue
                case .slowDown: interval += 5
                case .denied:
                    device = nil
                    notice = L("A autorização foi recusada no GitHub. Nada foi conectado.")
                    return
                case .expired:
                    device = nil
                    notice = L("O código expirou. Comece de novo para receber outro.")
                    return
                }
            } catch {
                device = nil
                report(error)
                return
            }
        }
        if device != nil {
            device = nil
            notice = L("O código expirou. Comece de novo para receber outro.")
        }
    }

    private func connect(token: String, method: IntegrationConnection.Method) async {
        do {
            let access = try await GitHubClient(transport: transport, token: token).access(method: method)
            let connection = try database.saveConnection(access, method: method, in: workspaceID, context: context)
            try credentials.save(token, for: connection.credentialRef)
            refresh()
            notice =
                access.grants.isEmpty
                ? L("Conta {1} conectada. Nenhum repositório foi autorizado ainda.", access.login)
                : L("Conta {1} conectada. Escolha quais repositórios ler.", access.login)
        } catch {
            report(error)
        }
    }

    // MARK: Reading GitHub (on demand, and when the app opens)

    /// Reads every active connection, then the local repositories. Failures are named per connection or
    /// repository, never assumed away.
    public func syncAll() async {
        for connection in snapshot.connections where connection.status == .active {
            await sync(connection.id)
        }
        await syncLocal()
    }

    // MARK: Local repositories (read-only, never pushed)

    /// Links a Git repository in a folder the person picked, then reads it.
    public func linkLocal(_ folder: URL, to project: Project.ID) async {
        do {
            try await database.linkLocalRepository(at: folder, to: project, runner: gitRunner, context: context)
            await syncLocal()
        } catch {
            report(error)
        }
    }

    /// Reads the commits of every local repository that serves a project. Git only lists; nothing is written.
    public func syncLocal() async {
        guard !isSyncingLocal else { return }
        isSyncingLocal = true
        defer {
            isSyncingLocal = false
            refresh()
        }
        do {
            for target in try database.localSyncTargets(in: workspaceID) {
                do {
                    let batch = try await database.readLocal(target, runner: gitRunner, now: now())
                    try database.ingest(batch, into: target.repository.id, now: now())
                } catch {
                    // One repository out of reach does not stop the others.
                    try database.noteSyncFailure(target.repository.id, describeGitHub(error))
                }
            }
        } catch {
            report(error)
        }
    }

    public func sync(_ connectionID: IntegrationConnection.ID) async {
        guard !syncing.contains(connectionID),
            let connection = snapshot.connections.first(where: { $0.id == connectionID })
        else { return }
        if let until = connection.rateLimitedUntil, until > now() {
            notice = L("O GitHub pediu uma pausa até {1}.", until.formatted(date: .omitted, time: .shortened))
            return
        }
        syncing.insert(connectionID)
        defer {
            syncing.remove(connectionID)
            refresh()
        }
        do {
            guard let token = try credentials.token(for: connection.credentialRef) else {
                try database.markConnection(
                    connectionID, status: .needsReconnect, error: L("O token não está mais no Keychain deste Mac."),
                    context: context)
                return
            }
            let client = GitHubClient(transport: transport, token: token, host: connection.host)
            try database.reconcile(
                connectionID, with: try await client.access(method: connection.method), context: context)
            for target in try database.syncTargets(for: connectionID) {
                do {
                    let batch = try await client.batch(for: target, since: target.repository.syncCursor, now: now())
                    try database.ingest(batch, into: target.repository.id, now: now())
                } catch GitHubAPIError.repositoryChanged {
                    try database.noteSyncFailure(
                        target.repository.id,
                        L(
                            "O nome {1} aponta agora para outro repositório. Nada dele foi lido.",
                            target.repository.fullName))
                } catch GitHubAPIError.forbidden {
                    try database.noteSyncFailure(target.repository.id, L("Sem permissão de leitura neste repositório."))
                } catch GitHubAPIError.notFound {
                    try database.noteSyncFailure(target.repository.id, L("O repositório não foi encontrado."))
                }
            }
            try database.markConnection(connectionID, error: nil, syncedAt: now(), context: context)
        } catch GitHubAPIError.unauthorized {
            try? database.markConnection(
                connectionID, status: .needsReconnect, error: L("O GitHub recusou o token. Conecte de novo."),
                context: context)
        } catch GitHubAPIError.rateLimited(let retryAfter, let reset) {
            // The whole sync stops at the first rate limit, and nothing is asked again before the pause ends.
            try? database.markConnection(
                connectionID, error: L("Limite de leituras do GitHub atingido."),
                rateLimitedUntil: GitHubAPIError.resume(retryAfter: retryAfter, reset: reset, now: now()),
                context: context)
        } catch {
            try? database.markConnection(connectionID, error: describeGitHub(error), context: context)
            report(error)
        }
    }

    // MARK: Connected mode

    public var isServiceAvailable: Bool { evidenceSource() != nil }

    /// Turning it off always stops here, and asks the service to drop what it holds for this Mac.
    public func setConnectedMode(_ on: Bool) async {
        isConnectedMode = on
        defaults?.set(on, forKey: Self.connectedKey)
        connectedCursors = [:]
        if on {
            await syncConnected()
            return
        }
        connectedStatus = nil
        guard let source = evidenceSource() else { return }
        do throws(PortalTransportError) {
            try await source.declare([])
        } catch {
            connectedStatus =
                L(
                    "Desligado neste Mac. O serviço não respondeu e ainda pode guardar eventos destes repositórios; ligue e desligue de novo para repetir o pedido."
                )
        }
    }

    /// Declares the repositories read here, then pulls by cursor what the service saw and passes it through
    /// the same rules as a local read. Proposals are made here; the service proposes nothing.
    public func syncConnected(pageSize: Int = 500, maxPages: Int = 20) async {
        guard isConnectedMode else { return }
        guard let source = evidenceSource() else {
            connectedStatus = L("Configure o endereço e a chave do portal em Clientes para usar o modo conectado.")
            return
        }
        do throws(PortalTransportError) {
            let repositories = (try? database.connectedRepositories(in: workspaceID)) ?? []
            try await source.declare(repositories)
            let key = cursorKey(for: source)
            var received = 0
            var queue = ConnectedEvidencePage.Queue(queued: 0, dead: 0)
            for _ in 0..<maxPages {
                let cursor = connectedCursors[key, default: 0]
                let page = try await source.evidence(after: cursor, limit: pageSize)
                queue = page.queue
                do {
                    try database.ingestConnected(page.items, in: workspaceID, now: now())
                } catch {
                    report(error)
                    return
                }
                received += page.items.count
                guard page.nextCursor > cursor else { break }
                connectedCursors[key] = page.nextCursor
                if page.items.count < pageSize { break }
            }
            refresh()
            connectedStatus = Self.connectedText(repositories: repositories.count, received: received, queue: queue)
        } catch {
            connectedStatus =
                switch error {
                case .unauthorized: L("O portal recusou a chave deste Mac. Nada foi lido do serviço.")
                case .unreachable: L("O serviço não respondeu. Tenta de novo quando o app voltar à frente.")
                case .rejected, .stale: L("O serviço recusou o pedido. Nada foi alterado aqui.")
                }
        }
    }

    /// Asks the service for GitHub's authorisation address. The browser does the rest: GitHub
    /// returns to the service, which checks the state. Nil, with the reason in the status, when it cannot.
    public func authorizationURL() async -> URL? {
        guard let source = evidenceSource() else {
            connectedStatus = L("Configure o endereço e a chave do portal em Clientes para autorizar a GitHub App.")
            return nil
        }
        do throws(PortalTransportError) {
            let url = try await source.authorizationURL()
            connectedStatus = L("Autorize a GitHub App no navegador. O link vale por 10 minutos e uma só vez.")
            return url
        } catch {
            connectedStatus =
                switch error {
                case .unauthorized: L("O portal recusou a chave deste Mac.")
                case .unreachable: L("O serviço não respondeu. Nada foi autorizado.")
                case .rejected, .stale: L("O portal não tem a GitHub App configurada para autorizar pelo navegador.")
                }
            return nil
        }
    }

    /// The portal's address or key changed: whatever is there now is read from the start.
    public func resetConnectedCursors() {
        connectedCursors = [:]
    }

    /// The data profile (`-profile dev`, `-profile smoke`) shares these defaults with the real one.
    private func cursorKey(for source: any GitHubEvidenceSource) -> String {
        "\(defaults?.string(forKey: "profile") ?? "")|\(source.baseURL?.absoluteString ?? "")"
    }

    static func connectedText(repositories: Int, received: Int, queue: ConnectedEvidencePage.Queue) -> String {
        var parts = [
            repositories == 0
                ? L("Nenhum repositório com instalação do GitHub App para monitorar.")
                : repositories == 1 ? L("1 repositório monitorado.") : L("{1} repositórios monitorados.", repositories),
            received == 0
                ? L("Nada novo do serviço.")
                : received == 1 ? L("1 evidência recebida.") : L("{1} evidências recebidas.", received),
        ]
        if queue.queued > 0 { parts.append(L("{1} eventos aguardando no serviço.", queue.queued)) }
        if queue.dead > 0 { parts.append(L("{1} eventos falharam no serviço.", queue.dead)) }
        return parts.joined(separator: " ")
    }

    // MARK: Connections

    public func rename(_ id: IntegrationConnection.ID, to nickname: String) {
        attempt { try database.renameConnection(id, to: nickname) }
    }

    public func disconnectImpact(_ id: IntegrationConnection.ID) -> (repositories: Int, projects: Int) {
        (try? database.disconnectImpact(id)) ?? (0, 0)
    }

    /// Forgets this account on this Mac: its token leaves the Keychain and its repositories stop being read.
    /// Installations in organisations are left as they are on GitHub.
    public func disconnect(_ id: IntegrationConnection.ID) {
        attempt {
            let reference = try database.disconnect(id, context: context)
            try credentials.delete(reference)
        }
    }

    /// Deletes Keychain items whose connections are already gone, after everything was erased.
    public func forget(_ references: [String]) {
        for reference in references { attempt { try credentials.delete(reference) } }
    }

    public func setMonitored(_ id: ExternalRepository.ID, _ isMonitored: Bool) {
        attempt { try database.setMonitored(id, isMonitored) }
    }

    // MARK: Projects (Project > Integrations)

    public func policy(of project: Project.ID) -> ProjectGitHubPolicy { snapshot.policy(for: project) }

    public func setPolicy(_ policy: ProjectGitHubPolicy, for project: Project.ID) {
        attempt { try database.savePolicy(policy, for: project, context: context) }
    }

    public func bind(_ repository: ExternalRepository.ID, to project: Project.ID) {
        attempt {
            try database.saveBinding(
                RepositoryBinding(repositoryId: repository, projectId: project, createdAt: now()), context: context)
        }
    }

    public func save(_ binding: RepositoryBinding) {
        attempt { try database.saveBinding(binding, context: context) }
    }

    public func unbind(_ id: RepositoryBinding.ID) {
        attempt { try database.removeBinding(id, context: context) }
    }

    // MARK: Identities

    public func addIdentity(login: String?, email: String?, project: Project.ID?) {
        let login = login?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let email = email?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        attempt {
            try database.saveIdentity(
                DeveloperIdentity(
                    workspaceId: workspaceID, projectId: project, login: login, emailAlias: email,
                    verification: .confirmed, createdAt: now()), context: context)
        }
    }

    public func removeIdentity(_ id: DeveloperIdentity.ID) {
        attempt { try database.removeIdentity(id, context: context) }
    }

    public func correct(_ evidence: Evidence.ID, to attribution: Attribution) {
        attempt { try database.correctAttribution(evidence, to: attribution, context: context) }
    }

    // MARK: Evidence and proposals

    public func link(_ evidence: Evidence.ID, to task: TaskItem.ID) {
        attempt { try database.linkEvidence(evidence, to: task, context: context) }
    }

    public func unlink(_ evidence: Evidence.ID, from task: TaskItem.ID) {
        attempt { try database.unlinkEvidence(evidence, from: task, context: context) }
    }

    /// Applies after checking the task and the evidence again. Undo puts the card back while nobody moved it.
    public func apply(_ proposal: StatusProposal.ID) {
        let applied = attempt { try database.applyProposal(proposal, context: context) }
        guard applied, let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { model in model.undo(proposal) }
        undoManager.setActionName(L("Aplicar proposta do GitHub"))
        undoManager.endUndoGrouping()
    }

    public func reject(_ proposal: StatusProposal.ID) {
        attempt { try database.rejectProposal(proposal, context: context) }
    }

    public func undo(_ proposal: StatusProposal.ID) {
        attempt { try database.undoProposal(proposal, context: context) }
    }

    public func label(_ proposal: StatusProposal.ID, as label: StatusProposal.Label?) {
        attempt { try database.labelVerdict(proposal, as: label, context: context) }
    }

    // MARK: Automation

    public func draftRule(for project: Project.ID) -> AutomationRule {
        AutomationRule(projectId: project, trigger: .pullRequestOpened, createdAt: now())
    }

    /// What the rule would change today, with nothing changed (preview and test without effect).
    public func preview(_ rule: AutomationRule) -> [ProposalDraft] {
        (try? database.previewRule(rule)) ?? []
    }

    @discardableResult
    public func save(_ rule: AutomationRule) -> Bool {
        attempt { try database.saveRule(rule, context: context) }
    }

    public func deleteRule(_ id: AutomationRule.ID) {
        attempt { try database.deleteRule(id, context: context) }
    }

    // MARK: Plumbing

    @discardableResult
    private func attempt(_ body: () throws -> Void) -> Bool {
        do {
            try body()
            refresh()
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func report(_ error: any Error) {
        Self.log.error("github failed: \(String(describing: error), privacy: .public)")
        errorMessage = describeGitHub(error)
    }
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
