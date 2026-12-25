import Foundation
import GRDB
import ShizumiCore
import ShizumiLocalization

/// What applying a proposal created or changed, so the caller can register its undo.
public struct AppliedChange: Equatable, Sendable {
    public var createdTasks: [TaskItem.ID] = []
    public var deliverables: [Deliverable.ID] = []
    public var risk: RiskItem.ID?
    public var memory: MemoryItem.ID?
    public var inboxItem: InboxItem.ID?
    /// The version of the plan an approved plan or replan left behind.
    public var planVersion: PlanVersion.ID?
    /// The inverse proposal, for changes that are undone by another change (tags).
    public var undo: ProposalPayload?

    public init() {}
}

/// The dates the planning engine gives a proposed plan, and what it could not solve.
public struct PlanPreview: Equatable, Sendable {
    /// One per step, in order. Nil when the step has no estimate or does not fit.
    public var spans: [PlannedSpan?]
    public var notes: [String]

    public init(spans: [PlannedSpan?], notes: [String]) {
        self.spans = spans
        self.notes = notes
    }
}

extension AppDatabase {
    // MARK: Facts for the executor

    func scheduledTask(_ db: Database, where condition: String, _ arguments: StatementArguments) throws
        -> ScheduledTask?
    {
        try ScheduledTask.fetchOne(
            db,
            sql: """
                SELECT task.*, workflowColumn.semanticStatus FROM task
                JOIN workflowColumn ON workflowColumn.id = task.columnId WHERE \(condition)
                """, arguments: arguments)
    }

    public func task(number: Int, in workspaceID: Workspace.ID) throws -> ScheduledTask? {
        try read { db in
            try scheduledTask(db, where: "task.workspaceId = ? AND task.number = ?", [workspaceID, number])
        }
    }

    /// The current state of what a proposal names. Read from the records, never from the model.
    public func policyFacts(for payload: ProposalPayload, scope: ChatScope, in workspaceID: Workspace.ID) throws
        -> PolicyFacts
    {
        let autonomy = try autonomy(for: workspaceID)
        let paused = try areAgentsPaused(in: workspaceID)
        let money = payload.isFinancial ? try finance(for: workspaceID) : nil
        let clientProjects = try clientProjects(of: scope, in: workspaceID)
        let version = try policyVersion(in: workspaceID)
        let assisted = try assistedActions(for: workspaceID)
        return try read { db in
            var facts = PolicyFacts(scope: scope, autonomy: autonomy, isPaused: paused)
            facts.clientProjects = clientProjects
            facts.policyVersion = version
            facts.assistedActions = assisted
            for id in payload.taskIDs {
                guard let item = try scheduledTask(db, where: "task.id = ?", [id]), item.task.workspaceId == workspaceID
                else { continue }
                let criteria = try String.fetchAll(
                    db, sql: "SELECT id FROM acceptanceCriterion WHERE taskId = ? AND isMet = 0", arguments: [id])
                facts.tasks[id] = .init(
                    number: item.task.number, version: item.task.version, projectId: item.task.projectId,
                    status: item.status, isPlanFixed: item.task.isPlanFixed && item.task.plannedDate != nil,
                    criteria: Set(criteria))
            }
            facts.projects = Set(
                try Project.ID.fetchAll(
                    db, sql: "SELECT id FROM project WHERE workspaceId = ?", arguments: [workspaceID]))
            facts.pendingInbox = Set(
                try InboxItem.ID.fetchAll(
                    db, sql: "SELECT id FROM inboxItem WHERE workspaceId = ? AND state = 'pending'",
                    arguments: [workspaceID]))
            if let money {
                let balances = LedgerBalances(money)
                for charge in money.receivables {
                    facts.charges[charge.id] = .init(
                        balanceMinor: balances.balance(of: charge), isCanceled: charge.canceledAt != nil)
                }
                for agreement in money.agreements {
                    let charges = money.receivables.filter { $0.agreementId == agreement.id }
                    facts.agreements[agreement.id] = .init(
                        version: agreement.version, isActive: agreement.status == .active, charges: charges,
                        received: Dictionary(uniqueKeysWithValues: charges.map { ($0.id, balances.received($0.id)) }))
                }
            }
            return facts
        }
    }

    /// The projects linked to the client of a client scope, read from the links of this workspace. Empty for
    /// any other scope, and for a client of another workspace.
    public func clientProjects(of scope: ChatScope, in workspaceID: Workspace.ID) throws -> Set<Project.ID> {
        guard case .client(let clientID) = scope else { return [] }
        return try read { db in
            Set(
                try Project.ID.fetchAll(
                    db,
                    sql: """
                        SELECT l.projectId FROM clientProjectLink l JOIN clientOrganization c ON c.id = l.clientId
                        WHERE l.clientId = ? AND c.workspaceId = ?
                        """, arguments: [clientID, workspaceID]))
        }
    }

    // MARK: Plan preview

    /// Runs a proposed plan through the planning engine of the schedule: capacity, commitments and the
    /// work already planned decide the dates, never the model.
    public func preview(_ plan: ProposalPayload.Plan, in workspaceID: Workspace.ID, today: Day, calendar: Calendar)
        throws -> PlanPreview
    {
        let snapshot = try schedule(
            ActivitiesQuery(
                workspaceID: workspaceID, filter: TaskFilter(), sort: TaskSort(), today: today,
                endOfWeek: today.endOfWeek(in: calendar)))
        let column = WorkflowColumn.ID()
        let drafts = plan.steps.enumerated().map { index, step in
            TaskItem(
                workspaceId: workspaceID, number: 1_000_000 + index, projectId: plan.projectId, columnId: column,
                title: step.title, estimateMinutes: step.estimateMinutes, createdAt: .distantPast)
        }
        let dependencies = plan.steps.enumerated().flatMap { index, step in
            step.dependsOn.filter(drafts.indices.contains).map {
                TaskDependency(predecessorId: drafts[$0].id, successorId: drafts[index].id)
            }
        }
        // Work that already has dates keeps them and keeps its share of the capacity.
        let existing = snapshot.plannedOpenTasks.map { task -> TaskItem in
            var task = task
            task.isPlanFixed = true
            return task
        }
        do {
            let proposal = try PlanEngine.propose(
                PlanInput(
                    tasks: drafts + existing, dependencies: dependencies, availability: snapshot.availability,
                    blocks: snapshot.blocks, start: today), in: calendar)
            var notes: [String] = []
            let missing = drafts.filter { $0.estimateMinutes == nil }.count
            if missing > 0 {
                notes.append(
                    missing == 1
                        ? L("1 tarefa sem estimativa: sem datas calculadas.")
                        : L("{1} tarefas sem estimativa: sem datas calculadas.", missing))
            }
            let own = Set(drafts.map(\.id))
            if proposal.issues.contains(where: {
                if case .beyondHorizon(let id) = $0 { own.contains(id) } else { false }
            }) {
                notes.append(L("Parte do plano não cabe na capacidade do próximo ano."))
            }
            return PlanPreview(
                spans: drafts.map { $0.estimateMinutes == nil ? nil : proposal.spans[$0.id] }, notes: notes)
        } catch PlanError.noAvailability {
            return PlanPreview(
                spans: drafts.map { _ in nil },
                notes: [L("Disponibilidade não informada no Cronograma: as datas não foram calculadas.")])
        } catch {
            return PlanPreview(spans: drafts.map { _ in nil }, notes: [L("As dependências formam um ciclo.")])
        }
    }

    /// What a replan would cause, in words, from the same impact check the schedule uses when a bar is dragged.
    func replanWarnings(_ replan: ProposalPayload.Replan, in workspaceID: Workspace.ID, today: Day, calendar: Calendar)
        throws -> [String]
    {
        let snapshot = try schedule(
            ActivitiesQuery(
                workspaceID: workspaceID, filter: TaskFilter(), sort: TaskSort(), today: today,
                endOfWeek: today.endOfWeek(in: calendar)))
        var warnings: [String] = []
        for move in replan.moves {
            guard let task = snapshot.tasks.first(where: { $0.id == move.taskId })?.task else { continue }
            let impact = PlanEdit.impact(
                moving: task, to: PlannedSpan(start: move.start, end: move.end), among: snapshot.plannedOpenTasks,
                dependencies: snapshot.dependencies, availability: snapshot.availability, blocks: snapshot.blocks,
                in: calendar)
            if impact.missedDeadline != nil {
                warnings.append(L("#{1} terminaria depois do prazo combinado.", task.number))
            }
            if !impact.unfinishedPredecessors.isEmpty {
                warnings.append(L("#{1} começaria antes de terminar uma tarefa de que depende.", task.number))
            }
            if !impact.overtakenSuccessors.isEmpty {
                warnings.append(L("#{1} terminaria depois do início de uma tarefa que depende dela.", task.number))
            }
            if !impact.newlyOverloadedDays.isEmpty {
                warnings.append(
                    L("#{1} passaria da capacidade em {2} dia(s).", task.number, impact.newlyOverloadedDays.count))
            }
        }
        return warnings
    }

    // MARK: Applying

    /// Writes an accepted proposal through the same paths a manual change uses: versions are checked,
    /// the audit log gets its entries, and nothing is half applied. The caller validated it just before.
    @discardableResult
    public func apply(
        _ payload: ProposalPayload, in workspaceID: Workspace.ID, today: Day, calendar: Calendar, context: ChangeContext
    ) throws -> AppliedChange {
        var applied = AppliedChange()
        // A proposal made while the module was on is not applied after it was turned off.
        if payload.isFinancial, try !read({ db in try Self.isFinanceActive(db, workspaceID) }) {
            throw FinanceError.moduleDisabled
        }
        func draft(_ task: ProposalPayload.NewTask) -> TaskDraft {
            var draft = TaskDraft(title: task.title)
            draft.details = task.details
            draft.projectId = task.projectId
            draft.priority = task.priority
            draft.dueDate = task.dueDate
            draft.estimateMinutes = task.estimateMinutes
            draft.kind = task.kind
            draft.checklist = task.nextStep.map { [$0] } ?? []
            draft.origin = .assistant
            return draft
        }

        switch payload {
        case .task(let task):
            applied.createdTasks = [try createTask(draft(task), in: workspaceID, context: context).id]
        case .tags(let tags):
            let before = try updateTaskTags(tags, context: context)
            applied.undo = .tags(.init(taskId: tags.taskId, expectedVersion: before.version + 1, tags: before.tags))
        case .statusChange(let change):
            let (column, previous) = try read { db -> (WorkflowColumn.ID, SemanticStatus) in
                guard let task = try TaskItem.fetchOne(db, id: change.taskId) else { throw WorkError.taskNotFound }
                guard task.version == change.expectedVersion else { throw WorkError.versionConflict }
                guard let current = try WorkflowColumn.fetchOne(db, id: task.columnId),
                    let target = try Self.columns(db, of: current.workflowId).first(where: {
                        $0.semanticStatus == change.status
                    })
                else { throw WorkError.columnNotFound }
                return (target.id, current.semanticStatus)
            }
            try moveTasks([change.taskId], to: column, context: context)
            // The way back, at the version the move left, for a change an assisted policy made.
            let version = try read { db in try TaskItem.fetchOne(db, id: change.taskId)?.version } ?? 0
            applied.undo = .statusChange(.init(taskId: change.taskId, expectedVersion: version, status: previous))
        case .plan(let plan):
            let preview = try preview(plan, in: workspaceID, today: today, calendar: calendar)
            applied = try write("assistant.plan.apply") { db in
                var applied = AppliedChange()
                var deliverables: [String: Deliverable.ID] = [:]
                if let project = plan.projectId {
                    // Each deliverable once, in the order the plan first names it.
                    var titles: [String] = []
                    for step in plan.steps {
                        let title = step.deliverable.trimmingCharacters(in: .whitespaces)
                        if !title.isEmpty, !titles.contains(title) { titles.append(title) }
                    }
                    let next =
                        try Int.fetchOne(
                            db, sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM deliverable WHERE projectId = ?",
                            arguments: [project]) ?? 0
                    for (offset, title) in titles.enumerated() {
                        let deliverable = Deliverable(
                            projectId: project, title: title, position: next + offset, createdAt: context.now)
                        try deliverable.insert(db)
                        try Self.log(db, context, workspaceID, "project", project.description, "deliverable.create")
                        deliverables[title] = deliverable.id
                        applied.deliverables.append(deliverable.id)
                    }
                }
                var created: [TaskItem] = []
                for (index, step) in plan.steps.enumerated() {
                    var draft = TaskDraft(title: step.title)
                    draft.projectId = plan.projectId
                    draft.estimateMinutes = step.estimateMinutes
                    draft.plannedDate = preview.spans[index]?.start
                    draft.origin = .assistant
                    var task = try Self.createTask(db, draft, in: workspaceID, context: context)
                    task.plannedEndDate = preview.spans[index]?.end
                    task.deliverableId = deliverables[step.deliverable.trimmingCharacters(in: .whitespaces)]
                    task.estimateLowMinutes = step.estimateLowMinutes
                    task.estimateHighMinutes = step.estimateHighMinutes
                    try task.update(db)
                    let criteria = (step.criteria ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    for (position, text) in criteria.filter({ !$0.isEmpty }).enumerated() {
                        try AcceptanceCriterion(taskId: task.id, text: text, position: position).insert(db)
                    }
                    created.append(task)
                }
                for (index, step) in plan.steps.enumerated() {
                    for other in step.dependsOn where created.indices.contains(other) {
                        try TaskDependency(predecessorId: created[other].id, successorId: created[index].id).insert(db)
                    }
                }
                applied.createdTasks = created.map(\.id)
                // Approving the plan is a change of plan like any other: it leaves a version.
                applied.planVersion = try Self.recordPlan(
                    db, reason: L("Plano aprovado: {1}", plan.goal), isBaseline: false, in: workspaceID,
                    context: context
                ).id
                return applied
            }
        case .risk(let risk):
            applied.risk = try saveRisk(
                RiskItem(
                    projectId: risk.projectId, title: risk.title, cause: risk.cause, event: risk.event,
                    consequence: risk.consequence, probability: risk.probability, impact: risk.impact,
                    responsePlan: risk.responsePlan, createdAt: context.now), context: context
            ).id
        case .triage(let triage):
            applied.inboxItem = triage.inboxItemId
            if triage.discards {
                try setDiscarded(true, item: triage.inboxItemId, context: context)
            } else {
                applied.createdTasks = [try convert(triage.inboxItemId, draft: draft(triage.task), context: context).id]
            }
        case .replan(let replan):
            let tasks = try read { db in try TaskItem.fetchAll(db, keys: replan.moves.map(\.taskId)) }
            let changes = replan.moves.compactMap { move in
                tasks.first { $0.id == move.taskId }.map {
                    PlanChange(
                        taskId: move.taskId, before: $0.plannedDays,
                        after: PlannedSpan(start: move.start, end: move.end))
                }
            }
            applied.planVersion = try applyPlan(
                changes, reason: L("Proposta do assistente"),
                expecting: Dictionary(uniqueKeysWithValues: replan.moves.map { ($0.taskId, $0.expectedVersion) }),
                in: workspaceID, context: context
            ).id
        case .memory(let memory):
            applied.memory = try save(
                MemoryItem(workspaceId: workspaceID, kind: memory.kind, text: memory.text, createdAt: context.now),
                context: context
            ).id
        case .payment(let payment):
            let charge = try read { db in try Receivable.fetchOne(db, id: payment.receivableId) }
            guard let charge, charge.workspaceId == workspaceID else { throw FinanceError.receivableNotFound }
            try registerPayment(
                PaymentDraft(
                    sourceId: charge.sourceId, receivedDay: payment.receivedDay, amountMinor: payment.amountMinor,
                    currency: charge.currency, method: payment.method, note: payment.note,
                    shares: [.init(receivableId: charge.id, amountMinor: payment.amountMinor)]),
                in: workspaceID, context: context)
        case .agreementChange(let change):
            let split = try renegotiation(of: change.agreementId, newTotalMinor: change.newTotalMinor, in: workspaceID)
            try renegotiate(
                change.agreementId, newTotalMinor: change.newTotalMinor,
                lines: split.openMinor > 0 ? try change.plan.lines(totalMinor: split.openMinor) : [],
                reason: L("Proposta do assistente"), expecting: change.expectedVersion, context: context)
        }
        return applied
    }

    /// What a new total keeps and what it leaves to charge again, from the records as they are now.
    public func renegotiation(
        of id: FinancialAgreement.ID, newTotalMinor: Int, in workspaceID: Workspace.ID
    ) throws -> Renegotiation {
        try read { db in
            guard let agreement = try FinancialAgreement.fetchOne(db, id: id), agreement.workspaceId == workspaceID
            else { throw FinanceError.agreementNotFound }
            let charges = try Receivable.filter(Column("agreementId") == id).fetchAll(db)
            var received: [Receivable.ID: Int] = [:]
            for charge in charges { received[charge.id] = try Self.received(db, charge.id) }
            return try Renegotiation.propose(charges: charges, received: received, newTotalMinor: newTotalMinor)
        }
    }

    /// Returns the task as it was, so the change can be taken back.
    private func updateTaskTags(_ tags: ProposalPayload.Tags, context: ChangeContext) throws -> TaskItem {
        guard let before = try read({ db in try TaskItem.fetchOne(db, id: tags.taskId) }) else {
            throw WorkError.taskNotFound
        }
        let new = tags.tags
        try updateTask(tags.taskId, expectedVersion: tags.expectedVersion, context: context) { $0.tags = new }
        return before
    }
}

/// Runs the model's tool calls against the records, inside the scope of one conversation.
/// Reading is limited to what the conversation may see; a proposal goes through the executor and is
/// stored for the person, or applied when the project's policy allows that small action.
public struct AssistantToolHost: ToolHost {
    let database: AppDatabase
    let conversation: Conversation
    let calendar: Calendar
    let now: Date
    let providerName: String
    let isFinanceActive: Bool

    public init(
        database: AppDatabase, conversation: Conversation, calendar: Calendar, now: Date, providerName: String,
        isFinanceActive: Bool
    ) {
        self.database = database
        self.conversation = conversation
        self.calendar = calendar
        self.now = now
        self.providerName = providerName
        self.isFinanceActive = isFinanceActive
    }

    private var workspaceID: Workspace.ID { conversation.workspaceId }
    private var today: Day { Day(now, in: calendar) }
    private var context: ChangeContext { ChangeContext(now: now, actor: .agent, source: "assistant") }
    private static let outOfScope = L("Fora do escopo desta conversa.")

    public func run(tool: ToolSpec, arguments: JSONValue) async -> ToolOutcome {
        // The catalogue already leaves these out; a model that names them anyway gets nothing.
        guard
            ToolCatalog.tools(
                scope: conversation.scope, sources: conversation.sources, isFinanceActive: isFinanceActive
            )
            .contains(where: { $0.name == tool.name })
        else { return .failure(Self.outOfScope) }
        do {
            return tool.kind == .read ? try read(tool.name, arguments) : try propose(tool.name, arguments)
        } catch {
            return .failure(L("Não foi possível concluir: {1}.", error))
        }
    }

    // MARK: Scope

    /// The single project the conversation is about, if any. New records land there when the model names none.
    private func scopedProject() throws -> Project.ID? {
        switch conversation.scope {
        case .project(let id): id
        case .task(let id): try database.taskDetail(id)?.task.projectId
        case .client: try clientProjects().count == 1 ? try clientProjects().first : nil
        case .global, .finance: nil
        }
    }

    /// The projects the conversation may read, or nil when it is not cut to projects (global).
    private func scopedProjects() throws -> Set<Project.ID>? {
        switch conversation.scope {
        case .global: nil
        case .client: try clientProjects()
        case .project, .task: Set([try scopedProject()].compactMap { $0 })
        case .finance: []
        }
    }

    private func clientProjects() throws -> Set<Project.ID> {
        try database.clientProjects(of: conversation.scope, in: workspaceID)
    }

    private func isVisible(_ task: TaskItem, _ autonomy: [Project.ID: AutonomyLevel], _ clients: Set<Project.ID>)
        -> Bool
    {
        if let project = task.projectId, autonomy[project] == .off { return false }
        return PolicyExecutor.isInScope(
            task: task.id, project: task.projectId, scope: conversation.scope, clientProjects: clients)
    }

    // MARK: Reading

    private func read(_ name: String, _ arguments: JSONValue) throws -> ToolOutcome {
        let autonomy = try database.autonomy(for: workspaceID)
        let clients = try clientProjects()
        func isVisible(_ task: TaskItem) -> Bool { self.isVisible(task, autonomy, clients) }
        func json(_ value: JSONValue, citations: [Citation] = []) -> ToolOutcome {
            ToolOutcome(text: value.text, citations: citations)
        }
        func optional(_ day: Day?) -> JSONValue { day.map { .string($0.iso) } ?? .null }
        func span(_ arguments: JSONValue) -> [Day]? {
            guard let from = arguments["from"]?.string.flatMap(Day.init(iso:)),
                let to = arguments["to"]?.string.flatMap(Day.init(iso:)),
                from <= to
            else { return nil }
            // A bounded window: the model asks for a period, not for the whole calendar.
            return Array(PlannedSpan(start: from, end: to).days(in: calendar).prefix(62))
        }
        func schedule() throws -> ScheduleSnapshot {
            try database.schedule(
                ActivitiesQuery(
                    workspaceID: workspaceID, filter: TaskFilter(), sort: TaskSort(), today: today,
                    endOfWeek: today.endOfWeek(in: calendar)))
        }

        switch name {
        case "listProjects":
            let scoped = try scopedProjects()
            let projects = try database.projects(for: workspaceID).projects.filter {
                autonomy[$0.id] != .off && (scoped?.contains($0.id) ?? true)
            }
            return json([
                "projects": .array(
                    projects.map {
                        [
                            "id": .string($0.id.description), "name": .string($0.name),
                            "status": .string($0.status.rawValue),
                        ]
                    })
            ])

        case "searchTasks":
            let query = arguments["query"]?.string ?? ""
            let filter = arguments["filter"]?.string ?? "open"
            let rows = try database.read { db in
                try ScheduledTask.fetchAll(
                    db,
                    sql: """
                        SELECT task.*, workflowColumn.semanticStatus FROM task
                        JOIN workflowColumn ON workflowColumn.id = task.columnId
                        WHERE task.workspaceId = ? ORDER BY task.number
                        """, arguments: [workspaceID])
            }
            // Every task is read and matched here, because SQLite only folds ASCII case.
            let matching = rows.filter { item in
                guard isVisible(item.task) else { return false }
                guard query.isEmpty || item.task.title.localizedStandardContains(query) else { return false }
                switch filter {
                case "all": return true
                case "finished": return item.status == .finished
                case "overdue": return item.isOpen && (item.task.dueDate.map { $0 < today } ?? false)
                case "blocked": return item.isOpen && item.task.isBlocked
                default: return item.isOpen
                }
            }
            let listed = matching.prefix(40)
            return json(
                [
                    "total": .number(Double(matching.count)),
                    "tasks": .array(
                        listed.map { item in
                            [
                                "number": .number(Double(item.task.number)), "title": .string(item.task.title),
                                "status": .string(item.status.rawValue), "dueDate": optional(item.task.dueDate),
                                "projectId": item.task.projectId.map { .string($0.description) } ?? .null,
                                "blockedReason": item.task.blockedReason.map(JSONValue.string) ?? .null,
                                "version": .number(Double(item.task.version)),
                            ]
                        }),
                ],
                citations: listed.map { Citation(target: .task($0.id), label: "#\($0.task.number) \($0.task.title)") })

        case "getTaskEvidence":
            guard let number = arguments["task"]?.int, let item = try database.task(number: number, in: workspaceID),
                isVisible(item.task)
            else { return .failure(L("Tarefa não encontrada neste escopo.")) }
            // The same evidence the status rules read: reachable repositories only. Bodies are never stored.
            let evidence = try database.read { db in
                try AppDatabase.contexts(db, for: [item.id]).first?.evidence ?? []
            }
            return json(
                [
                    "task": .number(Double(item.task.number)),
                    "evidence": .array(
                        evidence.suffix(20).map { piece in
                            [
                                "kind": .string(piece.kind.rawValue),
                                "number": piece.number.map { .number(Double($0)) } ?? .null,
                                "title": .string(piece.title), "state": .string(piece.state.rawValue),
                                "checks": piece.checkSummary.map { .string($0.rawValue) } ?? .null,
                                "branch": piece.branch.map(JSONValue.string) ?? .null,
                                "occurredAt": .string(Day(piece.occurredAt, in: calendar).iso),
                                "attribution": .string(piece.attribution.rawValue),
                            ]
                        }),
                ], citations: [Citation(target: .task(item.id), label: "#\(item.task.number) \(item.task.title)")])

        case "getTask", "getCompletionPolicy":
            guard let number = arguments["task"]?.int, let item = try database.task(number: number, in: workspaceID),
                isVisible(item.task), let detail = try database.taskDetail(item.id)
            else { return .failure(L("Tarefa não encontrada neste escopo.")) }
            let task = detail.task
            let citation = [Citation(target: .task(task.id), label: "#\(task.number) \(task.title)")]
            if name == "getCompletionPolicy" {
                // The assistant never concludes a task: evidence rules belong to the GitHub integration.
                return json(
                    [
                        "automaticCompletion": false,
                        "requires": [
                            .string(L("todos os critérios de aceite verificados")), .string(L("confirmação da pessoa")),
                        ],
                        "openCriteria": .number(Double(detail.criteria.filter { !$0.isMet }.count)),
                    ], citations: citation)
            }
            return json(
                [
                    "number": .number(Double(task.number)), "title": .string(task.title),
                    "details": .string(task.details),
                    "status": .string(item.status.rawValue), "version": .number(Double(task.version)),
                    "dueDate": optional(task.dueDate), "plannedStart": optional(task.plannedDate),
                    "plannedEnd": optional(task.plannedEndDate), "datesFixed": .bool(task.isPlanFixed),
                    "estimateMinutes": task.estimateMinutes.map { .number(Double($0)) } ?? .null,
                    "tags": .array(task.tags.map(JSONValue.string)),
                    "blockedReason": task.blockedReason.map(JSONValue.string) ?? .null,
                    "criteria": .array(
                        detail.criteria.map {
                            ["id": .string($0.id.description), "text": .string($0.text), "met": .bool($0.isMet)]
                        }),
                    "waitsFor": .array(
                        detail.predecessors.map {
                            ["number": .number(Double($0.number)), "status": .string($0.status.rawValue)]
                        }),
                ], citations: citation)

        case "listInbox":
            let items = try database.inbox(for: workspaceID).filter { $0.state == .pending }
            return json([
                "items": .array(
                    items.map {
                        ["id": .string($0.id.description), "kind": .string($0.kind.rawValue), "text": .string($0.text)]
                    })
            ])

        case "searchDocuments":
            let scoped = try scopedProjects()
            // A client scope spans several projects: search them all, keep only theirs.
            let hits = try database.search(
                arguments["query"]?.string ?? "", in: workspaceID,
                project: scoped?.count == 1 ? scoped?.first : nil, limit: scoped == nil || scoped?.count == 1 ? 8 : 40
            )
            .filter { autonomy[$0.projectId] != .off && (scoped?.contains($0.projectId) ?? true) }
            .prefix(8)
            func place(_ hit: SearchHit) -> String {
                switch hit.location {
                case .page(let number): L("{1}, página {2}", hit.title, number)
                case .line(let number): L("{1}, linha {2}", hit.title, number)
                case .section(let title): L("{1}, seção {2}", hit.title, title)
                case nil: hit.title
                }
            }
            // Masked for every provider: this host is not told whether the model runs on the Mac or remotely.
            return json(
                [
                    "excerpts": .array(
                        hits.map { ["source": .string(place($0)), "text": .string(SecretFilter.redact($0.snippet))] })
                ],
                citations: hits.map { hit in
                    switch hit.source {
                    case .file(let id): Citation(target: .file(id), label: place(hit))
                    case .note(let id): Citation(target: .note(id), label: place(hit))
                    }
                })

        case "getSchedule":
            guard let days = span(arguments), let first = days.first, let last = days.last else {
                return .failure(L("Intervalo inválido."))
            }
            let snapshot = try schedule()
            let window = PlannedSpan(start: first, end: last)
            let tasks = snapshot.tasks.filter { item in
                isVisible(item.task)
                    && ((item.task.plannedDays.map { $0.start <= last && $0.end >= first } ?? false)
                        || (item.task.dueDate.map(window.contains) ?? false))
            }
            let visible = Set(tasks.map(\.id))
            let blocks = snapshot.blocks.filter { block in
                (block.taskId.map(visible.contains) ?? (conversation.scope == .global))
                    && (block.days(in: calendar).map { $0.start <= last && $0.end >= first } ?? false)
            }
            let scoped = try scopedProjects()
            return json(
                [
                    "tasks": .array(
                        tasks.map {
                            [
                                "number": .number(Double($0.task.number)), "title": .string($0.task.title),
                                "plannedStart": optional($0.task.plannedDate),
                                "plannedEnd": optional($0.task.plannedEndDate),
                                "dueDate": optional($0.task.dueDate), "datesFixed": .bool($0.task.isPlanFixed),
                                "version": .number(Double($0.task.version)),
                            ]
                        }),
                    "blocks": .array(
                        blocks.map { block in
                            [
                                "kind": .string(block.kind.rawValue), "title": .string(block.title),
                                "from": optional(block.days(in: calendar)?.start),
                                "to": optional(block.days(in: calendar)?.end),
                            ]
                        }),
                    "milestones": .array(
                        snapshot.milestones.filter { milestone in
                            window.contains(milestone.day)
                                && (scoped.map { milestone.projectId.map($0.contains) ?? false } ?? true)
                        }
                        .map { ["title": .string($0.title), "day": .string($0.day.iso), "fixed": .bool($0.isFixed)] }),
                ], citations: tasks.map { Citation(target: .task($0.id), label: "#\($0.task.number) \($0.task.title)") }
            )

        case "getCapacity":
            guard let days = span(arguments) else { return .failure(L("Intervalo inválido.")) }
            let snapshot = try schedule()
            guard snapshot.availability.isConfigured else {
                return json([
                    "configured": false,
                    "note": .string(L("A pessoa ainda não informou a disponibilidade no Cronograma.")),
                ])
            }
            let loads = CapacityEngine.loads(
                for: days, availability: snapshot.availability, blocks: snapshot.blocks,
                tasks: snapshot.plannedOpenTasks,
                in: calendar)
            return json(
                [
                    "configured": true,
                    "days": .array(
                        loads.map {
                            [
                                "day": .string($0.day.iso), "availableMinutes": .number(Double(max($0.netMinutes, 0))),
                                "plannedMinutes": .number(Double($0.plannedMinutes)),
                                "tasksWithoutEstimate": .number(Double($0.unknownEffortTasks)),
                            ]
                        }),
                ])

        case "getFinancialSummary", "listReceivables", "listAgreements", "previewBillingSchedule":
            return try readFinance(name, arguments)

        default:
            return .failure("Ferramenta desconhecida: \(name).")
        }
    }

    // MARK: Reading money

    /// Amounts go out as integers in minor units with their currency; the model never does the arithmetic.
    /// Notes, methods and attachments stay out: the model gets what the question needs.
    private func readFinance(_ name: String, _ arguments: JSONValue) throws -> ToolOutcome {
        func json(_ value: JSONValue) -> ToolOutcome { ToolOutcome(text: value.text) }
        func amount(_ aggregate: Aggregate) -> JSONValue {
            [
                "minorUnits": .number(Double(aggregate.minor)), "currency": .string(aggregate.base.rawValue),
                "complete": .bool(aggregate.isComplete),
            ]
        }
        if name == "previewBillingSchedule" {
            let plan: PaymentPlan
            switch ProposalParser.billingPlan(arguments) {
            case .success(let parsed): plan = parsed
            case .failure(let violation): return .failure(Self.describe(violation))
            }
            let total = arguments["totalMinor"]?.int ?? 0
            do throws(FinanceError) {
                let lines = try plan.lines(totalMinor: total)
                return json([
                    "totalMinorUnits": .number(Double(total)), "charges": .number(Double(lines.count)),
                    "lines": .array(
                        lines.map {
                            [
                                "label": .string($0.label), "dueDay": .string($0.dueDay.iso),
                                "amountMinorUnits": .number(Double($0.amountMinor)),
                            ]
                        }),
                ])
            } catch {
                return .failure(L("O plano não fecha: {1}.", error))
            }
        }

        let ledger = try database.finance(for: workspaceID)
        let balances = LedgerBalances(ledger)
        switch name {
        case "getFinancialSummary":
            var span = FinancePeriod.thisMonth.span(today: today)
            if arguments["from"] != nil || arguments["to"] != nil {
                guard let from = arguments["from"]?.string.flatMap(Day.init(iso:)),
                    let to = arguments["to"]?.string.flatMap(Day.init(iso:)), from <= to
                else { return .failure(L("Intervalo inválido.")) }
                span = PlannedSpan(start: from, end: to)
            }
            let receivable = FinanceMetrics.receivable(ledger, balances: balances, today: today)
            var byNature: [String: JSONValue] = [:]
            for nature in RevenueNature.allCases {
                var scope = FinanceFilter()
                scope.natures = [nature]
                let total = FinanceMetrics.received(ledger, balances: balances, in: span, scope: scope).total
                if total.minor != 0 || !total.isComplete { byNature[nature.rawValue] = amount(total) }
            }
            return json([
                "asOf": .string(today.iso), "from": .string(span?.start.iso ?? ""), "to": .string(span?.end.iso ?? ""),
                "basis": .string(L("caixa: pela data em que o dinheiro entrou, menos estornos")),
                "received": amount(FinanceMetrics.received(ledger, balances: balances, in: span).total),
                "receivedByNature": .object(byNature),
                "recurringReceived": amount(FinanceMetrics.recurringReceived(ledger, in: span)),
                "receivableOverdue": amount(receivable.overdue), "receivableUpcoming": amount(receivable.upcoming),
                "contracted": amount(FinanceMetrics.contracted(ledger)),
                "mrr": amount(FinanceMetrics.mrr(ledger, on: today).total),
                "recurringIncome": amount(FinanceMetrics.recurringIncome(ledger, on: today).total),
            ])

        case "listReceivables":
            var filter = FinanceFilter()
            filter.period = .all
            filter.phases = arguments["filter"]?.string == "overdue" ? [.overdue] : [.scheduled, .dueToday, .overdue]
            filter.text = arguments["query"]?.string ?? ""
            let rows = ledger.rows(filter, balances: balances, today: today)
            return json([
                "total": .number(Double(rows.count)),
                "receivables": .array(
                    rows.prefix(40).map { row in
                        let source = ledger.source(row.receivable.sourceId)
                        return [
                            "id": .string(row.id.description), "label": .string(row.receivable.label),
                            "source": .string(source?.name ?? ""),
                            "client": .string(source.map(ledger.clientName) ?? ""),
                            "dueDay": .string(row.receivable.dueDay.iso), "status": .string(row.status.phase.rawValue),
                            "amountMinorUnits": .number(Double(row.receivable.amountMinor)),
                            "balanceMinorUnits": .number(Double(row.balanceMinor)),
                            "currency": .string(row.receivable.currency.rawValue),
                        ]
                    }),
            ])

        default:  // listAgreements
            let agreements = ledger.agreements.filter { $0.status == .active }
            return json([
                "agreements": .array(
                    agreements.prefix(40).map { agreement in
                        let charges = ledger.receivables.filter { $0.agreementId == agreement.id }
                        return [
                            "id": .string(agreement.id.description), "title": .string(agreement.title),
                            "source": .string(ledger.source(agreement.sourceId)?.name ?? ""),
                            "version": .number(Double(agreement.version)),
                            "totalMinorUnits": .number(Double(agreement.totalMinor)),
                            "receivedMinorUnits": .number(Double(charges.reduce(0) { $0 + balances.received($1.id) })),
                            "openCharges": .number(
                                Double(charges.filter { $0.canceledAt == nil && balances.balance(of: $0) > 0 }.count)),
                            "currency": .string(agreement.currency.rawValue),
                        ]
                    })
            ])
        }
    }

    // MARK: Proposing

    private func propose(_ name: String, _ arguments: JSONValue) throws -> ToolOutcome {
        let reason = arguments["reason"]?.string ?? ""
        let workspace = workspaceID
        let database = database
        let autonomy = try database.autonomy(for: workspace)
        let clients = try clientProjects()
        let visible: [Int: TaskItem.ID] = try {
            // Only numbers of tasks the conversation can see resolve; the rest do not exist for the model.
            let numbers = Self.taskNumbers(in: arguments)
            var found: [Int: TaskItem.ID] = [:]
            for number in numbers {
                if let item = try database.task(number: number, in: workspace), isVisible(item.task, autonomy, clients)
                {
                    found[number] = item.id
                }
            }
            return found
        }()
        let parser = ProposalParser(defaultProject: try scopedProject()) { visible[$0] }

        func refuse(_ violations: [PolicyViolation]) throws -> ToolOutcome {
            let text = violations.map(Self.describe).joined(separator: " ")
            try database.logRefusedOutput(text, tool: name, in: workspace, context: context)
            return .failure(L("{1} Nada foi alterado.", text))
        }

        let payload: ProposalPayload
        switch parser.payload(for: name, arguments) {
        case .success(let parsed): payload = parsed
        case .failure(let violation): return try refuse([violation])
        }
        let facts = try database.policyFacts(for: payload, scope: conversation.scope, in: workspace)
        var proposal = AgentProposal(
            workspaceId: workspace, conversationId: conversation.id,
            agent: Self.role(for: payload, scope: conversation.scope),
            payload: payload, reason: reason, providerName: providerName, policyVersion: facts.policyVersion,
            createdAt: now)

        switch PolicyExecutor.decide(payload, facts: facts) {
        case .reject(let violations):
            return try refuse(violations)
        case .propose(var warnings):
            if case .plan(let plan) = payload {
                warnings += try database.preview(plan, in: workspace, today: today, calendar: calendar).notes
            }
            if case .replan(let replan) = payload {
                warnings += try database.replanWarnings(replan, in: workspace, today: today, calendar: calendar)
            }
            proposal.warnings = warnings
            try database.save(proposal, context: context)
            return ToolOutcome(
                text: JSONValue.object([
                    "status": "pending", "proposalId": .string(proposal.id.description),
                    "note": .string(L("A proposta aguarda a decisão da pessoa. Nada foi alterado.")),
                    "warnings": .array(warnings.map(JSONValue.string)),
                ]).text, proposalID: proposal.id)
        case .applyNow:
            let applied = try database.apply(payload, in: workspace, today: today, calendar: calendar, context: context)
            proposal.status = .applied
            proposal.wasAutomatic = true
            proposal.decidedAt = now
            proposal.undo = applied.undo
            try database.save(proposal, context: context)
            return ToolOutcome(
                text: JSONValue.object([
                    "status": "applied", "proposalId": .string(proposal.id.description),
                    "note": .string(L("Aplicada pela política assistida do projeto. A pessoa pode desfazer.")),
                ]).text, proposalID: proposal.id)
        }
    }

    /// Every task number mentioned in the arguments, wherever it sits.
    static func taskNumbers(in arguments: JSONValue) -> Set<Int> {
        var numbers = Set([arguments["task"]?.int].compactMap { $0 })
        for move in arguments["moves"]?.array ?? [] { if let number = move["task"]?.int { numbers.insert(number) } }
        return numbers
    }

    static func role(for payload: ProposalPayload, scope: ChatScope) -> AgentRole {
        if scope == .finance { return .finance }
        switch payload {
        case .plan, .replan: return .planner
        case .triage: return .organizer
        case .task, .statusChange, .tags, .risk, .memory, .payment, .agreementChange: return .assistant
        }
    }

    /// The refusal in words the model can act on and the person can read in the history.
    public static func describe(_ violation: PolicyViolation) -> String {
        switch violation {
        case .paused: L("Os agentes estão pausados.")
        case .unknownTask: L("A tarefa indicada não existe neste escopo.")
        case .unknownProject: L("O projeto indicado não existe neste escopo.")
        case .unknownInboxItem: L("O item da caixa de entrada não existe ou já foi triado.")
        case .versionConflict(let task, let expected, let actual):
            L(
                "A tarefa #{1} mudou desde a leitura (versão {2} lida, {3} atual). Leia de novo antes de propor.", task,
                expected, actual)
        case .outOfScope: Self.outOfScope
        case .autonomyOff: L("O projeto está em gestão manual, sem IA.")
        case .emptyTitle: L("Falta o título ou o texto.")
        case .invalidValue(let field): L("Valor inválido em {1}.", field)
        case .cyclicPlan: L("As dependências do plano formam um ciclo.")
        case .fixedDates(let task): L("A tarefa #{1} tem datas fixas, que só a pessoa move.", task)
        case .unknownCharge: L("A cobrança indicada não existe neste escopo.")
        case .unknownAgreement: L("O contrato indicado não existe ou não está ativo.")
        case .chargeClosed: L("A cobrança está cancelada ou já foi quitada.")
        case .exceedsBalance:
            L("O valor passa do saldo em aberto da cobrança. Crédito não alocado só se registra na tela do Financeiro.")
        case .agreementChanged: L("O contrato mudou desde a leitura. Leia de novo antes de propor.")
        case .belowReceived:
            L(
                "O novo total fica abaixo do que já foi recebido. Isso pede ajuste ou estorno explícito, feito pela pessoa."
            )
        }
    }
}
