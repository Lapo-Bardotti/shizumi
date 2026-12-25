import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// The optional weekly review: what was delivered, what changed, bottlenecks, estimates against logged
/// time, one improvement and how the last one went. Suggestions are proposals; nothing changes by itself.
struct ReviewSheet: View {
    let model: ScheduleModel
    let preview: ReviewPreview
    @State private var current: WeeklyReview
    @State private var previous: WeeklyReview?

    init(model: ScheduleModel, preview: ReviewPreview) {
        self.model = model
        self.preview = preview
        _current = State(initialValue: preview.current)
        _previous = State(initialValue: preview.previous)
    }

    var body: some View {
        let summary = preview.summary
        SheetFrame(title: L("Revisão da semana de {1}", ScheduleText.span(summary.week, in: model))) {
            Section {
                if summary.delivered.isEmpty {
                    Text(L("Nenhuma tarefa concluída nesta semana.")).foregroundStyle(.szSecondary)
                }
                // Ids carry the section: one task in two sections of a form misplaces rows.
                ForEach(summary.delivered.map { ("delivered-\($0.id)", $0) }, id: \.0) { _, task in
                    Text(verbatim: "#\(task.number) \(task.title)").lineLimit(2)
                }
            } header: {
                Text(L("O que entreguei"))
            }

            Section {
                LabeledContent(L("Tarefas criadas"), value: "\(summary.created)")
                LabeledContent(L("Tarefas reabertas"), value: "\(summary.reopened.count)")
                if summary.planChanges.isEmpty {
                    LabeledContent(L("Versões do plano"), value: L("nenhuma"))
                }
                ForEach(summary.planChanges) { version in
                    LabeledContent(L("Versão {1} do plano", version.number)) { Text(version.reason).lineLimit(2) }
                }
            } header: {
                Text(L("O que mudou"))
            }

            Section {
                if summary.blocked.isEmpty {
                    Text(L("Nenhuma tarefa aberta está bloqueada.")).foregroundStyle(.szSecondary)
                }
                ForEach(summary.blocked.map { ("blocked-\($0.id)", $0) }, id: \.0) { _, task in
                    LabeledContent {
                        Text(task.blockedReason ?? "").lineLimit(2)
                    } label: {
                        Text(verbatim: "#\(task.number) \(task.title)").lineLimit(2)
                    }
                }
            } header: {
                Text(L("Bloqueios"))
            }

            Section {
                if summary.estimates.isEmpty {
                    Text(L("Nenhuma entrega da semana tem estimativa e tempo registrado.")).foregroundStyle(
                        .szSecondary)
                }
                ForEach(summary.estimates, id: \.task.number.description) { check in
                    LabeledContent {
                        Text(
                            L(
                                "{1} de {2} estimados", ScheduleText.duration(check.actualMinutes),
                                ScheduleText.duration(check.estimateMinutes))
                        )
                    } label: {
                        Text(verbatim: "#\(check.task.number) \(check.task.title)").lineLimit(2)
                    }
                }
            } header: {
                Text(L("Previsto e realizado"))
            } footer: {
                Group { Text(L("Compara a primeira estimativa com o tempo registrado na tarefa.")) }
                    .foregroundStyle(.szSecondary)
            }

            if !summary.deliveryTimes.isEmpty {
                Section {
                    ForEach(summary.deliveryTimes, id: \.task.number.description) { time in
                        LabeledContent {
                            Text(Self.describe(time)).multilineTextAlignment(.trailing)
                        } label: {
                            Text(verbatim: "#\(time.task.number) \(time.task.title)").lineLimit(2)
                        }
                    }
                } header: {
                    Text(L("Tempo de calendário e esforço"))
                } footer: {
                    Group {
                        Text(
                            L(
                                "Lead time conta da criação à conclusão; ciclo, do início à conclusão. Esforço é só o tempo registrado."
                            )
                        )
                    }
                    .foregroundStyle(.szSecondary)
                }
            }

            if !summary.suggestions.isEmpty {
                Section {
                    ForEach(summary.suggestions.indices.map { ("suggestion-\($0)", summary.suggestions[$0]) }, id: \.0)
                    {
                        _, suggestion in
                        let text = Self.text(suggestion, model: model)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(text.proposal)
                            Text(text.reason).font(.szMeta).foregroundStyle(.szSecondary)
                            Text(text.impact).font(.szMeta).foregroundStyle(.szSecondary)
                            Text(text.reference).font(.szMeta).foregroundStyle(.szSecondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text(L("Sugestões"))
                } footer: {
                    Group { Text(L("São propostas. Nada muda até você decidir.")) }
                        .foregroundStyle(.szSecondary)
                }
            }

            if let last = previous, !last.improvement.isEmpty {
                Section {
                    Text(last.improvement)
                    Picker(L("Como foi"), selection: evaluation) {
                        Text(L("Não avaliada")).tag(WeeklyReview.Evaluation?.none)
                        ForEach(WeeklyReview.Evaluation.allCases, id: \.self) { value in
                            Text(Self.title(value)).tag(Optional(value))
                        }
                    }
                    TextField(L("Observação"), text: note, prompt: Text(L("Opcional")))
                } header: {
                    Text(L("Melhoria da revisão anterior"))
                }
            }

            Section {
                TextField(
                    L("Melhoria"), text: $current.improvement,
                    prompt: Text(L("Ex.: limitar a dois itens em andamento")), axis: .vertical)
            } header: {
                Text(L("Uma melhoria para a próxima semana"))
            } footer: {
                Group { Text(L("Na próxima revisão você conta como foi.")) }
                    .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { model.review = nil }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Salvar revisão")) { model.saveReview(current, evaluating: previous) }
                .keyboardShortcut(.defaultAction)
        }
        .frame(minHeight: 560)
    }

    private var evaluation: Binding<WeeklyReview.Evaluation?> {
        Binding(get: { previous?.evaluation }, set: { previous?.evaluation = $0 })
    }

    private var note: Binding<String> {
        Binding(get: { previous?.evaluationNote ?? "" }, set: { previous?.evaluationNote = $0 })
    }

    static func title(_ evaluation: WeeklyReview.Evaluation) -> String {
        switch evaluation {
        case .helped: L("Ajudou")
        case .partly: L("Ajudou em parte")
        case .didNotHelp: L("Não ajudou")
        case .notTried: L("Não tentei")
        }
    }

    /// Lead time, cycle and effort side by side, each said only when known.
    static func describe(_ time: ReviewSummary.DeliveryTime) -> String {
        func days(_ value: Double) -> String {
            value < 1 ? L("menos de 1 dia") : value < 1.5 ? L("1 dia") : L("{1} dias", Int(value.rounded()))
        }
        var parts = ["lead time \(days(time.leadDays))"]
        if let cycle = time.cycleDays { parts.append(L("ciclo {1}", days(cycle))) }
        parts.append(
            time.effortMinutes.map { L("esforço {1}", ScheduleText.duration($0)) } ?? L("esforço não registrado"))
        return parts.joined(separator: " · ")
    }

    /// Every suggestion says why, what it is expected to change and where the practice comes from.
    static func text(_ suggestion: ReviewSuggestion, model: ScheduleModel) -> (
        proposal: String, reason: String, impact: String, reference: String
    ) {
        switch suggestion.kind {
        case .wipLimit(let column, let count, let limit):
            (
                L("Terminar itens em {1} antes de começar outros.", column),
                L("{1} tem {2} itens para um limite de {3}.", column, count, limit),
                L("Menos trabalho em andamento tende a encurtar o ciclo."),
                L("Referência: Kanban Guide, controle de WIP.")
            )
        case .agingItem(let task, let days, let expected, let sample):
            (
                L("Rever o que segura #{1} {2}.", task.number, task.title),
                L(
                    "Em andamento há {1} dias; 85% de {2} tarefas concluídas terminaram em até {3} {4}.", days, sample,
                    expected, expected == 1 ? L("dia") : L("dias")),
                L("Resolver o que o segura libera a capacidade que ele ocupa."),
                L("Referência: idade do item.")
            )
        case .split(let task, let estimate, let weekly):
            (
                L("Dividir #{1} {2} em partes menores.", task.number, task.title),
                L(
                    "A estimativa de {1} passa da capacidade semanal de {2}.", ScheduleText.duration(estimate),
                    ScheduleText.duration(weekly)),
                L("Partes que cabem numa semana mostram avanço antes do fim."),
                L("Referência: capacidade e prazo.")
            )
        case .estimateBias(let ratio, let sample):
            (
                ratio > 1
                    ? L("Estimar com faixa mínima e máxima, ou rever as estimativas para cima.")
                    : L("Rever as estimativas para baixo."),
                L(
                    "Em {1} tarefas concluídas, o tempo real foi {2}× o estimado, na mediana.", sample,
                    ratio.formatted(.number.precision(.fractionLength(1)))),
                L("Estimativas mais próximas do real deixam prazos e previsões mais confiáveis."),
                L("Referência: Buehler et al., 1994, comparar estimativas com a experiência passada.")
            )
        }
    }
}
