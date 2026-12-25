import Foundation
import Testing

@testable import ShizumiCore

@Suite("Client rules")
struct ClientRulesTests {
    let workspace = Workspace.ID()
    let column = WorkflowColumn.ID()
    let created = Date(timeIntervalSince1970: 1_800_000_000)
    let client: ClientOrganization
    let project: Project
    let link: ClientProjectLink

    init() {
        client = ClientOrganization(workspaceId: workspace, name: "Clínica", slug: "clinica", createdAt: created)
        project = Project(
            workspaceId: workspace, name: "Portal administrativo", objective: "Cadastro e permissões",
            details: "Detalhe interno", workflowId: Workflow.ID(), createdAt: created)
        link = ClientProjectLink(clientId: client.id, projectId: project.id, createdAt: created)
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    func task(
        _ number: Int, _ bucket: SummaryBucket = .pending, from start: String? = nil, to end: String? = nil,
        due: String? = nil, fixed: Bool = false
    ) -> PublishableTask {
        PublishableTask(
            task: TaskItem(
                workspaceId: workspace, number: number, projectId: project.id, columnId: column,
                title: "Tarefa \(number)", details: "Descrição privada \(number)", estimateMinutes: 987_654,
                plannedDate: start.map(day), plannedEndDate: end.map(day), isPlanFixed: fixed, dueDate: due.map(day),
                blockedReason: "Motivo privado \(number)", createdAt: created),
            bucket: bucket)
    }

    func activity(
        _ title: String, on iso: String, kind: WorkActivity.Kind = .implementation,
        state: WorkActivity.State = .done, editorial: EditorialState = .published, minutes: Int? = nil
    ) -> WorkActivity {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return WorkActivity(
            workspaceId: workspace, projectId: project.id, title: title, kind: kind,
            privateSummary: "Resumo privado de \(title)", publicDescription: "Texto público de \(title)",
            state: state, occurredAt: calendar.date(byAdding: .hour, value: 10, to: day(iso).date(in: calendar))!,
            timeZoneIdentifier: "America/Sao_Paulo", durationMinutes: minutes, editorial: editorial,
            publishedRevision: editorial == .published ? 1 : 0, createdAt: created)
    }

    func source(
        tasks: [PublishableTask] = [], deliverables: [Deliverable] = [], milestones: [Milestone] = [],
        dependencies: [TaskDependency] = [], activities: [WorkActivity] = []
    ) -> ProjectionSource {
        var ids: [String: String] = [:]
        for item in tasks { ids[ItemKey.task(item.task.id)] = "pub-task-\(item.task.number)" }
        for (index, item) in deliverables.enumerated() {
            ids[ItemKey.deliverable(item.id)] = "pub-deliverable-\(index)"
        }
        for (index, item) in milestones.enumerated() { ids[ItemKey.milestone(item.id)] = "pub-milestone-\(index)" }
        return ProjectionSource(
            link: link, project: project, tasks: tasks, deliverables: deliverables, milestones: milestones,
            dependencies: dependencies, activities: activities, publicIds: ids)
    }

    func policy(
        _ fields: Set<PublishableField> = [], schedule: ScheduleDetail? = nil, selected: [PublishableTask] = [],
        all: Bool = false, excluded: Set<String> = []
    ) -> PublicationPolicy {
        PublicationPolicy(
            clientId: client.id, projectId: project.id, allowedFields: fields, scheduleDetail: schedule,
            selectedTaskIds: Set(selected.map(\.task.id)), includesAllTasks: all, excludedItems: excluded,
            updatedAt: created)
    }

    // MARK: The allowlist

    /// Puts a marker named after the field in every free-text field of a record, including fields
    /// that do not exist yet: it works on the encoded form, not on a list written by hand.
    func marked<Record: Codable>(_ record: Record, as type: String) throws -> Record {
        var object = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        for (key, value) in object {
            let marker = "MARK<\(type).\(key)>"
            let replacement: Any? =
                value is String
                ? marker : (value as? [Any]).flatMap { $0.isEmpty || $0.first is String ? [marker] : nil }
            guard let replacement else { continue }
            var candidate = object
            candidate[key] = replacement
            // Fields that are not free text (ids, enums, days) refuse the marker and keep their value.
            if (try? JSONDecoder().decode(Record.self, from: JSONSerialization.data(withJSONObject: candidate))) != nil
            {
                object = candidate
            }
        }
        return try JSONDecoder().decode(Record.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func markers(in document: ProjectDocument) throws -> Set<String> {
        let text = String(decoding: try PortalWire.encode(document), as: UTF8.self)
        return Set(
            text.components(separatedBy: "MARK<").dropFirst().compactMap { $0.components(separatedBy: ">").first })
    }

    func markedSource() throws -> ProjectionSource {
        var item = task(1, .inProgress, from: "2026-12-07", to: "2026-12-09", due: "2026-12-10")
        item.task.tags = ["interno"]
        item.task = try marked(item.task, as: "task")
        var meeting = activity("Reunião", on: "2026-12-08", kind: .meeting, minutes: 60)
        meeting.taskIds = [item.task.id]
        meeting = try marked(meeting, as: "activity")
        var tagged = project
        tagged.tags = ["interno"]
        tagged.scopeIncluded = "x"
        tagged.scopeExcluded = "x"
        tagged.successCriterion = "x"
        let deliverable = try marked(
            Deliverable(
                projectId: project.id, title: "Entrega", details: "Detalhe", state: .accepted, createdAt: created),
            as: "deliverable")
        let milestone = try marked(
            Milestone(
                workspaceId: workspace, projectId: project.id, title: "Marco", day: day("2026-12-11"),
                createdAt: created),
            as: "milestone")
        var result = source(tasks: [item], deliverables: [deliverable], milestones: [milestone], activities: [meeting])
        result.project = try marked(tagged, as: "project")
        return result
    }

    @Test("with everything allowed, only the listed fields of each record leave; a private field never does")
    func allowlistAtItsWidest() throws {
        let source = try markedSource()
        let everything = policy(Set(PublishableField.allCases), schedule: .allTasks, all: true)
        let found = try markers(in: ProjectionBuilder.document(source, policy: everything))
        let allowed: Set<String> = [
            "project.name", "project.objective", "task.title", "milestone.title", "activity.title",
            "activity.publicDescription", "activity.publicId",
        ]
        #expect(found.subtracting(allowed).isEmpty)
        #expect(found == allowed)
    }

    @Test("a policy that allows nothing lets out the project's name and nothing else")
    func privateByDefault() throws {
        let found = try markers(in: ProjectionBuilder.document(try markedSource(), policy: policy()))
        #expect(found == ["project.name"])
    }

    @Test("each field of the policy opens its own content and no other")
    func eachFieldAlone() throws {
        let source = try markedSource()
        let opens: [PublishableField: Set<String>] = [
            .projectDescription: ["project.objective"], .tasks: ["task.title"], .nextSteps: ["task.title"],
            .activities: ["activity.title", "activity.publicDescription", "activity.publicId"],
        ]
        for field in PublishableField.allCases {
            let found = try markers(in: ProjectionBuilder.document(source, policy: policy([field], all: true)))
            #expect(found == (opens[field] ?? []).union(["project.name"]), "field \(field.rawValue)")
        }
    }

    @Test("no internal identifier, estimate, blocked reason or private text is in the bytes")
    func nothingPrivateInTheBytes() throws {
        let first = task(1, .inProgress, from: "2026-12-07", to: "2026-12-09", due: "2026-12-10")
        let second = task(2, .pending, from: "2026-12-10")
        var done = activity("Cadastro de usuários", on: "2026-12-08", minutes: 90)
        done.taskIds = [first.task.id, second.task.id]
        done.author = "Autora externa"
        done.evidence = "Evidência interna"
        let deliverable = Deliverable(
            projectId: project.id, title: "Entrega", details: "Detalhe privado", createdAt: created)
        let milestone = Milestone(
            workspaceId: workspace, projectId: project.id, title: "Marco", day: day("2026-12-11"), createdAt: created)
        let source = source(
            tasks: [first, second], deliverables: [deliverable], milestones: [milestone],
            dependencies: [TaskDependency(predecessorId: first.task.id, successorId: second.task.id)],
            activities: [done])
        let everything = policy(Set(PublishableField.allCases), schedule: .allTasks, all: true)
        let text = String(
            decoding: try PortalWire.encode(ProjectionBuilder.document(source, policy: everything)), as: UTF8.self)
        let internalIDs: [String] = [
            workspace.description, project.id.description, client.id.description, first.task.id.description,
            second.task.id.description, done.id.description, deliverable.id.description, milestone.id.description,
            column.description,
        ]
        for id in internalIDs { #expect(!text.localizedCaseInsensitiveContains(id)) }
        for secret in ["privad", "987654", "Detalhe interno", "Motivo", "Autora", "Evidência"] {
            #expect(!text.contains(secret))
        }
        #expect(!text.contains("null"))
    }

    // MARK: Content rules

    @Test("dates, duration and task links appear only with their own permission")
    func gatedDetails() {
        let planned = task(1, .inProgress, from: "2026-12-07", to: "2026-12-09", due: "2026-12-10", fixed: true)
        var work = activity("Permissões", on: "2026-12-08", minutes: 45)
        work.taskIds = [planned.task.id]
        let source = source(tasks: [planned], activities: [work])

        let bare = ProjectionBuilder.document(source, policy: policy([.tasks, .activities], selected: [planned]))
        #expect(bare.tasks.first?.payload.estimatedDate == nil)
        #expect(bare.activities.first?.payload.durationMinutes == nil)
        #expect(bare.activities.first?.payload.taskId == "pub-task-1")
        #expect(bare.activities.first?.payload.occurredOn == "2026-12-08")
        #expect(bare.activities.first?.payload.projectId == link.publicId)

        let full = ProjectionBuilder.document(
            source, policy: policy([.tasks, .dates, .activities, .activityDuration], selected: [planned]))
        #expect(full.tasks.first?.payload.estimatedDate == "2026-12-09")
        #expect(full.tasks.first?.payload.status == "doing")
        #expect(full.activities.first?.payload.durationMinutes == 45)

        // The activity is out, the task is not: the link to it stays home.
        let alone = ProjectionBuilder.document(source, policy: policy([.activities]))
        #expect(alone.activities.first?.payload.taskId == nil)
    }

    @Test("only selected tasks are listed; an exclusion wins over 'all'; canceled tasks never leave")
    func taskSelection() {
        let tasks = [task(1), task(2, .inProgress), task(3, .canceled), task(4, .done)]
        let source = source(tasks: tasks)
        let chosen: [String] = ProjectionBuilder.document(source, policy: policy([.tasks], selected: [tasks[1]]))
            .tasks.map(\.payload.title)
        #expect(chosen == ["Tarefa 2"])
        let all: [String] = ProjectionBuilder.document(
            source, policy: policy([.tasks], all: true, excluded: [ItemKey.task(tasks[0].task.id)])
        ).tasks.map(\.payload.title)
        #expect(all == ["Tarefa 2", "Tarefa 4"])
    }

    @Test("progress is accepted deliverables over the total, and absent when there are none")
    func progress() {
        let deliverables = [
            Deliverable(projectId: project.id, title: "A", state: .accepted, createdAt: created),
            Deliverable(projectId: project.id, title: "B", state: .delivered, position: 1, createdAt: created),
        ]
        let with = ProjectionBuilder.document(source(deliverables: deliverables), policy: policy([.progress]))
        #expect(with.project.progress == ProgressPayload(done: 1, total: 2, method: ProjectionBuilder.progressMethod))
        let without = ProjectionBuilder.document(
            source(tasks: [task(1, .done)]), policy: policy([.progress], all: true))
        #expect(without.project.progress == nil)
    }

    @Test("next steps are open tasks, dated ones first, at most five, as titles only")
    func nextSteps() {
        let tasks = [
            task(1, .done), task(2, .pending), task(3, .inProgress, due: "2026-12-12"),
            task(4, .pending, from: "2026-12-09"), task(5), task(6), task(7), task(8),
        ]
        let source = source(tasks: tasks)
        let plain = ProjectionBuilder.document(source, policy: policy([.nextSteps], all: true)).project.nextSteps
        #expect(plain == ["Tarefa 4", "Tarefa 3", "Tarefa 2", "Tarefa 5", "Tarefa 6"])
        #expect(ProjectionBuilder.document(source, policy: policy([.tasks], all: true)).project.nextSteps == nil)
    }

    @Test("the project status is the external one and always goes out")
    func projectStatus() {
        var paused = project
        paused.status = .paused
        var source = source()
        source.project = paused
        #expect(ProjectionBuilder.document(source, policy: policy()).project.status == "waiting")
    }

    // MARK: Editorial flow

    @Test("content moves by explicit acts; publishing and correcting are not hand moves")
    func editorialMoves() {
        #expect(EditorialState.private.canMove(to: .draft))
        #expect(EditorialState.draft.canMove(to: .approved))
        #expect(EditorialState.published.canMove(to: .draft))
        #expect(EditorialState.withdrawn.canMove(to: .draft))
        #expect(!EditorialState.private.canMove(to: .published))
        #expect(!EditorialState.draft.canMove(to: .published))
        #expect(!EditorialState.approved.canMove(to: .published))
        #expect(!EditorialState.withdrawn.canMove(to: .published))
    }

    @Test("an edit under review does not change what is out; a withdrawn activity is out of everything")
    func externalVersion() throws {
        var work = activity("Cadastro", on: "2026-12-08")
        work.publishedCopy = try work.frozen()
        // Edited after publication, back to review.
        work.publicDescription = "Texto novo ainda não aprovado"
        work.editorial = .draft
        let source = source(activities: [work])
        let out = ProjectionBuilder.document(source, policy: policy([.activities])).activities
        #expect(out.first?.payload.description == "Texto público de Cadastro")

        work.editorial = .withdrawn
        #expect(
            ProjectionBuilder.document(self.source(activities: [work]), policy: policy([.activities])).activities
                .isEmpty)

        let never = activity("Rascunho", on: "2026-12-08", editorial: .draft)
        #expect(never.external == nil)
        #expect(activity("Aprovada", on: "2026-12-08", editorial: .approved).external == nil)
    }

    @Test("an activity names only projects that show activities, its own first, the same in every document")
    func activityProjects() {
        let other = Project.ID()
        var shared = activity("Revisão", on: "2026-12-08")
        shared.additionalProjectIds = [other]
        var source = source(activities: [shared])
        let alone = ProjectionBuilder.document(source, policy: policy([.activities])).activities.first?.payload
        #expect(alone?.projectId == link.publicId)
        #expect(alone?.additionalProjectIds == nil)
        source.activityProjects = [project.id: link.publicId, other: "pub-other-project"]
        let both = ProjectionBuilder.document(source, policy: policy([.activities])).activities.first?.payload
        #expect(both?.projectId == link.publicId)
        #expect(both?.additionalProjectIds == ["pub-other-project"])
    }

    // MARK: External schedule

    @Test("the three levels: milestones, then chosen tasks, then every allowed task; each says its level")
    func scheduleLevels() {
        let tasks = [task(1, .inProgress, from: "2026-12-07", to: "2026-12-09"), task(2, .pending, from: "2026-12-10")]
        let source = source(
            tasks: tasks,
            deliverables: [Deliverable(projectId: project.id, title: "Entrega", state: .accepted, createdAt: created)],
            milestones: [
                Milestone(
                    workspaceId: workspace, projectId: project.id, title: "Marco", day: day("2026-12-11"),
                    isFixed: true, createdAt: created),
                // Of no project: a personal date, never on a client's schedule.
                Milestone(workspaceId: workspace, title: "Pessoal", day: day("2026-12-12"), createdAt: created),
            ])
        func kinds(_ policy: PublicationPolicy) -> [String] {
            ProjectionBuilder.document(source, policy: policy).schedule.map {
                "\($0.payload.kind):\($0.payload.title):\($0.payload.detail)"
            }
        }
        #expect(ProjectionBuilder.document(source, policy: policy()).schedule.isEmpty)
        #expect(kinds(policy(schedule: .milestones)) == ["milestone:Marco:milestones"])
        #expect(
            kinds(policy(schedule: .selectedTasks, selected: [tasks[1]]))
                == ["delivery:Tarefa 2:selected", "milestone:Marco:milestones"])
        #expect(
            kinds(policy(schedule: .allTasks, selected: [tasks[1]]))
                == ["interval:Tarefa 1:all", "delivery:Tarefa 2:selected", "milestone:Marco:milestones"])
    }

    @Test("a forecast note goes out on its own schedule item only when the policy lets notes out")
    func forecastNotes() throws {
        let tasks = [task(1, .inProgress, from: "2026-12-07", to: "2026-12-09"), task(2, .pending)]
        let milestone = Milestone(
            workspaceId: workspace, projectId: project.id, title: "Marco", day: day("2026-12-11"), createdAt: created)
        var source = source(tasks: tasks, milestones: [milestone])
        source.forecastNotes = [
            ItemKey.milestone(milestone.id): "  Adiado: o cliente pediu mais uma rodada de revisão.  ",
            ItemKey.task(tasks[0].task.id): "Depende da aprovação do layout.",
            // An undated task is not on the schedule, so its note has nowhere to go.
            ItemKey.task(tasks[1].task.id): "Nota sem lugar",
        ]
        func notes(_ policy: PublicationPolicy) -> [String] {
            ProjectionBuilder.document(source, policy: policy).schedule.compactMap(\.payload.note)
        }
        #expect(notes(policy([.tasks], schedule: .allTasks, all: true)).isEmpty)
        let allowed = policy([.forecastNotes], schedule: .allTasks, all: true)
        #expect(
            notes(allowed) == [
                "Depende da aprovação do layout.", "Adiado: o cliente pediu mais uma rodada de revisão.",
            ])
        #expect(notes(policy([.forecastNotes], schedule: .milestones)).count == 1)
        let bytes = String(
            decoding: try PortalWire.encode(ProjectionBuilder.document(source, policy: allowed)), as: UTF8.self)
        #expect(!bytes.contains("Nota sem lugar"))
        // The person's scope says whether notes are shown, project by project.
        let person = PortalMembership(clientId: client.id, name: "Ana", email: "ana@example.com", createdAt: created)
        let scope = person.scope(projects: [("p-a", allowed), ("p-b", policy([.tasks], schedule: .milestones))])
        #expect(
            scope.show.forecastNotes && scope.byProject[0].show.forecastNotes && !scope.byProject[1].show.forecastNotes)
        #expect(throws: ClientError.noteTooLong) { try ForecastNote.checked(String(repeating: "a", count: 501)) }
        #expect(try ForecastNote.checked("   ") == nil)
    }

    @Test("a single day gets no bar; fixed, forecast and done are told apart; undated tasks stay off")
    func scheduleShapes() throws {
        let tasks = [
            task(1, .done, from: "2026-12-07", to: "2026-12-09", fixed: true), task(2, .pending, from: "2026-12-10"),
            task(3, .pending, due: "2026-12-15"), task(4, .pending),
        ]
        let items = ProjectionBuilder.document(source(tasks: tasks), policy: policy(schedule: .allTasks)).schedule
            .map(\.payload)
        let titles: [String] = items.map(\.title)
        #expect(titles == ["Tarefa 1", "Tarefa 2", "Tarefa 3"])
        #expect(items[0].kind == "interval" && items[0].end == "2026-12-09")
        #expect(items[0].dateKind == "fixed" && items[0].done)
        #expect(items[1].kind == "delivery" && items[1].end == nil)
        #expect(items[1].dateKind == "estimate" && !items[1].done)
        // A deadline with no plan is a promise, shown as a day.
        #expect(items[2].start == "2026-12-15" && items[2].end == nil && items[2].dateKind == "fixed")
    }

    @Test("a dependency line needs both ends on the schedule and its own permission")
    func scheduleDependencies() {
        let tasks = [
            task(1, .pending, from: "2026-12-07"), task(2, .pending, from: "2026-12-08"),
            task(3, .pending, from: "2026-12-09"),
        ]
        let edges = [
            TaskDependency(predecessorId: tasks[0].task.id, successorId: tasks[1].task.id),
            TaskDependency(predecessorId: tasks[1].task.id, successorId: tasks[2].task.id),
        ]
        let source = source(tasks: tasks, dependencies: edges)
        func lines(_ policy: PublicationPolicy) -> [Identified<DependencyPayload>] {
            ProjectionBuilder.document(source, policy: policy).dependencies
        }
        #expect(lines(policy(schedule: .allTasks)).isEmpty)
        #expect(lines(policy([.dependencies], schedule: .allTasks)).count == 2)
        // Task 3 is private: the line into it disappears with it, and nothing says it existed.
        let partial = lines(policy([.dependencies], schedule: .selectedTasks, selected: [tasks[0], tasks[1]]))
        #expect(
            partial == [
                Identified(
                    id: ProjectionBuilder.dependencyID(from: "pub-task-1", to: "pub-task-2"),
                    payload: DependencyPayload(projectId: link.publicId, fromId: "pub-task-1", toId: "pub-task-2"))
            ])
        #expect(
            ProjectionBuilder.dependencyID(from: "a", to: "b") != ProjectionBuilder.dependencyID(from: "b", to: "a"))
    }

    @Test("meetings are on the schedule only when allowed, and only published ones")
    func scheduleMeetings() {
        let meetings = [
            activity("Alinhamento", on: "2026-12-08", kind: .meeting, state: .planned),
            activity("Interna", on: "2026-12-09", kind: .meeting, editorial: .private),
            activity("Código", on: "2026-12-09"),
        ]
        let source = source(activities: meetings)
        #expect(ProjectionBuilder.document(source, policy: policy(schedule: .milestones)).schedule.isEmpty)
        let items = ProjectionBuilder.document(source, policy: policy([.meetings], schedule: .milestones)).schedule
        let titles: [String] = items.map(\.payload.title)
        #expect(titles == ["Alinhamento"])
        #expect(items.first?.payload.kind == "meeting" && items.first?.payload.done == false)
    }

    // MARK: Reports

    @Test("the summary groups published work by day and project, in a fixed order, and adds no words")
    func deterministicSummary() throws {
        let activities = [
            activity("Permissões", on: "2026-12-08", minutes: 30), activity("Cadastro", on: "2026-12-07"),
            activity("Planejada", on: "2026-12-08", state: .planned), activity("Fora do período", on: "2026-12-20"),
            activity("Privada", on: "2026-12-08", editorial: .private),
        ]
        let document = ProjectionBuilder.document(source(activities: activities), policy: policy([.activities]))
        func report() -> ReportDocument {
            ReportBuilder.document(
                title: "Semana", from: day("2026-12-07"), through: day("2026-12-13"), version: 1, cutoffAt: created,
                projects: [document])
        }
        let built = report()
        let days: [String] = built.days.map(\.day)
        #expect(days == ["2026-12-07", "2026-12-08"])
        let lines: [String] = built.days.flatMap { $0.projects.flatMap { $0.lines.map(\.title) } }
        #expect(lines == ["Cadastro", "Permissões"])
        // Duration was not allowed in the projection, so the report cannot have it.
        #expect(built.days[1].projects[0].lines[0].durationMinutes == nil)
        #expect(try PortalWire.encode(built) == PortalWire.encode(report()))

        let payload = built.payload(projectIds: [link.publicId])
        let headings: [String] = payload.sections.map(\.heading)
        #expect(headings == ["7 de dezembro de 2026", "8 de dezembro de 2026"])
        #expect(payload.sections[0].items == ["Portal administrativo: Cadastro. Texto público de Cadastro"])
        #expect(payload.sources?.count == 2)
        let empty = ReportBuilder.document(
            title: "Vazio", from: day("2027-01-01"), through: day("2027-01-02"), version: 1, cutoffAt: created,
            projects: [document]
        ).payload(projectIds: [link.publicId])
        #expect(empty.sections.count == 1 && empty.sections[0].items.isEmpty && empty.sources == nil)
    }

    // MARK: Wire format (docs/portal/api.md)

    @Test("an upsert carries exactly the envelope fields; a withdrawal has no payload; nothing is null")
    func envelope() throws {
        let upsert = WireOperation(
            operationId: "op_0123456789abcdef", type: .upsert, id: "task-0001", clientId: "client-0001", revision: 2,
            policyVersion: 3, payload: .task(TaskPayload(projectId: "project-0001", title: "Cadastro", status: "doing"))
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: PortalWire.encode(upsert)) as? [String: Any])
        #expect(
            Set(object.keys) == [
                "operationId", "type", "kind", "id", "clientId", "revision", "policyVersion", "payload",
            ])
        #expect(object["kind"] as? String == "task")
        let payload = try #require(object["payload"] as? [String: Any])
        #expect(Set(payload.keys) == ["projectId", "title", "status"])
        #expect(try PortalWire.decode(WireOperation.self, from: PortalWire.encode(upsert)) == upsert)

        let withdrawal = WireOperation(
            withdrawing: .scheduleItem, id: "item-0001", clientId: "client-0001", revision: 4, policyVersion: 3)
        let bytes = String(decoding: try PortalWire.encode(withdrawal), as: UTF8.self)
        #expect(!bytes.contains("payload") && !bytes.contains("null") && bytes.contains("\"type\":\"withdraw\""))
        #expect(try PortalWire.decode(WireOperation.self, from: PortalWire.encode(withdrawal)) == withdrawal)
    }

    @Test("the acknowledgement of the portal is read as it is written, fractional seconds included")
    func acknowledgement() throws {
        let body = Data(
            """
            {"operationId":"op_7f3c2a9e1b4d5c6f","status":"applied","type":"invite","kind":"invitation",
            "id":"item_0a1b2c3d4e5f","revision":3,"policyVersion":2,"state":"invited",
            "appliedAt":"2026-12-03T20:15:00.000Z","expiresAt":"2026-12-06T20:15:00.000Z"}
            """.utf8)
        let ack = try PortalWire.decode(WireAck.self, from: body)
        #expect(ack.kind == .invitation && ack.state == "invited" && ack.revision == 3)
        #expect(ack.expiresAt == ack.appliedAt.addingTimeInterval(3 * 86_400))
    }

    @Test("an invitation token is 32 random bytes in base64url, never the same twice")
    func invitationToken() {
        let tokens = (0..<20).map { _ in PortalWire.newToken() }
        #expect(Set(tokens).count == 20)
        for token in tokens {
            #expect(token.count == 43)
            #expect(token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        }
    }

    @Test("a person's scope keeps each project's policy, joined only to list pages; access names the state")
    func membershipScope() {
        var person = PortalMembership(clientId: client.id, name: "Ana", email: "ana@example.com", createdAt: created)
        let narrow = policy([.activities, .dates], schedule: .milestones)
        let wide = policy([.reports, .progress], schedule: .selectedTasks)
        let scope = person.scope(projects: [("p-b", wide), ("p-a", narrow)])
        #expect(scope.projects == ["p-a", "p-b"])
        #expect(scope.sections == ScopeSections(activities: true, schedule: true, reports: true))
        #expect(scope.scheduleDetail == "selected")
        #expect(
            scope.show
                == ScopeShow(
                    durations: false, estimatedDates: true, dependencies: false, meetings: false, progress: true))
        // Each project keeps its own policy: the joined view above never reaches an item.
        #expect(scope.byProject.map(\.project) == ["p-a", "p-b"])
        #expect(scope.byProject[0].sections == ScopeSections(activities: true, schedule: true, reports: false))
        #expect(scope.byProject[0].scheduleDetail == "milestones" && !scope.byProject[0].show.progress)
        #expect(scope.byProject[1].scheduleDetail == "selected" && !scope.byProject[1].show.estimatedDates)
        let none = person.scope(projects: [])
        #expect(none.sections == ScopeSections(activities: false, schedule: false, reports: false))
        #expect(person.access == "enabled")
        person.state = .suspended
        #expect(person.access == "suspended")
        person.state = .revoked
        #expect(person.access == "revoked")
    }

    @Test("a person's own policy only narrows the project's: fields, level, tasks and exclusions")
    func personalPolicyNarrows() {
        let tasks = [task(1), task(2), task(3)]
        let project = policy(
            [.activities, .dates, .tasks], schedule: .selectedTasks, selected: [tasks[0], tasks[1]],
            excluded: ["milestone:a"])
        var personal = policy([.activities, .reports, .tasks], schedule: .allTasks, selected: [tasks[1], tasks[2]])
        personal.membershipId = PortalMembership.ID()
        let narrowed = project.narrowed(by: personal)
        #expect(narrowed.allowedFields == [.activities, .tasks])
        #expect(narrowed.scheduleDetail == .selectedTasks)
        #expect(narrowed.selectedTaskIds == [tasks[1].task.id])
        #expect(narrowed.excludedItems == ["milestone:a"])
        #expect(narrowed.membershipId == personal.membershipId)
        // No schedule on either side means no schedule; no personal policy means the project's.
        personal.scheduleDetail = nil
        #expect(project.narrowed(by: personal).scheduleDetail == nil)
        #expect(project.narrowed(by: nil) == project)
        // "All tasks" on one side takes the other side's choice.
        let all = policy([.tasks], all: true)
        #expect(all.narrowed(by: project).selectedTaskIds == project.selectedTaskIds)
        #expect(!all.narrowed(by: project).includesAllTasks)
        #expect(project.narrowed(by: all).selectedTaskIds == project.selectedTaskIds)
    }

    @Test("the access log reads both logs as words, newest first, and filters by person and by project")
    func accessLog() throws {
        let at = { (seconds: TimeInterval) in Date(timeIntervalSince1970: 1_800_000_000 + seconds) }
        let index = AccessLogIndex(subjects: [
            "p-site": .init(name: "Site", projects: ["p-site"]),
            "p-app": .init(name: "App", projects: ["p-app"]),
            "r-1": .init(name: "Semana", projects: ["p-site"]),
            "m-ana": .init(name: "Ana", person: "m-ana"),
            "t-1": .init(name: "Página", projects: ["p-app"]),
        ])
        let access = [
            WireEvent(id: 1, at: at(10), action: "sign_in", result: "ok", membershipId: "m-ana"),
            WireEvent(
                id: 2, at: at(20), action: "view", resource: "projeto:p-site", result: "ok", membershipId: "m-ana"),
            WireEvent(
                id: 3, at: at(30), action: "view", resource: "relatorio:r-1", result: "ok", membershipId: "m-bia"),
            WireEvent(id: 4, at: at(40), action: "denied", resource: "clinica:projeto:p-x", result: "denied"),
        ]
        let admin = [
            WireEvent(id: 1, at: at(5), action: "upsert:membership", resource: "m-ana", result: "applied:revoked"),
            WireEvent(id: 2, at: at(15), action: "upsert:task", resource: "t-1", result: "applied:published"),
            WireEvent(id: 3, at: at(25), action: "upsert:task", resource: "t-1", result: "refused:scope_mismatch"),
        ]
        let lines = AccessLog.lines(access: access, admin: admin, index: index)
        #expect(lines.map(\.at) == lines.map(\.at).sorted(by: >))
        #expect(lines.first?.text == "Teve o acesso negado" && lines.first?.isRefusal == true)
        let texts = Set(lines.map(\.text))
        #expect(
            texts.isSuperset(of: [
                "Entrou no portal", "Abriu o projeto Site", "Abriu o relatório Semana", "Acesso revogado: Ana",
                "Publicação de tarefa: Página", "Recusado pelo portal (scope_mismatch): Publicação de tarefa: Página",
            ]))
        #expect(AccessLog.filter(lines, person: "m-ana", project: nil).count == 3)
        #expect(
            AccessLog.filter(lines, person: nil, project: "p-site").map(\.text) == [
                "Abriu o relatório Semana", "Abriu o projeto Site",
            ])
        #expect(AccessLog.filter(lines, person: "m-ana", project: "p-app").isEmpty)
        #expect(AccessLog.filter(lines, person: nil, project: nil).count == lines.count)
    }

    @Test("the reporter rewords known lines only, adds none, and the payload reads the wording")
    func clientReporter() throws {
        let line = { (title: String, text: String) in
            ReportLine(activityPublicId: "a-\(title)", title: title, description: text, kind: "implementation")
        }
        let document = ReportDocument(
            title: "Semana", periodStart: "2026-12-07", periodEnd: "2026-12-11", version: 1, cutoffAt: created,
            days: [
                ReportDay(
                    day: "2026-12-07",
                    projects: [
                        ReportProject(
                            projectPublicId: "p", name: "Site", lines: [line("Cadastro", "No ar"), line("Busca", "")])
                    ])
            ])
        let request = ClientReporter.request(for: document)
        #expect(request.tools.isEmpty)
        #expect(request.messages.first?.text.hasSuffix("L1: Site: Cadastro. No ar\nL2: Site: Busca") == true)

        #expect(ClientReporter.applying("Sem chaves aqui.\nL7: fora", to: document, by: "local") == nil)
        let long = String(repeating: "a", count: 400)
        let worded = try #require(
            ClientReporter.applying(
                "  L2:  A busca ficou pronta.  \nL3: linha nova\nL1: \(long)", to: document, by: "local"))
        let lines = worded.days[0].projects[0].lines
        #expect(lines.count == 2 && lines[1].wording == "A busca ficou pronta.")
        #expect(lines[0].wording?.count == ClientReporter.maxLineLength)
        #expect(ClientReporter.sameFacts(document, worded) && worded.wordedBy == "local")
        #expect(worded.payload(projectIds: ["p"]).sections[0].items[1] == "Site: A busca ficou pronta.")
        #expect(document.payload(projectIds: ["p"]).sections[0].items == ["Site: Cadastro. No ar", "Site: Busca"])
    }

    @Test("the client's address segment follows the portal's rule and the zone travels with it")
    func clientPayload() {
        var named = client
        named.slug = ""
        named.name = "Clínica São José & Cia."
        named.timeZoneIdentifier = "America/Fortaleza"
        #expect(
            named.payload
                == ClientPayload(
                    slug: "clinica-sao-jose-cia", name: "Clínica São José & Cia.", timezone: "America/Fortaleza"))
        named.slug = "ab"
        #expect(named.payload.slug == "ab-" + named.publicId.prefix(8))
        named.slug = String(repeating: "a", count: 39) + "-b"
        #expect(named.payload.slug.count == 39)
        named.displayBrand = "Marca"
        #expect(named.payload.name == "Marca")
        // A logo travels only when it is a PNG or JPEG within the limit.
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        named.logo = png
        #expect(named.payload.logo == LogoPayload(contentType: "image/png", data: png.base64EncodedString()))
        named.logo = Data("%PDF-1.4".utf8)
        #expect(named.payload.logo == nil)
        named.logo = Data([0xFF, 0xD8, 0xFF]) + Data(count: ClientLogo.maxBytes)
        #expect(named.payload.logo == nil)
        #expect(throws: ClientError.logoTooLarge) { try ClientLogo.checked(named.logo!) }
    }

    // MARK: Outbox

    func operation(
        _ type: OperationType, _ entity: String, revision: Int = 1, after seconds: TimeInterval = 0,
        state: OutboxOperation.State = .pending
    ) -> OutboxOperation {
        OutboxOperation(
            sequence: Int(seconds), workspaceId: workspace, clientId: client.id, type: type, entity: entity,
            revision: revision, body: Data(), state: state, nextAttemptAt: created, createdAt: created)
    }

    @Test("retries wait longer each time, up to an hour")
    func backoff() {
        let delays: [TimeInterval] = [1, 2, 3, 4, 20].map(OutboxRules.delay(afterAttempts:))
        #expect(delays == [5, 10, 20, 40, 3600])
    }

    @Test("removals and revocations go first; then the oldest; what is not due waits")
    func deliveryOrder() {
        var later = operation(.upsert, "client:a", after: 5)
        later.nextAttemptAt = created.addingTimeInterval(600)
        let operations = [
            operation(.upsert, "project:p", after: 1), operation(.upsert, "client:a"),
            operation(.revoke, "membership:m", after: 9), operation(.upsert, "client:b", state: .acked),
            later,
        ]
        let order: [String] = OutboxRules.due(operations, at: created.addingTimeInterval(60)).map(\.entity)
        #expect(order == ["membership:m", "client:a", "project:p"])
    }

    @Test("an operation waiting after a failure holds back everything behind it")
    func waitingHeadBlocks() {
        var failed = operation(.upsert, "client:a")
        failed.nextAttemptAt = created.addingTimeInterval(5)
        let behind = operation(.upsert, "project:p", after: 1)
        let early: [String] = OutboxRules.due([failed, behind], at: created.addingTimeInterval(4)).map(\.entity)
        let ready: [String] = OutboxRules.due([failed, behind], at: created.addingTimeInterval(5)).map(\.entity)
        #expect(early.isEmpty)
        #expect(ready == ["client:a", "project:p"])
    }

    @Test("a newer revision replaces a pending older one; a revocation cancels the invitation on its way")
    func supersededOperations() {
        let old = operation(.upsert, "project:p", revision: 1)
        let invitation = operation(.invite, "invitation:m1")
        let otherInvitation = operation(.invite, "invitation:m2")
        let tombstone = operation(.withdraw, "activity:x")
        let open = [old, invitation, otherInvitation, tombstone]

        let newer = operation(.upsert, "project:p", revision: 2)
        #expect(OutboxRules.superseded(by: newer, among: open) == [old.id])

        let revoke = operation(.revoke, "membership:m1", revision: 2)
        #expect(OutboxRules.superseded(by: revoke, among: open) == [invitation.id])

        let withdraw = operation(.withdraw, "project:p", revision: 2)
        #expect(OutboxRules.superseded(by: withdraw, among: open) == [old.id])
        // Content never cancels a removal.
        #expect(OutboxRules.superseded(by: operation(.upsert, "activity:x", revision: 9), among: open).isEmpty)
    }

    @Test("the status shown comes from the latest operation of the thing")
    func publicationStatus() {
        var op = operation(.upsert, "project:p")
        #expect(PublicationStatus.of(nil) == nil)
        #expect(PublicationStatus.of(op) == .pendingSend)
        op.lastError = "sem conexão"
        #expect(PublicationStatus.of(op) == .error("sem conexão"))
        op.state = .acked
        op.ackedAt = created
        #expect(PublicationStatus.of(op) == .published(at: created))
        var gone = operation(.withdraw, "project:p", revision: 2)
        #expect(PublicationStatus.of(gone) == .withdrawalPending)
        gone.state = .acked
        #expect(PublicationStatus.of(gone) == .withdrawn)
    }

    @Test("the token travels only over https, or plain http to this Mac")
    func portalAddress() {
        #expect(PortalSettings(baseURL: "https://portal.example.com").url != nil)
        #expect(PortalSettings(baseURL: "http://127.0.0.1:3100").url != nil)
        #expect(PortalSettings(baseURL: "http://localhost:3100").url != nil)
        #expect(PortalSettings(baseURL: "http://portal.example.com").url == nil)
        #expect(PortalSettings(baseURL: "").url == nil)
    }

    // MARK: Small rules

    @Test("addresses are normalized or refused; the portal address segment comes from the name")
    func emailAndSlug() {
        #expect(PortalMembership.normalized(email: "  Rafael@Example.COM ") == "rafael@example.com")
        for bad in ["rafael", "rafael@", "@example.com", "a b@example.com", "rafael@example", "a@b@c.com"] {
            #expect(PortalMembership.normalized(email: bad) == nil)
        }
        #expect(ClientOrganization.slug(from: "Clínica São José & Cia.") == "clinica-sao-jose-cia")
    }

    @Test("the same value always encodes to the same bytes, and survives a round trip")
    func stableEncoding() throws {
        let tasks = [task(1, .inProgress, from: "2026-12-07", to: "2026-12-09")]
        let document = ProjectionBuilder.document(
            source(tasks: tasks, activities: [activity("Cadastro", on: "2026-12-08", minutes: 30)]),
            policy: policy(Set(PublishableField.allCases), schedule: .allTasks, all: true))
        let bytes = try PortalWire.encode(document)
        #expect(try PortalWire.encode(PortalWire.decode(ProjectDocument.self, from: bytes)) == bytes)
        #expect(try PortalWire.decode(ProjectDocument.self, from: bytes) == document)
    }
}
