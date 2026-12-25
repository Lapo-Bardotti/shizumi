import SwiftUI

/// Motion tokens. Durations are design parameters, not measured targets.
public enum Motion {
    /// Hover, press, focus, selection: 80 to 120 ms.
    public static let feedback = Animation.easeOut(duration: 0.10)
    /// Checkbox, badge, count: 120 to 180 ms.
    public static let micro = Animation.easeOut(duration: 0.15)
    /// List and board content, tabs, group expansion: 180 to 260 ms.
    public static let content = Animation.easeInOut(duration: 0.22)
    /// Sidebar, inspector, assistant and layout changes: 220 to 320 ms.
    public static let structural = Animation.easeInOut(duration: 0.27)
    /// A destination's page coming in: content transition, ease-out because it is an entrance.
    public static let page = Animation.easeOut(duration: 0.26)
    /// Direct manipulation. Damped, no visible bounce.
    public static let manipulation = Animation.spring(response: 0.30, dampingFraction: 0.86)

    /// What replaces any spatial animation under Reduce Motion: a short fade, never movement.
    public static let reduced = Animation.linear(duration: 0.08)

    /// the macOS setting and the in-app option add up, so either one on reduces motion.
    public static func isReduced(system: Bool, app: Bool) -> Bool { system || app }

    /// The animation to run for a token once Reduce Motion is known.
    public static func resolved(_ animation: Animation, reduced: Bool) -> Animation {
        reduced ? Self.reduced : animation
    }
}

// Written by hand because the @Entry macro ships only with Xcode, not with the Command Line Tools.
private struct PrefersReducedMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The in-app "Reduzir movimento" option. The app sets it once at the root of each window.
    public var prefersReducedMotion: Bool {
        get { self[PrefersReducedMotionKey.self] }
        set { self[PrefersReducedMotionKey.self] = newValue }
    }
}

/// The one place that reads Reduce Motion: true when the macOS setting or the in-app option is on.
/// Views use it instead of `accessibilityReduceMotion`, so the in-app option reaches them too.
@propertyWrapper
public struct ReducedMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    @Environment(\.prefersReducedMotion) private var app

    public init() {}

    public var wrappedValue: Bool { Motion.isReduced(system: system, app: app) }
}

private struct MotionModifier<Value: Equatable>: ViewModifier {
    @ReducedMotion private var reduceMotion
    let animation: Animation
    let value: Value

    func body(content: Content) -> some View {
        content.animation(Motion.resolved(animation, reduced: reduceMotion), value: value)
    }
}

extension View {
    /// Animates changes of `value` with a motion token, honoring Reduce Motion in one place.
    public func motion<Value: Equatable>(_ animation: Animation, value: Value) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }
}

/// A page fading in and rising a few points as it appears; only the fade under Reduce Motion.
/// The page is usable at once: the entrance never delays input and is not replayed on updates.
private struct PageEntrance: ViewModifier {
    @ReducedMotion private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .scaleEffect(shown || reduceMotion ? 1 : 0.985, anchor: .top)
            .onAppear {
                withAnimation(Motion.resolved(Motion.page, reduced: reduceMotion)) { shown = true }
            }
    }
}

extension View {
    /// Plays the page entrance once when this view appears (content transition).
    public func pageEntrance() -> some View {
        modifier(PageEntrance())
    }
}
