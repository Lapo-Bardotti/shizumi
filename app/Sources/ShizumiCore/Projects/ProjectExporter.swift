import Foundation
import ShizumiLocalization

/// Everything of one project that an export reads.
public struct ProjectExportInput: Equatable, Sendable {
    public var project: Project
    public var deliverables: [Deliverable]
    public var milestones: [Milestone]
    public var tasks: [ScheduledTask]
    public var columnNames: [WorkflowColumn.ID: String]
    public var dependencies: [TaskDependency]
    public var risks: [RiskItem]
    public var notes: [ProjectNote]
    public var files: [ProjectFile]
    public var links: [ProjectLink]

    public init(
        project: Project, deliverables: [Deliverable] = [], milestones: [Milestone] = [], tasks: [ScheduledTask] = [],
        columnNames: [WorkflowColumn.ID: String] = [:], dependencies: [TaskDependency] = [], risks: [RiskItem] = [],
        notes: [ProjectNote] = [], files: [ProjectFile] = [], links: [ProjectLink] = []
    ) {
        self.project = project
        self.deliverables = deliverables
        self.milestones = milestones
        self.tasks = tasks
        self.columnNames = columnNames
        self.dependencies = dependencies
        self.risks = risks
        self.notes = notes
        self.files = files
        self.links = links
    }
}

/// What an export wrote and, above all, what it did not.
public struct ExportManifest: Equatable, Codable, Sendable {
    public struct LeftOut: Equatable, Codable, Sendable {
        public var item: String
        public var reason: String
    }

    public var included: [String]
    public var leftOut: [LeftOut]
}

/// The files of an export, ready to be written. Names are fixed so two exports can be compared.
public struct ProjectExport: Equatable, Sendable {
    public static let markdownName = "projeto.md"
    public static let jsonName = "projeto.json"
    public static let tasksName = "tarefas.csv"
    public static let manifestName = "MANIFESTO.md"
    public static let filesFolder = "arquivos"

    public var markdown: String
    public var json: Data
    public var tasksCSV: String
    public var manifest: ExportManifest

    /// The manifest as a text file that travels with the export.
    public var manifestText: String {
        var lines = [L("# Manifesto da exportação"), "", L("## Incluído"), ""]
        lines += manifest.included.map { "- \($0)" }
        lines += ["", L("## Ficou de fora"), ""]
        lines += manifest.leftOut.isEmpty ? [L("Nada.")] : manifest.leftOut.map { "- \($0.item): \($0.reason)" }
        return lines.joined(separator: "\n") + "\n"
    }
}

public enum ProjectExporter {
    /// - Parameter copiedFiles: managed files the caller is copying next to the export. Linked originals are
    ///   never copied: the export only refers to where they are.
    public static func export(
        _ input: ProjectExportInput, copiedFiles: Set<ProjectFile.ID> = [], now: Date
    ) throws -> ProjectExport {
        var manifest = ExportManifest(
            included: [
                L("{1}: visão geral, entregáveis, marcos, riscos e notas", ProjectExport.markdownName),
                L("{1}: os mesmos registros em formato estruturado, com as dependências", ProjectExport.jsonName),
                L("{1}: {2} tarefas", ProjectExport.tasksName, input.tasks.count),
            ], leftOut: [])
        for file in input.files.sorted(by: { $0.name < $1.name }) {
            if copiedFiles.contains(file.id) {
                manifest.included.append("\(ProjectExport.filesFolder)/\(file.name)")
            } else if file.mode == .linkedOriginal {
                manifest.leftOut.append(
                    .init(item: file.name, reason: L("arquivo vinculado, citado pelo caminho de origem e não copiado")))
            } else {
                manifest.leftOut.append(
                    .init(item: file.name, reason: L("cópia gerenciada não incluída nesta exportação")))
            }
        }
        manifest.leftOut.append(
            .init(
                item: L("Checklists, critérios de aceite e histórico das tarefas"),
                reason: L("não fazem parte deste formato de exportação")))
        return ProjectExport(
            markdown: markdown(input), json: try json(input, copiedFiles: copiedFiles, now: now),
            tasksCSV: tasksCSV(input), manifest: manifest)
    }

    // MARK: CSV

    static let csvHeader = [
        "numero", "titulo", "situacao", "coluna", "prioridade", "prazo", "inicio_planejado", "fim_planejado",
        "estimativa_min", "entregavel", "tags", "bloqueio", "criada_em", "concluida_em",
    ]

    public static func tasksCSV(_ input: ProjectExportInput) -> String {
        let deliverables = Dictionary(uniqueKeysWithValues: input.deliverables.map { ($0.id, $0.title) })
        let stamp = ISO8601DateFormatter()
        var rows = [csvHeader]
        for item in input.tasks.sorted(by: { $0.task.number < $1.task.number }) {
            let task = item.task
            rows.append([
                String(task.number), task.title, item.status.rawValue, input.columnNames[task.columnId] ?? "",
                task.priority.map { "P\($0.rawValue)" } ?? "", task.dueDate?.iso ?? "", task.plannedDate?.iso ?? "",
                task.plannedEndDate?.iso ?? "", task.estimateMinutes.map(String.init) ?? "",
                task.deliverableId.flatMap { deliverables[$0] } ?? "", task.tags.joined(separator: " "),
                task.blockedReason ?? "", stamp.string(from: task.createdAt),
                task.finishedAt.map(stamp.string(from:)) ?? "",
            ])
        }
        // RFC 4180: CRLF between records.
        return rows.map { $0.map(csvField).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// Quotes a field that holds a comma, a quote or a line break, and guards a leading formula sign,
    /// because these files are opened in spreadsheets.
    static func csvField(_ value: String) -> String {
        var value = value
        if let first = value.first, "=+-@".contains(first) { value = "'" + value }
        guard value.contains(where: { ",\"\n\r".contains($0) }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: JSON

    struct Document: Codable {
        struct FileReference: Codable {
            var name: String
            var mode: ProjectFile.Mode
            var originPath: String
            var folder: String
            var checksum: String?
            var revision: Int
            /// Path inside the export when the file was copied.
            var exportedPath: String?
        }

        var formatVersion = 1
        var exportedAt: Date
        var project: Project
        var deliverables: [Deliverable]
        var milestones: [Milestone]
        var tasks: [TaskItem]
        var dependencies: [TaskDependency]
        var risks: [RiskItem]
        var notes: [ProjectNote]
        var files: [FileReference]
        var links: [ProjectLink]
    }

    static func json(_ input: ProjectExportInput, copiedFiles: Set<ProjectFile.ID>, now: Date) throws -> Data {
        let document = Document(
            exportedAt: now, project: input.project, deliverables: input.deliverables, milestones: input.milestones,
            tasks: input.tasks.map(\.task).sorted { $0.number < $1.number }, dependencies: input.dependencies,
            risks: input.risks, notes: input.notes,
            // The bookmark stays behind: it is an access grant of this Mac, not project content.
            files: input.files.map { file in
                Document.FileReference(
                    name: file.name, mode: file.mode, originPath: file.originPath, folder: file.folder,
                    checksum: file.checksum, revision: file.revision,
                    exportedPath: copiedFiles.contains(file.id) ? "\(ProjectExport.filesFolder)/\(file.name)" : nil)
            }, links: input.links)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    // MARK: Markdown

    public static func markdown(_ input: ProjectExportInput) -> String {
        let project = input.project
        var lines = ["# \(project.name)", ""]
        func field(_ title: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            lines += ["**\(title):** \(value)", ""]
        }
        field(L("Objetivo"), project.objective)
        field(L("Descrição"), project.details)
        field(L("Escopo incluído"), project.scopeIncluded)
        field(L("Escopo excluído"), project.scopeExcluded)
        field(L("Critério de sucesso"), project.successCriterion)
        field(L("Data-alvo"), project.targetDate?.iso)

        let progress = PortfolioBuilder.progress(of: project.id, in: input.deliverables)
        lines += [L("## Entregáveis"), ""]
        if input.deliverables.isEmpty {
            lines += [L("Nenhum entregável registrado."), ""]
        } else {
            lines += [L("{1} de {2} aceitos.", progress.accepted, progress.total), ""]
            lines += input.deliverables.sorted { $0.position < $1.position }.map { deliverable in
                "- [\(deliverable.state == .accepted ? "x" : " ")] \(deliverable.title)"
            }
            lines.append("")
        }
        if !input.milestones.isEmpty {
            lines += [L("## Marcos"), ""]
            lines += input.milestones.sorted { $0.day < $1.day }.map { milestone in
                L("- {1}: {2}{3}", milestone.day.iso, milestone.title, milestone.isFixed ? L(" (data fixa)") : "")
            }
            lines.append("")
        }
        if !input.risks.isEmpty {
            lines += [L("## Riscos e problemas"), ""]
            for risk in RiskRules.ordered(input.risks) {
                let assessment =
                    risk.score.map { L("P×I {1}", $0) }
                    ?? (risk.kind == .issue ? L("problema ocorrido") : L("não avaliado"))
                lines.append(
                    L("- {1} ({2}{3})", risk.title, assessment, risk.status == .closed ? L(", encerrado") : ""))
                if !risk.responsePlan.isEmpty { lines.append(L("  - Resposta: {1}", risk.responsePlan)) }
            }
            lines.append("")
        }
        if !input.links.isEmpty {
            lines += [L("## Links"), ""]
            lines += input.links.map { "- [\($0.displayTitle)](\($0.url))" }
            lines.append("")
        }
        for note in input.notes.sorted(by: { $0.title < $1.title }) {
            lines += [L("## Nota: {1}", note.title), "", note.body, ""]
        }
        return lines.joined(separator: "\n")
    }
}
