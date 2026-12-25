import Foundation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore
import SwiftUI

extension Snapshots {
    /// The assistant panel in each of its states, with a made-up conversation played by a script.
    static func assistantScenes(window: CGSize) throws -> [SnapshotScene] {
        let panel = CGSize(width: 380, height: 980)

        func assistant(mode: AIMode, paused: Bool = false, available: Bool = true, seeded: Bool = false) throws
            -> AssistantModel
        {
            let database = try AppDatabase.inMemory()
            let now = Date()
            let workspace = try database.loadOrCreateWorkspace(now: now)
            let provider = ScriptedProvider(
                id: "local", turns: [],
                availability: available
                    ? .available : .unavailable(L("O servidor local não respondeu em http://127.0.0.1:11434.")))
            let model = AssistantModel(
                database: database, workspaceID: workspace.id, calendar: .current, secrets: MemorySecretStore(),
                providers: { _ in [provider] }, now: { now })
            model.mode = mode
            if paused { model.setPaused(true) }
            guard seeded else { return model }
            let context = ChangeContext(now: now, source: "snapshot")
            var draft = TaskDraft(title: L("Enviar proposta revisada"))
            draft.dueDate = Day(now, in: .current).adding(days: 2, in: .current)
            let task = try database.createTask(draft, in: workspace.id, context: context)
            let conversation = Conversation(workspaceId: workspace.id, scope: .global, createdAt: now)
            try database.save(conversation)
            let proposal = try database.save(
                AgentProposal(
                    workspaceId: workspace.id, conversationId: conversation.id,
                    payload: .task(.init(title: L("Pedir as fotos à clínica"), dueDate: draft.dueDate)),
                    reason: L("A proposta revisada depende das fotos novas."), providerName: "roteiro", createdAt: now),
                context: context)
            try database.save(
                ChatMessage(
                    conversationId: conversation.id, role: .user, text: L("O que falta para enviar a proposta?"),
                    createdAt: now))
            try database.save(
                ChatMessage(
                    conversationId: conversation.id, role: .assistant,
                    text:
                        L(
                            "A #{1} vence em dois dias e não tem bloqueio registrado. Falta o material das fotos; proponho uma tarefa para pedi-las.",
                            task.number),
                    citations: [Citation(target: .task(task.id), label: "#\(task.number) \(task.title)")],
                    proposalIds: [proposal.id], providerName: "roteiro", createdAt: now.addingTimeInterval(1)))
            try database.saveAvailability(
                Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0]), for: workspace.id)
            let plan = try database.save(
                AgentProposal(
                    workspaceId: workspace.id, conversationId: conversation.id, agent: .planner,
                    payload: .plan(
                        .init(
                            goal: L("Publicar o site da clínica"), questions: [L("Quem aprova os textos?")],
                            assumptions: [L("As fotos chegam antes dos textos")],
                            steps: [
                                .init(
                                    title: L("Fechar estrutura das páginas"), estimateMinutes: 240,
                                    estimateLowMinutes: 180, estimateHighMinutes: 360,
                                    criteria: [L("Mapa do site aprovado")]),
                                .init(title: L("Escrever os textos"), estimateMinutes: 480, dependsOn: [0]),
                                .init(title: L("Revisão com a cliente"), dependsOn: [1]),
                            ])),
                    reason: L("Pedido de plano na conversa."), providerName: "roteiro", createdAt: now),
                context: context)
            try database.save(
                ChatMessage(
                    conversationId: conversation.id, role: .assistant,
                    text: L("Rascunho de plano, com as datas que o cronograma calcula."),
                    proposalIds: [plan.id], providerName: "roteiro", createdAt: now.addingTimeInterval(2)))
            model.open(conversation.id)
            model.draft = L("E o orçamento?")
            return model
        }

        /// A finance conversation with a payment and a contract change waiting for the person.
        func financeConversation() throws -> AssistantModel {
            let model = try assistant(mode: .local)
            let database = model.database
            let now = Date()
            let today = Day(now, in: .current)
            let context = ChangeContext(now: now, source: "snapshot")
            let source = try database.saveSource(
                FinancialSource(
                    workspaceId: model.workspaceID, name: L("Clínica Aurora"), nature: .fixedPriceProject,
                    createdAt: now),
                context: context)
            let agreement = try database.createAgreement(
                AgreementDraft(
                    sourceId: source.id, title: L("Site institucional"), totalMinor: 600_000,
                    plan: PaymentPlan(mode: .equal, count: 3, firstDue: today)),
                in: model.workspaceID, today: today, context: context)
            guard let first = try database.finance(for: model.workspaceID).receivables.first else {
                throw CocoaError(.featureUnsupported)
            }
            let conversation = Conversation(workspaceId: model.workspaceID, scope: .finance, createdAt: now)
            try database.save(conversation)
            var ids: [AgentProposal.ID] = []
            for (payload, reason) in [
                (
                    ProposalPayload.payment(
                        .init(receivableId: first.id, amountMinor: 200_000, receivedDay: today, method: .pix)),
                    L("Você disse que a primeira parcela entrou hoje.")
                ),
                (
                    .agreementChange(
                        .init(
                            agreementId: agreement.id, expectedVersion: 1, newTotalMinor: 750_000,
                            plan: PaymentPlan(mode: .equal, count: 2, firstDue: today.addingCivil(days: 30)))),
                    L("Aditivo de R$ 1.500 combinado na reunião.")
                ),
            ] {
                let facts = try database.policyFacts(for: payload, scope: .finance, in: model.workspaceID)
                guard case .propose(let warnings) = PolicyExecutor.decide(payload, facts: facts) else {
                    throw CocoaError(.featureUnsupported)
                }
                ids.append(
                    try database.save(
                        AgentProposal(
                            workspaceId: model.workspaceID, conversationId: conversation.id, agent: .finance,
                            payload: payload, reason: reason, warnings: warnings, providerName: "roteiro",
                            createdAt: now), context: context
                    ).id)
            }
            try database.save(
                ChatMessage(
                    conversationId: conversation.id, role: .user,
                    text: L("Recebi a primeira parcela do site hoje, por Pix. E o aditivo sobe o total para 7.500."),
                    createdAt: now))
            try database.save(
                ChatMessage(
                    conversationId: conversation.id, role: .assistant,
                    text: L("Preparei as duas propostas. Nada foi registrado: confira os valores e aplique."),
                    proposalIds: ids, providerName: "roteiro", createdAt: now.addingTimeInterval(1)))
            model.open(conversation.id)
            return model
        }

        func scene(_ name: String, _ model: AssistantModel, searching: Bool = false) -> SnapshotScene {
            SnapshotScene(
                name: name, size: panel, view: AnyView(AssistantPanel(model: model, isSearching: searching)))
        }

        /// A file attached to the next message; its made-up password was taken out before it was kept.
        func attaching() throws -> AssistantModel {
            let model = try assistant(mode: .local)
            let file = FileManager.default.temporaryDirectory.appending(path: "ata-reuniao.md")
            try Data(L("# Ata\nFotos chegam na quinta.\nsenha: exemplo-inventado\n").utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            model.attach(file)
            model.draft = L("Resuma a ata e diga o que muda no prazo.")
            return model
        }

        /// Settings > Assistente: one assisted project with progress allowed, and a saved conversation summary.
        func settings() throws -> AppModel {
            let app = try model { $0.completeOnboarding(preset: nil) }
            let assistant = app.assistant
            guard let site = app.projects.createProject(ProjectDraft(name: L("Site da clínica"))) else {
                throw CocoaError(.featureUnsupported)
            }
            _ = app.projects.createProject(ProjectDraft(name: L("Livro")))
            assistant.setAutonomy(.assisted, for: site.id)
            assistant.setAssisted(.progress, true, for: site.id)
            assistant.startConversation(scope: .project(site.id))
            assistant.remember(L("Prefiro prazos às sextas"))
            let today = Day(Date(), in: .current)
            assistant.update(
                MemoryItem(
                    workspaceId: app.workspace.id, kind: .summary,
                    text: L("Layout aprovado na terça; fotos chegam na quinta; #3 espera a revisão da clínica."),
                    conversationId: assistant.conversation?.id,
                    validUntil: today.adding(days: MemoryItem.summaryDays, in: .current), createdAt: Date()))
            return app
        }

        let searching = try assistant(mode: .local, seeded: true)
        searching.searchText = L("fotos")
        let pending = try assistant(mode: .local, seeded: true)
        guard let proposal = pending.pending.last else { throw CocoaError(.featureUnsupported) }
        // The Home with what waits for a decision and the finance summary the person turned on.
        let app = try model { $0.completeOnboarding(preset: nil) }
        app.home.preferences.sceneMode = .off
        let finance = app.finance
        finance.updatePreferences { $0.showsHomeSummary = true }
        finance.beginAgreement()
        finance.editor?.newSourceName = L("Clínica Aurora")
        finance.editor?.title = L("Site institucional")
        finance.editor?.amountText = finance.fieldText(minor: 600_000)
        finance.editor?.mode = .equal
        finance.editor?.count = 3
        finance.saveAgreement()
        let home = SnapshotScene(
            name: "home-proposals", size: window,
            view: AnyView(HomeView(model: app.home, assistant: pending, finance: finance) { _ in }))
        return [
            home,
            scene("assistant-off", try assistant(mode: .off)),
            scene("assistant-paused", try assistant(mode: .local, paused: true)),
            scene("assistant-unavailable", try assistant(mode: .local, available: false)),
            scene("assistant-empty", try assistant(mode: .local)),
            scene("assistant-conversation", pending),
            scene("assistant-search", searching, searching: true),
            scene("assistant-attachment", try attaching()),
            SnapshotScene(
                name: "settings-assistant", size: CGSize(width: 560, height: 1560),
                view: AnyView(AssistantSettings().environment(try settings()))),
            scene("assistant-finance-proposals", try financeConversation()),
            // The same cards with Finance's privacy mode on: no value shows.
            scene(
                "assistant-finance-proposals-private",
                try {
                    let model = try financeConversation()
                    model.hidesAmounts = { true }
                    return model
                }()),
            // A search of the history in privacy mode: the matching message shows no amount.
            scene(
                "assistant-search-private",
                try {
                    let model = try financeConversation()
                    model.hidesAmounts = { true }
                    model.searchText = L("aditivo")
                    return model
                }(), searching: true),
            SnapshotScene(
                name: "assistant-proposal-editor", size: CGSize(width: 420, height: 320),
                view: AnyView(ProposalEditor(model: pending, proposal: proposal))),
        ]
    }
}
