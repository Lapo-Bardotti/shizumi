import Foundation

/// What the text read from a receipt suggests for a payment: amount, date, payer and the transaction's
/// identifier. The person checks and confirms; the reading only fills the form and registers nothing
/// (OCR assistido).
public struct ReceiptSuggestion: Equatable, Sendable {
    public var amountMinor: Int?
    public var day: Day?
    public var payer: String?
    public var identifier: String?

    public init(amountMinor: Int? = nil, day: Day? = nil, payer: String? = nil, identifier: String? = nil) {
        self.amountMinor = amountMinor
        self.day = day
        self.payer = payer
        self.identifier = identifier
    }

    public var isEmpty: Bool { amountMinor == nil && day == nil && payer == nil && identifier == nil }
}

public enum ReceiptText {
    private static let keywords = ["valor", "total", "pago", "pagamento", "transferido", "recebido", "quantia"]
    private static let months = [
        "jan": 1, "fev": 2, "mar": 3, "abr": 4, "mai": 5, "jun": 6, "jul": 7, "ago": 8, "set": 9, "out": 10,
        "nov": 11, "dez": 12,
    ]

    /// Reads lines in Brazilian format. The amount on a line that names a value ("Valor", "Total pago")
    /// wins, or a bare amount on the next line; otherwise the largest amount. The first full date is taken.
    public static func suggest(_ lines: [String], currency: Currency = .brl) -> ReceiptSuggestion {
        var mapping = ImportMapping(currency: currency)
        mapping.decimalComma = true
        let pattern = #"-?\d{1,3}(?:\.\d{3})*,\d{2}|-?\d+,\d{2}"#
        func amounts(_ line: String) -> [Int] {
            matches(pattern, in: line).compactMap { mapping.amount($0) }.filter { $0 > 0 }
        }
        var chosen: Int?
        for (index, line) in lines.enumerated() where chosen == nil {
            let folded = ImportMapping.fold(line)
            guard keywords.contains(where: folded.contains) else { continue }
            // The next line counts only when it holds nothing but the amount ("R$ 1.250,00").
            let next = index + 1 < lines.count ? lines[index + 1] : ""
            let bare = next.filter(\.isLetter).uppercased().allSatisfy { $0 == "R" }
            chosen = amounts(line).first ?? (bare ? amounts(next).first : nil)
        }
        let amount = chosen ?? lines.flatMap(amounts).max()
        return ReceiptSuggestion(
            amountMinor: amount, day: lines.lazy.compactMap(day).first, payer: labeled(payerLabels, in: lines),
            identifier: labeled(identifierLabels, in: lines))
    }

    private static let payerLabels = ["nome do pagador", "pagador", "remetente", "quem pagou", "de"]
    private static let identifierLabels = [
        "id da transacao", "id transacao", "identificador", "codigo de autenticacao", "autenticacao",
    ]

    /// The value after a label: "Pagador: Ana Souza" on one line, or "Pagador" alone with the value on the
    /// next line. Labels are compared without case and accents.
    static func labeled(_ labels: [String], in lines: [String]) -> String? {
        for (index, line) in lines.enumerated() {
            let folded = ImportMapping.fold(line)
            guard let label = labels.first(where: { folded == $0 || folded.hasPrefix($0 + ":") }) else { continue }
            let rest = line.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            let value = (folded == label && index + 1 < lines.count ? lines[index + 1] : rest)
                .trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { return value }
        }
        return nil
    }

    static func day(_ line: String) -> Day? {
        var mapping = ImportMapping()
        mapping.dateFormat = .dayMonthYear
        if let numeric = matches(#"\b\d{1,2}/\d{1,2}/\d{2,4}\b"#, in: line).first, let day = mapping.day(numeric) {
            return day
        }
        let folded = ImportMapping.fold(line)
        for found in matches(#"\b\d{1,2}(?: de)? [a-z]{3}[a-z]*\.?(?: de)? \d{4}\b"#, in: folded) {
            let words = found.replacingOccurrences(of: " de ", with: " ").split(separator: " ")
            guard words.count == 3, let month = months[String(words[1].prefix(3))] else { continue }
            if let day = mapping.day("\(words[0])/\(month)/\(words[2])") { return day }
        }
        return nil
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }
}
