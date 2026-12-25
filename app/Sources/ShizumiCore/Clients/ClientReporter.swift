import Foundation

/// The assistant's wording of a client report. It rewrites lines already in the report and nothing
/// else: no line is added, removed or merged, and the facts kept beside each line never change. What comes back
/// is a draft for the owner to read; publishing stays a separate act.
public enum ClientReporter {
    public static let maxLineLength = 300

    static let system = """
        Você reescreve, em português claro e cordial, linhas de um relatório de trabalho que será lido pelo \
        cliente. Cada linha chega com uma chave, como L1. Responda só com linhas no formato "L1: texto", uma \
        para cada linha que quiser reescrever. Use apenas o que está na linha: não acrescente fatos, números, \
        datas, nomes, causas nem resultados. Não junte, não divida e não crie linhas. Até 300 caracteres por linha.
        """

    /// What is sent to the model: the lines as the client would read them now, each with its key.
    public static func request(for document: ReportDocument) -> ModelRequest {
        let lines = keyed(document).map { key, project, line in "\(key): \(project): \(line.clientText)" }
        let text =
            "Relatório \"\(document.title)\", de \(document.periodStart) a \(document.periodEnd).\n"
            + lines.joined(separator: "\n")
        return ModelRequest(
            system: system, messages: [ModelMessage(role: .user, text: text)], tools: [], maxOutputTokens: 4000)
    }

    /// The document with the answer's wording on the lines it names. Unknown keys and empty texts are dropped;
    /// texts are cut to `maxLineLength`. Nil when no line was reworded.
    public static func applying(_ answer: String, to document: ReportDocument, by provider: String)
        -> ReportDocument?
    {
        var wording: [Int: String] = [:]
        for row in answer.split(whereSeparator: \.isNewline) {
            let parts = row.trimmingCharacters(in: .whitespaces).split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].first == "L", let index = Int(parts[0].dropFirst()),
                let text = PortalWire.line(String(parts[1]), max: maxLineLength)
            else { continue }
            wording[index] = text
        }
        var result = document
        var index = 0
        var applied = false
        for d in result.days.indices {
            for p in result.days[d].projects.indices {
                for l in result.days[d].projects[p].lines.indices {
                    index += 1
                    if let text = wording[index] {
                        result.days[d].projects[p].lines[l].wording = text
                        applied = true
                    }
                }
            }
        }
        guard applied else { return nil }
        result.wordedBy = provider
        return result
    }

    /// Whether two versions say the same facts, wording aside. A worded report must match its cut.
    public static func sameFacts(_ a: ReportDocument, _ b: ReportDocument) -> Bool {
        a.withoutWording == b.withoutWording
    }

    static func keyed(_ document: ReportDocument) -> [(String, String, ReportLine)] {
        document.days.flatMap { day in day.projects.flatMap { project in project.lines.map { (project.name, $0) } } }
            .enumerated().map { ("L\($0.offset + 1)", $0.element.0, $0.element.1) }
    }
}

extension ReportLine {
    /// The text the client reads: the assistant's wording when the owner kept it, the published text otherwise.
    public var clientText: String {
        wording ?? (description.isEmpty ? title : "\(title). \(description)")
    }
}

extension ReportDocument {
    var withoutWording: ReportDocument {
        var copy = self
        copy.wordedBy = nil
        for d in copy.days.indices {
            for p in copy.days[d].projects.indices {
                for l in copy.days[d].projects[p].lines.indices { copy.days[d].projects[p].lines[l].wording = nil }
            }
        }
        return copy
    }
}
