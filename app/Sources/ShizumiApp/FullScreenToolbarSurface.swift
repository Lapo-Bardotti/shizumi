import AppKit
import SwiftUI

/// Lets the page show through the toolbar, in a window and in full screen.
///
/// In full screen AppKit moves the toolbar to its own window above the page and paints an opaque grey
/// background there. The page is already drawn underneath, and neither `toolbarBackgroundVisibility` nor
/// `titlebarAppearsTransparent` removes that background, so this fades only the background views.
/// It also gives the floating sidebar the same gap above as below: AppKit drops the top one in full screen.
/// In a window it also centres the close, minimize and zoom buttons on the sidebar's rail.
/// Matches private AppKit classes by name; if macOS renames them, the grey band and the uneven gap
/// come back and nothing else breaks.
struct FullScreenToolbarSurface: NSViewRepresentable {
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> Probe { Probe { isFullScreen = $0 } }

    func updateNSView(_ probe: Probe, context: Context) {}

    final class Probe: NSView {
        private let onChange: (Bool) -> Void
        private var isFullScreen = false
        private var observers: [any NSObjectProtocol] = []
        /// Where each window button starts, counted from the close button.
        private var offsets: [CGFloat] = []

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            // AppKit rebuilds these views when the sidebar or the page changes, so one pass on entering is not enough.
            // It also puts the window buttons back after a resize or a slide of the sidebar, with no update after it,
            // so their own frames are watched too.
            let buttons = Self.buttons(of: window)
            offsets = buttons.map { $0.frame.minX - (buttons.first?.frame.minX ?? 0) }
            for button in buttons { button.postsFrameChangedNotifications = true }
            let sources: [(Notification.Name, NSObject)] =
                [(NSWindow.didUpdateNotification, window)] + buttons.map { (NSView.frameDidChangeNotification, $0) }
            observers = sources.map { name, object in
                NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                    // AppKit places the zoom button once more after its notification: put it back before the frame
                    // is drawn.
                    if name == NSView.frameDidChangeNotification { DispatchQueue.main.async { self?.apply() } }
                }
            }
        }

        private static func buttons(of window: NSWindow) -> [NSButton] {
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap(window.standardWindowButton)
        }

        private func apply() {
            // The close button lives in the title bar, whichever window is holding it.
            guard let window, let titlebar = window.standardWindowButton(.closeButton)?.superview else { return }
            if isFullScreen != window.styleMask.contains(.fullScreen) {
                isFullScreen.toggle()
                onChange(isFullScreen)
            }
            // Without the split view the window draws this background in a window too (an opaque band with a line
            // under it), so it is faded in both.
            let alpha: CGFloat = 0
            for view in titlebar.subviews
            where view.className == "NSTitlebarBackgroundView" && view.alphaValue != alpha {
                view.alphaValue = alpha
            }
            if isFullScreen { evenSidebarGap() } else { centerWindowButtons(in: window) }
        }

        /// AppKit starts the buttons at 18 pt, off the centre of the rail and of the icons under them. They stay at
        /// the same place with the bar open, so they do not move while it slides.
        private func centerWindowButtons(in window: NSWindow) {
            let buttons = Self.buttons(of: window)
            guard let last = buttons.last, let lastOffset = offsets.last, buttons.count == offsets.count else { return }
            let start = (SidebarView.collapsedWidth - lastOffset - last.frame.width) / 2
            for (button, offset) in zip(buttons, offsets) where abs(button.frame.minX - start - offset) > 0.5 {
                button.setFrameOrigin(NSPoint(x: start + offset, y: button.frame.minY))
            }
        }

        /// In a window AppKit sets both gaps itself, so this runs only in full screen.
        private func evenSidebarGap() {
            let splitView = Array(sequence(first: self as NSView, next: \.superview)).last { $0 is NSSplitView }
            for column in splitView?.subviews ?? [] {
                guard let panel = column.subviews.first(where: { $0.className.contains("GlassEffectView") }) else {
                    continue
                }
                let gap = panel.frame.minY
                for constraint in column.constraints
                where constraint.firstItem === column && constraint.secondItem === panel
                    && constraint.firstAttribute == .top && constraint.secondAttribute == .top
                    && constraint.constant != -gap
                {
                    constraint.constant = -gap
                }
            }
        }
    }
}

/// Fades what scrolls under the toolbar in full screen. In a window the system does it, but its effect belongs
/// to the toolbar it can reach, and in full screen that toolbar is in another window.
struct FullScreenToolbarFade: ViewModifier {
    @Environment(\.isFullScreen) private var isFullScreen

    func body(content: Content) -> some View {
        content.mask {
            GeometryReader { proxy in
                VStack(spacing: 0) {
                    if isFullScreen {
                        LinearGradient(
                            stops: [.init(color: .clear, location: 0.5), .init(color: .black, location: 1)],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: proxy.safeAreaInsets.top)
                    }
                    Rectangle()
                }
                .ignoresSafeArea()
            }
        }
    }
}

// Written by hand because the @Entry macro ships only with Xcode, not with the Command Line Tools.
private struct IsFullScreenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the window holding this page is in full screen.
    var isFullScreen: Bool {
        get { self[IsFullScreenKey.self] }
        set { self[IsFullScreenKey.self] = newValue }
    }
}
