import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// End dates under the history of finished work, the critical path and the drift from the baseline.
/// Read-only: nothing here changes the plan.
struct ForecastSheet: View {
    let model: ScheduleModel

    var body: some View {
        if let preview = model.forecast {
            let forecast = preview.forecast
            SheetFrame(title: L("Previsão do plano em vista")) {
                Section {
                    ForEach(forecast.scenarios, id: \.name) { scenario in
                        LabeledContent(Self.title(scenario.name)) {
                            Text(scenario.end.map { ScheduleText.day(model.date(of: $0)) } ?? L("Sem data"))
                                .fontWeight(.medium)
                        }
                    }
                    // A row, not a footer: a footer this long pushed the following sections out of their groups.
                    Text(Self.footer(forecast)).font(.szMeta).foregroundStyle(.szSecondary)
                } header: {
                    Text(L("Término de todo o trabalho em vista"))
                }

                Section {
                    if deadlines(preview).isEmpty {
                        Text(L("Nenhuma tarefa em vista tem prazo e data prevista.")).foregroundStyle(.szSecondary)
                    } else {
                        // Ids carry the section: the same task in two sections of one form misplaced rows.
                        ForEach(deadlines(preview).map { ("deadline-\($0.id)", $0) }, id: \.0) { _, task in
                            deadline(task, forecast: forecast)
                        }
                    }
                } header: {
                    Text(L("Tarefas com prazo"))
                } footer: {
                    Group { Text(L("Término no cenário mais longo: estimativas máximas, ou P85 com histórico.")) }
                        .foregroundStyle(.szSecondary)
                }

                Section {
                    if preview.criticalPath.isEmpty {
                        Text(L("Nenhuma dependência leva ao último término do plano."))
                            .foregroundStyle(.szSecondary)
                    } else {
                        ForEach(Array(preview.criticalPath.enumerated()), id: \.element.description) { index, id in
                            Text(
                                verbatim: "\(index + 1). "
                                    + (preview.tasks[id].map { "#\($0.number) \($0.title)" } ?? "")
                            )
                            .lineLimit(2)
                        }
                    }
                } header: {
                    Text(L("Caminho crítico"))
                } footer: {
                    Group {
                        Text(
                            L(
                                "Premissas: as datas do cenário central se mantêm e uma pessoa executa o plano. Atrasar uma tarefa desta cadeia atrasa o fim."
                            )
                        )
                    }
                    .foregroundStyle(.szSecondary)
                }

                Section {
                    let drifts = drift()
                    if model.snapshot.baseline == nil {
                        Text(L("Nenhuma baseline guardada. Use Planejar > Guardar o plano atual como baseline."))
                            .foregroundStyle(.szSecondary)
                    } else if drifts.isEmpty {
                        Text(L("Nenhuma tarefa em vista mudou de término desde a baseline."))
                            .foregroundStyle(.szSecondary)
                    }
                    ForEach(drifts, id: \.task.number.description) { item in
                        LabeledContent {
                            Text(Self.days(item.days)).fontWeight(.medium)
                        } label: {
                            Text(verbatim: "#\(item.task.number) \(item.task.title)").lineLimit(2)
                        }
                    }
                } header: {
                    Text(L("Comparado à baseline"))
                } footer: {
                    Group { Text(L("Diferença entre o término planejado hoje e o término guardado na baseline.")) }
                        .foregroundStyle(.szSecondary)
                }

                Section {
                    calibration(forecast.calibration)
                } header: {
                    Text(L("Estimativas comparadas ao realizado"))
                } footer: {
                    Group {
                        Text(L("Usa a primeira estimativa de cada tarefa concluída e o tempo registrado nela."))
                    }
                    .foregroundStyle(.szSecondary)
                }
            } actions: {
                Spacer()
                Button(L("Fechar")) { model.forecast = nil }
                    .keyboardShortcut(.defaultAction)
            }
            .frame(minHeight: 480)
        }
    }

    private func deadlines(_ preview: ForecastPreview) -> [TaskItem] {
        preview.tasks.values.filter { $0.dueDate != nil && preview.forecast.scenarios.last?.ends[$0.id] != nil }
            .sorted { $0.number < $1.number }
    }

    private func deadline(_ task: TaskItem, forecast: PlanForecast) -> some View {
        let end = forecast.scenarios.last?.ends[task.id]
        let late = end.flatMap { end in task.dueDate.map { end > $0 } } ?? false
        let due = task.dueDate.map { ScheduleText.day(model.date(of: $0)) } ?? ""
        // One line per row: two-line values made the grouped form misplace the rows that followed.
        return LabeledContent {
            Text(
                L(
                    "{1} · prazo {2}{3}", end.map { ScheduleText.day(model.date(of: $0)) } ?? "", due,
                    late ? L(", passa do prazo") : "")
            )
            .foregroundStyle(late ? AnyShapeStyle(.red) : AnyShapeStyle(Color.szSecondary))
        } label: {
            Text(verbatim: "#\(task.number) \(task.title)").lineLimit(1)
        }
    }

    @ViewBuilder
    private func calibration(_ calibration: Calibration) -> some View {
        if calibration.sample == 0 {
            Text(L("Ainda não há tarefa concluída com estimativa e tempo registrado."))
                .foregroundStyle(.szSecondary)
        } else {
            LabeledContent(L("Tarefas comparadas"), value: "\(calibration.sample)")
            if let ratio = calibration.medianRatio {
                LabeledContent(L("Real ÷ estimado, mediana")) {
                    Text(ratio.formatted(.number.precision(.fractionLength(1))) + L("×"))
                }
            }
            if calibration.withRange > 0 {
                LabeledContent(
                    L("Dentro da faixa informada"),
                    value: L("{1} de {2}", calibration.insideRange, calibration.withRange))
            }
        }
    }

    /// Tasks in view whose planned end moved since the baseline, the largest moves first.
    func drift() -> [(task: TaskItem, days: Int)] {
        model.groups.flatMap(\.rows).compactMap { row -> (task: TaskItem, days: Int)? in
            guard row.status == .notStarted || row.status == .active, let now = row.planned, let then = row.baseline
            else { return nil }
            let days =
                model.calendar.dateComponents([.day], from: model.date(of: then.end), to: model.date(of: now.end)).day
                ?? 0
            return days == 0 ? nil : (row.task, days)
        }
        .sorted { abs($0.days) > abs($1.days) }
    }

    static func title(_ name: PlanForecast.Scenario.Name) -> String {
        switch name {
        case .p50: L("P50, metade das simulações")
        case .p85: L("P85, 85% das simulações")
        case .optimistic: L("Com as estimativas mínimas")
        case .likely: L("Com as estimativas prováveis")
        case .pessimistic: L("Com as estimativas máximas")
        }
    }

    static func footer(_ forecast: PlanForecast) -> String {
        var lines = [method(forecast)]
        if case .heuristic = forecast.method,
            forecast.scenario(.optimistic)?.end == forecast.scenario(.pessimistic)?.end
        {
            lines.append(L("Nenhuma tarefa em vista tem faixa mínima e máxima, por isso as datas coincidem."))
        }
        let count = forecast.unestimated.count
        if count > 0 {
            lines.append(
                L(
                    "{1} {2} fora da previsão.", count,
                    count == 1 ? L("tarefa sem estimativa ficou") : L("tarefas sem estimativa ficaram"))
            )
        }
        return lines.joined(separator: "\n")
    }

    static func method(_ forecast: PlanForecast) -> String {
        switch forecast.method {
        case .empirical(let sample, let runs):
            L(
                "Simulado {1} vezes com a razão entre tempo real e estimado de {2} tarefas concluídas. É uma probabilidade sob estas premissas, não uma garantia.",
                runs, sample)
        case .heuristic(let sample):
            L(
                "Há {1} de {2} tarefas concluídas com estimativa e tempo registrado. Sem histórico suficiente, a previsão usa a faixa que você informou, sem percentis.",
                sample, ForecastEngine.threshold)
        }
    }

    static func days(_ days: Int) -> String {
        let count = abs(days)
        return L("{1}{2} {3}", days > 0 ? "+" : "−", count, count == 1 ? L("dia") : L("dias"))
    }
}
