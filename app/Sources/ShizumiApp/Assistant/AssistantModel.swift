import Foundation
import OSLog
import Observation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore

/// The assistant panel's state: which model answers, the conversation in view, proposals waiting for
/// a decision, memory and the companion. The model proposes; nothing changes until the person applies
///. Every run is one request from the person and ends.
@MainActor
@Observable
public final class AssistantModel {
    /// Mode chosen in Settings. Set by the shell whenever the workspace changes.
    public var mode: AIMode = .off {
        didSet { if mode != oldValue { Task { await checkRoute() } } }
    }
    /// The finance module is on. Its tools and scope exist only then.
    public var isFinanceActive = true
    /// The clients module is on. The client scope is offered only then.
    public var isClientsActive = true

    public private(set) var config = AssistantConfig()
    public private(set) var isPaused = false
    public private(set) var route: AssistantRoute = .off
    public private(set) var conversations: [Conversation] = []
    public private(set) var conversation: Conversation?
    public private(set) var messages: [ChatMessage] = []
    public private(set) var isAnswering = false
    public private(set) var pending: [AgentProposal] = []
    public private(set) var decided: [AgentProposal] = []
    public private(set) var history: [ActionLogEntry] = []
    public private(set) var memory: [MemoryItem] = []
    public private(set) var projects: [Project] = []
    public private(set) var clients: [ClientOrganization] = []
    public private(set) var autonomy: [Project.ID: AutonomyLevel] = [:]
    /// What each assisted project lets through without asking.
    public private(set) var assistedActions: [Project.ID: Set<AssistedAction>] = [:]
    public private(set) var follow = FollowPreferences()
    public private(set) var nudges: [Nudge] = []
    /// Something to say once, in words for the person.
    public var notice: String?
    public var errorMessage: String?

    /// What is being typed. Kept with the conversation, so leaving the panel never loses it.
    public var draft: String = "" {
        didSet { if draft != oldValue { saveDraft() } }
    }
    /// Files to go with the next message, already read and masked.
    /// Kept in memory only, unlike the draft.
    public private(set) var attachments: [ChatAttachment] = []
    /// What the person looks for in the history, and what matches it.
    public var searchText = "" {
        didSet { if searchText != oldValue { search() } }
    }
    public private(set) var searchResults: [ConversationMatch] = []
    static let attachmentLimit = 5

    public let calendar: Calendar
    let database: AppDatabase
    let workspaceID: Workspace.ID
    private let secrets: any SecretStore
    private let makeProviders: @MainActor (AssistantConfig) -> [any ModelProvider]
    private let now: () -> Date
    @ObservationIgnored private var providers: [any ModelProvider] = []
    @ObservationIgnored public weak var undoManager: UndoManager? {
        didSet { changes.undoManager = undoManager }
    }
    @ObservationIgnored private let changes: TaskChanges
    @ObservationIgnored private var run: Task<Void, Never>?
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "assistant")

    /// - Parameter providers: every provider the mode may choose from, in order of preference. Tests and
    ///   the click-through pass a scripted one; the app builds the real ones from the configuration.
    public init(
        database: AppDatabase, workspaceID: Workspace.ID, calendar: Calendar, secrets: any SecretStore,
        providers: (@MainActor (AssistantConfig) -> [any ModelProvider])? = nil, now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.calendar = calendar
        self.secrets = secrets
        self.now = now
        makeProviders = providers ?? { config in Self.standardProviders(config, secrets: secrets) }
        changes = TaskChanges(database: database, source: "assistant", now: now)
        changes.didFail = { [unowned self] in report($0) }
        // An answer cut by a quit stays visible, marked as interrupted, instead of looking finished.
        try? database.closeInterruptedMessages(in: workspaceID)
        refresh()
    }

    /// The model the running app uses. Data profiles other than the real one (`-profile dev`, `-profile smoke`)
    /// keep the remote key in memory and never touch the keychain; the smoke profile can play a script
    /// (`-assistantScript demo`) so the click-through exercises the panel without a model.
    public convenience init(
        launchingWith database: AppDatabase, workspace: Workspace, calendar: Calendar, now: @escaping () -> Date
    ) {
        let defaults = UserDefaults.standard
        let profile = defaults.string(forKey: "profile")
        let secrets: any SecretStore = profile == nil ? KeychainSecretStore() : MemorySecretStore()
        var providers: (@MainActor (AssistantConfig) -> [any ModelProvider])?
        if profile == "smoke", defaults.string(forKey: "assistantScript") == "demo" {
            let demo = AssistantScript.demo()
            providers = { _ in [demo] }
        }
        self.init(
            database: database, workspaceID: workspace.id, calendar: calendar, secrets: secrets, providers: providers,
            now: now)
        mode = workspace.aiMode
    }

    /// The models the app knows how to reach: the local server chosen in Settings and Apple's model on
    /// this machine, then the remote API. Which of them may answer is the mode's decision, not this list's.
    static func standardProviders(_ config: AssistantConfig, secrets: any SecretStore) -> [any ModelProvider] {
        var list: [any ModelProvider] = []
        if !config.localModel.isEmpty {
            list.append(
                config.localKind == .lmStudio
                    ? LMStudioProvider(config: config) as any ModelProvider : OllamaProvider(config: config))
        }
        #if canImport(FoundationModels)
            list.append(SystemModelProvider())
        #endif
        list.append(RemoteProvider(model: config.cloudModel, secrets: secrets))
        return list
    }

    public var today: Day { Day(now(), in: calendar) }
    private var context: ChangeContext { ChangeContext(now: now(), source: "assistant") }

    // MARK: Reading

    public func refresh() {
        do {
            config = try database.assistantConfig(for: workspaceID)
            isPaused = try database.areAgentsPaused(in: workspaceID)
            conversations = try database.conversations(for: workspaceID)
            let all = try database.proposals(for: workspaceID)
            pending = all.filter { $0.status == .pending }
            decided = all.filter { $0.status != .pending }
            history = try database.automationLog(for: workspaceID)
            memory = try database.memory(for: workspaceID)
            projects = try database.projects(for: workspaceID).projects
            clients = try database.chatClients(for: workspaceID)
            autonomy = try database.autonomy(for: workspaceID)
            assistedActions = try database.assistedActions(for: workspaceID)
            follow = try database.followPreferences(for: workspaceID)
            if let id = conversation?.id {
                conversation = conversations.first { $0.id == id }
                messages = try database.messages(in: id)
            }
        } catch {
            report(error)
        }
    }

    /// Asks every eligible provider whether it can answer now. Local never stands in for cloud, nor the reverse.
    public func checkRoute() async {
        providers = makeProviders(config)
        var entries: [(descriptor: ProviderDescriptor, availability: ProviderAvailability)] = []
        for provider in providers where provider.descriptor.isCloud == (mode == .cloud) {
            entries.append((provider.descriptor, await provider.availability()))
        }
        route = AssistantRoute.resolve(mode: mode, isPaused: isPaused, providers: entries)
    }

    /// The provider that answers now, if any.
    public var provider: (any ModelProvider)? {
        guard case .ready(let id) = route else { return nil }
        return providers.first { $0.descriptor.id == id }
    }

    /// What the panel says when no model can answer. Nil when one can.
    public var blocker: String? {
        switch route {
        case .off: L("IA desligada")
        case .ready: nil
        case .unavailable(.paused): L("Agentes pausados")
        case .unavailable(.localUnavailable(let why)), .unavailable(.cloudUnavailable(let why)): why
        }
    }

    public func pending(for conversationID: Conversation.ID) -> [AgentProposal] {
        pending.filter { $0.conversationId == conversationID }
    }

    /// Proposals waiting for the person that land in the project or change one of its tasks.
    public func pending(forProject id: Project.ID) -> [AgentProposal] {
        pending.filter { proposal in
            proposal.payload.concerns(id) { task in (try? database.taskDetail(task))?.task.projectId }
        }
    }

    public func proposal(_ id: AgentProposal.ID) -> AgentProposal? {
        (pending + decided).first { $0.id == id }
    }

    // MARK: Conversations

    /// Starts a conversation with a scope the person sees and can change. Financial data needs its own scope.
    public func startConversation(scope: ChatScope = .global) {
        let new = Conversation(workspaceId: workspaceID, scope: scope, createdAt: now())
        attempt {
            try database.save(new)
            conversation = new
            draft = ""
        }
    }

    public func open(_ id: Conversation.ID) {
        // The list may predate the conversation (another window, the companion): read it again first.
        if !conversations.contains(where: { $0.id == id }) { refresh() }
        guard let found = conversations.first(where: { $0.id == id }) else { return }
        conversation = found
        draft = found.draft
        refresh()
    }

    public func deleteConversation(_ id: Conversation.ID) {
        attempt {
            try database.deleteConversation(id)
            if conversation?.id == id {
                conversation = nil
                messages = []
            }
        }
    }

    /// Changing the scope starts over: what one scope read never leaks into a wider one.
    public func setScope(_ scope: ChatScope) {
        guard scope != conversation?.scope else { return }
        let carried = draft
        startConversation(scope: scope)
        draft = carried
    }

    public func setSource(_ source: SourceKind, included: Bool) {
        if conversation == nil { startConversation() }
        guard var current = conversation else { return }
        if included { current.excludedSources.remove(source) } else { current.excludedSources.insert(source) }
        current.updatedAt = now()
        let updated = current
        attempt { try database.save(updated) }
    }

    /// The scope in words, as the panel and the model both see it.
    public func describe(_ scope: ChatScope) -> String {
        switch scope {
        case .global: return L("Tudo, exceto financeiro")
        case .finance: return L("Financeiro")
        case .project(let id): return L("Projeto {1}", projects.first { $0.id == id }?.name ?? L("removido"))
        case .client(let id):
            return L("Cliente {1}, sem financeiro", clients.first { $0.id == id }?.name ?? L("removido"))
        case .task(let id):
            let task = try? database.taskDetail(id)?.task
            return task.map { L("Tarefa #{1} {2}", $0.number, $0.title) } ?? L("Tarefa removida")
        }
    }

    private func saveDraft() {
        guard var current = conversation, current.draft != draft else { return }
        current.draft = draft
        conversation = current
        try? database.save(current)
    }

    // MARK: Asking

    /// Sends the draft and streams the answer into the conversation. Stops at the first of: the answer
    /// ends, the person cancels, the budget runs out, the model fails.
    public func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty, !isAnswering else { return }
        if conversation == nil, provider != nil { startConversation() }
        guard let (conversation, provider) = readyToAsk() else { return }
        let earlier = messages.filter { $0.status == .complete }
        let question = ChatMessage(
            conversationId: conversation.id, role: .user, text: text, attachments: attachments, createdAt: now())
        do { try database.save(question) } catch {
            report(error)
            return
        }
        messages.append(question)
        draft = ""
        attachments = []
        answer(question, after: earlier, in: conversation, with: provider)
    }

    /// Set by the window: shows the assistant panel. Nil in tests and snapshots.
    @ObservationIgnored public var openPanel: (() -> Void)?

    /// Why the inbox cannot ask for a triage now, in words, or nil when it can.
    public var triageBlocker: String? {
        if let blocker { return blocker }
        if provider?.descriptor.capabilities.tools == false { return L("O modelo escolhido não usa ferramentas.") }
        return isAnswering ? L("O assistente está respondendo.") : nil
    }

    /// Asks the assistant, in a new conversation, where pending inbox items should go. Only proposals come
    /// back, each waiting in the panel for the person; nothing is triaged here.
    public func proposeTriage(of items: [InboxItem]) {
        let ids = items.filter { $0.state == .pending }.map(\.id)
        guard !ids.isEmpty else { return }
        if let triageBlocker {
            notice = triageBlocker
            return
        }
        startConversation()
        draft = AssistantPrompt.triageRequest(ids)
        send()
        if ids.count > AssistantPrompt.triageLimit {
            notice =
                L(
                    "A triagem foi pedida para os primeiros {1} itens. Peça de novo para os outros.",
                    AssistantPrompt.triageLimit)
        }
        openPanel?()
    }

    /// The last answer can be asked again: nothing is being written and a question precedes it.
    public var canRetry: Bool {
        !isAnswering && messages.last?.role == .assistant && messages.contains { $0.role == .user }
    }

    /// Asks the last question again. The old answer goes; proposals it made stay pending or decided as they are.
    public func retry() {
        guard canRetry, let last = messages.last, let index = messages.lastIndex(where: { $0.role == .user }),
            let (conversation, provider) = readyToAsk()
        else { return }
        do { try database.deleteMessage(last.id) } catch {
            report(error)
            return
        }
        messages.removeLast()
        answer(
            messages[index], after: messages[..<index].filter { $0.status == .complete }, in: conversation,
            with: provider)
    }

    public private(set) var isSummarizing = false

    /// There is an answer to summarize and nothing is being written.
    public var canSummarize: Bool {
        !isAnswering && !isSummarizing && messages.contains { $0.role == .assistant && $0.status == .complete }
    }

    /// Saves a summary of this conversation in the memory, where it is read, edited and deleted.
    /// Written by the conversation's model with no tools, under the same rules as an answer; used for
    /// `MemoryItem.summaryDays`, only in conversations of the same scope.
    public func summarize() {
        guard canSummarize, let (conversation, provider) = readyToAsk() else { return }
        let history =
            messages.filter { $0.status == .complete }.map {
                ModelMessage(role: $0.role == .user ? .user : .assistant, text: $0.modelText)
            } + [ModelMessage(role: .user, text: AssistantPrompt.summaryRequest)]
        let system = AssistantPrompt.system(
            scope: describe(conversation.scope), today: today, memory: [], hasTools: false)
        let host = AssistantToolHost(
            database: database, conversation: conversation, calendar: calendar, now: now(),
            providerName: provider.descriptor.model, isFinanceActive: isFinanceActive)
        let stream = AgentRunner.run(system: system, history: history, tools: [], provider: provider, host: host)
        let validUntil = today.adding(days: MemoryItem.summaryDays, in: calendar)
        isSummarizing = true
        run = Task { [weak self] in
            var text = ""
            var failure: String?
            do {
                for try await event in stream {
                    switch event {
                    case .text(let chunk): text += chunk
                    case .finished(let summary): failure = Self.describe(summary.ending)
                    case .tool: break
                    }
                }
            } catch {
                failure = Self.describe(error)
            }
            guard let self else { return }
            self.isSummarizing = false
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard failure == nil, !trimmed.isEmpty else {
                self.notice = L("O resumo não foi salvo. {1}", failure ?? L("O modelo não respondeu."))
                return
            }
            let item = MemoryItem(
                workspaceId: self.workspaceID, kind: .summary, text: trimmed, conversationId: conversation.id,
                validUntil: validUntil, createdAt: self.now())
            self.attempt { try self.database.save(item, context: self.context) }
            self.notice =
                L(
                    "Resumo salvo na memória por {1} dias. Veja, edite ou apague em Configurações > Assistente.",
                    MemoryItem.summaryDays)
        }
    }

    /// The conversation and the model to ask, or nil with the reason said to the person.
    private func readyToAsk() -> (Conversation, any ModelProvider)? {
        guard let provider else {
            notice = blocker ?? L("Nenhum modelo disponível.")
            return nil
        }
        guard let conversation else { return nil }
        if conversation.scope == .finance, provider.descriptor.isCloud, !config.allowsFinanceInCloud {
            notice = L("Dados financeiros não vão para um modelo remoto sem a sua permissão em Configurações.")
            return nil
        }
        return (conversation, provider)
    }

    private func answer(
        _ question: ChatMessage, after earlier: [ChatMessage], in conversation: Conversation,
        with provider: any ModelProvider
    ) {
        var answer = ChatMessage(
            conversationId: conversation.id, role: .assistant, text: "", status: .streaming,
            providerName: provider.descriptor.model, createdAt: question.createdAt.addingTimeInterval(0.001))
        do { try database.save(answer) } catch {
            report(error)
            return
        }
        messages.append(answer)
        isAnswering = true

        let capabilities = provider.descriptor.capabilities
        let tools =
            capabilities.tools
            ? ToolCatalog.tools(
                scope: conversation.scope, sources: conversation.sources, isFinanceActive: isFinanceActive)
            : []
        let system = AssistantPrompt.system(
            scope: describe(conversation.scope), today: today,
            memory: MemoryItem.forPrompt(
                memory, scope: conversation.scope,
                scopes: Dictionary(conversations.map { ($0.id, $0.scope) }, uniquingKeysWith: { first, _ in first }),
                today: today),
            hasTools: capabilities.tools)
        let host = AssistantToolHost(
            database: database, conversation: conversation, calendar: calendar, now: now(),
            providerName: provider.descriptor.model, isFinanceActive: isFinanceActive)
        let history = (earlier + [question]).map {
            ModelMessage(role: $0.role == .user ? .user : .assistant, text: $0.modelText)
        }
        let stream = AgentRunner.run(system: system, history: history, tools: tools, provider: provider, host: host)

        run = Task { [weak self] in
            do {
                for try await event in stream {
                    guard let self else { return }
                    switch event {
                    case .text(let chunk):
                        answer.text += chunk
                    case .tool(_, let outcome):
                        answer.citations += outcome.citations.filter { !answer.citations.contains($0) }
                        if let id = outcome.proposalID { answer.proposalIds.append(id) }
                    case .finished(let summary):
                        if let served = summary.servedModel { answer.providerName = served }
                        answer.status = .complete
                        answer.failure = Self.describe(summary.ending)
                    }
                    self.show(answer)
                }
            } catch is CancellationError {
                answer.status = .canceled
            } catch {
                answer.status = Task.isCancelled ? .canceled : .failed
                answer.failure = Task.isCancelled ? nil : Self.describe(error)
            }
            if Task.isCancelled, answer.status == .streaming { answer.status = .canceled }
            guard let self else { return }
            self.show(answer)
            try? self.database.save(answer)
            self.isAnswering = false
            self.refresh()
        }
    }

    /// Reads a file for the next message. Its text goes through the secret filter before it is kept.
    public func attach(_ url: URL) {
        guard attachments.count < Self.attachmentLimit else {
            notice = L("Até {1} anexos por mensagem.", Self.attachmentLimit)
            return
        }
        do {
            let attachment = try AppDatabase.chatAttachment(at: url)
            attachments.append(attachment)
            if attachment.maskedSecrets > 0 {
                notice =
                    L(
                        "{1}: {2} antes de anexar.", attachment.name,
                        attachment.maskedSecrets == 1
                            ? L("1 segredo foi removido") : L("{1} segredos foram removidos", attachment.maskedSecrets))
            }
        } catch {
            report(error)
        }
    }

    public func removeAttachment(_ attachment: ChatAttachment) {
        attachments.removeAll { $0 == attachment }
    }

    private func search() {
        do { searchResults = try database.searchConversations(searchText, in: workspaceID) } catch { report(error) }
    }

    /// Set by the window: shows a cited record in its own screen. Nil in tests and snapshots.
    @ObservationIgnored public var openCitation: ((Citation.Target) -> Void)?

    /// Set by the app to Finance's privacy mode: money cards then show no values. Read while a view
    /// draws, so Finance's observable flag redraws the cards when it changes.
    @ObservationIgnored public var hidesAmounts: () -> Bool = { false }

    /// Conversation text as the panel shows it: in Finance's privacy mode amounts become "•••".
    /// Display only; the stored message and what the model reads keep the text as written.
    public func shown(_ text: String) -> String { hidesAmounts() ? AmountMask.hide(text) : text }

    /// Where a match was said, in words: the conversation's title or its scope.
    public func title(of conversationID: Conversation.ID) -> String {
        guard let found = conversations.first(where: { $0.id == conversationID }) else { return L("Conversa") }
        return found.title.isEmpty ? describe(found.scope) : found.title
    }

    /// Stops the answer where it is. What was written stays, marked as interrupted.
    public func cancel() {
        run?.cancel()
    }

    private func show(_ message: ChatMessage) {
        if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index] = message }
    }

    static func describe(_ ending: RunSummary.Ending) -> String? {
        switch ending {
        case .completed: nil
        case .budgetExhausted: L("A resposta parou no limite de consultas desta pergunta.")
        case .invalidOutput: L("O modelo mandou pedidos inválidos repetidas vezes. Nada foi alterado.")
        case .truncated: L("A resposta passou do tamanho máximo e foi cortada.")
        case .refused: L("O modelo recusou responder.")
        }
    }

    static func describe(_ error: any Error) -> String {
        switch error as? ProviderError {
        case .notLoopback(let host): L("{1} não é este computador. Permita outro endereço em Configurações.", host)
        case .missingCredential: L("Guarde a chave do provedor remoto em Configurações.")
        case .http(let status, let message): status == 0 ? message : L("O provedor respondeu {1}: {2}", status, message)
        case .malformedStream: L("O provedor mandou uma resposta que não deu para ler.")
        case .unavailable(let why): why
        case nil: error.localizedDescription
        }
    }

    // MARK: Proposals

    /// Applies a proposal, optionally as the person edited it, through the same paths a manual change uses.
    public func apply(_ id: AgentProposal.ID, edited: ProposalPayload? = nil) {
        guard let proposal = proposal(id), proposal.status == .pending else { return }
        let payload = edited ?? proposal.payload
        if case .plan = payload {
            attempt {
                let applied = try database.apply(
                    payload, in: workspaceID, today: today, calendar: calendar, context: context)
                try database.decide(id, as: .applied, edited: edited, context: context)
                let versions = try database.undoState(for: applied.createdTasks).versions
                // Undo takes the approval back once, checked against those versions.
                changes.registerUndo(L("Aprovar plano")) { [weak self, database, changes] in
                    try database.undoPlan(id, applied: applied, expecting: versions, context: changes.context("undo"))
                    self?.refresh()
                }
            }
            return
        }
        guard case .replan = payload else {
            attempt {
                try database.apply(payload, in: workspaceID, today: today, calendar: calendar, context: context)
                try database.decide(id, as: .applied, edited: edited, context: context)
            }
            return
        }
        // Same path as a replan made in the schedule: undoable, and undo or redo leaves a version.
        let onReplay: @MainActor () throws -> Void = { [database, changes, workspaceID] in
            try database.recordPlanVersion(
                reason: L("Replanejamento desfeito ou refeito"), isBaseline: false, in: workspaceID,
                context: changes.context("undo"))
        }
        changes.perform(L("Aplicar replanejamento"), on: payload.taskIDs, onReplay: onReplay) {
            try database.apply(payload, in: workspaceID, today: today, calendar: calendar, context: context)
            try database.decide(id, as: .applied, edited: edited, context: context)
        }
        refresh()
    }

    public func reject(_ id: AgentProposal.ID) {
        attempt { try database.decide(id, as: .rejected, context: context) }
    }

    /// Decides several proposals at once. Approving skips any that is not safe in a batch, which stays
    /// pending to be looked at alone; returns how many were skipped. Each one is applied and logged on its own,
    /// so a failure stops at that proposal and leaves the earlier ones decided.
    @discardableResult
    public func decide(_ ids: Set<AgentProposal.ID>, approve: Bool) -> Int {
        let chosen = pending.filter { ids.contains($0.id) }
        var skipped = 0
        attempt {
            for proposal in chosen {
                if approve {
                    guard proposal.isBatchSafe else {
                        skipped += 1
                        continue
                    }
                    try database.apply(
                        proposal.payload, in: workspaceID, today: today, calendar: calendar, context: context)
                    try database.decide(proposal.id, as: .applied, context: context)
                } else {
                    try database.decide(proposal.id, as: .rejected, context: context)
                }
            }
        }
        return skipped
    }

    /// Takes back a change an assisted policy applied without asking, with the inverse it recorded.
    public func undoAutomatic(_ id: AgentProposal.ID) {
        attempt { try database.undoAutomatic(id, today: today, calendar: calendar, context: context) }
    }

    /// The dates the planning engine would give a proposed plan, before anything is applied.
    public func preview(_ plan: ProposalPayload.Plan) -> PlanPreview? {
        try? database.preview(plan, in: workspaceID, today: today, calendar: calendar)
    }

    // MARK: Settings

    public func save(_ new: AssistantConfig) {
        attempt { try database.save(new, for: workspaceID) }
        Task { await checkRoute() }
    }

    public var hasRemoteKey: Bool { secrets.secret(named: SecretName.remoteAPIKey)?.isEmpty == false }

    /// Keeps the key in the keychain only. An empty value removes it.
    public func setRemoteKey(_ key: String) {
        do {
            try secrets.setSecret(key.trimmingCharacters(in: .whitespacesAndNewlines), named: SecretName.remoteAPIKey)
        } catch {
            report(error)
        }
        Task { await checkRoute() }
    }

    /// Pauses every agent at once: no answer, no proposal, no reminder until resumed.
    public func setPaused(_ paused: Bool) {
        if paused { cancel() }
        attempt { try database.setAgentsPaused(paused, in: workspaceID, context: context) }
        Task { await checkRoute() }
    }

    public func setAutonomy(_ level: AutonomyLevel, for projectID: Project.ID) {
        attempt { try database.setAutonomy(level, for: projectID, in: workspaceID, context: context) }
    }

    public func actions(for projectID: Project.ID) -> Set<AssistedAction> {
        assistedActions[projectID] ?? AssistedAction.defaults
    }

    public func setAssisted(_ action: AssistedAction, _ isOn: Bool, for projectID: Project.ID) {
        var actions = actions(for: projectID)
        if isOn { actions.insert(action) } else { actions.remove(action) }
        attempt { try database.setAssistedActions(actions, for: projectID, in: workspaceID, context: context) }
    }

    public func save(_ preferences: FollowPreferences) {
        attempt { try database.save(preferences, for: workspaceID) }
        refreshNudges()
    }

    // MARK: Memory

    public func remember(_ text: String, kind: MemoryItem.Kind = .preference) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        attempt {
            try database.save(
                MemoryItem(workspaceId: workspaceID, kind: kind, text: trimmed, createdAt: now()), context: context)
        }
    }

    public func update(_ item: MemoryItem) {
        attempt { try database.save(item, context: context) }
    }

    public func forget(_ id: MemoryItem.ID) {
        attempt { try database.deleteMemory(id, context: context) }
    }

    // MARK: Companion

    /// What the companion would say now, after quiet hours, frequency, the daily cap and what the person
    /// dismissed or muted. Nothing is shown while agents are paused.
    public func refreshNudges() {
        guard !isPaused, mode != .off else {
            nudges = []
            return
        }
        do {
            let snapshot = try database.schedule(
                ActivitiesQuery(
                    workspaceID: workspaceID, filter: TaskFilter(), sort: TaskSort(field: .number), today: today,
                    endOfWeek: today.endOfWeek(in: calendar)))
            let candidates = CompanionEngine.candidates(
                tasks: snapshot.tasks, blocks: snapshot.blocks, pendingProposals: pending.count, today: today,
                in: calendar)
            let delivery = CompanionEngine.deliver(
                candidates, history: try database.nudgeRecords(for: workspaceID), preferences: follow, now: now(),
                in: calendar)
            for nudge in delivery.new {
                try database.record(nudge, as: .shown, in: workspaceID, today: today, now: now())
            }
            nudges = delivery.nudges
        } catch {
            report(error)
        }
    }

    public func dismiss(_ nudge: Nudge, snoozeHours: Int? = nil) {
        let until = snoozeHours.map { now().addingTimeInterval(Double($0) * 3600) }
        attempt {
            try database.record(
                nudge, as: until == nil ? .dismissed : .snoozed, until: until, in: workspaceID, today: today, now: now()
            )
        }
        nudges.removeAll { $0.id == nudge.id }
    }

    // MARK: Errors

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            report(error)
        }
        refresh()
    }

    private func report(_ error: any Error) {
        Self.log.error("\(String(describing: error), privacy: .public)")
        errorMessage = Self.message(for: error)
    }

    static func message(for error: any Error) -> String {
        switch error as? AssistantError {
        case .proposalAlreadyDecided: L("Esta proposta já foi decidida.")
        case .proposalNotFound: L("A proposta não existe mais.")
        case .conversationNotFound: L("A conversa não existe mais.")
        case .memoryNotFound: L("Este item da memória não existe mais.")
        case .emptyText: L("Escreva algo antes de salvar.")
        case .unreadableAttachment: L("Este arquivo não é texto nem PDF com texto, então não dá para anexar.")
        case .attachmentTooLarge: L("O arquivo passa de 10 MB, o limite de um anexo.")
        case .citationNotFound: L("O registro citado não existe mais.")
        case .notUndoable: L("Esta mudança já foi desfeita ou não foi aplicada automaticamente.")
        case nil:
            (error as? FinanceError)?.message
                ?? ((error as? WorkError) == .versionConflict
                    ? L("A tarefa mudou depois da proposta. Peça uma proposta nova.") : error.localizedDescription)
        }
    }
}

/// A fixed conversation for the click-through: one answer that reads tasks and proposes one.
/// It is reachable only with `-profile smoke -assistantScript demo` and its model is named "roteiro".
enum AssistantScript {
    static func demo() -> ScriptedProvider {
        let propose = ToolCall(
            id: "demo-1", name: "proposeTask",
            arguments: [
                "title": .string(L("Revisar a proposta do roteiro")),
                "reason": .string(L("Exemplo do roteiro de teste: a pessoa pediu uma tarefa.")),
            ])
        let turns: [ScriptedProvider.Turn] = Array(
            repeating: [
                // Word by word, so the answer is still being written when the click-through presses Parar.
                .init(
                    L(
                        "Li as tarefas em vista e procurei o que ainda não tem dono nem data combinada antes de sugerir algo. "
                    )
                    .split(separator: " ").map { "\($0) " },
                    calls: [ToolCall(id: "demo-0", name: "searchTasks", arguments: ["filter": "open"])]),
                .init([L("Proponho uma tarefa; ela só existe depois que você aplicar.")], calls: [propose]),
                .init([L("Proposta pronta para revisar.")]),
            ], count: 20
        ).flatMap { $0 }
        return ScriptedProvider(id: "local", turns: turns, pace: .milliseconds(40))
    }
}
