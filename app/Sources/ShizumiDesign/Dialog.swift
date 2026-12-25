import SwiftUI

extension View {
    /// A question or a notice on the theme, in place of the system alert. Its buttons are `SZChoice`s.
    /// The one with the `.cancel` role answers to Escape.
    public func szDialog(
        _ title: String, isPresented: Binding<Bool>, @ViewBuilder actions: @escaping () -> some View,
        @ViewBuilder message: @escaping () -> some View
    ) -> some View {
        sheet(isPresented: isPresented) {
            SZDialog(title: title, isPresented: isPresented, actions: actions(), message: message())
        }
    }
}

private struct SZDialog<Actions: View, Message: View>: View {
    let title: String
    @Binding var isPresented: Bool
    let actions: Actions
    let message: Message
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(title)
                .font(.szHomeTitle)
                .foregroundStyle(palette.title)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Spacing.m) { message }
                .font(.szBody)
                .foregroundStyle(.szSecondary)
                .textFieldStyle(SZInputStyle())
            HStack(spacing: Spacing.s) {
                Spacer()
                actions
                    .buttonStyle(DialogButtonStyle())
                    .environment(\.closeChoices) { isPresented = false }
            }
            .padding(.top, Spacing.s)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(Spacing.xl)
        .frame(width: 420)
        .background(ThemeBackground())
    }
}

private struct DialogButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let button = Button(configuration).buttonStyle(SZActionStyle(prominent: configuration.role == nil))
        if configuration.role == .cancel {
            button.keyboardShortcut(.cancelAction)
        } else {
            button
        }
    }
}
