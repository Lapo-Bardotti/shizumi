import Foundation
import Testing

@testable import ShizumiCore

@Suite("Work rules")
struct WorkRulesTests {
    let workspace = Workspace.ID()
    let workflow = Workflow.ID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let columns: [WorkflowColumn]

    init() {
        columns = Workflow.standardColumns(for: workflow)
    }

    func task(in column: WorkflowColumn) -> TaskItem {
        TaskItem(workspaceId: workspace, number: 1, columnId: column.id, title: "Escrever proposta", createdAt: now)
    }

    @Test("the standard workflow maps to the four indicators")
    func standardBuckets() {
        #expect(columns.map(\.bucket) == [.pending, .pending, .inProgress, .inReview, .done])
        #expect(columns[2].wipLimit == 2)
    }

    @Test("the review mark is ignored outside an active column")
    func reviewOnlyWhenActive() {
        let column = WorkflowColumn(
            workflowId: workflow, name: "Feito", position: 0, semanticStatus: .finished, isReviewStage: true)
        #expect(!column.isReviewStage)
        #expect(column.bucket == .done)
    }

    @Test("a workflow needs a start and an end, and named columns")
    func validation() {
        #expect(throws: WorkflowError.missingStatus(.finished)) { try Workflow.validate(Array(columns.dropLast())) }
        #expect(throws: WorkflowError.missingStatus(.notStarted)) { try Workflow.validate(Array(columns.dropFirst(2))) }
        #expect(throws: WorkflowError.cannotDeleteLastColumn) { try Workflow.validate([]) }
        var unnamed = columns
        unnamed[0].name = "  "
        #expect(throws: WorkflowError.emptyName) { try Workflow.validate(unnamed) }
        #expect(throws: Never.self) { try Workflow.validate(columns) }
    }

    @Test("moving within the same column raises nothing")
    func sameColumn() {
        let doing = columns[2]
        let warnings = BoardRules.warnings(
            moving: task(in: doing), from: doing, to: doing, occupancy: 5, unmetCriteria: 3, openPredecessors: 2)
        #expect(warnings.isEmpty)
    }

    @Test("a full column, a block, open predecessors and unmet criteria warn without forbidding")
    func warnings() {
        var blocked = task(in: columns[1])
        blocked.blockedReason = "Aguardando contrato"

        let toDoing = BoardRules.warnings(
            moving: blocked, from: columns[1], to: columns[2], occupancy: 2, unmetCriteria: 1, openPredecessors: 1)
        #expect(
            toDoing == [
                .wipLimitReached(limit: 2, current: 2), .blocked(reason: "Aguardando contrato"),
                .openPredecessors(count: 1),
            ])

        let toDone = BoardRules.warnings(
            moving: task(in: columns[2]), from: columns[2], to: columns[4], occupancy: 9, unmetCriteria: 2,
            openPredecessors: 0)
        #expect(toDone == [.acceptanceCriteriaIncomplete(unmet: 2)])

        let backToBacklog = BoardRules.warnings(
            moving: blocked, from: columns[2], to: columns[0], occupancy: 0, unmetCriteria: 2, openPredecessors: 3)
        #expect(backToBacklog.isEmpty)
    }

    @Test("starting, finishing and reopening keep dates and count cycles")
    func lifecycle() {
        var item = task(in: columns[0])
        item.enter(columns[2], from: .notStarted, at: now)
        #expect(item.startedAt == now)
        #expect(item.finishedAt == nil)

        let later = now.addingTimeInterval(3600)
        item.enter(columns[3], from: .active, at: later)
        #expect(item.startedAt == now)

        item.enter(columns[4], from: .active, at: later)
        #expect(item.finishedAt == later)
        #expect(item.cycle == 1)

        let reopened = later.addingTimeInterval(3600)
        item.enter(columns[2], from: .finished, at: reopened)
        #expect(item.cycle == 2)
        #expect(item.finishedAt == nil)
        #expect(item.startedAt == reopened)
    }

    @Test("a dependency cannot point at itself, repeat or close a loop")
    func dependencies() {
        let a = TaskItem.ID()
        let b = TaskItem.ID()
        let c = TaskItem.ID()
        let existing = [
            TaskDependency(predecessorId: a, successorId: b), TaskDependency(predecessorId: b, successorId: c),
        ]
        #expect(throws: DependencyError.selfDependency) {
            try DependencyGraph.validate(adding: TaskDependency(predecessorId: a, successorId: a), to: existing)
        }
        #expect(throws: DependencyError.duplicate) {
            try DependencyGraph.validate(adding: existing[0], to: existing)
        }
        #expect(throws: DependencyError.cycle) {
            try DependencyGraph.validate(adding: TaskDependency(predecessorId: c, successorId: a), to: existing)
        }
        #expect(throws: Never.self) {
            try DependencyGraph.validate(adding: TaskDependency(predecessorId: a, successorId: c), to: existing)
        }
    }

    @Test("a group of the global board resolves to the columns of one workflow")
    func groupDestinations() {
        #expect(BoardRules.destinations(for: .pending, in: columns).map(\.name) == ["Backlog", "Pronto"])
        #expect(BoardRules.destinations(for: .inReview, in: columns).map(\.name) == ["Revisão"])
        #expect(BoardRules.destinations(for: .canceled, in: columns).isEmpty)
    }

    @Test("ranks place a card at the edges and between neighbours")
    func ranks() {
        #expect(BoardRules.rank(after: nil, before: nil) == 1024)
        #expect(BoardRules.rank(after: 1024, before: nil) == 2048)
        #expect(BoardRules.rank(after: nil, before: 1024) == 0)
        #expect(BoardRules.rank(after: 1024, before: 2048) == 1536)
    }

    @Test("days compare, add and find the end of the week without a time zone")
    func days() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        calendar.firstWeekday = 1
        let thursday = try #require(Day(iso: "2026-12-03"))
        #expect(thursday.adding(days: 30, in: calendar).iso == "2027-01-02")
        #expect(thursday.endOfWeek(in: calendar).iso == "2026-12-05")
        #expect(Day(thursday.date(in: calendar), in: calendar) == thursday)
        #expect(try #require(Day(iso: "2026-11-30")) < thursday)
        #expect(Day(iso: "2026-02-30") == nil)
        #expect(Day(iso: "amanhã") == nil)
    }

    @Test("the audit diff lists changed fields and never copies long text")
    func diff() {
        let old = task(in: columns[0])
        var new = old
        new.title = "Enviar proposta"
        new.details = "Texto longo"
        new.priority = .p1
        let changes = new.changes(from: old)
        #expect(changes["title"] == ["Escrever proposta", "Enviar proposta"])
        #expect(changes["priority"] == [nil, "P1"])
        #expect(changes["details"] == ["…", "…"])
        #expect(changes["dueDate"] == nil)
    }

    @Test("a filter separates scope from the rest and drops missing projects")
    func filter() {
        let kept = Project.ID()
        let gone = Project.ID()
        var filter = TaskFilter()
        #expect(filter.isEmpty)
        filter.projectIDs = [kept, gone]
        filter.buckets = [.done]
        filter.text = "nota"
        #expect(filter.scope.projectIDs == [kept, gone])
        #expect(filter.scope.buckets.isEmpty)
        let dropped = filter.removeMissingProjects(existing: [kept])
        #expect(dropped)
        #expect(filter.projectIDs == [kept])
        let droppedAgain = filter.removeMissingProjects(existing: [kept])
        #expect(!droppedAgain)
    }

    @Test("one workflow shows its columns, several are grouped by stage")
    func boardLanes() {
        let other = Workflow.ID()
        let otherColumns = [
            WorkflowColumn(workflowId: other, name: "A fazer", position: 0, semanticStatus: .notStarted),
            WorkflowColumn(workflowId: other, name: "Feito", position: 1, semanticStatus: .finished),
            WorkflowColumn(workflowId: other, name: "Desistido", position: 2, semanticStatus: .canceled),
        ]
        func row(_ number: Int, _ column: WorkflowColumn, rank: Double) -> TaskRow {
            TaskRow(
                task: TaskItem(
                    workspaceId: workspace, number: number, columnId: column.id, title: "T\(number)", rank: rank,
                    createdAt: now))
        }
        let rows = [row(1, columns[2], rank: 20), row(2, columns[2], rank: 10), row(3, otherColumns[0], rank: 5)]
        let all = columns + otherColumns

        let single = BoardLayout.lanes(rows: Array(rows.prefix(2)), columns: all, scope: [workflow])
        #expect(single.count == 5)
        #expect(single[2].rows.map(\.task.number) == [2, 1])
        #expect(single[2].wipLimit == 2)
        #expect(!single[2].isOverLimit)

        let grouped = BoardLayout.lanes(rows: rows, columns: all, scope: [workflow, other])
        #expect(grouped.map(\.id) == ["pending", "inProgress", "inReview", "done"])
        #expect(grouped[0].rows.map(\.task.number) == [3])
        #expect(grouped[1].rows.map(\.task.number) == [2, 1])

        let withCanceled = BoardLayout.lanes(
            rows: rows + [row(4, otherColumns[2], rank: 1)], columns: all, scope: [workflow, other])
        #expect(withCanceled.last?.id == "canceled")
    }

    @Test("the history lists every changed field, skips column moves and unreadable diffs, and names parts")
    func fieldHistory() {
        func entry(_ action: String, _ diff: String?) -> ActionLogEntry {
            ActionLogEntry(
                workspaceId: workspace, occurredAt: now, actor: .agent, source: "assistant", entityType: "task",
                entityId: "x", action: action, diff: diff)
        }
        let changes = TaskHistory.fieldChanges([
            entry("task.update", #"{"columnId":["a","b"],"priority":["P3","P1"],"assignees":[null,"Bia"]}"#),
            entry("task.update", "not json"),
            entry("task.decision", nil),
            entry("task.create", nil),
        ])
        #expect(changes.map(\.field) == ["assignees", "priority", "task.decision"])
        #expect(changes[0].old == nil && changes[0].new == "Bia")
        #expect(changes[1].old == "P3" && changes[1].new == "P1")
        #expect(changes.allSatisfy { $0.actor == .agent })
    }

    @Test("a change of assignees is part of the audited diff")
    func assigneesDiff() {
        let old = task(in: columns[0])
        var new = old
        new.assignees = ["Bia", "Caio"]
        #expect(new.changes(from: old) == ["assignees": ["", "Bia,Caio"]])
    }

    @Test("entry and exit rules warn about what is missing, without repeating the built-in warnings")
    func columnRules() {
        var origin = columns[2]
        origin.exitRules = [.checklistDone, .evidence]
        var destination = columns[3]
        destination.entryRules = [.estimate, .unblocked, .criteriaMet]
        var item = task(in: origin)
        item.blockedReason = "espera"
        let warnings = BoardRules.warnings(
            moving: item, from: origin, to: destination, occupancy: 0, unmetCriteria: 1, openPredecessors: 0,
            openChecklist: 2)
        #expect(
            warnings == [
                .blocked(reason: "espera"), .exitRule(.checklistDone, column: "Em andamento"),
                .exitRule(.evidence, column: "Em andamento"), .entryRule(.estimate, column: "Revisão"),
                .entryRule(.criteriaMet, column: "Revisão"),
            ])

        item.blockedReason = nil
        item.estimateMinutes = 30
        item.evidenceState = .verifiable
        #expect(
            BoardRules.warnings(
                moving: item, from: origin, to: destination, occupancy: 0, unmetCriteria: 0, openPredecessors: 0
            ).isEmpty)
    }
}
