import Foundation
import ShizumiCore
import ShizumiLocalization
import SwiftUI
import UniformTypeIdentifiers

extension ScheduleMode {
    var title: String { self == .timeline ? L("Timeline") : L("Calendário") }
}

extension ScheduleScale {
    func title(in mode: ScheduleMode) -> String {
        switch (mode, self) {
        case (.calendar, .day): L("Dia")
        case (.calendar, .week): L("Semana")
        case (.calendar, .month): L("Mês")
        case (.timeline, .day): L("2 semanas")
        case (.timeline, .week): L("8 semanas")
        case (.timeline, .month): L("6 meses")
        }
    }
}

extension TimeBlock.Kind {
    var title: String {
        switch self {
        case .execution: L("Bloco de execução")
        case .commitment: L("Compromisso")
        case .external: L("Evento externo")
        }
    }

    var systemImage: String {
        switch self {
        case .execution: "hammer"
        case .commitment: "person.crop.circle"
        case .external: "arrow.down.left.circle"
        }
    }
}

extension CalendarEntry {
    /// The kind in words, so it never depends on colour or shape alone.
    var kindTitle: String {
        switch kind {
        case .block(let block): block.kind.title
        case .deadline: L("Prazo")
        case .milestone(let milestone): milestone.isFixed ? L("Marco com data fixa") : L("Marco")
        case .planned: L("Dia planejado")
        }
    }

    var systemImage: String {
        switch kind {
        case .block(let block): block.kind.systemImage
        case .deadline: "flag"
        case .milestone: "diamond"
        case .planned: "calendar"
        }
    }
}

@MainActor
enum ScheduleText {
    /// "45 min", "2 h", "2 h 30 min". Never rounds effort to look tidier.
    static func duration(_ minutes: Int) -> String {
        let (hours, rest) = (abs(minutes) / 60, abs(minutes) % 60)
        if hours == 0 { return L("{1} min", rest) }
        return rest == 0 ? "\(hours) h" : L("{1} h {2} min", hours, rest)
    }

    /// Hours with at most one decimal, for the places too narrow for `duration`.
    static func hours(_ minutes: Int) -> String {
        (Double(minutes) / 60).formatted(.number.precision(.fractionLength(0...1)))
    }

    /// Day and short month without the abbreviation's full stop, so it can end a sentence.
    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated)).replacingOccurrences(of: ".", with: "")
    }

    static func span(_ span: PlannedSpan?, in model: ScheduleModel) -> String {
        guard let span else { return L("sem data") }
        let start = day(model.date(of: span.start))
        return span.start == span.end ? start : L("{1} a {2}", start, day(model.date(of: span.end)))
    }

    static func period(_ model: ScheduleModel) -> String {
        let period = model.period
        let start = model.date(of: period.start)
        switch (model.layout.mode, model.scale) {
        case (.calendar, .day):
            return start.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        case (.calendar, .month):
            return model.date(of: model.anchor).formatted(.dateTime.month(.wide).year())
        default:
            return
                L(
                    "{1} a {2} de {3}", day(start), day(model.date(of: period.end)),
                    model.date(of: period.end).formatted(.dateTime.year()))
        }
    }

    /// What a change of planned days would cause, one sentence per consequence.
    static func sentences(_ impact: EditImpact, for task: TaskItem, in model: ScheduleModel) -> [String] {
        var result: [String] = []
        if impact.movesFixedPlan { result.append(L("As datas desta tarefa estão marcadas como fixas.")) }
        if let due = impact.missedDeadline {
            result.append(L("Termina depois do prazo combinado ({1}). O prazo não muda.", day(model.date(of: due))))
        }
        func names(_ ids: [TaskItem.ID]) -> String {
            ids.compactMap { model.task($0) }.map { "#\($0.number) \($0.title)" }.joined(separator: ", ")
        }
        if !impact.unfinishedPredecessors.isEmpty {
            result.append(L("Começa antes de terminar o que ela espera: {1}.", names(impact.unfinishedPredecessors)))
        }
        if !impact.overtakenSuccessors.isEmpty {
            result.append(L("Termina depois do início de quem depende dela: {1}.", names(impact.overtakenSuccessors)))
        }
        if !impact.newlyOverloadedDays.isEmpty {
            let days = impact.newlyOverloadedDays.map { day(model.date(of: $0)) }.joined(separator: ", ")
            result.append(L("Passa da capacidade em: {1}.", days))
        }
        return result
    }

    static func sentence(_ issue: PlanIssue, in preview: ReplanPreview, model: ScheduleModel) -> String {
        func name(_ id: TaskItem.ID) -> String { preview.tasks[id].map { "#\($0.number) \($0.title)" } ?? L("tarefa") }
        switch issue {
        case .missesDeadline(let id, let due, let end):
            return L(
                "{1} termina em {2}, depois do prazo de {3}.", name(id), day(model.date(of: end)),
                day(model.date(of: due)))
        case .noEstimate(let id):
            return L("{1} não tem estimativa. As datas dela não foram calculadas.", name(id))
        case .beyondHorizon(let id):
            return L("{1} não cabe na capacidade do próximo ano.", name(id))
        case .fixedOverload(let day, let over):
            return
                L(
                    "Em {1} as tarefas com data fixa passam da capacidade em {2}.", self.day(model.date(of: day)),
                    duration(over))
        case .fixedBeforePredecessor(let id, let other):
            return L("{1} tem data fixa antes do fim de {2}, de que ela depende.", name(id), name(other))
        }
    }

    static func load(_ load: DayLoad) -> String {
        var text = L("{1} planejadas de {2} livres", duration(load.plannedMinutes), duration(max(load.netMinutes, 0)))
        if load.isOverloaded { text += L(", {1} acima", duration(-load.slackMinutes)) }
        if load.unknownEffortTasks > 0 {
            text +=
                load.unknownEffortTasks == 1
                ? L(", mais 1 tarefa sem estimativa") : L(", mais {1} tarefas sem estimativa", load.unknownEffortTasks)
        }
        return text
    }
}

/// The schedule as a file other calendars can import.
struct CalendarFile: FileDocument {
    static let readableContentTypes: [UTType] = [.calendarEvent]
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
