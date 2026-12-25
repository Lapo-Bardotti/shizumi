import CoreText
import Foundation
import SwiftUI

/// Zen Maru Gothic, the face of the Shizumi logotype, greeting and page titles (SIL Open Font License, the
/// license sits beside the files). Only a subset ships: Latin, Portuguese accents and the kanji 静み.
public enum BrandFont {
    public static let bold = "ZenMaruGothic-Bold"
    public static let medium = "ZenMaruGothic-Medium"
    static let files = ["ZenMaruGothic-700.ttf", "ZenMaruGothic-500.ttf"]

    /// Makes the faces available to this process. The app bundle has them flat in Resources; a run from the
    /// package (tests, snapshots) finds them in the repository. Safe to call more than once.
    public static func register() { _ = registration }

    private static let registration: Void = {
        let resources = Bundle.main.resourceURL
        let repository = URL(filePath: #filePath).appending(path: "../../../Resources/Fonts").standardizedFileURL
        for file in files {
            let url = [resources?.appending(path: file), repository.appending(path: file)]
                .compactMap { $0 }
                .first { FileManager.default.fileExists(atPath: $0.path) }
            if let url { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
        }
    }()
}

extension Font {
    /// The brand face at a size that follows the person's text size, like the system styles.
    public static func brand(size: CGFloat, weight: BrandWeight = .bold) -> Font {
        .custom(weight == .bold ? BrandFont.bold : BrandFont.medium, size: size, relativeTo: .largeTitle)
    }

    public enum BrandWeight: Sendable { case bold, medium }
}
