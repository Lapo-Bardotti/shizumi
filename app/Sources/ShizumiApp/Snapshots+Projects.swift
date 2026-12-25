import Foundation
import ShizumiCore
import ShizumiLocalization
import SwiftUI

extension Snapshots {
    /// Projects with made-up work, so every kind of mark appears at least once. Lives only in this tool.
    static func projectScenes(window: CGSize) throws -> [SnapshotScene] {
        func seeded(_ configure: (ProjectsModel, Project) -> Void = { _, _ in }) throws -> ProjectsModel {
            try seededApp(configure).projects
        }
        func seededApp(_ configure: (ProjectsModel, Project) -> Void = { _, _ in }) throws -> AppModel {
            let app = try model { $0.completeOnboarding(preset: nil) }
            let (projects, activities, schedule) = (app.projects, app.activities, app.schedule)
            let today = projects.today
            func day(_ offset: Int) -> Day { today.adding(days: offset, in: projects.calendar) }
            schedule.saveAvailability(Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0]))

            guard
                let site = projects.createProject(
                    ProjectDraft(
                        name: L("Site da clínica"),
                        objective: L("Colocar no ar o site novo da clínica, com agendamento por formulário."),
                        targetDate: day(30), template: .software))
            else { throw CocoaError(.fileWriteUnknown) }
            // Scope written, then widened: the scope change signal.
            projects.update(site.id) { $0.scopeIncluded = L("Cinco páginas e formulário de agendamento.") }
            projects.update(site.id) { $0.scopeIncluded = L("Cinco páginas, formulário de agendamento e blog.") }
            projects.createProject(
                ProjectDraft(
                    name: L("Livro sobre hábitos"), objective: L("Primeira versão completa do manuscrito."),
                    template: .research))
            projects.createProject(ProjectDraft(name: L("Mudança de casa"), status: .paused, template: .personal))
            projects.selectedProjectID = nil

            let deliverables = projects.snapshot.deliverables.filter { $0.projectId == site.id }
            if deliverables.count == 3 {
                projects.setState(.accepted, for: deliverables[0].id)
                projects.setState(.delivered, for: deliverables[1].id)
            }
            let columns = activities.snapshot.columns
            // Title, column, estimate, deadline, blocked reason.
            let samples: [(String, Int, Int?, Int?, String?)] = [
                (L("Definir estrutura das páginas"), 4, 240, nil, nil),
                (L("Layout da página inicial"), 2, 600, 3, nil),
                (L("Revisar textos com a cliente"), 1, 240, nil, L("Aguardando os textos da cliente")),
                (L("Formulário de contato"), 0, 480, 4, nil),
                (L("Configurar domínio e certificado"), 0, nil, 9, nil),
            ]
            var created: [TaskItem] = []
            for (title, column, estimate, due, blocked) in samples {
                var draft = TaskDraft(title: title)
                draft.projectId = site.id
                draft.columnId = columns[column].id
                draft.estimateMinutes = estimate
                draft.dueDate = due.map(day)
                guard let task = activities.createTask(draft) else { continue }
                if let blocked { activities.update(task.id) { $0.blockedReason = blocked } }
                created.append(task)
            }
            if created.count == samples.count {
                activities.addDependency(on: created[2].id, to: created[3].id)
                if deliverables.count == 3 {
                    let version = deliverables[1].id
                    activities.update(created[1].id) { $0.deliverableId = version }
                    activities.update(created[3].id) { $0.deliverableId = version }
                }
            }
            var milestone = schedule.draftMilestone(on: day(12))
            milestone.projectId = site.id
            milestone.title = L("Entrega da primeira versão")
            milestone.isFixed = true
            schedule.save(milestone)

            func risk(_ kind: RiskItem.Kind, _ title: String, _ change: (inout RiskItem) -> Void = { _ in }) {
                var item = projects.draftRisk(kind, for: site.id)
                item.title = title
                change(&item)
                projects.save(item)
            }
            risk(.risk, L("Cliente atrasa a entrega dos textos")) {
                ($0.probability, $0.impact, $0.response, $0.owner) = (4, 3, .mitigate, L("Ana"))
                $0.reviewAt = day(-2)
                $0.cause = L("Os textos dependem da agenda da clínica.")
            }
            risk(.risk, L("Domínio expira antes da publicação")) {
                ($0.probability, $0.impact, $0.response) = (2, 5, .avoid)
                $0.reviewAt = day(10)
            }
            risk(.risk, L("Hospedagem muda de preço"))
            risk(.risk, L("Formulário reprovado na revisão de privacidade")) { ($0.probability, $0.impact) = (4, 3) }
            risk(.issue, L("Formulário antigo parou de enviar e-mails")) { $0.impact = 3 }
            risk(.opportunity, L("Cliente quer um blog depois da publicação")) { ($0.probability, $0.impact) = (3, 2) }
            risk(.risk, L("Fotos sem autorização de uso")) {
                ($0.probability, $0.impact, $0.status) = (2, 4, .closed)
            }

            var decisions = projects.draftNote(for: site.id)
            decisions.title = L("Decisões")
            decisions.body =
                L(
                    "# Decisões\n\n## Hospedagem\n\nFica no provedor atual da clínica. **Sem migração** nesta fase.\n\n- Domínio continua o mesmo\n- Certificado renovado pelo provedor\n\n## Formulário\n\nEnvia para o e-mail da recepção, sem guardar dados no site."
                )
            projects.save(decisions)

            let folder = FileManager.default.temporaryDirectory.appending(path: "pos-snapshot-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            func file(_ name: String, _ text: String) throws -> URL {
                let url = folder.appending(path: name)
                try Data(text.utf8).write(to: url)
                return url
            }
            projects.importFiles(
                [
                    try file(
                        "briefing.md", L("# Briefing\n\nO site apresenta os serviços e recebe pedidos de agendamento.")),
                    try file("contrato.txt", L("Contrato de prestação de serviços. Entrega em duas etapas.")),
                    try file("logo.png", L("não é uma imagem de verdade")),
                ], mode: .managedCopy, into: site.id)
            projects.importFiles(
                [try file("referencias.md", L("# Referências\n\nSites de clínicas com agendamento simples."))],
                mode: .linkedOriginal, into: site.id)
            projects.addLink("https://example.com/agendamento", title: L("Exemplo de agendamento"), to: site.id)
            let followed = folder.appending(path: "Atas", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: followed, withIntermediateDirectories: true)
            try Data(L("Reunião de abertura com a clínica.").utf8).write(to: followed.appending(path: "abertura.txt"))
            projects.importFiles([followed], mode: .linkedOriginal, into: site.id)
            if let contract = projects.snapshot.files.first(where: { $0.name == "contrato.txt" }) {
                projects.updateFile(contract.id) {
                    $0.folder = "contratos/2026"
                    $0.tags = ["assinado"]
                }
            }
            projects.notice = nil
            projects.statuses = Set(Project.Status.allCases)
            configure(projects, site)
            projects.refresh()
            return app
        }

        func screen(_ projects: ProjectsModel, clients: Bool = false, assistant: AssistantModel? = nil) -> AnyView {
            AnyView(ProjectsView(model: projects, showsClients: clients, assistant: assistant) { _ in })
        }
        /// The overview with the assistant's pending proposals for the project, or its empty state.
        func overview(_ name: String, size: CGSize, proposing: Bool) throws -> SnapshotScene {
            let app = try seededApp(open(.overview))
            let assistant = app.assistant
            if proposing, let site = app.projects.selectedProjectID {
                try assistant.database.save(
                    AgentProposal(
                        workspaceId: assistant.workspaceID,
                        payload: .task(.init(title: L("Pedir as fotos da equipe à clínica"), projectId: site)),
                        reason: L("A página Equipe do briefing ainda não tem fotos."), providerName: "roteiro",
                        createdAt: Date()),
                    context: ChangeContext(now: Date(), source: "snapshot"))
            }
            assistant.refresh()
            return SnapshotScene(name: name, size: size, view: screen(app.projects, assistant: assistant))
        }
        func scene(
            _ name: String, size: CGSize? = nil, _ configure: @escaping (ProjectsModel, Project) -> Void = { _, _ in }
        ) throws -> SnapshotScene {
            SnapshotScene(name: name, size: size ?? window, view: screen(try seeded(configure)))
        }
        func open(_ section: ProjectSection) -> (ProjectsModel, Project) -> Void {
            { projects, site in
                projects.selectedProjectID = site.id
                projects.section = section
            }
        }

        let empty = try model { $0.completeOnboarding(preset: nil) }.projects
        let forms = try seeded(open(.risks))
        guard let site = forms.detail else { throw CocoaError(.fileReadUnknown) }
        let compact = CGSize(width: 760, height: 560)
        var scenes = [
            try scene("projects-portfolio"),
            try scene("projects-portfolio-compact", size: compact),
            try scene("projects-portfolio-no-match") { projects, _ in projects.statuses = [.done] },
            SnapshotScene(name: "projects-portfolio-empty", size: window, view: screen(empty)),
            try overview("projects-overview", size: CGSize(width: 1180, height: 1340), proposing: true),
            try overview("projects-overview-compact", size: CGSize(width: 760, height: 900), proposing: false),
            try scene("projects-risks", size: CGSize(width: 1180, height: 1000), open(.risks)),
            try scene("projects-files", open(.files)),
            try scene("projects-files-empty") { projects, _ in
                projects.selectedProjectID = projects.snapshot.projects.first { $0.name.hasPrefix(L("Livro")) }?.id
                projects.section = .files
            },
            try scene("projects-notes", open(.notes)),
            try scene("projects-search") { projects, _ in projects.searchText = L("agendamento") },
            SnapshotScene(
                name: "projects-new", size: CGSize(width: 460, height: 480),
                view: AnyView(NewProjectSheet(model: forms, paidProject: .constant(nil)))),
            SnapshotScene(
                name: "projects-edit", size: CGSize(width: 460, height: 620),
                view: AnyView(EditProjectSheet(model: forms, project: site.project, paidProject: .constant(nil)))),
            SnapshotScene(
                name: "projects-risk-scale", size: CGSize(width: 460, height: 600),
                view: AnyView(RiskScaleSheet(model: forms, projectID: site.project.id))),
            SnapshotScene(
                name: "projects-export", size: CGSize(width: 460, height: 380),
                view: AnyView(ExportSheet(model: forms, project: site.project))),
        ]
        if let risk = site.risks.first {
            scenes.append(
                SnapshotScene(
                    name: "projects-risk", size: CGSize(width: 460, height: 1180),
                    view: AnyView(RiskSheet(model: forms, risk: risk, isNew: false))))
        }
        if let deliverable = site.deliverables.first {
            scenes.append(
                SnapshotScene(
                    name: "projects-deliverable", size: CGSize(width: 460, height: 340),
                    view: AnyView(DeliverableSheet(model: forms, deliverable: deliverable, isNew: false))))
        }
        if let file = forms.snapshot.files.first(where: { $0.mode == .linkedOriginal }) {
            scenes.append(
                SnapshotScene(
                    name: "projects-file-entry", size: CGSize(width: 460, height: 460),
                    view: AnyView(FileEntrySheet(model: forms, file: file))))
        }
        return scenes
    }
}
