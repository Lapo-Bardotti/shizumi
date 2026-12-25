import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

extension ScheduleModel {
    /// Takes the pending error out of the model, so a form can show it in place.
    fileprivate func takeError() -> String? {
        defer { errorMessage = nil }
        return errorMessage
    }
}

// MARK: - Planned days of a task

/// Form alternative to dragging a bar: the same change, with the same consequences shown before saving.
struct DatesSheet: View {
    let model: ScheduleModel
    let taskID: TaskItem.ID
    @Environment(\.dismiss) private var dismiss
    @State private var isPlanned: Bool
    @State private var hasEnd: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var isFixed: Bool

    /// The fields start from the task. Set here and not on appear, so the end picker's range
    /// never clamps the saved end against a placeholder start.
    init(model: ScheduleModel, taskID: TaskItem.ID) {
        self.model = model
        self.taskID = taskID
        let task = model.task(taskID)
        let first = task?.plannedDate ?? model.today
        _isPlanned = State(initialValue: task?.plannedDate != nil)
        _hasEnd = State(initialValue: task?.plannedEndDate != nil)
        _start = State(initialValue: model.date(of: first))
        _end = State(initialValue: model.date(of: task?.plannedEndDate ?? first))
        _isFixed = State(initialValue: task?.isPlanFixed ?? false)
    }

    private var startDay: Day? { isPlanned ? model.day(of: start) : nil }
    private var endDay: Day? { isPlanned && hasEnd ? max(model.day(of: end), model.day(of: start)) : nil }

    var body: some View {
        let task = model.task(taskID)
        let impact =
            task.map {
                ScheduleText.sentences(model.impact(of: taskID, start: startDay, end: endDay), for: $0, in: model)
            } ?? []
        SheetFrame(title: task.map { L("Datas de #{1} {2}", $0.number, $0.title) } ?? L("Datas")) {
            Section {
                Toggle(L("No cronograma"), isOn: $isPlanned)
                if isPlanned {
                    DatePicker(L("Início planejado"), selection: $start, displayedComponents: .date)
                    Toggle(L("Tem fim planejado"), isOn: $hasEnd)
                    if hasEnd {
                        DatePicker(L("Fim planejado"), selection: $end, in: start..., displayedComponents: .date)
                    }
                    Toggle(L("Datas fixas"), isOn: $isFixed)
                        .help(L("O replanejamento não move datas fixas"))
                }
            } footer: {
                Group {
                    if let due = task?.dueDate {
                        Text(L("Prazo combinado: {1}. Ele não muda por aqui.", ScheduleText.day(model.date(of: due))))
                    } else {
                        Text(L("Sem fim, a tarefa aparece como um dia planejado, sem duração inventada."))
                    }

                }
                .foregroundStyle(.szSecondary)
            }
            if !impact.isEmpty {
                Section(L("O que esta mudança causa")) {
                    ForEach(impact, id: \.self) { sentence in
                        Label(sentence, systemImage: "exclamationmark.triangle").font(.szMeta)
                    }
                }
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(impact.isEmpty ? L("Salvar") : L("Salvar mesmo assim"), action: save)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func save() {
        let fixed = isPlanned && isFixed
        if model.task(taskID)?.isPlanFixed != fixed { model.update(taskID) { $0.isPlanFixed = fixed } }
        model.requestDates(for: taskID, start: startDay, end: endDay)
        // The consequences were listed in this form, so there is nothing left to confirm.
        model.confirmPendingEdit()
        dismiss()
    }
}

// MARK: - Blocks

struct BlockSheet: View {
    let model: ScheduleModel
    @State private var block: TimeBlock
    let isNew: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isAllDay: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var error: String?
    /// Work logged from this event goes to Clients; nil while the module is off.
    let clients: ClientsModel?
    @State private var logging: WorkActivity?
    /// Outside calendars a saved block can be written to; nil in tests and snapshots without a source.
    let calendars: CalendarLinkModel?
    @State private var isWritingToCalendar = false

    /// Same reason as in `DatesSheet`: the end picker is bounded by the start from the first render.
    init(
        model: ScheduleModel, block: TimeBlock, isNew: Bool, clients: ClientsModel? = nil,
        calendars: CalendarLinkModel? = nil
    ) {
        self.model = model
        self.isNew = isNew
        self.clients = clients
        self.calendars = calendars
        let start = block.startsAt ?? block.startDay.map(model.date(of:)) ?? .now
        _block = State(initialValue: block)
        _isAllDay = State(initialValue: block.isAllDay)
        _start = State(initialValue: start)
        _end = State(initialValue: block.endsAt ?? block.endDay.map(model.date(of:)) ?? start)
    }

    private var openTasks: [TaskItem] { model.snapshot.tasks.filter(\.isOpen).map(\.task) }

    var body: some View {
        SheetFrame(title: isNew ? L("Novo {1}", block.kind.title.lowercased()) : block.kind.title, error: error) {
            Section {
                if block.kind == .external {
                    LabeledContent(L("Tipo"), value: block.kind.title)
                } else {
                    SZSelect(L("Tipo"), selection: $block.kind, value: block.kind.title) {
                        Text(TimeBlock.Kind.commitment.title).tag(TimeBlock.Kind.commitment)
                        Text(TimeBlock.Kind.execution.title).tag(TimeBlock.Kind.execution)
                    }
                }
                if block.kind == .execution {
                    SZSelect(
                        L("Tarefa"), selection: $block.taskId,
                        value: openTasks.first { $0.id == block.taskId }.map { "#\($0.number) \($0.title)" }
                            ?? L("Escolha uma tarefa")
                    ) {
                        Text(L("Escolha uma tarefa")).tag(TaskItem.ID?.none)
                        ForEach(openTasks) { task in
                            Text(verbatim: "#\(task.number) \(task.title)").tag(TaskItem.ID?.some(task.id))
                        }
                    }
                } else if block.isSynced {
                    // Read-only data reads as text: a disabled field measured 4.3:1 in light mode.
                    LabeledContent(L("Título"), value: block.title)
                } else {
                    TextField(L("Título"), text: $block.title, prompt: Text(L("Ex.: reunião com o cliente")))
                }
            } footer: {
                Group {
                    Text(
                        block.isSynced
                            ? L(
                                "Horário ocupado lido de um calendário externo. Mude no app Calendário; a próxima leitura traz a mudança."
                            )
                            : block.kind == .execution
                                ? L("Tempo reservado para trabalhar na tarefa. Conta como esforço planejado dela.")
                                : L("Tempo em que você não está disponível. Sai da capacidade do dia."))

                }
                .foregroundStyle(.szSecondary)
            }
            .disabled(block.isSynced)
            Section {
                if block.isSynced {
                    let format: Date.FormatStyle =
                        isAllDay ? .dateTime.day().month().year() : .dateTime.day().month().year().hour().minute()
                    LabeledContent(L("Dia inteiro"), value: isAllDay ? L("Sim") : L("Não"))
                    LabeledContent(L("Começa"), value: start.formatted(format))
                    LabeledContent(L("Termina"), value: end.formatted(format))
                } else {
                    Toggle(L("Dia inteiro"), isOn: $isAllDay)
                    DatePicker(
                        L("Começa"), selection: $start, displayedComponents: isAllDay ? .date : [.date, .hourAndMinute])
                    DatePicker(
                        L("Termina"), selection: $end, in: start...,
                        displayedComponents: isAllDay ? .date : [.date, .hourAndMinute])
                }
            } footer: {
                Group {
                    Text(L("Fuso: {1}.", block.timeZoneIdentifier))

                }
                .foregroundStyle(.szSecondary)
            }
            .disabled(block.isSynced)
            if let clients, !isNew, !block.isAllDay {
                loggedWork(clients)
            }
            if let calendars, !calendars.sources.isEmpty, !block.isSynced,
                let saved = model.snapshot.blocks.first(where: { $0.id == block.id })
            {
                calendarWrite(calendars, saved: saved)
            }
        } actions: {
            if block.isSynced {
                Spacer()
                Button(L("Fechar")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            } else {
                editActions
            }
        }
    }

    /// Activities logged from this event, and "Registrar atividade" prefilled from it. Nothing is
    /// written to the outside calendar.
    private func loggedWork(_ clients: ClientsModel) -> some View {
        Section {
            let logged = clients.activities(loggedFrom: block.id)
            if logged.isEmpty {
                Text(L("Nenhuma atividade registrada a partir deste evento."))
                    .foregroundStyle(.szSecondary)
            }
            ForEach(logged) { activity in
                LabeledContent(activity.title) {
                    let state =
                        switch activity.state {
                        case .done: L("Realizada")
                        case .planned: L("Planejada")
                        case .canceled: L("Cancelada")
                        }
                    Text(
                        ([state] + [activity.durationMinutes.map(ScheduleText.duration)].compactMap { $0 })
                            .joined(separator: " · "))
                }
                .accessibilityIdentifier("block-logged-\(activity.id)")
            }
            Button(L("Registrar atividade…")) {
                let task = block.taskId.flatMap { id in model.snapshot.tasks.first { $0.id == id }?.task }
                logging = clients.newActivity(from: block, task: task)
            }
            .accessibilityIdentifier("block-log-activity")
        } header: {
            Text(L("Atividades registradas"))
        }
        .sheet(item: $logging) { draft in
            LogActivitySheet(model: clients, project: nil, draft: draft)
        }
    }

    /// Approved write to an outside calendar. It starts from the saved block, so unsaved edits in
    /// this form are never sent.
    private func calendarWrite(_ links: CalendarLinkModel, saved: TimeBlock) -> some View {
        Section {
            if saved.calendarEventId != nil {
                Text(L("Escrito em um calendário externo. Mudanças feitas aqui não alteram o evento lá."))
            } else {
                Button(L("Escrever no calendário…")) { isWritingToCalendar = true }
                    .accessibilityIdentifier("block-write-calendar")
            }
        } header: {
            Text(L("Calendário externo"))
        }
        .sheet(isPresented: $isWritingToCalendar) {
            let task = saved.taskId.flatMap { id in model.snapshot.tasks.first { $0.id == id }?.task }
            CalendarWriteSheet(links: links, block: saved, title: task?.title ?? saved.title, calendar: model.calendar)
        }
    }

    @ViewBuilder
    private var editActions: some View {
        Group {
            if !isNew {
                Button(L("Excluir"), role: .destructive) {
                    model.deleteBlock(block.id)
                    dismiss()
                }
            }
            Spacer()
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(L("Salvar"), action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(block.kind == .execution && block.taskId == nil)
        }
    }

    private func save() {
        var edited = block
        if edited.kind == .execution { edited.title = "" } else { edited.taskId = nil }
        if isAllDay {
            (edited.startsAt, edited.endsAt) = (nil, nil)
            edited.startDay = model.day(of: start)
            edited.endDay = max(model.day(of: end), model.day(of: start))
        } else {
            (edited.startDay, edited.endDay) = (nil, nil)
            (edited.startsAt, edited.endsAt) = (start, end)
        }
        if model.save(edited) { dismiss() } else { error = model.takeError() }
    }
}

// MARK: - Milestones

struct MilestoneSheet: View {
    let model: ScheduleModel
    @State var milestone: Milestone
    let isNew: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        SheetFrame(title: isNew ? L("Novo marco") : L("Marco"), error: error) {
            Section {
                TextField(L("Título"), text: $milestone.title, prompt: Text(L("Ex.: entrega da primeira versão")))
                DatePicker(
                    L("Data"),
                    selection: Binding(
                        get: { model.date(of: milestone.day) }, set: { milestone.day = model.day(of: $0) }),
                    displayedComponents: .date)
                SZSelect(
                    L("Projeto"), selection: $milestone.projectId,
                    value: model.projects.first { $0.id == milestone.projectId }?.name ?? L("Sem projeto")
                ) {
                    Text(L("Sem projeto")).tag(Project.ID?.none)
                    ForEach(model.projects) { project in
                        Text(project.name).tag(Project.ID?.some(project.id))
                    }
                }
                Toggle(L("Data fixa"), isOn: $milestone.isFixed)
            } footer: {
                Group {
                    Text(L("Um marco é uma data que importa, sem duração. Data fixa quer dizer combinada com alguém."))

                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            if !isNew {
                Button(L("Excluir"), role: .destructive) {
                    model.deleteMilestone(milestone.id)
                    dismiss()
                }
            }
            Spacer()
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(L("Salvar")) {
                if model.save(milestone) { dismiss() } else { error = model.takeError() }
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Availability

/// Hours per weekday and days off. Saving changes capacity; simulating only changes what the screen shows.
struct AvailabilitySheet: View {
    let model: ScheduleModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = Availability()
    @State private var newHoliday = Date.now

    /// Weekday indices (0 is Sunday) in the order the calendar starts its week.
    private var weekdays: [Int] { (0..<7).map { ($0 + model.calendar.firstWeekday - 1) % 7 } }

    var body: some View {
        SheetFrame(title: L("Capacidade e disponibilidade")) {
            Section {
                ForEach(weekdays, id: \.self) { index in
                    let name = model.calendar.standaloneWeekdaySymbols[index]
                    LabeledContent(name.prefix(1).uppercased() + name.dropFirst()) {
                        Text(
                            draft.minutesByWeekday[index] == 0
                                ? L("não trabalho") : ScheduleText.duration(draft.minutesByWeekday[index])
                        )
                        .monospacedDigit()
                        Stepper(L("Tempo de {1}", name), value: $draft.minutesByWeekday[index], in: 0...960, step: 30)
                            .labelsHidden()
                    }
                }
            } header: {
                Text(L("Tempo para trabalho por dia da semana"))
            } footer: {
                Group {
                    Text(
                        L(
                            "Total: {1} por semana. Compromissos saem deste tempo em cada dia.",
                            ScheduleText.duration(draft.minutesByWeekday.reduce(0, +)))
                    )

                }
                .foregroundStyle(.szSecondary)
            }
            Section(L("Feriados e dias de folga")) {
                ForEach(draft.holidays.sorted(), id: \.self) { day in
                    LabeledContent(model.date(of: day).formatted(.dateTime.weekday(.wide).day().month(.wide).year())) {
                        Button {
                            draft.holidays.remove(day)
                        } label: {
                            Label(L("Remover folga"), systemImage: "xmark.circle")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    DatePicker(L("Novo dia de folga"), selection: $newHoliday, displayedComponents: .date)
                    Button(L("Adicionar")) { draft.holidays.insert(model.day(of: newHoliday)) }
                }
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Simular sem salvar")) {
                model.simulation = draft
                dismiss()
            }
            .help(L("Mostra a capacidade com estes valores. Nada é gravado."))
            Button(L("Salvar")) {
                model.simulation = nil
                model.saveAvailability(draft)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .frame(minHeight: 560)
        .onAppear { draft = model.availability }
    }
}

// MARK: - Replanning

/// Before and after of every task the plan would move, and what the plan cannot solve.
struct ReplanSheet: View {
    let model: ScheduleModel
    @State private var reason = ""

    var body: some View {
        if let preview = model.replan {
            let changes = preview.proposal.changes
            SheetFrame(title: L("Replanejar tarefas em vista")) {
                Section {
                    if changes.isEmpty {
                        Text(
                            L("Nenhuma data mudaria. O plano atual já respeita capacidade, dependências e datas fixas.")
                        )
                        .foregroundStyle(.szSecondary)
                    }
                    ForEach(changes) { change in
                        LabeledContent {
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(ScheduleText.span(change.after, in: model)).fontWeight(.medium)
                                Text(L("antes: {1}", ScheduleText.span(change.before, in: model)))
                                    .font(.szMeta)
                                    .foregroundStyle(.szSecondary)
                                if let range = preview.endRange[change.taskId], range.lowerBound < range.upperBound {
                                    Text(
                                        L(
                                            "fim entre {1}",
                                            ScheduleText.span(
                                                PlannedSpan(start: range.lowerBound, end: range.upperBound), in: model))
                                    )
                                    .font(.szMeta)
                                    .foregroundStyle(.szSecondary)
                                }
                            }
                        } label: {
                            Text(verbatim: preview.tasks[change.taskId].map { "#\($0.number) \($0.title)" } ?? "")
                                .lineLimit(2)
                        }
                    }
                } header: {
                    Text(changes.isEmpty ? L("Proposta") : L("Proposta: {1} tarefas mudam de data", changes.count))
                } footer: {
                    Group {
                        Text(
                            L(
                                "Calculado com a capacidade informada, compromissos, dependências e datas fixas. Prazos combinados não mudam."
                            )
                        )
                        Text(
                            L(
                                "Ordem: prazo ou meta do projeto, tarefas que liberam outras, risco do projeto e prioridade. O fim usa a estimativa provável; a faixa usa a mínima e a máxima."
                            )
                        )

                    }
                    .foregroundStyle(.szSecondary)
                }
                if !preview.proposal.issues.isEmpty {
                    Section {
                        ForEach(Array(preview.proposal.issues.enumerated()), id: \.offset) { _, issue in
                            Label(
                                ScheduleText.sentence(issue, in: preview, model: model),
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.szMeta)
                        }
                    } header: {
                        Text(L("O que o plano não resolve"))
                    } footer: {
                        Group {
                            Text(
                                L(
                                    "Saídas: negociar o prazo, reduzir o escopo, soltar uma data fixa ou rever a capacidade. Depois, replaneje de novo."
                                )
                            )

                        }
                        .foregroundStyle(.szSecondary)
                    }
                }
                if !changes.isEmpty {
                    Section {
                        TextField(L("Motivo"), text: $reason, prompt: Text(L("Ex.: cliente adiou a revisão")))
                    } footer: {
                        Group {
                            Text(L("Fica guardado como uma versão do plano. Dá para desfazer com ⌘Z."))

                        }
                        .foregroundStyle(.szSecondary)
                    }
                }
            } actions: {
                Button(L("Cancelar"), role: .cancel) { model.replan = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if !changes.isEmpty {
                    Button(preview.proposal.isFeasible ? L("Aplicar") : L("Aplicar mesmo assim")) {
                        model.applyReplan(reason: reason)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .frame(minHeight: 420)
        }
    }
}
