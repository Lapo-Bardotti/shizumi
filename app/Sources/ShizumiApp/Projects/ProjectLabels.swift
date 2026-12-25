import Foundation
import ShizumiCore
import ShizumiLocalization
import SwiftUI

// Words, icons and colours for the Projects destination. The domain carries no presentation.

extension Project.Status {
    var title: String {
        switch self {
        case .idea: L("Ideia")
        case .active: L("Ativo")
        case .paused: L("Pausado")
        case .done: L("Concluído")
        case .archived: L("Arquivado")
        }
    }

    var systemImage: String {
        switch self {
        case .idea: "lightbulb"
        case .active: "circle.lefthalf.filled"
        case .paused: "pause.circle"
        case .done: "checkmark.circle.fill"
        case .archived: "archivebox"
        }
    }

    /// Colour goes on the icon only; the word keeps text contrast.
    var color: Color {
        switch self {
        case .active: .blue
        case .done: .green
        case .idea, .paused, .archived: .szSecondary
        }
    }
}

extension Deliverable.State {
    var title: String {
        switch self {
        case .planned: L("Planejado")
        case .delivered: L("Entregue")
        case .accepted: L("Aceito")
        }
    }

    var systemImage: String {
        switch self {
        case .planned: "circle.dashed"
        case .delivered: "shippingbox"
        case .accepted: "checkmark.seal.fill"
        }
    }

    var color: Color { self == .accepted ? .green : .szSecondary }
}

extension ProjectSection {
    var title: String {
        switch self {
        case .overview: L("Visão geral")
        case .files: L("Arquivos")
        case .risks: L("Riscos")
        case .notes: L("Notas")
        case .finance: L("Financeiro")
        case .integrations: L("Integrações")
        }
    }
}

extension ProjectTemplate {
    var title: String {
        switch self {
        case .blank: L("Em branco")
        case .software: L("Software")
        case .study: L("Estudo")
        case .personal: L("Pessoal")
        case .research: L("Pesquisa")
        }
    }

    /// What choosing the template creates, so nothing appears in the project unannounced.
    var summary: String {
        var parts: [String] = []
        if !deliverableTitles.isEmpty {
            parts.append(L("Entregáveis: {1}.", deliverableTitles.joined(separator: ", ")))
        }
        if noteOutline != nil { parts.append(L("Uma nota \"Visão do projeto\" com os títulos a preencher.")) }
        return parts.isEmpty
            ? L("Nada é criado além do projeto.")
            : parts.joined(separator: " ") + L(" Tudo pode ser renomeado ou removido.")
    }
}

extension RiskItem.Kind {
    var title: String {
        switch self {
        case .risk: L("Risco")
        case .issue: L("Problema")
        case .opportunity: L("Oportunidade")
        }
    }

    var systemImage: String {
        switch self {
        case .risk: "exclamationmark.triangle"
        case .issue: "exclamationmark.octagon"
        case .opportunity: "plus.circle"
        }
    }

    /// What tells the three apart, for the form.
    var explanation: String {
        switch self {
        case .risk: L("Condição incerta que pode afetar o objetivo.")
        case .issue: L("Algo que já aconteceu. Não tem probabilidade.")
        case .opportunity: L("Condição incerta com efeito positivo. Fica fora da matriz.")
        }
    }
}

extension RiskItem.Response {
    var title: String {
        switch self {
        case .mitigate: L("Mitigar")
        case .avoid: L("Evitar")
        case .transfer: L("Transferir ou compartilhar")
        case .accept: L("Aceitar com monitoramento")
        }
    }
}

extension RiskLevel {
    var title: String {
        switch self {
        case .low: L("Baixo")
        case .moderate: L("Moderado")
        case .high: L("Alto")
        case .critical: L("Crítico")
        }
    }

    /// How strongly a matrix cell of this band is filled. One neutral tone in four steps, so the
    /// matrix reads the same without colour; the score and the legend say the band in words.
    var fillOpacity: Double {
        // The darkest step still leaves the score, in secondary text, above 4.5:1 in light and dark.
        switch self {
        case .low: 0.02
        case .moderate: 0.05
        case .high: 0.085
        case .critical: 0.12
        }
    }
}

extension ProjectFile.Mode {
    var title: String { self == .managedCopy ? L("Cópia gerenciada") : L("Vínculo ao original") }
}

extension ProjectFile.IndexStatus {
    var title: String {
        switch self {
        case .pending: L("Aguardando leitura")
        case .indexed: L("Na busca")
        case .notSupported: L("Fora da busca: formato não lido")
        case .unreadable: L("Fora da busca: não foi possível ler o texto")
        case .unavailable: L("Original fora de alcance")
        }
    }
}

extension ProjectFile.Format {
    var systemImage: String {
        switch self {
        case .markdown: "doc.richtext"
        case .text: "doc.plaintext"
        case .pdf: "doc.text"
        case .image: "photo"
        case .office: "doc.on.doc"
        case .other: "doc"
        }
    }
}

extension ChunkLocation {
    /// Where the text is, in the words of a citation.
    var citation: String {
        switch self {
        case .section(let title): L("seção \"{1}\"", title)
        case .line(let number): L("linha {1}", number)
        case .page(let number): L("página {1}", number)
        }
    }
}

extension SearchHit {
    /// Document, place and reading, for every citation.
    var citation: String {
        let reading =
            switch source {
            case .file: L("leitura {1}", revision)
            case .note: L("versão {1}", revision)
            }
        return [location?.citation, reading].compactMap { $0 }.joined(separator: ", ")
    }
}

@MainActor
enum ProjectText {
    static func day(_ day: Day, in model: ProjectsModel) -> String { ScheduleText.day(model.date(of: day)) }

    /// "2 de 5 entregáveis aceitos", or that there is nothing to measure. Never a percentage of cards.
    static func progress(_ progress: ProjectProgress) -> String {
        guard progress.total > 0 else { return L("Sem entregáveis: não há progresso para medir.") }
        return progress.total == 1
            ? L("{1} de 1 entregável aceito", progress.accepted)
            : L("{1} de {2} entregáveis aceitos", progress.accepted, progress.total)
    }

    static func tasks(open: Int, finished: Int) -> String {
        let total = open + finished
        guard total > 0 else { return L("Nenhuma tarefa neste projeto.") }
        return
            "\(open) \(open == 1 ? L("tarefa aberta") : L("tarefas abertas")), \(finished) \(finished == 1 ? L("concluída") : L("concluídas"))"
    }

    /// Probability, impact and the orienting score in words. Unknown is said, never shown as zero.
    static func assessment(_ risk: RiskItem) -> String {
        if risk.kind == .issue {
            return risk.impact.map { L("Impacto {1} de 5", $0) } ?? L("Impacto não avaliado")
        }
        guard let probability = risk.probability, let impact = risk.impact, let score = risk.score,
            let level = risk.level
        else {
            let known = [risk.probability.map { "P\($0)" }, risk.impact.map { "I\($0)" }].compactMap { $0 }
            return known.isEmpty ? L("Não avaliado") : L("Avaliação incompleta ({1})", known.joined(separator: ", "))
        }
        return L("P{1} × I{2} = {3}, {4}", probability, impact, score, level.title.lowercased())
    }

    static func name(of task: TaskItem.ID, in model: ProjectsModel) -> String {
        model.snapshot.tasks.first { $0.id == task }.map { "#\($0.task.number) \($0.task.title)" } ?? L("uma tarefa")
    }

    /// What a signal found, with the numbers behind it.
    static func sentence(_ signal: RiskSignal, in model: ProjectsModel) -> String {
        switch signal.kind {
        case .blockedDependency(let task, let blockedBy, let reason):
            return
                L(
                    "{1} espera {2}, que está bloqueada: {3}.", name(of: task, in: model),
                    name(of: blockedBy, in: model), reason)
        case .effortAboveCapacity(let due, let effort, let capacity, _, let unknown):
            var text =
                L(
                    "Até {1} há {2} de esforço estimado e {3} de tempo disponível.", day(due, in: model),
                    ScheduleText.duration(effort), ScheduleText.duration(capacity))
            if unknown > 0 {
                text +=
                    unknown == 1
                    ? L(" Mais 1 tarefa sem estimativa, fora da soma.")
                    : L(" Mais {1} tarefas sem estimativa, fora da soma.", unknown)
            }
            return text
        case .agedItem(let task, let age, let expected, let sample):
            return
                L(
                    "{1} está em andamento há {2} dias. De {3} tarefas concluídas, 85% levaram até {4} dias.",
                    name(of: task, in: model), age, sample, expected)
        case .scopeChanged(let fields, let changes, let last, _):
            let times = changes == 1 ? L("1 vez") : L("{1} vezes", changes)
            return
                L(
                    "{1} mudou {2} nos últimos {3} dias, a última em {4}.", scopeNames(fields), times,
                    RiskTriggers.nearDays, day(Day(last, in: model.calendar), in: model))
        }
    }

    static func signalTitle(_ signal: RiskSignal) -> String {
        switch signal.kind {
        case .blockedDependency: L("Dependência bloqueada")
        case .effortAboveCapacity: L("Esforço acima da capacidade")
        case .agedItem: L("Item envelhecido")
        case .scopeChanged: L("Mudança de escopo")
        }
    }

    static func scopeNames(_ fields: [String]) -> String {
        switch Set(fields) {
        case ["scopeIncluded"]: L("O escopo incluído")
        case ["scopeExcluded"]: L("O que fica fora do escopo")
        default: L("O escopo")
        }
    }

    /// One line of the project's history. An action the app does not know is said as such, not guessed.
    static func sentence(_ event: ProjectEvent) -> String {
        switch event {
        case .status(let change, let number, let title):
            if let from = change.fromColumnName {
                return L("#{1} {2}: de {3} para {4}", number, title, from, change.toColumnName)
            }
            return L("#{1} {2}: criada em {3}", number, title, change.toColumnName)
        case .log(let entry):
            let item = ProjectHistory.itemTitle(in: entry.diff)
            guard let phrase = ProjectHistory.phrases[entry.action] else { return L("Alteração registrada") }
            return item.map { "\(phrase): \($0)" } ?? phrase
        }
    }
}

/// Reads the audit log entries of a project. Pure, so it is tested without a screen.
enum ProjectHistory {
    static let phrases: [String: String] = [
        "project.create": L("Projeto criado"),
        "project.update": L("Projeto editado"),
        "deliverable.create": L("Entregável criado"),
        "deliverable.update": L("Entregável editado"),
        "deliverable.planned": L("Entregável voltou a planejado"),
        "deliverable.delivered": L("Entregável entregue"),
        "deliverable.accepted": L("Entregável aceito"),
        "deliverable.delete": L("Entregável excluído"),
        "risk.create": L("Registro de risco criado"),
        "risk.update": L("Registro de risco editado"),
        "risk.delete": L("Registro de risco excluído"),
        "note.create": L("Nota criada"),
        "note.update": L("Nota editada"),
        "note.delete": L("Nota excluída"),
        "file.copy": L("Arquivo copiado para a biblioteca"),
        "file.link": L("Arquivo vinculado"),
        "file.update": L("Arquivo alterado na biblioteca"),
        "file.remove": L("Arquivo removido da biblioteca"),
        "link.add": L("Link adicionado"),
        "folder.link": L("Pasta do Finder vinculada"),
        "folder.sync": L("Arquivos novos da pasta vinculados"),
        "folder.unlink": L("Pasta do Finder desvinculada"),
        "link.remove": L("Link removido"),
    ]

    /// The title of the item an entry is about, when its diff names one.
    static func itemTitle(in diff: String?) -> String? {
        guard let data = diff?.data(using: .utf8),
            let fields = try? JSONDecoder().decode([String: [String?]].self, from: data),
            let title = fields["title"]?.last ?? nil, !title.isEmpty
        else { return nil }
        return title
    }
}

/// A block of a Markdown note as the reading mode draws it.
enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case bullet(String)
    case paragraph(String)

    /// Headings, list items and paragraphs. Anything else stays as written: the note is the person's
    /// text and nothing in it is dropped.
    static func blocks(of text: String) -> [MarkdownBlock] {
        var result: [MarkdownBlock] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let hashes = trimmed.prefix { $0 == "#" }.count
            if trimmed.isEmpty {
                flush()
            } else if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flush()
                result.append(.heading(level: hashes, text: String(trimmed.dropFirst(hashes + 1))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flush()
                result.append(.bullet(String(trimmed.dropFirst(2))))
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        return result
    }
}
