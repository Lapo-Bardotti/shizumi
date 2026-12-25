import Foundation

/// Rows of a CSV file, as text. Quotes, doubled quotes inside them and line breaks inside quotes are
/// kept; the separator is whichever of `;`, `,` and tab splits the first line into the most columns.
public enum CSVTable {
    public static func parse(_ text: String) -> [[String]] {
        let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let separator: Character =
            [";", ",", "\t"].max { columns(first, $0) < columns(first, $1) } ?? ";"
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = Array(text)
        chars.append("\n")
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if quoted {
                if char == "\"" {
                    if index + 1 < chars.count, chars[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(char)
                }
            } else if char == "\"", field.isEmpty {
                quoted = true
            } else if char == separator {
                row.append(field)
                field = ""
            } else if char == "\n" || char == "\r" || char == "\r\n" {
                if char == "\r", index + 1 < chars.count, chars[index + 1] == "\n" { index += 1 }
                row.append(field)
                field = ""
                if row.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { rows.append(row) }
                row = []
            } else {
                field.append(char)
            }
            index += 1
        }
        return rows
    }

    static func columns(_ line: String, _ separator: Character) -> Int {
        var count = 1
        var quoted = false
        for char in line {
            if char == "\"" { quoted.toggle() } else if char == separator, !quoted { count += 1 }
        }
        return count
    }
}

/// Which column holds what, and how dates and amounts are written in the file.
public struct ImportMapping: Equatable, Sendable {
    public enum DateFormat: String, Sendable, CaseIterable {
        case dayMonthYear, yearMonthDay, monthDayYear
    }

    public var hasHeader = true
    public var dateColumn: Int?
    public var amountColumn: Int?
    public var descriptionColumn: Int?
    public var accountColumn: Int?
    public var dateFormat = DateFormat.dayMonthYear
    /// "1.234,56" when true, "1,234.56" when false.
    public var decimalComma = true
    public var currency: Currency

    public init(currency: Currency = .brl) {
        self.currency = currency
    }

    public var isComplete: Bool { dateColumn != nil && amountColumn != nil && descriptionColumn != nil }

    /// A first guess from the header names and the first rows. The person confirms or changes it.
    public static func guess(_ table: [[String]], currency: Currency = .brl) -> ImportMapping {
        var mapping = ImportMapping(currency: currency)
        let header = (table.first ?? []).map(Self.fold)
        func column(_ words: [String]) -> Int? { header.firstIndex { name in words.contains { name.contains($0) } } }
        mapping.dateColumn = column(["data", "date", "dia"])
        mapping.amountColumn = column(["valor", "amount", "value", "montante", "quantia"])
        mapping.descriptionColumn = column(["descri", "histor", "memo", "lancamento", "detalhe", "title", "titulo"])
        mapping.accountColumn = column(["conta", "account", "banco"])
        mapping.hasHeader = mapping.dateColumn != nil || mapping.amountColumn != nil
        let body = mapping.hasHeader ? Array(table.dropFirst()) : table
        if let column = mapping.amountColumn {
            let samples = body.prefix(20).compactMap { $0.indices.contains(column) ? $0[column] : nil }
            let comma = samples.filter { $0.range(of: #",\d{1,2}\s*-?\)?$"#, options: .regularExpression) != nil }
            let dot = samples.filter { $0.range(of: #"\.\d{1,2}\s*-?\)?$"#, options: .regularExpression) != nil }
            mapping.decimalComma = comma.count >= dot.count
        }
        if let column = mapping.dateColumn,
            let sample = body.first(where: { $0.indices.contains(column) })?[column],
            sample.range(of: #"^\s*\d{4}[-/.]"#, options: .regularExpression) != nil
        {
            mapping.dateFormat = .yearMonthDay
        }
        return mapping
    }

    /// Lowercase, without accents and spaces at the ends: how names and descriptions are compared.
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A signed amount in minor units, read without floating point. "R$ -1.234,56", "(80,00)" and
    /// "45,90-" are all understood. More decimal digits than the currency has is refused.
    public func amount(_ text: String) -> Int? {
        var kept = text.filter { $0.isNumber || $0 == "," || $0 == "." || $0 == "-" || $0 == "(" || $0 == ")" }
        let negative = kept.contains("-") || (kept.hasPrefix("(") && kept.hasSuffix(")"))
        kept.removeAll { $0 == "-" || $0 == "(" || $0 == ")" }
        let decimal: Character = decimalComma ? "," : "."
        let thousands: Character = decimalComma ? "." : ","
        kept.removeAll { $0 == thousands }
        let parts = kept.split(separator: decimal, omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.contains(",") && !$0.contains(".") }) else {
            return nil
        }
        let digits = currency.minorDigits
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= digits, !(parts[0].isEmpty && fraction.isEmpty) else { return nil }
        let whole = parts[0].isEmpty ? "0" : String(parts[0])
        guard let value = Int(whole + fraction + String(repeating: "0", count: digits - fraction.count)) else {
            return nil
        }
        return negative ? -value : value
    }

    public func day(_ text: String) -> Day? {
        let numbers = text.split { !$0.isNumber }.compactMap { Int($0) }
        guard numbers.count >= 3 else { return nil }
        let (year, month, day): (Int, Int, Int) =
            switch dateFormat {
            case .dayMonthYear: (numbers[2], numbers[1], numbers[0])
            case .yearMonthDay: (numbers[0], numbers[1], numbers[2])
            case .monthDayYear: (numbers[2], numbers[0], numbers[1])
            }
        let fullYear = year < 100 ? 2000 + year : year
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let candidate = Day.civil(monthIndex: fullYear * 12 + month - 1, day: day)
        // A day the month does not have is a mistake in the file, not the last day of the month.
        return candidate.dayOfMonth == day ? candidate : nil
    }
}

/// One row of the file as it would be imported, with what happens to it.
public struct ImportLine: Identifiable, Equatable, Sendable {
    public enum Destination: String, Sendable, CaseIterable {
        case income, expense, ownTransfer, contribution, skip
    }

    public enum Problem: String, Equatable, Sendable {
        case date, amount, zero
    }

    /// Position of the row in the file, header excluded.
    public var id: Int
    public var day: Day?
    /// Signed: income is positive, money that left is negative.
    public var amountMinor: Int
    public var currency: Currency
    public var description: String
    public var account: String
    /// The same row in the same file always gets the same key, so importing a file twice adds nothing.
    public var key: String
    public var problem: Problem?
    public var isDuplicate: Bool
    public var destination: Destination
    /// The open charge the person chose for this income to settle. Never filled by the app.
    public var match: Receivable.ID? = nil
    /// Open charges this income may settle, most likely first (suggested reconciliation).
    public var suggestions: [MatchSuggestion] = []
}

/// An open charge an imported income row may settle, and why it is suggested.
public struct MatchSuggestion: Equatable, Sendable {
    public var receivableID: Receivable.ID
    /// Row amount minus the open balance: zero when equal, positive when more arrived than was open.
    public var differenceMinor: Int
    /// Days from the due date to the row's date; negative when the money came early.
    public var daysFromDue: Int
    /// The client or source name found in the row's description.
    public var payer: String?
}

public enum StatementImport {
    /// Rows ready for review. Nothing is written: the person chooses what each row becomes.
    public static func preview(_ table: [[String]], mapping: ImportMapping, existingKeys: Set<String>) -> [ImportLine] {
        guard mapping.isComplete, let dateColumn = mapping.dateColumn, let amountColumn = mapping.amountColumn,
            let descriptionColumn = mapping.descriptionColumn
        else { return [] }
        let body = mapping.hasHeader ? Array(table.dropFirst()) : table
        var seen: [String: Int] = [:]
        return body.enumerated().map { index, row in
            func cell(_ column: Int?) -> String {
                guard let column, row.indices.contains(column) else { return "" }
                return row[column].trimmingCharacters(in: .whitespaces)
            }
            let day = mapping.day(cell(dateColumn))
            let amount = mapping.amount(cell(amountColumn))
            let description = cell(descriptionColumn)
            let account = cell(mapping.accountColumn)
            let problem: ImportLine.Problem? =
                day == nil ? .date : amount == nil ? .amount : amount == 0 ? .zero : nil
            // Two identical rows in one statement (two equal coffees on one day) are both real; the
            // occurrence number keeps them apart and still matches them on a second import.
            let base = [
                day?.iso ?? "", String(amount ?? 0), ImportMapping.fold(description), ImportMapping.fold(account),
            ].joined(separator: "|")
            let occurrence = seen[base, default: 0]
            seen[base] = occurrence + 1
            let key = "csv:\(base)#\(occurrence)"
            let duplicate = existingKeys.contains(key)
            let destination: ImportLine.Destination =
                problem != nil || duplicate ? .skip : (amount ?? 0) > 0 ? .income : .expense
            return ImportLine(
                id: index, day: day, amountMinor: amount ?? 0, currency: mapping.currency, description: description,
                account: account, key: key, problem: problem, isDuplicate: duplicate, destination: destination)
        }
    }

    /// Fills the suggestions of each readable income row. Nothing is chosen: `match` stays as it was.
    public static func suggestMatches(
        _ lines: [ImportLine], open rows: [ReceivableRow], payer: (FinancialSource) -> String = \.clientName
    ) -> [ImportLine] {
        lines.map { line in
            var line = line
            line.suggestions =
                line.problem == nil && !line.isDuplicate
                ? Reconciliation.suggestions(for: line, open: rows, payer: payer) : []
            return line
        }
    }
}

/// Suggested reconciliation: which open charges an income from a statement may settle.
public enum Reconciliation {
    /// Words that name no one in particular: company suffixes and how banks label a transfer.
    static let noise: Set<String> = ["ltda", "eireli", "epp", "cia", "inc", "llc", "pix", "ted", "doc", "recebido"]

    /// Open charges in the row's currency whose balance is equal to the amount or within
    /// `tolerancePercent` of it, due within `days` of the row's date. Ranked by how many strong signs
    /// agree (equal amount, payer named in the description), then by the smaller difference, then by the
    /// closer due date.
    public static func suggestions(
        for line: ImportLine, open rows: [ReceivableRow], payer: (FinancialSource) -> String = \.clientName,
        tolerancePercent: Int = 2, days: Int = 10
    ) -> [MatchSuggestion] {
        guard line.amountMinor > 0, let day = line.day else { return [] }
        let described = Set(words(line.description))
        let found = rows.compactMap { row -> MatchSuggestion? in
            let balance = row.balanceMinor
            let difference = line.amountMinor - balance
            let distance = row.receivable.dueDay.distance(to: day)
            guard balance > 0, row.status.phase != .canceled, row.receivable.canceledAt == nil,
                row.receivable.currency == line.currency, abs(difference) * 100 <= balance * tolerancePercent,
                abs(distance) <= days
            else { return nil }
            let names = row.source.map { [payer($0), $0.name] } ?? []
            let named = names.first { !Set(words($0)).isDisjoint(with: described) }
            return MatchSuggestion(
                receivableID: row.id, differenceMinor: difference, daysFromDue: distance, payer: named)
        }
        func signs(_ match: MatchSuggestion) -> Int {
            (match.differenceMinor == 0 ? 1 : 0) + (match.payer == nil ? 0 : 1)
        }
        return found.sorted { left, right in
            if signs(left) != signs(right) { return signs(left) > signs(right) }
            if abs(left.differenceMinor) != abs(right.differenceMinor) {
                return abs(left.differenceMinor) < abs(right.differenceMinor)
            }
            return abs(left.daysFromDue) < abs(right.daysFromDue)
        }
    }

    /// Folded words of three letters or more that can tell one payer from another.
    static func words(_ text: String) -> [String] {
        ImportMapping.fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count >= 3 && !noise.contains($0) }
    }
}

/// OFX statements (the SGML 1.x and the XML 2.x forms) turned into the same table a CSV gives, so one
/// review and one dedup serve both. Only posted transactions are read; balances and bank IDs are not.
public enum OFXStatement {
    public static func parse(_ text: String) -> (table: [[String]], mapping: ImportMapping)? {
        guard text.range(of: "<OFX>", options: .caseInsensitive) != nil else { return nil }
        let currency = value("CURDEF", in: text).map(Currency.init(rawValue:)) ?? .brl
        var table = [["data", "valor", "descricao", "conta"]]
        let account = value("ACCTID", in: text) ?? ""
        for block in text.components(separatedBy: "<STMTTRN>").dropFirst() {
            let body = block.components(separatedBy: "</STMTTRN>")[0]
            guard let posted = value("DTPOSTED", in: body), posted.count >= 8,
                let amount = value("TRNAMT", in: body)
            else { continue }
            let digits = posted.prefix(8)
            let date = "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(2))-\(digits.dropFirst(6).prefix(2))"
            let description = [value("NAME", in: body), value("MEMO", in: body)]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
            table.append([date, amount, description, account])
        }
        var mapping = ImportMapping(currency: currency)
        mapping.dateColumn = 0
        mapping.amountColumn = 1
        mapping.descriptionColumn = 2
        mapping.accountColumn = 3
        mapping.dateFormat = .yearMonthDay
        mapping.decimalComma = table.dropFirst().contains { $0[1].contains(",") && !$0[1].contains(".") }
        return (table, mapping)
    }

    /// The text after `<TAG>` up to the next tag or line end. SGML OFX leaves most tags unclosed.
    static func value(_ tag: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(tag)>", options: .caseInsensitive) else { return nil }
        let rest = text[open.upperBound...]
        let end = rest.firstIndex { $0 == "<" || $0.isNewline } ?? rest.endIndex
        let found = rest[..<end].trimmingCharacters(in: .whitespaces)
        return found.isEmpty ? nil : String(found)
    }
}
