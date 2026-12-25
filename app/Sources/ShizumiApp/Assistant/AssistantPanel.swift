import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Right panel of the assistant. The scope is always on screen, the draft is kept
/// with the conversation, and nothing the assistant suggests changes a record until the person applies it.
struct AssistantPanel: View {
    @Bindable var model: AssistantModel
    @State private var editing: AgentProposal?
    /// The history search replaces the conversation while open. It works with AI off too.
    @State private var isSearching: Bool
    @State private var isAttaching = false

    init(model: AssistantModel, isSearching: Bool = false) {
        self.model = model
        _isSearching = State(initialValue: isSearching)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if isSearching {
                search
            } else if let blocker = model.blocker {
                blocked(blocker)
            } else {
                conversation
                Divider()
                composer
            }
        }
        .task { await model.checkRoute() }
        .fileImporter(
            isPresented: $isAttaching, allowedContentTypes: [.text, .pdf, .sourceCode, .json, .commaSeparatedText],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                model.attach(url)
            }
        }
        .task(id: model.isPaused) { model.refreshNudges() }
        .sheet(item: $editing) { proposal in
            ProposalEditor(model: model, proposal: proposal)
        }
        .alert(L("Não foi possível concluir"), isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                Text(L("Assistente")).font(.szSection).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    isSearching.toggle()
                    if !isSearching { model.searchText = "" }
                } label: {
                    Label(isSearching ? L("Fechar a busca") : L("Buscar nas conversas"), systemImage: "magnifyingglass")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(isSearching ? L("Voltar à conversa") : L("Buscar nas conversas"))
                .accessibilityIdentifier("assistant-search")
                Menu {
                    Button(L("Nova conversa")) { model.startConversation() }
                    if !model.conversations.isEmpty {
                        Divider()
                        ForEach(model.conversations.prefix(15)) { conversation in
                            Button(conversation.title.isEmpty ? model.describe(conversation.scope) : conversation.title)
                            {
                                model.open(conversation.id)
                            }
                        }
                    }
                    if let id = model.conversation?.id {
                        Divider()
                        Button(L("Resumir na memória")) { model.summarize() }
                            .disabled(!model.canSummarize)
                        Button(L("Excluir esta conversa"), role: .destructive) { model.deleteConversation(id) }
                    }
                } label: {
                    Label(L("Conversas"), systemImage: "clock.arrow.circlepath")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L("Conversas"))
                .help(L("Histórico de conversas"))
                Button {
                    model.setPaused(!model.isPaused)
                } label: {
                    Label(
                        model.isPaused ? L("Retomar agentes") : L("Pausar agentes"),
                        systemImage: model.isPaused ? "play.circle" : "pause.circle")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(model.isPaused ? L("Retomar os agentes") : L("Pausar todos os agentes"))
                .accessibilityIdentifier("assistant-pause")
            }
            if model.blocker == nil, !isSearching { scope }
        }
        .padding(Spacing.m)
    }

    // MARK: Search

    private var search: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            TextField(L("Buscar nas conversas"), text: $model.searchText, prompt: Text(L("Palavras de uma mensagem")))
                .textFieldStyle(SZInputStyle())
                .accessibilityIdentifier("assistant-search-field")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.s) {
                    if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty, model.searchResults.isEmpty {
                        Text(L("Nada encontrado")).font(.szMeta).foregroundStyle(.szSecondary)
                    }
                    ForEach(model.searchResults) { match in
                        Button {
                            model.open(match.conversationId)
                            model.searchText = ""
                            isSearching = false
                        } label: {
                            VStack(alignment: .leading, spacing: Spacing.xs) {
                                Text(model.title(of: match.conversationId)).font(.szMeta.weight(.semibold))
                                Text(model.shown(match.snippet)).font(.szMeta).foregroundStyle(.szSecondary)
                                    .lineLimit(3)
                                    .accessibilityLabel(AmountMask.spoken(model.shown(match.snippet)))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(L("Abre a conversa"))
                    }
                }
            }
        }
        .padding(Spacing.m)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The scope and the sources it includes, visible and changeable at any time.
    private var scope: some View {
        let current = model.conversation?.scope ?? .global
        let excluded = model.conversation?.excludedSources ?? []
        return HStack(spacing: Spacing.s) {
            Menu {
                Picker(L("Escopo"), selection: Binding(get: { current }, set: { model.setScope($0) })) {
                    Text(L("Tudo, exceto financeiro")).tag(ChatScope.global)
                    ForEach(model.projects) { project in
                        Text(L("Projeto {1}", project.name)).tag(ChatScope.project(project.id))
                    }
                    // Only the projects linked to the client, never its money.
                    if model.isClientsActive {
                        ForEach(model.clients) { client in
                            Text(L("Cliente {1}", client.name)).tag(ChatScope.client(client.id))
                        }
                    }
                    if model.isFinanceActive { Text(L("Financeiro")).tag(ChatScope.finance) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(L("Escopo: {1}", model.describe(current))).lineLimit(1)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(L("Escopo"))
            .accessibilityValue(model.describe(current))
            Menu {
                ForEach(SourceKind.allCases, id: \.self) { source in
                    Toggle(
                        source.title,
                        isOn: Binding(
                            get: { !excluded.contains(source) }, set: { model.setSource(source, included: $0) }))
                }
            } label: {
                Text(
                    excluded.isEmpty
                        ? L("Todas as fontes") : L("{1} fontes", SourceKind.allCases.count - excluded.count))
            }
            .fixedSize()
            .accessibilityLabel(L("Fontes incluídas"))
            .help(L("Escolha o que esta conversa pode ler"))
        }
        .menuStyle(.button)
        .buttonStyle(SZActionStyle())
        .controlSize(.small)
    }

    // MARK: States

    private func blocked(_ blocker: String) -> some View {
        ContentUnavailableView {
            Label(
                model.mode == .off
                    ? L("IA desligada") : model.isPaused ? L("Agentes pausados") : L("Modelo indisponível"),
                systemImage: "bubble.left.and.text.bubble.right")
        } description: {
            switch (model.mode, model.isPaused) {
            case (.off, _):
                Text(L("A gestão manual continua disponível. Para usar o assistente, escolha um modo de IA."))
            case (_, true):
                Text(L("Nenhum agente responde, propõe ou lembra até você retomar."))
            default:
                Text(L("{1} O assistente não troca para outro modo sozinho.", blocker))
            }
        } actions: {
            if model.isPaused {
                Button(L("Retomar agentes")) { model.setPaused(false) }
            } else {
                SettingsLink { Text(L("Abrir Configurações")) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.m) {
                    ForEach(model.nudges) { nudge in
                        NudgeRow(model: model, nudge: nudge)
                    }
                    if model.messages.isEmpty {
                        Text(
                            L(
                                "Pergunte sobre o que está no escopo acima. Respostas citam a origem, e qualquer mudança vem como proposta para você revisar."
                            )
                        )
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                    }
                    ForEach(model.messages) { message in
                        MessageRow(model: model, message: message) { editing = $0 }
                            .id(message.id)
                    }
                    if model.canRetry {
                        Button(L("Tentar de novo"), systemImage: "arrow.clockwise") { model.retry() }
                            .buttonStyle(.borderless)
                            .font(.szMeta)
                            .help(L("Pergunta de novo a última mensagem e troca a resposta"))
                            .accessibilityIdentifier("assistant-retry")
                    }
                    let elsewhere = model.pending.filter { $0.conversationId != model.conversation?.id }
                    if !elsewhere.isEmpty {
                        DisclosureGroup(L("Outras propostas pendentes ({1})", elsewhere.count)) {
                            ForEach(elsewhere) { proposal in
                                ProposalCard(model: model, proposal: proposal) { editing = $0 }
                            }
                        }
                        .font(.szMeta)
                    }
                }
                .padding(Spacing.m)
            }
            .onChange(of: model.messages.last?.text) {
                if let id = model.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            if let notice = model.notice {
                InlineNotice(notice, actionTitle: L("Entendi")) { model.notice = nil }
            }
            ForEach(model.attachments, id: \.self) { attachment in
                HStack(spacing: Spacing.xs) {
                    Label(attachment.name, systemImage: "doc.text").font(.szMeta).lineLimit(1)
                    if attachment.isTruncated {
                        Text(L("cortado no limite")).font(.szMeta).foregroundStyle(.szSecondary)
                    }
                    Spacer(minLength: 0)
                    Button(L("Tirar {1}", attachment.name), systemImage: "xmark.circle") {
                        model.removeAttachment(attachment)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }
            HStack(alignment: .bottom, spacing: Spacing.s) {
                Button(L("Anexar arquivo"), systemImage: "paperclip") { isAttaching = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(model.isAnswering)
                    .help(L("Anexar texto, código ou PDF. Segredos são removidos antes."))
                    .accessibilityIdentifier("assistant-attach")
                TextField(
                    L("Mensagem"), text: $model.draft, prompt: Text(L("Pergunte ou peça uma proposta")), axis: .vertical
                )
                .lineLimit(1...6)
                .textFieldStyle(SZInputStyle())
                .onSubmit { model.send() }
                .disabled(model.isAnswering)
                .accessibilityIdentifier("assistant-draft")
                if model.isAnswering {
                    Button(L("Parar")) { model.cancel() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("assistant-cancel")
                } else {
                    Button(L("Enviar")) { model.send() }
                        .disabled(model.draft.trimmingCharacters(in: .whitespaces).isEmpty && model.attachments.isEmpty)
                        .accessibilityIdentifier("assistant-send")
                }
            }
            if let provider = model.provider {
                Text(
                    L(
                        "{1}: {2}{3}", provider.descriptor.isCloud ? L("Nuvem") : L("Neste Mac"),
                        provider.descriptor.model, provider.descriptor.capabilities.tools ? "" : L(", sem ferramentas"))
                )
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
            }
        }
        .padding(Spacing.m)
    }
}

private struct MessageRow: View {
    let model: AssistantModel
    let message: ChatMessage
    let edit: (AgentProposal) -> Void

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: Spacing.xs) {
            // Privacy mode hides amounts here as on the cards; VoiceOver says "valor oculto".
            let text = model.shown(message.text.isEmpty && message.status == .streaming ? "…" : message.text)
            Text(text)
                .font(.szBody)
                .textSelection(.enabled)
                .accessibilityLabel(AmountMask.spoken(text))
                .padding(message.role == .user ? Spacing.s : 0)
                .background(
                    message.role == .user ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                    in: .rect(cornerRadius: Radius.card)
                )
                .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
            ForEach(message.attachments, id: \.self) { attachment in
                Label(L("Anexo: {1}", attachment.name), systemImage: "paperclip")
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
            if message.role == .assistant {
                if !message.citations.isEmpty {
                    // Each source opens the original record.
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(L("Fontes")).font(.szMeta).foregroundStyle(.szSecondary)
                        ForEach(message.citations, id: \.self) { citation in
                            Button(citation.label) { model.openCitation?(citation.target) }
                                .buttonStyle(.link)
                                .font(.szMeta)
                                .lineLimit(1)
                                .help(L("Abrir {1}", citation.label))
                                .accessibilityHint(L("Abre o registro citado"))
                        }
                    }
                }
                ForEach(message.proposalIds, id: \.self) { id in
                    if let proposal = model.proposal(id) {
                        ProposalCard(model: model, proposal: proposal, edit: edit)
                    }
                }
                let notes = [message.status.note, message.failure, message.providerName.map { L("Modelo: {1}", $0) }]
                    .compactMap { $0 }
                if !notes.isEmpty {
                    Text(notes.joined(separator: " · "))
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(message.role == .user ? L("Você") : L("Assistente"))
    }
}

/// One proposal: what it does, why, what to weigh, and the decision. The diff is the payload in words.
struct ProposalCard: View {
    let model: AssistantModel
    let proposal: AgentProposal
    let edit: (AgentProposal) -> Void

    var body: some View {
        let described = model.describe(proposal.payload)
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack {
                Label(described.title, systemImage: "doc.badge.plus").font(.szBody.weight(.semibold))
                Spacer()
                Text(state).font(.szMeta).foregroundStyle(.szSecondary)
            }
            ForEach(described.lines, id: \.self) { line in
                Text(line).font(.szMeta)
                    // VoiceOver says the hidden value in words, as Finance does.
                    .accessibilityLabel(AmountMask.spoken(line))
            }
            // A plan is dated by the schedule's engine, not by the model; the card shows what it would get.
            if case .plan(let plan) = proposal.payload, proposal.status == .pending, let preview = model.preview(plan) {
                Text(L("Datas pelo cronograma")).font(.szMeta.weight(.semibold))
                ForEach(Array(zip(plan.steps, preview.spans).enumerated()), id: \.offset) { index, pair in
                    Text("\(index + 1). \(pair.1.map { model.span($0) } ?? L("sem data: falta estimativa"))")
                        .font(.szMeta)
                        .foregroundStyle(.szSecondary)
                }
                ForEach(preview.notes, id: \.self) { note in
                    Label(note, systemImage: "exclamationmark.triangle").font(.szMeta)
                }
            }
            if !proposal.reason.isEmpty {
                // The reason is the model's own words and may carry an amount, so private mode hides it too.
                let reason =
                    proposal.payload.isFinancial && model.hidesAmounts()
                    ? L("Motivo oculto no modo de privacidade do Financeiro")
                    : L("Motivo: {1}", model.shown(proposal.reason))
                Text(reason)
                    .font(.szMeta).foregroundStyle(.szSecondary)
                    .accessibilityLabel(AmountMask.spoken(reason))
            }
            ForEach(proposal.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.szMeta)
            }
            // Which rules judged it, so a decision can be traced to the policy then in force.
            Text(
                [
                    proposal.agent.title, proposal.providerName,
                    proposal.policyVersion > 0 ? L("política {1}", proposal.policyVersion) : "",
                ]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            )
            .font(.szMeta).foregroundStyle(.szSecondary)
            if proposal.status == .pending {
                HStack {
                    Button(L("Aplicar")) { model.apply(proposal.id) }
                        .accessibilityIdentifier("proposal-apply")
                    if ProposalEditor.canEdit(proposal.payload) {
                        Button(L("Editar…")) { edit(proposal) }
                            .accessibilityIdentifier("proposal-edit")
                    }
                    Button(L("Rejeitar")) { model.reject(proposal.id) }
                        .accessibilityIdentifier("proposal-reject")
                }
                .controlSize(.small)
            } else if proposal.wasAutomatic, proposal.status == .applied, proposal.undo != nil {
                Button(L("Desfazer")) { model.undoAutomatic(proposal.id) }.controlSize(.small)
                    .accessibilityIdentifier("proposal-undo")
            }
        }
        .padding(Spacing.s)
        .background(.background, in: .rect(cornerRadius: Radius.card))
        .overlay { RoundedRectangle(cornerRadius: Radius.card).strokeBorder(.separator) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Proposta: {1}", described.title))
        .accessibilityValue(state)
    }

    private var state: String {
        switch proposal.status {
        case .pending: L("Pendente")
        case .applied: proposal.wasAutomatic ? L("Aplicada automaticamente") : L("Aplicada")
        case .rejected: L("Rejeitada")
        case .undone: L("Desfeita")
        }
    }
}

private struct NudgeRow: View {
    let model: AssistantModel
    let nudge: Nudge

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s) {
            Image(systemName: nudge.isUrgent ? "exclamationmark.circle" : "bell")
                .foregroundStyle(nudge.isUrgent ? AnyShapeStyle(.orange) : AnyShapeStyle(Color.szSecondary))
                .accessibilityHidden(true)
            Text(nudge.message).font(.szMeta)
            Spacer(minLength: 0)
            Menu {
                Button(L("Dispensar")) { model.dismiss(nudge) }
                Button(L("Lembrar em 3 horas")) { model.dismiss(nudge, snoozeHours: 3) }
                Button(L("Lembrar amanhã")) { model.dismiss(nudge, snoozeHours: 24) }
            } label: {
                Label(L("Opções do lembrete"), systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(Spacing.s)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.card))
        .accessibilityElement(children: .combine)
    }
}

/// Changes a proposal before applying it. Only the parts a person writes in words are offered here;
/// dates and plans are changed by asking again or after applying, in their own screens.
struct ProposalEditor: View {
    let model: AssistantModel
    let proposal: AgentProposal
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var details = ""

    static func canEdit(_ payload: ProposalPayload) -> Bool {
        switch payload {
        case .task, .tags, .memory, .triage: true
        default: false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(L("Editar proposta")).font(.szSection)
            Form {
                switch proposal.payload {
                case .task, .triage:
                    TextField(L("Título"), text: $text)
                    TextField(L("Descrição"), text: $details, prompt: Text(L("Opcional")), axis: .vertical).lineLimit(
                        2...6)
                case .tags:
                    TextField(L("Tags"), text: $text, prompt: Text(L("Separadas por vírgula")))
                default:
                    TextField(L("Texto"), text: $text, axis: .vertical).lineLimit(1...4)
                }
            }
            .szForm()
            HStack {
                Button(L("Cancelar"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Aplicar")) {
                    model.apply(proposal.id, edited: edited)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty && !isTags)
            }
        }
        .padding(Spacing.l)
        .frame(width: 420)
        .onAppear(perform: load)
    }

    private var isTags: Bool { if case .tags = proposal.payload { true } else { false } }

    private func load() {
        switch proposal.payload {
        case .task(let task): (text, details) = (task.title, task.details)
        case .triage(let triage): (text, details) = (triage.task.title, triage.task.details)
        case .tags(let tags): text = tags.tags.joined(separator: ", ")
        case .memory(let memory): text = memory.text
        default: break
        }
    }

    private var edited: ProposalPayload {
        let title = text.trimmingCharacters(in: .whitespaces)
        switch proposal.payload {
        case .task(var task):
            (task.title, task.details) = (title, details)
            return .task(task)
        case .triage(var triage):
            (triage.task.title, triage.task.details) = (title, details)
            return .triage(triage)
        case .tags(var tags):
            tags.tags = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter {
                !$0.isEmpty
            }
            return .tags(tags)
        case .memory(var memory):
            memory.text = title
            return .memory(memory)
        default:
            return proposal.payload
        }
    }
}
