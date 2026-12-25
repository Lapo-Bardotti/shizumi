import AppKit
import SwiftUI

/// The app's colour themes. Light and dark are the Shizumi "pedra e musgo" palette (stone and moss):
/// warm paper and stone, with moss as the only accent, under 5% of the screen. Forest is the dark green look the
/// person picks by name.
public struct Palette: Equatable, Sendable {
    public var name: String
    /// The window behind every destination ("papel"), and the colour the Home landscape fades into.
    public var background: Color
    /// Cards, fields and the sidebar ("superfície").
    public var surface: Color
    public var sidebar: Color
    /// Fill of the active row: sidebar item, menu item ("musgo-suave").
    public var sidebarSelected: Color
    public var sidebarFooter: Color
    /// Lines and dividers ("pedra-clara").
    public var divider: Color
    /// Fill of fields on the background, like the Home command bar.
    public var field: Color
    public var keycap: Color
    /// The soft lane behind a column of cards on the board.
    public var lane: Color
    /// Main text ("tinta").
    public var title: Color
    /// Supporting text and icons ("pedra").
    public var secondary: Color
    /// The one accent ("musgo"): primary button, active item, focus.
    public var accent: Color
    /// Text and icons on top of the accent ("sobre-musgo").
    public var onAccent: Color
    public var track: Color
    public var blockBlue: Color
    public var blockGreen: Color
    public var dotBlue: Color
    public var dotGreen: Color
    public var ok: Color
    public var alert: Color

    /// Shizumi light: paper, stone and moss.
    public static let paper = Palette(
        name: "paper",
        background: Color(hex: 0xF7F6F1), surface: Color(hex: 0xFDFDFA), sidebar: Color(hex: 0xFDFDFA),
        sidebarSelected: Color(hex: 0xE6EAD6), sidebarFooter: Color(hex: 0xF7F6F1), divider: Color(hex: 0xE3DFD3),
        field: Color(hex: 0xFDFDFA), keycap: Color(hex: 0xE3DFD3), lane: Color(hex: 0xEFEDE6),
        title: Color(hex: 0x33322E), secondary: Color(hex: 0x6E675A),
        // Moss on paper measures 4.9:1, enough for text and controls; paper on moss the same.
        accent: Color(hex: 0x5F7233), onAccent: Color(hex: 0xFDFDFA), track: Color(hex: 0xECE9E0),
        blockBlue: Color(hex: 0xE6EAD6), blockGreen: Color(hex: 0xECE9E0), dotBlue: Color(hex: 0x5F7233),
        dotGreen: Color(hex: 0x6E675A), ok: Color(hex: 0x5F7233), alert: Color(hex: 0xB0453A))

    /// Shizumi dark: the same stone by night, with a lighter moss.
    public static let paperNight = Palette(
        name: "paperNight",
        background: Color(hex: 0x1D1E1C), surface: Color(hex: 0x262724), sidebar: Color(hex: 0x262724),
        sidebarSelected: Color(hex: 0x2C3222), sidebarFooter: Color(hex: 0x1D1E1C), divider: Color(hex: 0x3A3A35),
        field: Color(hex: 0x262724), keycap: Color(hex: 0x3A3A35), lane: Color(hex: 0x242522),
        title: Color(hex: 0xECEBE4), secondary: Color(hex: 0xA39E90), accent: Color(hex: 0xB0C26A),
        onAccent: Color(hex: 0x1D1E1C), track: Color(hex: 0x33342F), blockBlue: Color(hex: 0x2C3222),
        blockGreen: Color(hex: 0x30312C), dotBlue: Color(hex: 0xB0C26A), dotGreen: Color(hex: 0xA39E90),
        ok: Color(hex: 0xB0C26A), alert: Color(hex: 0xE3877F))

    public static let forest = Palette(
        name: "forest",
        background: Color(hex: 0x37524E), surface: Color(hex: 0x435D59), sidebar: Color(hex: 0x435D59),
        sidebarSelected: Color(hex: 0x728981), sidebarFooter: Color(hex: 0x57706A), divider: Color(hex: 0x4B635F),
        field: Color(hex: 0x536D68), keycap: Color(hex: 0x6D837D), lane: Color(hex: 0x3F5A56),
        title: Color(hex: 0xFDFDF9), secondary: Color(hex: 0xCED5D0), accent: Color(hex: 0xB9D2BD),
        onAccent: Color(hex: 0x1F2E2B), track: Color(hex: 0x5A736E), blockBlue: Color(hex: 0x617A75),
        blockGreen: Color(hex: 0x7A9487), dotBlue: Color(hex: 0xC6DBC8), dotGreen: Color(hex: 0x97C2A5),
        ok: Color(hex: 0xB8DAC0), alert: Color(hex: 0xE28C84))

    /// Paper in light mode and its night in dark mode, switching with the window's appearance by itself.
    public static let standard: Palette = {
        let paths: [WritableKeyPath<Palette, Color>] = [
            \.background, \.surface, \.sidebar, \.sidebarSelected, \.sidebarFooter, \.divider, \.field, \.keycap,
            \.lane, \.title, \.secondary, \.accent, \.onAccent, \.track, \.blockBlue, \.blockGreen, \.dotBlue,
            \.dotGreen, \.ok, \.alert,
        ]
        var palette = Palette.paper
        palette.name = "standard"
        for path in paths {
            palette[keyPath: path] = .adaptive(light: paper[keyPath: path], dark: paperNight[keyPath: path])
        }
        return palette
    }()
}

extension Color {
    /// One colour for the light appearance and another for the dark, resolved by AppKit when drawn.
    static func adaptive(light: Color, dark: Color) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
            })
    }

    /// An sRGB colour from 0xRRGGBB, the form the reference measurements use.
    public init(hex: UInt32) {
        self.init(
            .sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette.standard
}

extension EnvironmentValues {
    /// The theme in effect, set once at the root of each window.
    public var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// The theme's window colour, edge to edge, behind a destination.
public struct ThemeBackground: View {
    @Environment(\.palette) private var palette

    public init() {}

    public var body: some View {
        palette.background.ignoresSafeArea()
    }
}
