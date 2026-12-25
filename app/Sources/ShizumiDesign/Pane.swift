import ShizumiLocalization
import SwiftUI

// The rows of a settings pane: sections straight on the theme, divided by hairlines, with the app's own switch,
// slider and stepper. Each control hands VoiceOver the system control it stands for.

/// Lays a `Form` out as a settings pane. The panes keep writing `Form` and `Section`; only the drawing changes.
public struct SZPaneStyle: FormStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                ForEach(sections: configuration.content) { PaneSection(section: $0) }
            }
            .padding(.horizontal, Spacing.xxl)
            .padding(.bottom, Spacing.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PaneSection: View {
    let section: SectionConfiguration
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !section.header.isEmpty {
                VStack(alignment: .leading) { section.header }
                    .font(.szSection)
                    .foregroundStyle(palette.title)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, Spacing.s)
            }
            ForEach(section.content) { row in
                row
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .padding(.vertical, Spacing.xs + 2)
                if row.id != section.content.last?.id {
                    Rectangle().fill(palette.title.opacity(0.08)).frame(height: 1)
                }
            }
            if !section.footer.isEmpty {
                VStack(alignment: .leading) { section.footer }
                    .font(.szMeta)
                    .foregroundStyle(.szSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)
                    .padding(.top, Spacing.s)
            }
        }
        .font(.szBody)
    }
}

/// The name of a row and, under it, whatever else the label carries in a smaller, quieter text.
private struct RowLabel<Content: View>: View {
    let content: Content
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Group(subviews: content) { parts in
                if let first = parts.first { first.foregroundStyle(palette.title) }
                ForEach(parts.dropFirst()) { $0.font(.szMeta).foregroundStyle(.szSecondary) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PaneRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Spacing.l) {
            RowLabel(content: configuration.label)
            Spacer(minLength: Spacing.l)
            configuration.content.foregroundStyle(.szSecondary)
        }
    }
}

// MARK: - Switch and checkbox

public struct SZSwitchStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @Environment(\.palette) private var palette
        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var enabled
        @Environment(\.labelsVisibility) private var labels

        var body: some View {
            HStack(spacing: Spacing.l) {
                if labels != .hidden {
                    RowLabel(content: configuration.label)
                    Spacer(minLength: Spacing.l)
                }
                Button {
                    configuration.isOn.toggle()
                } label: {
                    Capsule()
                        .fill(configuration.isOn ? palette.accent : palette.track)
                        .strokeBorder(palette.title.opacity(0.14))
                        .frame(width: 38, height: 22)
                        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                            Circle()
                                .fill(configuration.isOn && scheme == .dark ? palette.background : .white)
                                .padding(3)
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
            .opacity(enabled ? 1 : 0.48)
            .motion(Motion.micro, value: configuration.isOn)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
            }
        }
    }
}

public struct SZCheckboxStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View { Box(configuration: configuration) }

    private struct Box: View {
        let configuration: Configuration
        @Environment(\.palette) private var palette

        private var box: some View {
            RoundedRectangle(cornerRadius: 5)
                .fill(configuration.isOn ? palette.accent : palette.field)
                .strokeBorder(palette.title.opacity(0.25))
                .frame(width: 17, height: 17)
                .overlay {
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.onAccent)
                            .accessibilityHidden(true)
                    }
                }
        }

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(spacing: Spacing.s) {
                    box
                    configuration.label.foregroundStyle(palette.title)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .motion(Motion.micro, value: configuration.isOn)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
            }
        }
    }
}

// MARK: - Field, slider and stepper

/// A text field in a row: the name on the left, what is typed on the right.
public struct SZField: View {
    private let title: String
    private let prompt: String?
    private let help: String?
    private let isSecure: Bool
    @Binding private var text: String

    public init(
        _ title: String, text: Binding<String>, prompt: String? = nil, help: String? = nil, isSecure: Bool = false
    ) {
        self.title = title
        self.prompt = prompt
        self.help = help
        self.isSecure = isSecure
        _text = text
    }

    /// Quieter than what is typed, so an example never reads as a value.
    private var hint: Text? { prompt.map { Text($0).foregroundStyle(.szSecondary) } }

    public var body: some View {
        LabeledContent {
            Group {
                if isSecure {
                    SecureField(title, text: $text, prompt: hint)
                } else {
                    TextField(title, text: $text, prompt: hint)
                }
            }
            .labelsHidden()
            // What is typed is the row's content, not a quiet value.
            .foregroundStyle(.primary)
            .frame(width: 280)
        } label: {
            // The field already says its name to VoiceOver.
            Text(title).accessibilityHidden(true)
            if let help { Text(help) }
        }
    }
}

/// A 0 to 1 slider in a row.
public struct SZSlider: View {
    private let title: String
    @Binding private var value: Double
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var enabled
    @FocusState private var isFocused: Bool

    public init(_ title: String, value: Binding<Double>) {
        self.title = title
        _value = value
    }

    public var body: some View {
        LabeledContent(title) {
            HStack(spacing: Spacing.m) {
                GeometryReader { proxy in
                    let knob: CGFloat = 16
                    let travel = proxy.size.width - knob
                    ZStack(alignment: .leading) {
                        Capsule().fill(palette.track).frame(height: 5)
                        Capsule().fill(palette.accent).frame(width: knob / 2 + travel * value, height: 5)
                        Circle().fill(.white)
                            .strokeBorder(
                                isFocused ? palette.accent : palette.title.opacity(0.2), lineWidth: isFocused ? 2 : 1
                            )
                            .frame(width: knob, height: knob)
                            .offset(x: travel * value)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { drag in
                            set((drag.location.x - knob / 2) / travel)
                        })
                }
                .frame(width: 180, height: 22)
                .focusable()
                .focused($isFocused)
                .focusEffectDisabled()
                .onMoveCommand { direction in
                    if direction == .left { set(value - 0.05) }
                    if direction == .right { set(value + 0.05) }
                }
                Text(value, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
        }
        .opacity(enabled ? 1 : 0.48)
        .accessibilityRepresentation { Slider(value: $value, in: 0...1) { Text(title) } }
    }

    private func set(_ new: Double) { value = min(1, max(0, new)) }
}

/// A number in a row, changed one step at a time.
public struct SZStepper: View {
    private let title: String
    private let shown: String
    private let range: ClosedRange<Int>
    private let step: Int
    @Binding private var value: Int
    @Environment(\.palette) private var palette

    /// - Parameter shown: the value in words, such as "22:00" for minutes.
    public init(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1, shown: String) {
        self.title = title
        self.shown = shown
        self.range = range
        self.step = step
        _value = value
    }

    public var body: some View {
        LabeledContent(title) {
            HStack(spacing: Spacing.s) {
                button("minus", by: -step)
                Text(shown).monospacedDigit().foregroundStyle(palette.title).frame(minWidth: 44)
                button("plus", by: step)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(shown)
        .accessibilityAdjustableAction { move(by: $0 == .increment ? step : -step) }
    }

    private func button(_ symbol: String, by change: Int) -> some View {
        Button {
            move(by: change)
        } label: {
            Image(systemName: symbol).frame(width: 12, height: 12)
        }
        .buttonStyle(SZActionStyle())
        .controlSize(.small)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(change > 0 ? L("Aumentar") : L("Diminuir"))
        .disabled(!range.contains(value + change))
    }

    private func move(by change: Int) {
        if range.contains(value + change) { value += change }
    }
}

/// A symbol that acts, without a frame until the pointer is over it.
public struct SZIconButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View { Icon(configuration: configuration) }

    private struct Icon: View {
        let configuration: Configuration
        @State private var isHovering = false
        @Environment(\.palette) private var palette
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: 14))
                .foregroundStyle(palette.title)
                .frame(width: 30, height: 30)
                .background(palette.title.opacity(isHovering && enabled ? 0.1 : 0), in: .rect(cornerRadius: 8))
                .contentShape(.rect)
                .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.6 : 1)
                .onHover { isHovering = $0 }
                .motion(Motion.feedback, value: isHovering)
        }
    }
}

extension View {
    /// A settings pane: the form on the theme, with every control from this library.
    public func szPane() -> some View {
        self.formStyle(SZPaneStyle())
            .labeledContentStyle(PaneRowStyle())
            .toggleStyle(SZSwitchStyle())
            .szSurface()
            .controlSize(.small)
    }
}
