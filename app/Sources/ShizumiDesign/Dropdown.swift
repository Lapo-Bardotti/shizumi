import SwiftUI

/// A menu drawn by the app: a button that opens a list of actions on the theme.
public struct SZMenu<Label: View, Content: View>: View {
    @State private var isOpen = false
    private let content: Content
    private let label: Label

    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.content = content()
        self.label = label()
    }

    public var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            label
        }
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            DropdownList(content: content, isCurrent: { _ in false }, row: { $0 })
                .buttonStyle(DropdownRowStyle())
                .toggleStyle(DropdownCheckStyle())
                .environment(\.closeChoices) { isOpen = false }
        }
    }
}

extension SZMenu where Label == DropdownLabel {
    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { DropdownLabel(Text(title)) }
    }
}

/// What a closed menu or select shows: its text and a chevron.
public struct DropdownLabel: View {
    private let text: Text

    public init(_ text: Text) { self.text = text }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            text.lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium)).accessibilityHidden(true)
        }
    }
}

/// One value out of a list, written as a `Picker` would be: each option carries its `tag`.
public struct SZSelect<Value: Hashable, Options: View>: View {
    private let title: String
    private let value: Text
    private let selection: Binding<Value>
    private let options: Options
    @State private var isOpen = false

    public init(_ title: String, selection: Binding<Value>, value: String, @ViewBuilder options: () -> Options) {
        self.init(title, selection: selection, value: Text(value), options: options)
    }

    public init(_ title: String, selection: Binding<Value>, value: Text, @ViewBuilder options: () -> Options) {
        self.title = title
        self.value = value
        self.selection = selection
        self.options = options()
    }

    public var body: some View {
        LabeledContent(title) {
            Button {
                isOpen.toggle()
            } label: {
                DropdownLabel(value)
            }
            .buttonStyle(SZActionStyle())
            .controlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .help(value)
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { list }
        }
    }

    private var list: some View {
        DropdownList(content: options, isCurrent: isCurrent) { option in
            Button {
                if let tag = option.containerValues.tag(for: Value.self) { selection.wrappedValue = tag }
                isOpen = false
            } label: {
                CheckedRow(isOn: isCurrent(option)) { option }
            }
            .buttonStyle(DropdownRowStyle())
            .accessibilityAddTraits(isCurrent(option) ? .isSelected : [])
        }
    }

    private func isCurrent(_ option: Subview) -> Bool {
        option.containerValues.tag(for: Value.self) == selection.wrappedValue
    }
}

// MARK: - The open list

private struct CheckedRow<Content: View>: View {
    let isOn: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).opacity(isOn ? 1 : 0)
                .accessibilityHidden(true)
            content.lineLimit(1)
        }
    }
}

/// The rows on the theme, with a line between sections. The arrows move between them, Return picks and
/// Escape closes.
private struct DropdownList<Content: View, Row: View>: View {
    let content: Content
    let isCurrent: (Subview) -> Bool
    @ViewBuilder let row: (Subview) -> Row
    @Environment(\.palette) private var palette
    @FocusState private var focused: Subview.ID?

    var body: some View {
        Group(sections: content) { sections in
            let rows = sections.flatMap { Array($0.content) }
            let list = VStack(alignment: .leading, spacing: 2) {
                ForEach(sections) { section in
                    if section.id != sections.first?.id {
                        Rectangle().fill(palette.title.opacity(0.12)).frame(height: 1).padding(Spacing.xs)
                    }
                    if !section.header.isEmpty {
                        section.header
                            .font(.szMeta)
                            .foregroundStyle(.szSecondary)
                            .padding(.horizontal, Spacing.s)
                            .padding(.top, Spacing.xs)
                    }
                    ForEach(section.content) { row($0).focused($focused, equals: $0.id) }
                }
            }
            .padding(Spacing.s)
            ViewThatFits(in: .vertical) {
                list
                ScrollView { list }
            }
            .frame(minWidth: 180, maxHeight: 440)
            .fixedSize(horizontal: true, vertical: false)
            .onMoveCommand { direction in
                guard direction == .up || direction == .down else { return }
                let current = rows.firstIndex { $0.id == focused } ?? -1
                let next = current + (direction == .down ? 1 : -1)
                if rows.indices.contains(next) { focused = rows[next].id }
            }
            .onAppear { focused = (rows.first(where: isCurrent) ?? rows.first)?.id }
        }
        .font(.szBody)
        .foregroundStyle(palette.title)
        // Past the edges, so the popover's own arrow takes the same colour.
        .background(palette.field.padding(-80))
    }
}

private struct DropdownRowStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @State private var isHovering = false
        @FocusState private var isFocused: Bool
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .modifier(DropdownRowLook(isHighlighted: isHovering || isFocused))
                .foregroundStyle(
                    configuration.role == .destructive
                        ? AnyShapeStyle(Color.szDestructive) : AnyShapeStyle(.foreground)
                )
                .opacity(enabled ? 1 : 0.48)
                .onHover { isHovering = $0 }
                .onTapGesture { configuration.trigger() }
                .focusable()
                .focused($isFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.return, .space]) { _ in
                    configuration.trigger()
                    return .handled
                }
        }
    }
}

/// A row that can be on, such as a filter: it stays open so several can be picked.
private struct DropdownCheckStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @State private var isHovering = false
        @FocusState private var isFocused: Bool

        var body: some View {
            CheckedRow(isOn: configuration.isOn) { configuration.label }
                .modifier(DropdownRowLook(isHighlighted: isHovering || isFocused))
                .onHover { isHovering = $0 }
                .onTapGesture { configuration.isOn.toggle() }
                .focusable()
                .focused($isFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.return, .space]) { _ in
                    configuration.isOn.toggle()
                    return .handled
                }
                .accessibilityRepresentation {
                    Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
                }
        }
    }
}

private struct DropdownRowLook: ViewModifier {
    let isHighlighted: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Spacing.s)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(isHighlighted ? palette.sidebarSelected : .clear, in: .rect(cornerRadius: 7))
            .contentShape(.rect)
    }
}
