import Foundation

/// The interface language. The code is written in Portuguese, so Portuguese is the key of every text and
/// English comes from `English.table`. A text missing from the table shows in Portuguese, never blank.
public enum AppLanguage: String, Sendable, CaseIterable {
    case portuguese = "pt-BR"
    case english = "en"

    /// Read once at launch from the macOS language list, which also holds the per-app choice in
    /// System Settings > General > Language & Region. Portuguese for any Portuguese, English for the rest.
    /// `POS_LANGUAGE=en` or `pt-BR` in the environment wins, for screenshots. Tests run in Portuguese,
    /// the language their expected texts are written in, unless they set `POS_LANGUAGE` themselves.
    public static let current: AppLanguage = {
        let process = ProcessInfo.processInfo
        if let forced = process.environment["POS_LANGUAGE"], !forced.isEmpty { return AppLanguage(code: forced) }
        if process.processName == "xctest" || process.processName.hasPrefix("swiftpm-testing-helper")
            || process.environment["XCTestConfigurationFilePath"] != nil
        {
            return .portuguese
        }
        return AppLanguage(code: Locale.preferredLanguages.first ?? "en")
    }()

    public init(code: String) {
        self = code.lowercased().hasPrefix("pt") ? .portuguese : .english
    }
}

/// The text in the interface language. `portuguese` is the text as written in the code.
// swift-format-ignore: AlwaysUseLowerCamelCase
public func L(_ portuguese: String) -> String {
    switch AppLanguage.current {
    case .portuguese: portuguese
    case .english: English.table[portuguese] ?? portuguese
    }
}

/// A text with values: `{1}`, `{2}`… in the template take the arguments in order, so a translation may move them.
// swift-format-ignore: AlwaysUseLowerCamelCase
public func L(_ template: String, _ arguments: Any...) -> String {
    var text = L(template)
    for (index, argument) in arguments.enumerated() {
        text = text.replacingOccurrences(of: "{\(index + 1)}", with: "\(argument)")
    }
    return text
}

/// English texts by their Portuguese original. Kept as tab-separated lines rather than a dictionary literal,
/// which would cost the compiler minutes to type-check at this size.
enum English {
    static let table: [String: String] = {
        var table: [String: String] = [:]
        for chunk in chunks {
            for line in chunk.split(separator: "\n", omittingEmptySubsequences: true) {
                let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                table[unescape(parts[0])] = unescape(parts[1])
            }
        }
        return table
    }()

    /// The table files write a line break as \n, a tab as \t and a quote as \", as in the Swift source.
    private static func unescape(_ text: Substring) -> String {
        guard text.contains("\\") else { return String(text) }
        var result = ""
        var iterator = text.makeIterator()
        while let character = iterator.next() {
            guard character == "\\", let next = iterator.next() else {
                result.append(character)
                continue
            }
            switch next {
            case "n": result.append("\n")
            case "t": result.append("\t")
            default: result.append(next)
            }
        }
        return result
    }
}
