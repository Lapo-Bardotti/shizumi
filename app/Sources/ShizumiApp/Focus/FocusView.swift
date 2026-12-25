import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// Focus: the Shizumi stone in the middle of the page. In the pomodoro the raked sand around it closes as
/// the phase goes by; in Breathe the stone grows and shrinks with the breath.
struct FocusView: View {
    @Bindable var model: FocusModel
    /// Opens the chosen task in Activities, while Activities is in the sidebar.
    var openTask: (() -> Void)?

    var body: some View {
        Group {
            switch model.tab {
            case .pomodoro: PomodoroPane(model: model, openTask: openTask)
            case .breathe: BreathePane(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .buttonStyle(SZActionStyle())
        .toolbar {
            ToolbarItem {
                SZSegments(L("Seção do Foco"), values: FocusModel.Tab.allCases, selection: $model.tab) { $0.title }
                    .help(L("Pomodoro ou respiração"))
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .onAppear {
            model.refreshCandidates()
            model.checkClock()
        }
    }
}

// MARK: - Pomodoro

private struct PomodoroPane: View {
    @Bindable var model: FocusModel
    var openTask: (() -> Void)?
    @State private var isAdjusting = false
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(spacing: Spacing.xl) {
                // The model moves `tick` once a second while the phase runs; nothing redraws while it waits.
                let now = model.tick
                VStack(spacing: Spacing.l) {
                    ZStack {
                        RakedSand(progress: model.progress(at: now), isBreak: model.timer.phase.isBreak)
                        BrandMark(size: 128)
                    }
                    .frame(width: 300, height: 300)
                    .accessibilityHidden(true)
                    VStack(spacing: Spacing.xs) {
                        Text(phaseLine)
                            .font(.szMeta.weight(.medium))
                            .foregroundStyle(.szSecondary)
                        Text(verbatim: FocusModel.clock(model.remaining(at: now)))
                            .font(.system(size: 52, weight: .light).monospacedDigit())
                            .foregroundStyle(palette.title)
                            .contentTransition(.numericText(countsDown: true))
                            .accessibilityLabel(spoken(model.remaining(at: now)))
                    }
                }
                controls
                taskPicker
                notes
                if isAdjusting { adjustments }
            }
            .padding(.vertical, Spacing.xxl)
            .padding(.horizontal, Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
    }

    private var phaseLine: String {
        let timer = model.timer
        let base =
            timer.phase.isBreak
            ? timer.phase.title : L("Foco · ciclo {1} de {2}", timer.currentCycle, timer.preferences.cyclesPerRound)
        return timer.isRunning ? base : timer.isIdle ? base : L("{1} · em pausa", base)
    }

    private func spoken(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        return L("{1} minutos e {2} segundos restantes", total / 60, total % 60)
    }

    private var controls: some View {
        HStack(spacing: Spacing.s) {
            Button {
                model.restartPhase()
            } label: {
                Label(L("Recomeçar"), systemImage: "arrow.counterclockwise")
            }
            .help(L("Voltar ao início desta fase"))
            .disabled(model.timer.isIdle)
            Button {
                model.toggle()
            } label: {
                Text(model.timer.isRunning ? L("Pausar") : model.timer.isIdle ? L("Começar") : L("Continuar"))
                    .frame(minWidth: 96)
            }
            .buttonStyle(SZActionStyle(prominent: true))
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityIdentifier("focus-toggle")
            Button {
                model.skip()
            } label: {
                Label(model.timer.phase.isBreak ? L("Pular pausa") : L("Pular"), systemImage: "forward.end")
            }
            .help(model.timer.phase.isBreak ? L("Voltar ao foco agora") : L("Ir para a pausa sem contar este ciclo"))
            Button {
                withAnimation(Motion.content) { isAdjusting.toggle() }
            } label: {
                Label(L("Ajustar tempos"), systemImage: "slider.horizontal.3")
            }
            .labelStyle(.iconOnly)
            .help(L("Ajustar tempos e sino"))
            .accessibilityAddTraits(isAdjusting ? .isSelected : [])
        }
    }

    private var taskPicker: some View {
        HStack(spacing: Spacing.s) {
            SZSelect(L("Tarefa"), selection: chosenTask, value: model.task.map(title(of:)) ?? L("Sem tarefa")) {
                Text(L("Sem tarefa")).tag(TaskItem.ID?.none)
                ForEach(model.candidates) { link in
                    Text(title(of: link)).tag(Optional(link.id))
                }
            }
            .fixedSize()
            if model.task != nil, let openTask {
                Button(L("Abrir"), action: openTask)
                    .controlSize(.small)
                    .help(L("Abrir a tarefa em Atividades"))
            }
        }
        .frame(maxWidth: 520)
    }

    private var chosenTask: Binding<TaskItem.ID?> {
        Binding(
            get: { model.task?.id },
            set: { id in model.task = id.flatMap { id in model.candidates.first { $0.id == id } } })
    }

    private func title(of link: TaskLink) -> String {
        let base = "#\(link.number) \(link.title)"
        return link.projectName.map { "\(base) · \($0)" } ?? base
    }

    @ViewBuilder private var notes: some View {
        if let done = model.lastCompletion {
            Text(completionText(done))
                .font(.szMeta)
                .foregroundStyle(.szSecondary)
                .multilineTextAlignment(.center)
                .transition(.opacity)
        }
        if model.suggestsBreathing {
            VStack(spacing: Spacing.s) {
                Text(L("Uma pausa pede um minuto de respiração."))
                    .font(.szBody)
                    .foregroundStyle(palette.title)
                Button(L("Respirar 1 minuto")) { model.startBreathing(.sigh, minutes: 1) }
                    .controlSize(.small)
            }
            .padding(Spacing.l)
            .frame(maxWidth: 360)
            .background(palette.sidebarSelected.opacity(0.6), in: .rect(cornerRadius: Radius.card))
        }
        Text(todayText)
            .font(.szMeta)
            .foregroundStyle(.szSecondary)
    }

    private func completionText(_ done: PomodoroTimer.Completion) -> String {
        switch done.phase {
        case .focus:
            if let task = model.task {
                L("Ciclo concluído. {1} min registrados em #{2}.", done.minutes, task.number)
            } else {
                L("Ciclo concluído.")
            }
        case .shortBreak, .longBreak: L("Pausa terminada.")
        }
    }

    private var todayText: String {
        switch model.cyclesToday {
        case 0: L("Nenhum ciclo hoje ainda.")
        case 1: L("1 ciclo hoje · {1} min", model.minutesToday)
        default: L("{1} ciclos hoje · {2} min", model.cyclesToday, model.minutesToday)
        }
    }

    private var adjustments: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            stepper(L("Foco"), \.focusMinutes)
            stepper(L("Pausa"), \.shortBreakMinutes)
            stepper(L("Pausa longa"), \.longBreakMinutes)
            SZStepper(
                L("Ciclos até a pausa longa"), value: $model.preferences.cyclesPerRound,
                in: FocusPreferences.cycleRange,
                shown: "\(model.preferences.cyclesPerRound)")
            Rectangle().fill(palette.divider).frame(height: 1)
            Toggle(L("Sino ao fim de cada fase"), isOn: $model.preferences.bellOn)
            if model.preferences.bellOn {
                SZSlider(L("Volume do sino"), value: $model.preferences.bellVolume)
            }
            Toggle(L("Sugerir respiração na pausa"), isOn: $model.preferences.suggestsBreathing)
            Toggle(L("Começar a próxima fase sozinho"), isOn: $model.preferences.autoStartsNext)
        }
        .toggleStyle(SZSwitchStyle())
        .font(.szBody)
        .controlSize(.small)
        .padding(Spacing.l)
        .frame(maxWidth: 420)
        .background(palette.surface, in: .rect(cornerRadius: Radius.panel))
        .overlay { RoundedRectangle(cornerRadius: Radius.panel).strokeBorder(palette.divider) }
        .transition(.opacity)
    }

    private func stepper(_ title: String, _ path: WritableKeyPath<FocusPreferences, Int>) -> some View {
        SZStepper(
            title, value: $model.preferences[dynamicMember: path], in: FocusPreferences.minuteRange,
            shown: L("{1} min", model.preferences[keyPath: path]))
    }
}

/// Concentric lines of raked sand around the stone. The lines close clockwise from the top as the phase goes by;
/// the outer one is the moss, the only accent on the page.
private struct RakedSand: View {
    var progress: Double
    var isBreak: Bool
    @Environment(\.palette) private var palette

    static let lines = 6

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = min(size.width, size.height) / 2 - 4
            let gap: CGFloat = 13
            for index in 0..<Self.lines {
                let radius = outer - CGFloat(index) * gap
                let circle = Path(
                    ellipseIn: CGRect(
                        x: center.x - radius, y: center.y - radius, width: radius * 2,
                        height: radius * 2))
                context.stroke(circle, with: .color(palette.divider), lineWidth: 1.2)
                guard progress > 0 else { continue }
                var arc = Path()
                arc.addArc(
                    center: center, radius: radius, startAngle: .degrees(-90),
                    endAngle: .degrees(-90 + 360 * progress), clockwise: false)
                let isOuter = index == 0
                let ink = isOuter ? palette.accent : palette.secondary.opacity(isBreak ? 0.25 : 0.4)
                context.stroke(
                    arc, with: .color(ink), style: StrokeStyle(lineWidth: isOuter ? 2.4 : 1.2, lineCap: .round))
            }
            // A pebble where the outer line has reached.
            if progress > 0, progress < 1 {
                let angle = (-90 + 360 * progress) * .pi / 180
                let point = CGPoint(x: center.x + outer * cos(angle), y: center.y + outer * sin(angle))
                context.fill(
                    Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)),
                    with: .color(palette.accent))
            }
        }
    }
}

// MARK: - Breathe

private struct BreathePane: View {
    @Bindable var model: FocusModel
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(spacing: Spacing.xl) {
                if let session = model.breathing {
                    BreathingSession(model: model, session: session)
                } else {
                    chooser
                }
            }
            .padding(.vertical, Spacing.xxl)
            .padding(.horizontal, Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
    }

    private var chooser: some View {
        VStack(spacing: Spacing.l) {
            BrandMark(size: 96)
            if let done = model.finishedBreathing {
                Text(L("{1}: concluída. Volte quando quiser.", done.title))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
            }
            VStack(spacing: Spacing.s) {
                ForEach(BreathingTechnique.allCases) { technique in
                    TechniqueRow(technique: technique, isChosen: model.chosenTechnique == technique) {
                        model.chosenTechnique = technique
                    }
                }
            }
            .frame(maxWidth: 480)
            HStack(spacing: Spacing.l) {
                SZStepper(
                    L("Duração"), value: $model.breathingMinutes, in: 1...60,
                    shown: L("{1} min", model.breathingMinutes)
                )
                .fixedSize()
                Button {
                    model.startBreathing()
                } label: {
                    Text(L("Começar")).frame(minWidth: 96)
                }
                .buttonStyle(SZActionStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("breathe-start")
            }
            .controlSize(.small)
        }
    }
}

private struct TechniqueRow: View {
    let technique: BreathingTechnique
    let isChosen: Bool
    let choose: () -> Void
    @Environment(\.palette) private var palette
    @State private var isHovering = false

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(technique.title).font(.szBody.weight(.medium)).foregroundStyle(palette.title)
                    Text(technique.purpose).font(.szMeta).foregroundStyle(.szSecondary)
                }
                Spacer(minLength: Spacing.m)
                Text(verbatim: technique.rhythm).font(.szMeta.monospacedDigit()).foregroundStyle(.szSecondary)
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isChosen ? palette.sidebarSelected : isHovering ? palette.surface : .clear,
                in: .rect(cornerRadius: Radius.card)
            )
            .overlay(alignment: .leading) {
                if isChosen { RoundedRectangle(cornerRadius: 1.5).fill(palette.accent).frame(width: 3, height: 22) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .motion(Motion.feedback, value: isHovering)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// The session itself: the stone breathes, the word of the step under it, the minutes left at the bottom.
private struct BreathingSession: View {
    let model: FocusModel
    let session: FocusModel.Breathing
    @ReducedMotion private var reduceMotion
    @Environment(\.palette) private var palette

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let elapsed = context.date.timeIntervalSince(session.startedAt)
            let moment = session.technique.moment(at: elapsed)
            let left = max(0, session.endsAt.timeIntervalSince(context.date))
            VStack(spacing: Spacing.xl) {
                ZStack {
                    breath(moment.fullness)
                    BrandMark(size: 132)
                        .scaleEffect(reduceMotion ? 1 : 0.82 + 0.3 * moment.fullness)
                }
                .frame(width: 320, height: 320)
                .accessibilityHidden(true)
                VStack(spacing: Spacing.xs) {
                    Text(moment.step?.cue ?? L("Silêncio"))
                        .font(.brand(size: 30, weight: .medium))
                        .foregroundStyle(palette.title)
                        .id(moment.stepIndex)
                        .transition(.opacity)
                        .accessibilityAddTraits(.updatesFrequently)
                    if let step = moment.step {
                        Text(verbatim: "\(Int(moment.secondsLeftInStep.rounded(.up)))")
                            .font(.szMeta.monospacedDigit())
                            .foregroundStyle(.szSecondary)
                            .accessibilityHidden(true)
                            .opacity(step.seconds >= 2 ? 1 : 0)
                    }
                }
                .animation(Motion.resolved(Motion.content, reduced: reduceMotion), value: moment.stepIndex)
                Text(L("{1} · {2} restantes", session.technique.title, FocusModel.clock(left)))
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                Button(L("Encerrar")) { model.stopBreathing() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("breathe-stop")
            }
        }
    }

    /// A ring of sand that opens with the breath. Under Reduce Motion it does not move: it only darkens.
    private func breath(_ fullness: Double) -> some View {
        let size = reduceMotion ? 260 : 170 + 140 * fullness
        return ZStack {
            Circle().fill(palette.sidebarSelected.opacity(0.35 + 0.4 * fullness))
                .frame(width: size, height: size)
            Circle().strokeBorder(palette.divider, lineWidth: 1.2)
                .frame(width: size + 26, height: size + 26)
            Circle().strokeBorder(palette.divider.opacity(0.7), lineWidth: 1)
                .frame(width: size + 52, height: size + 52)
        }
    }
}
