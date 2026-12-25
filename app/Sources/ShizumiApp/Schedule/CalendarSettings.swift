import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Settings > Calendars: which outside calendars the schedule reads, with what it reads said
/// plainly. Off by default.
struct CalendarSettings: View {
    @Bindable var model: CalendarLinkModel

    var body: some View {
        Form {
            if model.states.isEmpty {
                Section {
                    Text(L("Nenhuma integração de calendário disponível nesta execução."))
                }
            }
            ForEach(model.states) { state in
                Section {
                    Toggle(state.name, isOn: enabled(state))
                        .accessibilityIdentifier("calendar-\(state.id)")
                    LabeledContent(L("Situação"), value: status(state))
                    if state.isEnabled {
                        Button(L("Sincronizar agora")) { Task { await model.syncAll() } }
                    }
                } footer: {
                    // The form dims this text with the system colour, which measures under 4.5:1 in light mode.
                    Group {
                        Text(
                            L(
                                "Só os horários ocupados são lidos, com o nome do calendário. Títulos, notas, locais e convidados não são lidos nem guardados. Eventos marcados como livres não ocupam tempo. Nada é escrito no seu calendário sem você confirmar a prévia no Cronograma."
                            )
                        )
                    }
                    .foregroundStyle(.szSecondary)
                }
            }
            if let error = model.errorMessage {
                Section {
                    InlineNotice(error, actionTitle: L("Entendi")) { model.errorMessage = nil }
                }
            }
        }
        .szPane()
    }

    private func enabled(_ state: CalendarLinkModel.SourceState) -> Binding<Bool> {
        Binding(get: { state.isEnabled }, set: { isOn in Task { await model.setEnabled(isOn, source: state.id) } })
    }

    private func status(_ state: CalendarLinkModel.SourceState) -> String {
        guard state.isEnabled else { return L("Desligado") }
        switch state.access {
        case .denied: return L("Sem acesso em Ajustes do Sistema")
        case .notDetermined: return L("Aguardando permissão")
        case .granted:
            guard let last = state.lastSync else { return L("Ligado; ainda não sincronizado nesta sessão") }
            let count = state.eventCount == 1 ? L("1 horário ocupado") : L("{1} horários ocupados", state.eventCount)
            return L("{1}, lido {2}", count, last.formatted(date: .omitted, time: .shortened))
        }
    }
}
