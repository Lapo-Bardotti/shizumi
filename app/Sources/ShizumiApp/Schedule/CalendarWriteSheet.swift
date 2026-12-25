import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Preview of an approved write: the fields below are exactly what goes to the outside calendar,
/// and nothing is written until the person confirms. Notes start empty; the calendar has no default.
struct CalendarWriteSheet: View {
    let links: CalendarLinkModel
    let block: TimeBlock
    let calendar: Calendar
    @Environment(\.dismiss) private var dismiss
    @State private var calendars: [WritableCalendar]?
    @State private var calendarID: String?
    @State private var title: String
    @State private var notes = ""
    @State private var isWriting = false

    init(links: CalendarLinkModel, block: TimeBlock, title: String, calendar: Calendar) {
        self.links = links
        self.block = block
        self.calendar = calendar
        _title = State(initialValue: title)
    }

    private var draft: CalendarEventDraft? {
        guard let calendarID else { return nil }
        return CalendarEventDraft(block: block, calendarID: calendarID, title: title, notes: notes, calendar: calendar)
    }

    var body: some View {
        let format: Date.FormatStyle =
            block.isAllDay ? .dateTime.day().month().year() : .dateTime.day().month().year().hour().minute()
        let preview = CalendarEventDraft(block: block, calendarID: "", title: title, notes: notes, calendar: calendar)
        SheetFrame(title: L("Escrever no calendário"), error: links.errorMessage) {
            Section {
                Picker(L("Calendário"), selection: $calendarID) {
                    Text(calendars == nil ? L("Carregando…") : L("Escolha um calendário")).tag(String?.none)
                    ForEach(calendars ?? []) { item in
                        Text(verbatim: item.title).tag(String?.some(item.id))
                    }
                }
                .accessibilityIdentifier("calendar-write-calendar")
                TextField(L("Título"), text: $title)
                LabeledContent(L("Dia inteiro"), value: block.isAllDay ? L("Sim") : L("Não"))
                LabeledContent(L("Começa"), value: preview.start.formatted(format))
                LabeledContent(L("Termina"), value: preview.end.formatted(format))
                TextField(L("Notas"), text: $notes, prompt: Text(L("Nenhuma")), axis: .vertical)
                    .lineLimit(2...4)
            } footer: {
                Group {
                    Text(
                        L(
                            "Só estes campos são escritos, e só depois de confirmar. Cliente, projeto e detalhes da tarefa não vão para o calendário. Mudanças feitas depois aqui não alteram o evento lá; Desfazer (⌘Z) remove o evento."
                        )
                    )
                }
                .foregroundStyle(.szSecondary)
            }
        } actions: {
            Button(L("Cancelar"), role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(L("Escrever no calendário"), action: write)
                .keyboardShortcut(.defaultAction)
                .disabled(draft == nil || preview.title.isEmpty || isWriting)
                .accessibilityIdentifier("calendar-write-confirm")
        }
        .task {
            links.errorMessage = nil
            calendars = await links.calendarsForWriting()
        }
        .onDisappear { links.errorMessage = nil }
    }

    private func write() {
        guard let draft else { return }
        isWriting = true
        Task {
            let written = await links.write(draft, for: block.id)
            isWriting = false
            if written { dismiss() }
        }
    }
}
