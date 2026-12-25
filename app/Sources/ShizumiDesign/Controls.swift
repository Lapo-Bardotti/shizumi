import SwiftUI

/// Actions keep their keyboard shortcuts, roles and accessibility semantics.
public struct SZActionStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled
    @Environment(\.keyboardShortcut) private var shortcut
    @Environment(\.colorSchemeContrast) private var contrast
    private let prominent: Bool

    public init(prominent: Bool = false) { self.prominent = prominent }

    public func makeBody(configuration: Configuration) -> some View {
        let small = size == .small || size == .mini
        let primary = prominent || shortcut == .defaultAction
        let destructive = configuration.role == .destructive
        let shape = RoundedRectangle(cornerRadius: small ? 8 : Radius.card, style: .continuous)
        // The primary action is the moss of the palette, with its own ink on top.
        let ink = palette.onAccent
        let fill = palette.accent
        configuration.label
            .font(small ? .szMeta.weight(.medium) : .system(size: 13, weight: .medium))
            .foregroundStyle(
                destructive ? .szDestructive : primary ? ink : palette.title
            )
            .padding(.horizontal, small ? Spacing.s : Spacing.m)
            .frame(minHeight: small ? 26 : 32)
            .background(primary && !destructive ? fill : palette.field, in: shape)
            .overlay {
                shape.strokeBorder(palette.title.opacity(contrast == .increased ? 0.65 : 0.12))
            }
            .contentShape(shape)
            .modifier(ActionHover(shape: shape))
            .opacity(!enabled ? 0.48 : configuration.isPressed ? 0.72 : 1)
            .motion(Motion.feedback, value: configuration.isPressed)
    }
}

public struct SZInputStyle: TextFieldStyle {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool

    public init() {}

    public func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .focused($focused)
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, 6)
            .background(palette.field, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        focused ? palette.accent : palette.title.opacity(contrast == .increased ? 0.65 : 0.15),
                        lineWidth: focused ? 1.5 : 1
                    )
                    .allowsHitTesting(false)
            }
            .opacity(enabled ? 1 : 0.55)
    }
}

public struct SZSegments<Value: Hashable>: View {
    @Environment(\.palette) private var palette
    private let title: String
    private let values: [Value]
    private let selection: Binding<Value>
    private let label: (Value) -> String

    public init(_ title: String, values: [Value], selection: Binding<Value>, label: @escaping (Value) -> String) {
        self.title = title
        self.values = values
        self.selection = selection
        self.label = label
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { item in
                let active = selection.wrappedValue == item
                Button {
                    selection.wrappedValue = item
                } label: {
                    Text(label(item)).font(.szMeta.weight(.medium))
                        .foregroundStyle(palette.title)
                        .padding(.horizontal, Spacing.s).frame(minHeight: 24)
                        // The chosen segment is a raised piece of paper on the stone track.
                        .background(active ? palette.surface : .clear, in: .rect(cornerRadius: Radius.control))
                        .shadow(color: .black.opacity(active ? 0.07 : 0), radius: 1, y: 1)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .fixedSize()
        .padding(2)
        .background(palette.track, in: .rect(cornerRadius: Radius.control + 2))
        .motion(Motion.feedback, value: selection.wrappedValue)
        .accessibilityRepresentation {
            Picker(title, selection: selection) {
                ForEach(values, id: \.self) { item in Text(label(item)).tag(item) }
            }.pickerStyle(.segmented)
        }
    }
}

extension View {
    public func szSurface() -> some View {
        self.background(ThemeBackground())
            .textFieldStyle(SZInputStyle())
            .buttonStyle(SZActionStyle())
    }

    public func szForm() -> some View {
        self.formStyle(.grouped).scrollContentBackground(.hidden).szSurface()
    }
}

extension Color {
    /// The words of an action that erases or revokes.
    static let szDestructive = adaptive(light: Color(hex: 0x932D29), dark: Color(hex: 0xFFB3AE))
}

private struct ActionHover: ViewModifier {
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.palette) private var palette
    let shape: RoundedRectangle

    func body(content: Content) -> some View {
        content.overlay {
            shape.strokeBorder(palette.accent.opacity(enabled && hovering ? 0.65 : 0))
                .allowsHitTesting(false)
        }
        .onHover { hovering = $0 }
        .motion(Motion.feedback, value: hovering)
    }
}
