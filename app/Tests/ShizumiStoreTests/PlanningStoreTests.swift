import Foundation
import ShizumiCore
import Testing

@testable import ShizumiStore

@Suite("Planning store (recurrence)")
struct PlanningStoreTests {
    let database: AppDatabase
    let workspace: Workspace
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    var context: ChangeContext { ChangeContext(now: now, source: "test") }

    init() throws {
        database = try AppDatabase.inMemory()
        workspace = try database.loadOrCreateWorkspace(now: now)
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    func columns() throws -> [WorkflowColumn] {
        try database.schedule(
            ActivitiesQuery(
                workspaceID: workspace.id, filter: TaskFilter(), sort: TaskSort(), today: day("2026-12-07"),
                endOfWeek: day("2026-12-13"))
        ).activities.columns
    }

    func finish(_ id: TaskItem.ID) throws {
        let done = try #require(try columns().first { $0.semanticStatus == .finished })
        try database.moveTasks([id], to: done.id, context: context)
    }

    @Test("the first estimate is kept when the estimate is revised, and finished work becomes history")
    func estimateHistory() throws {
        var draft = TaskDraft(title: "Revisar contrato")
        draft.estimateMinutes = 60
        let created = try database.createTask(draft, in: workspace.id, context: context)
        let revised = try database.updateTask(created.id, context: context) { $0.estimateMinutes = 90 }
        #expect(revised.originalEstimateMinutes == 60)

        // Open, or finished with no logged time: nothing to learn from yet.
        #expect(try database.estimateHistory(in: workspace.id).isEmpty)
        try database.logTime(
            TimeEntry(taskId: created.id, day: day("2026-12-07"), minutes: 120, createdAt: now), context: context)
        #expect(try database.estimateHistory(in: workspace.id).isEmpty)
        try finish(created.id)
        let history = try database.estimateHistory(in: workspace.id)
        #expect(history == [EstimateOutcome(estimateMinutes: 60, actualMinutes: 120)])
    }

    @Test("a task estimated later keeps that first estimate")
    func lateEstimate() throws {
        let created = try database.createTask(TaskDraft(title: "Sem estimativa"), in: workspace.id, context: context)
        #expect(created.originalEstimateMinutes == nil)
        let first = try database.updateTask(created.id, context: context) { $0.estimateMinutes = 30 }
        let second = try database.updateTask(created.id, context: context) {
            $0.estimateMinutes = 45
            $0.originalEstimateMinutes = 999
        }
        #expect(first.originalEstimateMinutes == 30)
        #expect(second.originalEstimateMinutes == 30)
    }

    @Test("a review is one per week, and the next one records how the improvement went")
    func weeklyReview() throws {
        var first = WeeklyReview(workspaceId: workspace.id, weekStart: day("2026-11-30"), createdAt: now)
        first.improvement = "  Começar o dia pela tarefa mais antiga  "
        try database.saveWeeklyReview(first, evaluating: nil, context: context)
        #expect(
            try database.weeklyReviews(in: workspace.id).map(\.improvement) == ["Começar o dia pela tarefa mais antiga"]
        )

        var evaluated = try #require(try database.weeklyReviews(in: workspace.id).first)
        evaluated.evaluation = .helped
        evaluated.evaluationNote = "Menos troca de contexto"
        let second = WeeklyReview(workspaceId: workspace.id, weekStart: day("2026-12-07"), createdAt: now)
        try database.saveWeeklyReview(second, evaluating: evaluated, context: context)
        let stored = try database.weeklyReviews(in: workspace.id)
        #expect(stored.map(\.weekStart) == [day("2026-12-07"), day("2026-11-30")])
        #expect(stored.last?.evaluation == .helped)

        // A second review of the same week is refused by the store instead of duplicating it.
        let duplicate = WeeklyReview(workspaceId: workspace.id, weekStart: day("2026-12-07"), createdAt: now)
        #expect(throws: (any Error).self) {
            try database.saveWeeklyReview(duplicate, evaluating: nil, context: context)
        }
    }

    @Test("the review reads every task of the workspace with its status and logged time")
    func reviewInput() throws {
        var draft = TaskDraft(title: "Fechar relatório")
        draft.estimateMinutes = 30
        let task = try database.createTask(draft, in: workspace.id, context: context)
        try database.logTime(
            TimeEntry(taskId: task.id, day: day("2026-12-07"), minutes: 45, createdAt: now), context: context)
        try finish(task.id)
        let input = try database.reviewInput(in: workspace.id)
        #expect(input.tasks.map(\.status) == [.finished])
        #expect(input.loggedMinutes[task.id] == 45)
        #expect(input.history.count == 1)
        #expect(!input.columns.isEmpty)
    }

    @Test("finishing a repeating task creates the next occurrence once, and the rule moves with it")
    func recurrence() throws {
        var draft = TaskDraft(title: "Enviar nota fiscal")
        draft.plannedDate = day("2026-12-07")
        draft.dueDate = day("2026-12-10")
        draft.estimateMinutes = 30
        let created = try database.createTask(draft, in: workspace.id, context: context)
        try database.setChecklist(
            [ChecklistItem(taskId: created.id, text: "Emitir", isDone: true, position: 0)], for: created.id,
            context: context)
        let repeating = try database.updateTask(created.id, context: context) {
            $0.recurrence = TaskRecurrence(cadence: .monthly)
        }
        #expect(repeating.recurrence?.cadence == .monthly)

        try finish(created.id)
        let next = try #require(try database.taskDetail(created.id)).task
        #expect(next.recurrence == nil)
        let all = try database.reviewInput(in: workspace.id).tasks.map(\.task)
        let occurrence = try #require(all.first { $0.id != created.id })
        #expect(occurrence.title == "Enviar nota fiscal")
        #expect(occurrence.recurrence?.cadence == .monthly)
        // Finished on 2027-01-15, after January's date: the next one lands in February.
        #expect(occurrence.dueDate == day("2027-02-10"))
        #expect(occurrence.plannedDate == day("2027-02-07"))
        #expect(occurrence.estimateMinutes == 30)
        #expect(try database.taskDetail(occurrence.id)?.checklist.map(\.isDone) == [false])

        // Reopening and finishing again does not repeat the series a second time.
        let todo = try #require(try columns().first { $0.semanticStatus == .notStarted })
        try database.moveTasks([created.id], to: todo.id, context: context)
        try finish(created.id)
        #expect(try database.reviewInput(in: workspace.id).tasks.count == 2)
    }

    @Test("a task can depend on a task of another project, and the link names that project")
    func crossProjectDependency() throws {
        let site = try database.createProject(named: "Site", in: workspace.id, context: context)
        let book = try database.createProject(named: "Livro", in: workspace.id, context: context)
        var draft = TaskDraft(title: "Publicar capítulo no site")
        draft.projectId = site.id
        let publish = try database.createTask(draft, in: workspace.id, context: context)
        draft = TaskDraft(title: "Revisar capítulo")
        draft.projectId = book.id
        let review = try database.createTask(draft, in: workspace.id, context: context)

        let candidates = try database.dependencyCandidates(for: publish.id, matching: "capítulo")
        #expect(candidates.map(\.projectName) == ["Livro"])
        try database.addDependency(TaskDependency(predecessorId: review.id, successorId: publish.id), context: context)
        let detail = try #require(try database.taskDetail(publish.id))
        #expect(detail.predecessors.map(\.projectId) == [book.id])
        #expect(try database.taskDetail(review.id)?.successors.map(\.projectName) == ["Site"])
    }
}
