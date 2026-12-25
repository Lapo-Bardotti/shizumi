import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// What opened "Registrar atividade": the toolbar (no project) or a project.
struct LogActivityTarget: Identifiable {
    let id = UUID()
    var project: Project.ID?
    /// Opened from a client's page: the activity starts on that client.
    var client: ClientOrganization.ID?
}

/// "Registrar atividade" from anywhere: text, project or client, date (now by default),
/// kind, state, optional minutes, author and internal evidence. A finished calendar commitment can fill it
/// as a planned draft; saying it happened is the person's act.
struct LogActivitySheet: View {
    let model: ClientsModel
    @Environment(\.dismiss) private var dismiss
    @State private var activity: WorkActivity
    @State private var minutes = ""
    @State private var drafts: [WorkActivity] = []
    /// Opened from one event: the list of other commitments to draft from is not offered.
    private let isFromEvent: Bool

    /// Opened from a target: a project, a client or nothing (the toolbar).
    init(model: ClientsModel, target: LogActivityTarget) {
        var activity = model.newActivity(project: target.project)
        if target.project == nil, let client = target.client { activity.clientId = client }
        self.model = model
        _activity = State(initialValue: activity)
        isFromEvent = false
    }

    /// - Parameter draft: an activity already filled from a calendar event, opened from that event.
    init(model: ClientsModel, project: Project.ID?, draft: WorkActivity? = nil) {
        self.model = model
        _activity = State(initialValue: draft ?? model.newActivity(project: project))
        isFromEvent = draft != nil
        _minutes = State(initialValue: draft?.durationMinutes.map(String.init) ?? "")
    }

    private var hasClient: Bool { model.client(of: activity) != nil }

    var body: some View {
        SheetFrame(title: L("Registrar atividade"), error: model.errorMessage) {
            if !drafts.isEmpty {
                SZSelect(L("Do calendário"), selection: calendarChoice, value: calendarName) {
                    Text(L("Nenhum compromisso")).tag(Date?.none)
                    ForEach(drafts, id: \.occurredAt) { draft in
                        Text(
                            "\(draft.title), \(draft.occurredAt.formatted(.dateTime.day().month(.abbreviated).hour().minute()))"
                        )
                        .tag(Date?.some(draft.occurredAt))
                    }
                }
                .accessibilityIdentifier("log-from-calendar")
            }
            Section {
                TextField(L("O que foi feito"), text: $activity.title, axis: .vertical)
                    .lineLimit(1...3)
                    .accessibilityIdentifier("log-title")
                SZSelect(
                    L("Projeto"), selection: projectChoice,
                    value: model.clientProjects.first { $0.id == activity.projectId }?.name ?? L("Sem projeto")
                ) {
                    Text(L("Sem projeto")).tag(Project.ID?.none)
                    ForEach(model.clientProjects) { Text($0.name).tag(Project.ID?.some($0.id)) }
                }
                if activity.projectId == nil {
                    SZSelect(
                        L("Cliente"), selection: $activity.clientId,
                        value: model.clients.first { $0.id == activity.clientId }?.name ?? L("Escolha")
                    ) {
                        Text(L("Escolha")).tag(ClientOrganization.ID?.none)
                        ForEach(model.clients) { Text($0.name).tag(ClientOrganization.ID?.some($0.id)) }
                    }
                }
                DatePicker(L("Quando"), selection: $activity.occurredAt)
                SZSelect(L("Tipo"), selection: $activity.kind, value: activity.kind.title) {
                    ForEach(WorkActivity.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                SZSelect(L("Estado"), selection: $activity.state, value: stateName) {
                    Text(L("Realizada")).tag(WorkActivity.State.done)
                    Text(L("Planejada")).tag(WorkActivity.State.planned)
                    Text(L("Cancelada")).tag(WorkActivity.State.canceled)
                }
                .accessibilityIdentifier("log-state")
                TextField(L("Minutos"), text: $minutes, prompt: Text(L("Só se você informar")))
                    .accessibilityIdentifier("log-minutes")
            }
            Section {
                TextField(L("Autor"), text: text(\.author), prompt: Text(L("Você")))
                    .accessibilityIdentifier("log-author")
                TextField(
                    L("Evidência"), text: text(\.evidence), prompt: Text(L("Link, arquivo ou nota")), axis: .vertical
                )
                .lineLimit(1...3)
                .accessibilityIdentifier("log-evidence")
            } footer: {
                Text(L("Fica privada, com autor e evidência só para você. Para o cliente ver, aprove e publique."))
                    .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Registrar")) {
                var saved = activity
                // Whole minutes; anything else, or zero, reads as "not informed", never as a guess.
                saved.durationMinutes = Int(minutes.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
                if model.register(saved) != nil { dismiss() }
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("log-save")
            .disabled(activity.title.trimmingCharacters(in: .whitespaces).isEmpty || !hasClient)
        }
        .onAppear { if !isFromEvent { drafts = model.calendarDrafts() } }
    }

    private var calendarName: String {
        guard activity.origin == .calendar else { return L("Nenhum compromisso") }
        return activity.title
    }

    private var stateName: String {
        switch activity.state {
        case .done: L("Realizada")
        case .planned: L("Planejada")
        case .canceled: L("Cancelada")
        }
    }

    private var projectChoice: Binding<Project.ID?> {
        Binding(
            get: { activity.projectId },
            set: {
                activity.projectId = $0
                if $0 != nil { activity.clientId = nil }
            })
    }

    /// Choosing a commitment fills title, time, origin, its length to confirm and the link to it as a planned
    /// meeting; choosing none starts over.
    private var calendarChoice: Binding<Date?> {
        Binding(
            get: { activity.origin == .calendar ? activity.occurredAt : nil },
            set: { start in
                var next = model.newActivity(project: activity.projectId)
                if let draft = drafts.first(where: { $0.occurredAt == start }) {
                    next.title = draft.title
                    next.occurredAt = draft.occurredAt
                    next.timeZoneIdentifier = draft.timeZoneIdentifier
                    next.kind = draft.kind
                    next.state = draft.state
                    next.origin = draft.origin
                    next.timeBlockId = draft.timeBlockId
                    next.durationMinutes = draft.durationMinutes
                }
                next.clientId = activity.clientId
                activity = next
                minutes = next.durationMinutes.map(String.init) ?? ""
            })
    }

    private func text(_ keyPath: WritableKeyPath<WorkActivity, String?>) -> Binding<String> {
        Binding(get: { activity[keyPath: keyPath] ?? "" }, set: { activity[keyPath: keyPath] = $0 })
    }
}
