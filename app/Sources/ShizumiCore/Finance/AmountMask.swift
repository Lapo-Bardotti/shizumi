import Foundation
import ShizumiLocalization

/// Hides money amounts in free text while Finance's privacy mode is on. For display only:
/// what is stored, searched or sent to a model never changes. Knows Brazilian formats ("R$ 1.234,56",
/// "7.500", "7500,00", "7500 reais") and an amount after a currency sign; prefers hiding a count written
/// like "1.000" to showing a value. Dates, times, percentages, task numbers (#12) and plain integers stay.
public enum AmountMask {
    /// The same mark Finance shows for a hidden value.
    public static let mask = "•••"
    /// What VoiceOver says in place of the mark.
    public static let spokenMask = L("valor oculto")

    private static let pattern = try! NSRegularExpression(
        pattern: [
            // After a currency sign, any digits with separators: "R$ 1.234,56", "R$7", "US$ 1,234.56".
            #"-?(?:R\$|US\$|€|£|\$)[\s\x{00A0}\x{202F}]?-?\d(?:[\d.,]*\d)?"#,
            // Thousands grouped by dots, with optional cents: "7.500", "1.234,56". Not "07.12.2026" or a CPF.
            #"(?<![\w.,/:#])\d{1,3}(?:\.\d{3})+(?:,\d{1,2})?(?![\w]|[.,/:\-]\d|\s?%)"#,
            // Two decimals after a comma: "7500,00". Not "12,50%".
            #"(?<![\w.,/:#])\d+,\d{2}(?![\w]|[.,/:\-]\d|\s?%)"#,
            // A number followed by the currency's name: "7500 reais", "40 BRL".
            #"(?<![\w.,/:#])\d+(?:[.,]\d+)*[\s\x{00A0}]?(?:reais|real|BRL)\b"#,
        ].joined(separator: "|"), options: [.caseInsensitive])

    /// The text with every amount found replaced by `mask`. Text without amounts comes back unchanged.
    public static func hide(_ text: String) -> String {
        pattern.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text),
            withTemplate: NSRegularExpression.escapedTemplate(for: mask))
    }

    /// What VoiceOver reads for a text already masked: the mark in words, as Finance does.
    public static func spoken(_ masked: String) -> String {
        masked.replacingOccurrences(of: mask, with: spokenMask)
    }
}
