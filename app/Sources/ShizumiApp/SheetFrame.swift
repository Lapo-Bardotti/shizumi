import ShizumiDesign
import SwiftUI

/// One shared surface for task, project, schedule and financial editors.
struct SheetFrame<Content: View, Actions: View>: View {
    let title: String
    var error: String?
    var width: CGFloat = 460
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.szHomeTitle)
                .foregroundStyle(palette.title)
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .accessibilityAddTraits(.isHeader)
            Form { content }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .textFieldStyle(SZInputStyle())
            if let error {
                InlineNotice(error).padding(.horizontal, Spacing.l).padding(.bottom, Spacing.s)
            }
            HStack(spacing: Spacing.s) { actions }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.vertical, Spacing.m)
                .background(palette.sidebar)
                .overlay(alignment: .top) { Rectangle().fill(palette.keycap.opacity(0.35)).frame(height: 1) }
        }
        .frame(width: width)
        .frame(minHeight: 280)
        .buttonStyle(SZActionStyle())
        .background(ThemeBackground())
    }
}
