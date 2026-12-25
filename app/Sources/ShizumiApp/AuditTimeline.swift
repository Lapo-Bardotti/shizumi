import OSLog
import Observation
import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import ShizumiStore
import SwiftUI

/// The activity timeline: every audited change, searchable and filtered by origin, read in pages
/// instead of a fixed number of lines.
@MainActor
@Observable
public final class AuditTimelineModel {
    public static let pageSize = 100

    public var query: TimelineQuery {
        didSet { if query != oldValue { refresh() } }
    }
    public private(set) var entries: [TimelineEntry] = []
    public var errorMessage: String?

    private let database: AppDatabase
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "timeline")

    init(database: AppDatabase, workspaceID: Workspace.ID) {
        self.database = database
        query = TimelineQuery(workspaceID: workspaceID)
        query.limit = Self.pageSize
    }

    /// A full page came back, so there may be older entries.
    public var mayHaveMore: Bool { entries.count >= query.limit }

    public func refresh() {
        do {
            entries = try database.timeline(query)
        } catch {
            Self.log.error("timeline failed: \(String(describing: error), privacy: .public)")
            errorMessage = L("Não foi possível ler o registro.")
        }
    }

    public func showMore() { query.limit += Self.pageSize }

    public func toggle(_ category: TimelineCategory) {
        if query.categories.remove(category) == nil { query.categories.insert(category) }
        query.limit = Self.pageSize
    }
}

struct AuditTimelineView: View {
    let model: AuditTimelineModel
    let assistant: AssistantModel
    @Environment(\.palette) private var palette
    @State private var chosen: Set<AgentProposal.ID> = []
    @State private var notice: String?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack {
                TextField(L("Buscar"), text: $model.query.text, prompt: Text(L("Buscar no registro")))
                    .textFieldStyle(SZInputStyle())
                    .accessibilityIdentifier("timeline-search")
                SZMenu(
                    model.query.categories.isEmpty
                        ? L("Todas as origens") : L("{1} origem(ns)", model.query.categories.count)
                ) {
                    Section {
                        ForEach(categories, id: \.self) { category in
                            Toggle(
                                category.title,
                                isOn: Binding(
                                    get: { model.query.categories.contains(category) },
                                    set: { _ in model.toggle(category) }
                                ))
                        }
                    }
                    if !model.query.categories.isEmpty {
                        SZChoice(L("Mostrar todas")) { model.query.categories = [] }
                    }
                }
                .accessibilityIdentifier("timeline-filter")
            }
            if !assistant.pending.isEmpty { pending }
            if let notice {
                Text(notice).font(.szMeta).foregroundStyle(.szSecondary)
            }
            if model.entries.isEmpty {
                ContentUnavailableView(
                    model.query.text.isEmpty && model.query.categories.isEmpty
                        ? L("Nada registrado ainda") : L("Nada encontrado"),
                    systemImage: "clock.arrow.circlepath",
                    description: Text(
                        L("Cada mudança feita por você, pelo assistente, por automações ou pelo GitHub aparece aqui."))
                )
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.entries) { entry in
                            TimelineRow(item: entry).padding(.vertical, Spacing.s + 2)
                            Rectangle().fill(palette.title.opacity(0.08)).frame(height: 1)
                        }
                        if model.mayHaveMore {
                            Button(L("Mostrar mais")) { model.showMore() }
                                .accessibilityIdentifier("timeline-more")
                                .padding(.vertical, Spacing.m)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Spacing.xxl)
        .padding(.bottom, Spacing.xl)
        .szSurface()
        .controlSize(.small)
        .onAppear {
            assistant.refresh()
            model.refresh()
        }
    }

    /// Financial entries are offered only while Finance is on.
    private var categories: [TimelineCategory] {
        TimelineCategory.allCases.filter { $0 != .finance || model.query.includesFinance }
    }

    /// Pending proposals with a checkbox each. Approving in a batch takes only the safe ones.
    private var pending: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(L("Propostas pendentes ({1})", assistant.pending.count)).font(.szBody.weight(.semibold))
            ForEach(assistant.pending) { proposal in
                HStack(alignment: .firstTextBaseline) {
                    let described = assistant.describe(proposal.payload)
                    Toggle(
                        ([described.title] + described.lines.prefix(1)).joined(separator: " · "),
                        isOn: Binding(
                            get: { chosen.contains(proposal.id) },
                            set: { if $0 { chosen.insert(proposal.id) } else { chosen.remove(proposal.id) } })
                    )
                    .toggleStyle(SZCheckboxStyle())
                    if !proposal.isBatchSafe {
                        Text(L("revisar sozinha")).font(.szMeta).foregroundStyle(.szSecondary)
                            .help(L("Tem aviso, conclui uma tarefa ou mexe em datas: aprove no painel do assistente."))
                    }
                }
            }
            HStack {
                Button(chosen.count == assistant.pending.count ? L("Desmarcar todas") : L("Marcar todas")) {
                    chosen = chosen.count == assistant.pending.count ? [] : Set(assistant.pending.map(\.id))
                }
                Spacer()
                Button(L("Rejeitar selecionadas")) {
                    assistant.decide(chosen, approve: false)
                    notice = L("{1} proposta(s) rejeitada(s). Nada foi alterado.", chosen.count)
                    finish()
                }
                .accessibilityIdentifier("timeline-reject")
                Button(L("Aprovar selecionadas")) {
                    let skipped = assistant.decide(chosen, approve: true)
                    notice =
                        skipped == 0
                        ? L("Propostas aplicadas.")
                        : L("{1} proposta(s) ficaram pendentes para revisar sozinhas.", skipped)
                    finish()
                }
                .accessibilityIdentifier("timeline-approve")
                .disabled(!assistant.pending.contains { chosen.contains($0.id) && $0.isBatchSafe })
            }
            .disabled(chosen.isEmpty)
        }
        .padding(Spacing.m)
        .background(palette.sidebar, in: .rect(cornerRadius: Radius.card))
    }

    private func finish() {
        chosen = []
        model.refresh()
    }
}

/// What happened, where it came from, what it was about, who did it, when, and why when there is a reason.
private struct TimelineRow: View {
    let item: TimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Label(item.entry.action.timelineTitle, systemImage: item.category.systemImage)
                    .font(.szBody)
                Spacer()
                Text(item.entry.occurredAt, format: .dateTime.day().month(.abbreviated).hour().minute())
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
            Text(details).font(.szMeta).foregroundStyle(.szSecondary)
            if let reason = item.entry.reason, !reason.isEmpty {
                Text(L("Motivo: {1}", reason)).font(.szMeta).foregroundStyle(.szSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        [item.subject, item.category.title, item.entry.actor.title, L("via {1}", item.entry.source)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

extension TimelineCategory {
    var title: String {
        switch self {
        case .manual: L("Manual")
        case .assistant: L("IA")
        case .automation: L("Automação")
        case .github: "GitHub"
        case .risk: L("Risco")
        case .integration: L("Integração")
        case .finance: L("Financeiro")
        case .worklog: L("Registro de trabalho")
        case .publication: L("Publicação")
        }
    }

    var systemImage: String {
        switch self {
        case .manual: "hand.point.up"
        case .assistant: "sparkles"
        case .automation: "gearshape.2"
        case .github: "chevron.left.forwardslash.chevron.right"
        case .risk: "exclamationmark.triangle"
        case .integration: "point.3.connected.trianglepath.dotted"
        case .finance: "banknote"
        case .worklog: "text.badge.checkmark"
        case .publication: "paperplane"
        }
    }
}

extension String {
    /// A logged action such as "task.update" as a short sentence. Unknown ones keep their code, never a guess.
    var timelineTitle: String {
        if hasPrefix("proposal.") { return AssistantSettings.describe(self) }
        let parts = split(separator: ".").map(String.init)
        // Feminine subjects take the feminine participle ("Tarefa alterada", "Projeto alterado").
        let subjects: [String: (name: String, feminine: Bool)] = [
            "task": (L("Tarefa"), true), "project": (L("Projeto"), false), "risk": (L("Risco"), false),
            "deliverable": (L("Entregável"), false), "milestone": (L("Marco"), false), "note": (L("Nota"), true),
            "file": (L("Arquivo"), false), "workflow": (L("Fluxo"), false),
            "inbox": (L("Item da caixa de entrada"), false),
            "github": ("GitHub", false), "finance": (L("Lançamento financeiro"), false),
            "activity": (L("Atividade"), true), "report": (L("Relatório"), false), "client": (L("Cliente"), false),
            "membership": (L("Acesso ao portal"), false), "portal": (L("Portal"), false),
            "calendar": (L("Calendário"), false), "radar": (L("Radar"), false), "module": (L("Módulo"), false),
            "memory": (L("Memória"), true), "plan": (L("Plano"), false), "review": (L("Revisão semanal"), true),
        ]
        let verbs = [
            "create": L("criado"), "update": L("alterado"), "delete": L("excluído"), "move": L("movido"),
            "save": L("salvo"),
            "remove": L("removido"), "restore": L("restaurado"), "capture": L("capturado"),
            "convert": L("convertido em tarefa"),
            "discard": L("descartado"), "publish": L("publicado"), "withdraw": L("retirado"), "draft": L("em rascunho"),
            "link": L("vinculado"), "unlink": L("desvinculado"), "connect": L("conectado"),
            "disconnect": L("desconectado"),
            "invite": L("convidado"), "revoke": L("revogado"), "sync": L("sincronizado"), "log": L("registrado"),
            "version": L("versionado"), "replan": L("replanejado"), "checklist": L("com checklist editado"),
            "criteria": L("com critérios editados"), "decision": L("com decisão registrada"), "active": L("ativado"),
            "disabled": L("desativado"),
        ]
        guard let first = parts.first, let subject = subjects[first] else { return self }
        guard var verb = parts.dropFirst().reversed().lazy.compactMap({ verbs[$0] }).first else {
            return "\(subject.name): \(parts.dropFirst().joined(separator: " "))"
        }
        if subject.feminine, let participle = verb.split(separator: " ").first, participle.hasSuffix("o") {
            verb = String(participle.dropLast()) + "a" + verb.dropFirst(participle.count)
        }
        return "\(subject.name) \(verb)"
    }
}
