import AppKit
import ShizumiLocalization
import SwiftUI

/// The Shizumi stone (logo/marca-e1.png), the symbol of the brand. Painted art, so it is kept for 32 pt and up;
/// below that the flat seal is the one to use.
public struct BrandMark: View {
    private let size: CGFloat

    public init(size: CGFloat = 38) { self.size = size }

    public var body: some View {
        if let image = Self.image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .accessibilityLabel(L("Pedra Shizumi"))
        } else {
            Color.clear.frame(width: size, height: size).accessibilityHidden(true)
        }
    }

    /// From the app bundle, or from the repository on a run from the package (tests, snapshots).
    @MainActor private static let image: NSImage? = {
        let name = "shizumi-mark.png"
        let repository = URL(filePath: #filePath).appending(path: "../../../Resources/Brand").standardizedFileURL
        return [Bundle.main.resourceURL?.appending(path: name), repository.appending(path: name)]
            .compactMap { $0 }
            .lazy
            .compactMap { NSImage(contentsOf: $0) }
            .first
    }()
}

/// The logotype: the stone and the name in Zen Maru Gothic.
public struct BrandLogotype: View {
    @Environment(\.palette) private var palette
    private let showsName: Bool

    public init(showsName: Bool = true) { self.showsName = showsName }

    public var body: some View {
        HStack(spacing: Spacing.s + 2) {
            BrandMark()
            if showsName {
                Text(verbatim: "Shizumi")
                    .font(.brand(size: 22))
                    .foregroundStyle(palette.title)
                    .lineLimit(1)
                    .fixedSize()
                    .transition(.opacity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Shizumi"))
    }
}
