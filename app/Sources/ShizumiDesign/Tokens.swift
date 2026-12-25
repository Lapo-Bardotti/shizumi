import AppKit
import SwiftUI

/// Spatial scale on a 4 pt grid.
public enum Spacing {
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
}

/// Moderate corners for content; native controls keep the radius the system gives them.
public enum Radius {
    public static let control: CGFloat = 6
    public static let card: CGFloat = 10
    public static let panel: CGFloat = 14
}

extension Font {
    /// The greeting and the page titles are set in Zen Maru Gothic, the Shizumi logotype face; everything else stays in SF. Without the font installed they fall back to SF Rounded.
    public static let szGreeting = Font.brand(size: 42)
    public static let szPageTitle = Font.brand(size: 28)
    public static let szSection = Font.system(size: 17, weight: .semibold)
    public static let szHomeTitle = Font.system(size: 20, weight: .semibold)
    public static let szNavigation = Font.system(size: 15)
    public static let szBody = Font.system(size: 14)
    public static let szMeta = Font.system(size: 12)
    /// Tabular digits so dates and amounts line up in columns.
    public static let szMetric = Font.system(size: 22, weight: .semibold).monospacedDigit()
}

extension ShapeStyle where Self == Color {
    /// Secondary text, in the warm stone of the palette. The system's secondary label measures 3.95:1 on a white
    /// background in light mode, under the 4.5:1 small text needs (WCAG AA); this one passes in light and in dark.
    public static var szSecondary: Color { Color(nsColor: .szSecondaryText) }
}

extension NSColor {
    static let szSecondaryText = NSColor(name: nil) { appearance in
        let match = appearance.bestMatch(from: [
            .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
        ])
        return switch match {
        // Shizumi "pedra": 5.3:1 on the light paper, 6.6:1 on the dark one.
        case .darkAqua: NSColor(srgbRed: 0xA3 / 255, green: 0x9E / 255, blue: 0x90 / 255, alpha: 1)
        // With Increase Contrast on, secondary text is drawn as primary.
        case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua: .labelColor
        default: NSColor(srgbRed: 0x6E / 255, green: 0x67 / 255, blue: 0x5A / 255, alpha: 1)
        }
    }
}
