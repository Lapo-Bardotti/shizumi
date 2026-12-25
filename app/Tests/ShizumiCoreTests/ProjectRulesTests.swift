import Foundation
import Testing

@testable import ShizumiCore

@Suite("Project rules")
struct ProjectRulesTests {
    let workspace = Workspace.ID()
    let column = WorkflowColumn.ID()
    let project = Project.ID()
    let created = Date(timeIntervalSince1970: 1_780_000_000)

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        calendar.firstWeekday = 2
        return calendar
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    /// Noon of the day in São Paulo. 2026-12-07 is a Monday.
    func noon(_ iso: String) -> Date { day(iso).date(in: calendar).addingTimeInterval(12 * 3600) }

    func item(
        _ number: Int, _ status: SemanticStatus = .notStarted, estimate: Int? = nil, due: String? = nil,
        blocked: String? = nil, priority: TaskItem.Priority? = nil, started: String? = nil, finished: String? = nil,
        cycle: Int = 1, in owner: Project.ID? = nil
    ) -> ScheduledTask {
        ScheduledTask(
            task: TaskItem(
                workspaceId: workspace, number: number, projectId: owner ?? project, columnId: column,
                title: "Tarefa \(number)", priority: priority, estimateMinutes: estimate, dueDate: due.map(day),
                blockedReason: blocked, createdAt: created, startedAt: started.map(noon),
                finishedAt: finished.map(noon),
                cycle: cycle),
            status: status)
    }

    func risk(_ title: String, _ probability: Int? = nil, _ impact: Int? = nil, kind: RiskItem.Kind = .risk) -> RiskItem
    {
        RiskItem(
            projectId: project, kind: kind, title: title, probability: probability, impact: impact, createdAt: created)
    }

    // MARK: Portfolio

    @Test("a rewritten scope in the last two weeks is a signal; writing it the first time or long ago is not")
    func scopeChanges() {
        let now = noon("2026-12-07")
        func update(_ diff: String, daysAgo: Double, of owner: Project.ID? = nil, action: String = "project.update")
            -> ActionLogEntry
        {
            ActionLogEntry(
                workspaceId: workspace, occurredAt: now.addingTimeInterval(-daysAgo * 86_400), actor: .user,
                source: "test", entityType: "project", entityId: (owner ?? project).description, action: action,
                diff: diff)
        }
        let first = update(#"{"scopeIncluded":[null,"…"]}"#, daysAgo: 3)
        let rewrite = update(#"{"scopeIncluded":["…","…"],"name":["A","B"]}"#, daysAgo: 2)
        let cleared = update(#"{"scopeExcluded":["…",null]}"#, daysAgo: 1)
        let old = update(#"{"scopeIncluded":["…","…"]}"#, daysAgo: 20)
        let other = update(#"{"scopeIncluded":["…","…"]}"#, daysAgo: 30, of: Project.ID())
        #expect(RiskTriggers.scopeChanges(in: [first], now: now).isEmpty)
        #expect(RiskTriggers.scopeChanges(in: [old, other], now: now).isEmpty)
        let signals = RiskTriggers.scopeChanges(in: [old, first, rewrite, cleared], now: now)
        #expect(
            signals == [
                RiskSignal(
                    projectId: project,
                    kind: .scopeChanged(
                        fields: ["scopeIncluded", "scopeExcluded"], changes: 2, lastChangedAt: cleared.occurredAt,
                        since: now.addingTimeInterval(-14 * 86_400)))
            ])
    }

    @Test("progress counts accepted deliverables and is unknown without deliverables")
    func progress() {
        let states: [Deliverable.State] = [.accepted, .delivered, .planned, .accepted]
        let deliverables = states.map {
            Deliverable(projectId: project, title: "Entrega", state: $0, createdAt: created)
        }
        let progress = PortfolioBuilder.progress(of: project, in: deliverables)
        #expect(progress.accepted == 2)
        #expect(progress.total == 4)
        #expect(progress.fraction == 0.5)
        #expect(progress.method == .acceptedDeliverables)
        // Delivered is not accepted, and finished cards are never used instead.
        #expect(PortfolioBuilder.progress(of: Project.ID(), in: deliverables).fraction == nil)
    }

    @Test("the next action is open, free to start, in progress first, then by deadline")
    func nextAction() {
        let blocked = item(1, .active, blocked: "Aguardando acesso")
        let predecessor = item(2, due: "2026-12-20")
        let waiting = item(3, due: "2026-12-08")
        let later = item(4, due: "2026-12-15")
        let done = item(5, .finished)
        let dependencies = [TaskDependency(predecessorId: predecessor.id, successorId: waiting.id)]
        let all = [blocked, predecessor, waiting, later, done]
        #expect(PortfolioBuilder.nextAction(among: all, dependencies: dependencies)?.number == 4)
        let started = item(6, .active)
        #expect(PortfolioBuilder.nextAction(among: all + [started], dependencies: dependencies)?.number == 6)
        #expect(PortfolioBuilder.nextAction(among: [blocked, done], dependencies: []) == nil)
    }

    @Test("portfolio entries carry progress, counts, next milestone and the open risks of each project")
    func entries() {
        var snapshot = ProjectsSnapshot()
        let other = Project.ID()
        snapshot.projects = [
            Project(id: project, workspaceId: workspace, name: "Site", workflowId: Workflow.ID(), createdAt: created),
            Project(id: other, workspaceId: workspace, name: "Livro", workflowId: Workflow.ID(), createdAt: created),
        ]
        snapshot.tasks = [item(1, .active), item(2, .finished), item(3), item(4, in: other)]
        snapshot.deliverables = [Deliverable(projectId: project, title: "Versão", state: .accepted, createdAt: created)]
        snapshot.milestones = [
            Milestone(
                workspaceId: workspace, projectId: project, title: "Passado", day: day("2026-12-01"), createdAt: created
            ),
            Milestone(
                workspaceId: workspace, projectId: project, title: "Entrega", day: day("2026-12-18"), createdAt: created
            ),
        ]
        var closed = risk("Encerrado", 5, 5)
        closed.status = .closed
        snapshot.risks = [
            risk("Fornecedor", 2, 3), risk("Prazo", 4, 4), closed, risk("Indicação", 3, 3, kind: .opportunity),
        ]
        let entries = PortfolioBuilder.entries(snapshot, now: noon("2026-12-07"), in: calendar)
        #expect(entries.count == 2)
        #expect(entries[0].progress.fraction == 1)
        #expect(entries[0].openTasks == 2)
        #expect(entries[0].finishedTasks == 1)
        #expect(entries[0].nextAction?.number == 1)
        #expect(entries[0].nextMilestone?.title == "Entrega")
        #expect(entries[0].openRisks == 2)
        #expect(entries[0].topRisk?.title == "Prazo")
        #expect(entries[1].progress.fraction == nil)
        #expect(entries[1].openTasks == 1)
        #expect(entries[1].topRisk == nil)
    }

    // MARK: Risks

    @Test("score bands follow the proposed matrix; unknown stays unknown and an issue has no score")
    func riskLevels() {
        let scores: [Int] = [1, 4, 5, 9, 10, 15, 16, 25]
        let levels: [RiskLevel] = scores.map(RiskLevel.init(score:))
        let expected: [RiskLevel] = [.low, .low, .moderate, .moderate, .high, .high, .critical, .critical]
        #expect(levels == expected)
        #expect(risk("Avaliado", 3, 4).score == 12)
        #expect(risk("Avaliado", 3, 4).level == .high)
        #expect(risk("Sem impacto", 3, nil).score == nil)
        #expect(risk("Sem impacto", 3, nil).level == nil)
        #expect(risk("Aconteceu", 3, 4, kind: .issue).score == nil)
        // The highest impact asks for a review even with a low score.
        #expect(risk("Raro e severo", 1, 5).level == .moderate)
        #expect(risk("Raro e severo", 1, 5).needsReviewForImpact)
        #expect(!risk("Fora da escala", 6, 2).hasValidAssessment)
        #expect(!risk("Fora da escala", 2, 0).hasValidAssessment)
    }

    @Test("the register lists open entries first, by what deserves attention, and the matrix plots assessed risks")
    func riskOrderAndMatrix() {
        var closed = risk("Encerrado", 5, 5)
        closed.status = .closed
        let severe = risk("Severo", 1, 5)
        let high = risk("Alto", 4, 4)
        let unknown = risk("Sem avaliação")
        let issue = risk("Problema", nil, 3, kind: .issue)
        let titles: [String] = RiskRules.ordered([closed, unknown, high, issue, severe]).map(\.title)
        let expected: [String] = ["Severo", "Alto", "Problema", "Sem avaliação", "Encerrado"]
        #expect(titles == expected)
        let cells = RiskRules.matrix([closed, unknown, high, issue, severe])
        #expect(cells[3][3] == [high.id])
        #expect(cells[0][4] == [severe.id])
        #expect(cells.joined().map(\.count).reduce(0, +) == 2)
    }

    @Test("a scale always has five definitions per axis")
    func riskScale() {
        let scale = RiskScale(probability: ["Quase nunca", " "], impact: [])
        let expected: [String] = ["Quase nunca", "Improvável", "Possível", "Provável", "Quase certa"]
        #expect(scale.probability == expected)
        #expect(scale.impact == RiskScale.standard.impact)
    }

    // MARK: Triggers

    @Test("an open task that waits for a blocked one raises a signal with the reason")
    func blockedDependency() {
        let blocker = item(1, .active, blocked: "Sem acesso ao servidor")
        let waiting = item(2)
        let finished = item(3, .finished, blocked: "Antigo")
        let other = item(4)
        let dependencies = [
            TaskDependency(predecessorId: blocker.id, successorId: waiting.id),
            TaskDependency(predecessorId: finished.id, successorId: other.id),
        ]
        let signals = RiskTriggers.blockedDependencies(
            tasks: [blocker, waiting, finished, other], dependencies: dependencies)
        let expected = [
            RiskSignal(
                projectId: project,
                kind: .blockedDependency(task: waiting.id, blockedBy: blocker.id, reason: "Sem acesso ao servidor"))
        ]
        #expect(signals == expected)
    }

    @Test("12 hours due in five working days with 6 hours available raises a signal")
    func effortAboveCapacity() {
        // 72 minutes each working day: 6 hours from Monday to Friday.
        let availability = Availability(minutesByWeekday: [0, 72, 72, 72, 72, 72, 0])
        let tasks = [
            item(1, estimate: 480, due: "2026-12-11"), item(2, .active, estimate: 240, due: "2026-12-10"),
            item(3, due: "2026-12-11"), item(4, .finished, estimate: 600, due: "2026-12-09"),
        ]
        let signals = RiskTriggers.effortAboveCapacity(
            tasks: tasks, availability: availability, blocks: [], today: day("2026-12-07"), in: calendar)
        let expected = [
            RiskSignal(
                projectId: project,
                kind: .effortAboveCapacity(
                    due: day("2026-12-11"), effortMinutes: 720, capacityMinutes: 360, tasks: tasks.prefix(3).map(\.id),
                    unknownEffortTasks: 1))
        ]
        #expect(signals == expected)
    }

    @Test("no signal when the work fits, the deadline is far, or availability was never informed")
    func effortWithinCapacity() {
        let availability = Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0])
        let today = day("2026-12-07")
        let fits = [item(1, estimate: 600, due: "2026-12-11")]
        #expect(
            RiskTriggers.effortAboveCapacity(
                tasks: fits, availability: availability, blocks: [], today: today, in: calendar
            )
            .isEmpty)
        let far = [item(1, estimate: 60_000, due: "2027-03-01")]
        #expect(
            RiskTriggers.effortAboveCapacity(
                tasks: far, availability: availability, blocks: [], today: today, in: calendar
            )
            .isEmpty)
        let heavy = [item(1, estimate: 6000, due: "2026-12-11")]
        #expect(
            RiskTriggers.effortAboveCapacity(
                tasks: heavy, availability: Availability(), blocks: [], today: today, in: calendar
            )
            .isEmpty)
    }

    @Test("a commitment takes capacity away, and the earlier deadline is the one reported")
    func effortWithCommitments() {
        let availability = Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0])
        let start = day("2026-12-07").date(in: calendar).addingTimeInterval(9 * 3600)
        let meeting = TimeBlock.timed(
            workspaceId: workspace, kind: .commitment, title: "Reunião", from: start,
            to: start.addingTimeInterval(3 * 3600),
            timeZoneIdentifier: "America/Sao_Paulo", createdAt: created)
        // Monday offers 240 minutes; with the meeting, 60.
        let tasks = [item(1, estimate: 120, due: "2026-12-07"), item(2, estimate: 30, due: "2026-12-11")]
        #expect(
            RiskTriggers.effortAboveCapacity(
                tasks: tasks, availability: availability, blocks: [], today: day("2026-12-07"), in: calendar
            ).isEmpty)
        let signals = RiskTriggers.effortAboveCapacity(
            tasks: tasks, availability: availability, blocks: [meeting], today: day("2026-12-07"), in: calendar)
        let expected = [
            RiskSignal(
                projectId: project,
                kind: .effortAboveCapacity(
                    due: day("2026-12-07"), effortMinutes: 120, capacityMinutes: 60, tasks: [tasks[0].id],
                    unknownEffortTasks: 0))
        ]
        #expect(signals == expected)
    }

    @Test("an item in progress longer than most finished ones took is reported, with the sample; no history, no signal")
    func agedItems() {
        // Five tasks that took 1, 2, 3, 4 and 5 days: 85% of them took 5 days or less.
        let history = (1...5).map { days in
            item(
                days, .finished, started: "2026-11-10", finished: day("2026-11-10").adding(days: days, in: calendar).iso
            )
        }
        let old = item(10, .active, started: "2026-11-27")
        let recent = item(11, .active, started: "2026-12-05")
        let now = noon("2026-12-07")
        let signals = RiskTriggers.agedItems(tasks: history + [old, recent], now: now)
        let expected = [
            RiskSignal(projectId: project, kind: .agedItem(task: old.id, ageDays: 10, expectedDays: 5, sample: 5))
        ]
        #expect(signals == expected)
        #expect(RiskTriggers.agedItems(tasks: Array(history.prefix(4)) + [old], now: now).isEmpty)
    }

    // MARK: Flow metrics

    @Test("flow figures count unique finished items in the window and say what they were measured on")
    func flowMetrics() {
        let window = DateInterval(start: noon("2026-11-09"), end: noon("2026-12-07"))
        let tasks = [
            item(1, .active, started: "2026-12-01"), item(2, .active, blocked: "Aguardando", started: "2026-12-04"),
            item(3), item(4, .finished, started: "2026-11-10", finished: "2026-11-12"),
            // Reopened and finished again: one delivery, timed on the last attempt.
            item(5, .finished, started: "2026-11-20", finished: "2026-11-26", cycle: 2),
            item(6, .finished, started: "2026-10-01", finished: "2026-10-03"),
            item(7, .canceled, started: "2026-11-10", finished: "2026-11-11"),
            // Finished without ever being started: delivered, but with no cycle time.
            item(8, .finished, finished: "2026-11-30"),
        ]
        let workflow = Workflow(workspaceId: workspace, name: "Fluxo padrão", version: 3, createdAt: created)
        let metrics = FlowRules.metrics(tasks: tasks, window: window, now: noon("2026-12-07"), workflows: [workflow])
        #expect(metrics.wip == 2)
        #expect(metrics.blockedInProgress == 1)
        #expect(metrics.throughput == 3)
        #expect(metrics.throughputPerWeek == 0.75)
        #expect(metrics.cycleSample == 2)
        #expect(metrics.medianCycleDays == 2)
        #expect(metrics.p85CycleDays == 6)
        #expect(metrics.reopenedInSample == 1)
        let ages: [Int] = metrics.ages.map(\.days)
        let expectedAges: [Int] = [6, 3]
        #expect(ages == expectedAges)
        #expect(metrics.workflows == [FlowMetrics.FlowVersion(name: "Fluxo padrão", version: 3)])
        #expect(metrics.window == window)
    }

    @Test("percentiles use the nearest rank and an empty sample has none")
    func percentiles() {
        let values: [Double] = [5, 1, 3, 2, 4]
        #expect(FlowRules.percentile(50, of: values) == 3)
        #expect(FlowRules.percentile(85, of: values) == 5)
        #expect(FlowRules.percentile(85, of: [7]) == 7)
        #expect(FlowRules.percentile(50, of: []) == nil)
    }

    // MARK: Library

    @Test("markdown is cut at headings and each piece is cited by its section")
    func markdownChunks() {
        let text =
            "Abertura sem título.\n\n# Objetivo\n\nEntregar o site.\n\n## Escopo #1\n\nPáginas e formulário.\n#semespaco\n"
        let chunks = TextChunker.markdown(text)
        let expected = [
            TextChunk(location: .line(1), text: "Abertura sem título."),
            TextChunk(location: .section("Objetivo"), text: "Objetivo\n\nEntregar o site."),
            TextChunk(location: .section("Escopo #1"), text: "Escopo #1\n\nPáginas e formulário.\n#semespaco"),
        ]
        #expect(chunks == expected)
        #expect(TextChunker.markdown("").isEmpty)
        #expect(
            TextChunker.markdown("# Só o título\n") == [
                TextChunk(location: .section("Só o título"), text: "Só o título")
            ])
    }

    @Test("plain text is cut at paragraphs, located by line, and long text becomes several pieces")
    func plainChunks() {
        let chunks = TextChunker.plain("Primeiro parágrafo.\ncontinua.\n\n\nSegundo.", maxCharacters: 20)
        let expected = [
            TextChunk(location: .line(1), text: "Primeiro parágrafo.\ncontinua."),
            TextChunk(location: .line(5), text: "Segundo."),
        ]
        #expect(chunks == expected)
        #expect(TextChunker.plain("Um.\n\nDois.").count == 1)
        let pages = TextChunker.pages(["Página um.", "  \n", "Página três."])
        let locations: [ChunkLocation] = pages.map(\.location)
        let expectedLocations: [ChunkLocation] = [.page(1), .page(3)]
        #expect(locations == expectedLocations)
    }

    @Test("a location survives being stored, including a section title with a colon")
    func chunkLocations() {
        let locations: [ChunkLocation] = [.section("Escopo: fase 1"), .line(12), .page(3)]
        let restored: [ChunkLocation?] = locations.map { ChunkLocation(code: $0.code) }
        #expect(restored == locations)
        #expect(ChunkLocation(code: "page:x") == nil)
        #expect(ChunkLocation(code: "nada") == nil)
    }

    @Test("formats are told apart by extension and only text formats are read")
    func formats() {
        let names: [String] = [
            "Notas.MD", "ata.txt", "contrato.pdf", "foto.heic", "planilha.xlsx", "dados.bin", "semextensao",
        ]
        let formats: [ProjectFile.Format] = names.map(ProjectFile.Format.init(fileName:))
        let expected: [ProjectFile.Format] = [.markdown, .text, .pdf, .image, .office, .other, .other]
        #expect(formats == expected)
        let indexable: [Bool] = expected.map(\.isIndexable)
        let expectedIndexable: [Bool] = [true, true, true, false, false, false, false]
        #expect(indexable == expectedIndexable)
    }

    @Test("logical folders form a tree and odd paths are normalised")
    func folders() {
        func file(_ name: String, in folder: String) -> ProjectFile {
            ProjectFile(
                projectId: project, name: name, mode: .managedCopy, originPath: "/tmp/\(name)", folder: folder,
                addedAt: created)
        }
        let tree = FileFolder.tree(of: [
            file("b.md", in: ""), file("a.md", in: ""), file("contrato.pdf", in: "contratos/2026"),
            file("antigo.pdf", in: "contratos"),
        ])
        let top: [String] = tree.files.map(\.name)
        let expectedTop: [String] = ["a.md", "b.md"]
        #expect(top == expectedTop)
        #expect(tree.folders.map(\.path) == ["contratos"])
        #expect(tree.folders[0].files.map(\.name) == ["antigo.pdf"])
        #expect(tree.folders[0].folders.map(\.path) == ["contratos/2026"])
        #expect(tree.folders[0].folders[0].name == "2026")
        #expect(FileFolder.normalized(" contratos // 2026 /") == "contratos/2026")
    }

    // MARK: Templates and export

    @Test("a blank project starts empty and the other templates only propose deliverables and an outline")
    func templates() {
        #expect(ProjectTemplate.blank.deliverableTitles.isEmpty)
        #expect(ProjectTemplate.blank.noteOutline == nil)
        #expect(ProjectTemplate.allCases.count == 5)
        #expect(ProjectTemplate.research.deliverableTitles.count == 4)
        #expect(ProjectTemplate.personal.noteOutline != nil)
    }

    @Test("a followed folder adds its visible files under its own name, once each, up to the cap")
    func folderScan() {
        let paths = ["b.md", "atas/jan.md", ".DS_Store", ".git/config", "atas/.oculto.txt", "a.pdf"]
        let entries = FolderScan.newEntries(folderName: "Clínica", relativePaths: paths, alreadyLinked: ["a.pdf"])
        #expect(entries.map(\.relativePath) == ["atas/jan.md", "b.md"])
        #expect(entries.map(\.folder) == ["Clínica/atas", "Clínica"])
        #expect(
            FolderScan.newEntries(folderName: "X", relativePaths: paths, alreadyLinked: [], maxFiles: 2).count == 2)
        #expect(
            FolderScan.newEntries(folderName: "X", relativePaths: paths, alreadyLinked: ["a.pdf"], maxFiles: 1)
                .isEmpty)
    }

    @Test("a link keeps only web addresses with a host, and a bare host gets https")
    func links() {
        #expect(ProjectLink.address(from: " https://example.com/a?b=1 ") == "https://example.com/a?b=1")
        #expect(ProjectLink.address(from: "http://localhost:3000/x") == "http://localhost:3000/x")
        #expect(ProjectLink.address(from: "example.com/docs") == "https://example.com/docs")
        for refused in [
            "", "texto solto", "file:///etc/passwd", "javascript:alert(1)", "ftp://example.com",
            "https://ana:segredo@example.com", "mailto:ana@example.com", "notes://abc", "https://", "intranet",
        ] {
            #expect(ProjectLink.address(from: refused) == nil, "\(refused)")
        }
        let link = ProjectLink(projectId: project, url: "https://docs.example.com/x", addedAt: created)
        #expect(link.displayTitle == "docs.example.com")
        var named = link
        named.title = "Guia"
        #expect(named.displayTitle == "Guia")
    }

    @Test("CSV fields are quoted when needed and a leading formula sign is neutralised")
    func csvFields() {
        #expect(ProjectExporter.csvField("simples") == "simples")
        #expect(ProjectExporter.csvField("a, b") == "\"a, b\"")
        #expect(ProjectExporter.csvField("diz \"oi\"") == "\"diz \"\"oi\"\"\"")
        #expect(ProjectExporter.csvField("duas\nlinhas") == "\"duas\nlinhas\"")
        #expect(ProjectExporter.csvField("=SOMA(A1)") == "'=SOMA(A1)")
        #expect(ProjectExporter.csvField("-5, depois") == "\"'-5, depois\"")
    }

    @Test("an export writes the records, keeps bookmarks out and says what was left out")
    func export() throws {
        let owner = Project(
            id: project, workspaceId: workspace, name: "Site da clínica", objective: "Publicar o site",
            workflowId: Workflow.ID(), createdAt: created)
        let deliverable = Deliverable(projectId: project, title: "Versão inicial", state: .accepted, createdAt: created)
        var task = item(1, .active, estimate: 90, due: "2026-12-11").task
        task.title = "Layout, com \"aspas\""
        task.deliverableId = deliverable.id
        let managed = ProjectFile(
            projectId: project, name: "briefing.md", mode: .managedCopy, storedFileName: "x-briefing.md",
            originPath: "/Users/ana/briefing.md", addedAt: created)
        let kept = ProjectFile(
            projectId: project, name: "anotacoes.txt", mode: .managedCopy, storedFileName: "y-anotacoes.txt",
            originPath: "/Users/ana/anotacoes.txt", addedAt: created)
        let linked = ProjectFile(
            projectId: project, name: "contrato.pdf", mode: .linkedOriginal, bookmark: Data([1, 2, 3]),
            originPath: "/Users/ana/contrato.pdf", addedAt: created)
        let input = ProjectExportInput(
            project: owner, deliverables: [deliverable], tasks: [ScheduledTask(task: task, status: .active)],
            columnNames: [column: "Em andamento"], risks: [risk("Prazo", 4, 4)],
            notes: [ProjectNote(projectId: project, title: "Decisões", body: "Usar fotos reais.", createdAt: created)],
            files: [managed, kept, linked],
            links: [ProjectLink(projectId: project, url: "https://example.com/referencia", addedAt: created)])
        let export = try ProjectExporter.export(input, copiedFiles: [managed.id], now: created)

        let rows = export.tasksCSV.components(separatedBy: "\r\n")
        #expect(rows[0] == ProjectExporter.csvHeader.joined(separator: ","))
        #expect(
            rows[1].hasPrefix("1,\"Layout, com \"\"aspas\"\"\",active,Em andamento,,2026-12-11,,,90,Versão inicial,"))
        #expect(rows.count == 3)

        let json = String(decoding: export.json, as: UTF8.self)
        #expect(json.contains("\"formatVersion\" : 1"))
        #expect(json.contains("\"exportedPath\" : \"arquivos\\/briefing.md\""))
        #expect(!json.contains("bookmark"))

        #expect(export.markdown.contains("# Site da clínica"))
        #expect(export.markdown.contains("1 de 1 aceitos."))
        #expect(export.markdown.contains("- Prazo (P×I 16)"))
        #expect(export.markdown.contains("## Nota: Decisões"))
        #expect(export.markdown.contains("- [example.com](https://example.com/referencia)"))
        #expect(json.contains("example.com"))

        #expect(export.manifest.included.contains("arquivos/briefing.md"))
        let leftOut: [String] = export.manifest.leftOut.map(\.item)
        let expectedLeftOut: [String] = [
            "anotacoes.txt", "contrato.pdf", "Checklists, critérios de aceite e histórico das tarefas",
        ]
        #expect(leftOut == expectedLeftOut)
        #expect(export.manifestText.contains("- contrato.pdf: arquivo vinculado"))
    }
}
