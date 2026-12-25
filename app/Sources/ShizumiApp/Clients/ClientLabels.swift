import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

extension WorkActivity.Kind {
    var title: String {
        switch self {
        case .implementation: L("Implementação")
        case .fix: L("Correção")
        case .maintenance: L("Manutenção")
        case .meeting: L("Reunião")
        case .training: L("Treinamento")
        case .research: L("Pesquisa")
        case .support: L("Suporte")
        case .review: L("Revisão")
        case .delivery: L("Entrega")
        case .other: L("Outra")
        }
    }
}

extension PortalMembership.State {
    var title: String {
        switch self {
        case .draft: L("Rascunho, nada enviado")
        case .invited: L("Convidado")
        case .suspended: L("Suspenso")
        case .revoked: L("Revogado")
        }
    }
}

extension PublishableField {
    /// The fields that change something on the portal. The project's name and status always go out; its
    /// milestones go on the schedule level chosen below; deliverables count only in the progress.
    static let editable: [PublishableField] = allCases.filter {
        ![.projectStatus, .deliverables, .milestones].contains($0)
    }

    var title: String {
        switch self {
        case .projectDescription: L("Objetivo do projeto")
        case .projectStatus: L("Situação do projeto")
        case .progress: L("Progresso por entregáveis aceitos")
        case .deliverables: L("Entregáveis")
        case .tasks: L("Tarefas escolhidas")
        case .dates: L("Datas")
        case .nextSteps: L("Próximos passos")
        case .milestones: L("Marcos")
        case .activities: L("Atividades aprovadas")
        case .activityDuration: L("Duração das atividades")
        case .meetings: L("Reuniões no cronograma")
        case .dependencies: L("Dependências no cronograma")
        case .reports: L("Relatórios")
        case .forecastNotes: L("Notas de mudança de previsão")
        }
    }
}

extension ScheduleDetail {
    var title: String {
        switch self {
        case .milestones: L("Só marcos e entregas")
        case .selectedTasks: L("Marcos e tarefas escolhidas")
        case .allTasks: L("Todas as tarefas permitidas")
        }
    }
}

extension PublicationStatus {
    /// The state in words and an icon. Colour only repeats what the words say.
    var label: (title: String, systemImage: String, tint: Color) {
        switch self {
        case .private: (L("Privado"), "lock", .szSecondary)
        case .draft: (L("Rascunho"), "pencil", .szSecondary)
        case .approved: (L("Aprovado, não enviado"), "checkmark", .szSecondary)
        case .pendingSend: (L("Na fila para o portal"), "arrow.up.circle", .orange)
        case .published(let date):
            (L("Publicado em {1}", date.formatted(date: .abbreviated, time: .shortened)), "checkmark.circle", .green)
        case .error: (L("Erro no envio"), "exclamationmark.triangle", .red)
        case .withdrawalPending: (L("Retirada na fila; pode estar visível"), "arrow.uturn.backward.circle", .orange)
        case .withdrawn: (L("Retirado"), "minus.circle", .szSecondary)
        }
    }
}

struct PublicationBadge: View {
    let status: PublicationStatus?

    var body: some View {
        let label = (status ?? .private).label
        StatusBadge(label.title, systemImage: label.systemImage, tint: label.tint)
            .font(.szMeta)
            .foregroundStyle(.szSecondary)
    }
}

extension ReportSchedule.Cadence {
    var title: String {
        switch self {
        case .weekly: L("Semanal")
        case .monthly: L("Mensal")
        }
    }
}

extension ReportSchedule.Delivery {
    var title: String {
        switch self {
        case .review: L("Para revisão")
        case .automatic: L("Publicação automática restrita")
        }
    }
}
