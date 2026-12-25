import SwiftUI

/// One of the choices in a `SZMenu` or a `szDialog`: closes it, then runs the action.
/// The button closes it itself, not its style, because VoiceOver runs a button's action without the style.
public struct SZChoice: View {
    private let title: String
    private let role: ButtonRole?
    private let action: () -> Void
    @Environment(\.closeChoices) private var close

    public init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void = {}) {
        self.title = title
        self.role = role
        self.action = action
    }

    public var body: some View {
        Button(title, role: role) {
            close()
            action()
        }
    }
}

private struct CloseChoicesKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    var closeChoices: @MainActor () -> Void {
        get { self[CloseChoicesKey.self] }
        set { self[CloseChoicesKey.self] = newValue }
    }
}
