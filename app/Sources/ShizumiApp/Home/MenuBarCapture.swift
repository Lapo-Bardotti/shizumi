import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Quick capture from the menu bar (R10): one field that drops text into the Home inbox, whatever window is open.
/// Nothing is triaged here; the item waits in the inbox like any other capture.
struct MenuBarCapture: View {
    /// App-wide, not per profile: it decides whether the icon is in the menu bar at all.
    static let visibilityKey = "menuBarCapture.isShown"

    let model: HomeModel
    /// The pomodoro or breathing in progress, shown above the field with a pause button.
    var focus: FocusModel? = nil
    @State private var text = ""
    @State private var saved = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let focus, let status = focus.shortStatus {
                HStack(spacing: Spacing.s) {
                    Image(systemName: "wind").accessibilityHidden(true)
                    Text(verbatim: "\(focus.statusTitle) · \(status)").monospacedDigit()
                    Spacer()
                    if focus.breathing == nil {
                        Button(focus.timer.isRunning ? L("Pausar") : L("Continuar")) { focus.toggle() }
                            .controlSize(.small)
                            .accessibilityIdentifier("menubar-focus-toggle")
                    }
                }
                .font(.szBody)
                Divider()
            }
            Text(L("Capturar para a inbox"))
                .font(.szSection)
                .accessibilityAddTraits(.isHeader)
            TextField(L("Captura"), text: $text, prompt: Text(L("Uma ideia, uma tarefa, um link")), axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
                .accessibilityIdentifier("menubar-capture-field")
            HStack {
                Text(saved ? L("Guardado na inbox.") : L("Return guarda. A triagem fica na Home."))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                    .accessibilityHidden(!saved)
                Spacer()
                Button(L("Guardar"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("menubar-capture-save")
            }
        }
        .padding(Spacing.l)
        .frame(width: 320)
        .onAppear {
            saved = false
            focused = true
        }
    }

    private func save() {
        guard model.capture(text) else { return }
        text = ""
        saved = true
        AccessibilityNotification.Announcement(L("Guardado na inbox")).post()
    }
}
