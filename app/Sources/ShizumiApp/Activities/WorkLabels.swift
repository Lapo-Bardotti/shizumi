import ShizumiCore
import ShizumiLocalization
import SwiftUI

// Words, icons and colours for the work domain. The domain itself carries no presentation.

extension SummaryBucket {
    var title: String {
        switch self {
        case .pending: L("Pendentes")
        case .inProgress: L("Em andamento")
        case .inReview: L("Em revisão")
        case .done: L("Concluídas")
        case .canceled: L("Canceladas")
        }
    }

    var systemImage: String {
        switch self {
        case .pending: "circle.dashed"
        case .inProgress: "circle.lefthalf.filled"
        case .inReview: "eye.circle"
        case .done: "checkmark.circle.fill"
        case .canceled: "xmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .pending, .canceled: .szSecondary
        case .inProgress: .blue
        case .inReview: .purple
        case .done: .green
        }
    }
}

extension SemanticStatus {
    var title: String {
        switch self {
        case .notStarted: L("Não iniciado")
        case .active: L("Em andamento")
        case .finished: L("Concluído")
        case .canceled: L("Cancelado")
        }
    }
}

extension ColumnTint {
    var title: String {
        switch self {
        case .gray: L("Cinza")
        case .blue: L("Azul")
        case .teal: L("Verde-azulado")
        case .green: L("Verde")
        case .yellow: L("Amarelo")
        case .orange: L("Laranja")
        case .red: L("Vermelho")
        case .purple: L("Roxo")
        }
    }

    var color: Color {
        switch self {
        case .gray: .gray
        case .blue: .blue
        case .teal: .teal
        case .green: .green
        case .yellow: .yellow
        case .orange: .orange
        case .red: .red
        case .purple: .purple
        }
    }
}

extension TaskItem.Priority {
    var title: String { "P\(rawValue)" }

    /// P1 and P2 stand out; P3 and P4 stay quiet so the list is not a wall of colour.
    var color: Color {
        switch self {
        case .p1: .red
        case .p2: .orange
        case .p3, .p4: .szSecondary
        }
    }
}

extension TaskItem.Kind {
    var title: String {
        switch self {
        case .feature: L("Funcionalidade")
        case .bug: L("Correção")
        case .research: L("Pesquisa")
        case .study: L("Estudo")
        case .review: L("Revisão")
        case .maintenance: L("Manutenção")
        case .administrative: L("Administrativo")
        case .other: L("Outro")
        }
    }
}

extension TaskItem.EvidenceState {
    var title: String {
        switch self {
        case .none: L("Sem evidência")
        case .partial: L("Parcial")
        case .verifiable: L("Verificável")
        case .accepted: L("Aceita")
        case .rejected: L("Rejeitada")
        }
    }
}

extension TaskFilter.DueWindow {
    var title: String {
        switch self {
        case .today: L("Hoje")
        case .thisWeek: L("Esta semana")
        case .overdue: L("Atrasadas")
        case .noDate: L("Sem data")
        }
    }
}

extension TaskSort.Field {
    var title: String {
        switch self {
        case .manual: L("Ordem do quadro")
        case .number: L("Número")
        case .title: L("Título")
        case .project: L("Projeto")
        case .status: L("Status")
        case .priority: L("Prioridade")
        case .dueDate: L("Prazo")
        }
    }
}

extension ActivitiesMode {
    var title: String { self == .list ? L("Lista") : L("Kanban") }
}

extension TransitionWarning {
    var message: String {
        switch self {
        case .wipLimitReached(let limit, let current):
            L("A coluna já tem {1} de {2} tarefas do limite de trabalho em andamento.", current, limit)
        case .acceptanceCriteriaIncomplete(let unmet):
            unmet == 1 ? L("Falta 1 critério de aceite.") : L("Faltam {1} critérios de aceite.", unmet)
        case .openPredecessors(let count):
            count == 1 ? L("Depende de 1 tarefa ainda aberta.") : L("Depende de {1} tarefas ainda abertas.", count)
        case .blocked(let reason):
            L("Está bloqueada: {1}", reason)
        case .entryRule(let rule, let column):
            L("Para entrar em {1}: {2}.", column, rule.title.lowercased())
        case .exitRule(let rule, let column):
            L("Para sair de {1}: {2}.", column, rule.title.lowercased())
        }
    }
}

extension ColumnRequirement {
    var title: String {
        switch self {
        case .estimate: L("Ter estimativa")
        case .unblocked: L("Estar desbloqueada")
        case .checklistDone: L("Checklist completo")
        case .criteriaMet: L("Critérios de aceite atendidos")
        case .evidence: L("Evidência verificável ou aceita")
        }
    }
}

extension BoardLane {
    var title: String {
        switch kind {
        case .column(let column): column.name
        case .group(let bucket): bucket.title
        }
    }

    var bucket: SummaryBucket {
        switch kind {
        case .column(let column): column.bucket
        case .group(let bucket): bucket
        }
    }
}

/// Turns a failure into a sentence that says what happened and what to do.
func describe(_ error: any Error) -> String {
    switch error {
    case WorkError.emptyTitle: L("Dê um título antes de salvar.")
    case WorkError.versionConflict:
        L("Este item mudou depois da ação. Nada foi sobrescrito; confira e repita se ainda fizer sentido.")
    case WorkError.taskNotFound: L("A tarefa não existe mais.")
    case WorkError.projectNotFound: L("O projeto não existe mais.")
    case WorkError.columnNotFound: L("A coluna não existe mais. Abra o fluxo do projeto para conferir.")
    case WorkError.columnNotInWorkflow: L("Essa coluna pertence ao fluxo de outro projeto.")
    case WorkflowError.emptyName: L("Toda coluna precisa de um nome.")
    case WorkflowError.missingStatus(let status):
        L("O fluxo precisa de ao menos uma coluna do tipo \"{1}\".", status.title)
    case WorkflowError.cannotDeleteLastColumn: L("O fluxo precisa de ao menos uma coluna.")
    case WorkflowError.invalidMigrationTarget: L("Escolha para qual coluna vão as tarefas da coluna removida.")
    case DependencyError.selfDependency: L("Uma tarefa não pode depender dela mesma.")
    case DependencyError.cycle: L("Essa dependência fecharia um ciclo entre as tarefas.")
    case DependencyError.duplicate: L("Essa dependência já existe.")
    case ScheduleError.emptyTitle: L("Dê um título antes de salvar.")
    case ScheduleError.invalidInterval: L("O fim precisa vir depois do início.")
    case ScheduleError.blockNotFound: L("Esse bloco não existe mais.")
    case ScheduleError.milestoneNotFound: L("Esse marco não existe mais.")
    case ScheduleError.invalidMinutes: L("Informe quantos minutos foram trabalhados.")
    case InboxError.emptyCapture: L("Escreva algo antes de guardar.")
    case InboxError.itemNotFound: L("Esse item não está mais na caixa de entrada.")
    default: error.localizedDescription
    }
}

extension TaskRecurrence {
    /// The periods offered in the inspector.
    static let choices: [TaskRecurrence] = [
        .days(1), .weeks(1), .weeks(2), .months(1), .months(3), .months(12),
    ].map(TaskRecurrence.init(cadence:))

    var title: String {
        switch cadence {
        case .days(1): L("Todo dia")
        case .weeks(1): L("Toda semana")
        case .months(1): L("Todo mês")
        case .months(3): L("A cada 3 meses")
        case .months(12): L("Todo ano")
        case .days(let n): L("A cada {1} dias", n)
        case .weeks(let n): L("A cada {1} semanas", n)
        case .months(let n): L("A cada {1} meses", n)
        }
    }
}

extension TaskFieldChange {
    /// One readable line, such as "Prioridade: P3 para P1". IDs are turned into names with `name`;
    /// a value that no longer resolves (a deleted project) is said to be gone, not shown as an ID.
    func text(naming name: (String, String) -> String?) -> String {
        if let part = Self.parts[field] { return part }
        let label = Self.labels[field] ?? field
        // Long text is logged as changed, not copied.
        if old == "…" || new == "…" { return L("{1} alterado", label) }
        func show(_ value: String?) -> String {
            guard let value, !value.isEmpty else { return L("vazio") }
            switch field {
            case "projectId", "deliverableId": return name(field, value) ?? L("item removido")
            case "kind": return TaskItem.Kind(rawValue: value)?.title ?? value
            case "evidenceState": return TaskItem.EvidenceState(rawValue: value)?.title ?? value
            case "plannedDate", "plannedEndDate", "dueDate":
                return Day(iso: value).map { $0.date(in: .current).formatted(date: .abbreviated, time: .omitted) }
                    ?? value
            case "isPlanFixed": return value == "true" ? "sim" : L("não")
            case "estimateMinutes", "estimateLowMinutes", "estimateHighMinutes": return L("{1} min", value)
            case "tags", "assignees": return value.replacingOccurrences(of: ",", with: ", ")
            default: return value
            }
        }
        return L("{1}: {2} para {3}", label, show(old), show(new))
    }

    private static let parts: [String: String] = [
        "task.checklist": L("Checklist editado"), "task.criteria": L("Critérios de aceite editados"),
        "task.criteria.change": L("Critérios de aceite alterados"),
        "task.dependency.add": L("Dependência adicionada"), "task.dependency.remove": L("Dependência removida"),
        "task.decision": L("Decisão registrada"), "task.attachment.add": L("Arquivo anexado"),
        "task.attachment.remove": L("Anexo removido"), "task.time.log": L("Tempo registrado"),
        "task.time.delete": L("Registro de tempo removido"),
    ]

    private static let labels: [String: String] = [
        "title": L("Título"), "details": L("Descrição"), "projectId": L("Projeto"), "deliverableId": L("Entregável"),
        "priority": L("Prioridade"), "kind": L("Tipo"), "tags": L("Tags"), "assignees": L("Responsáveis"),
        "estimateMinutes": L("Estimativa"), "estimateLowMinutes": L("Mínimo"), "estimateHighMinutes": L("Máximo"),
        "plannedDate": L("Início planejado"), "plannedEndDate": L("Fim planejado"), "isPlanFixed": L("Datas fixas"),
        "dueDate": L("Prazo combinado"), "evidenceState": L("Evidência"), "blockedReason": L("Bloqueio"),
        "recurrence": L("Repetição"),
    ]
}

extension ActionLogEntry.Actor {
    var title: String {
        switch self {
        case .user: L("Você")
        case .agent: L("Assistente")
        case .automation: L("Automação")
        case .system: L("Sistema")
        }
    }
}
