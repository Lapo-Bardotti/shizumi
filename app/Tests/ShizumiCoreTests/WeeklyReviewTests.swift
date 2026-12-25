import Foundation
import Testing

@testable import ShizumiCore

@Suite("Weekly review")
struct WeeklyReviewTests {
    let workspace = Workspace.ID()
    let workflow = Workflow.ID()

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        calendar.firstWeekday = 2
        return calendar
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }
    func at(_ iso: String) -> Date { day(iso).date(in: calendar).addingTimeInterval(12 * 3600) }

    /// The week of Monday 2026-11-30 to Sunday 2026-12-06.
    var week: PlannedSpan { PlannedSpan(start: day("2026-11-30"), end: day("2026-12-06")) }

    func item(
        _ number: Int, _ status: SemanticStatus, column: WorkflowColumn.ID = WorkflowColumn.ID(),
        created: String = "2026-11-01", started: String? = nil, finished: String? = nil, estimate: Int? = nil,
        cycle: Int = 1, blocked: String? = nil
    ) -> ScheduledTask {
        ScheduledTask(
            task: TaskItem(
                workspaceId: workspace, number: number, columnId: column, title: "Tarefa \(number)",
                estimateMinutes: estimate, blockedReason: blocked, createdAt: at(created),
                startedAt: started.map(at), finishedAt: finished.map(at), cycle: cycle),
            status: status)
    }

    @Test("the week lists deliveries, changes, blocks and estimates against logged time")
    func facts() throws {
        let delivered = item(1, .finished, started: "2026-11-28", finished: "2026-12-02", estimate: 60)
        let earlier = item(2, .finished, started: "2026-11-01", finished: "2026-11-20")
        let reopened = item(3, .active, started: "2026-12-03", cycle: 2)
        let blocked = item(4, .notStarted, created: "2026-12-01", blocked: "Aguardando cliente")
        let version = PlanVersion(
            workspaceId: workspace, number: 3, reason: "Cliente adiou", entries: [], createdAt: at("2026-12-04"))
        let old = PlanVersion(
            workspaceId: workspace, number: 2, reason: "Antiga", entries: [], createdAt: at("2026-11-02"))
        let input = ReviewInput(
            tasks: [delivered, earlier, reopened, blocked], loggedMinutes: [delivered.id: 90],
            planVersions: [version, old])

        let summary = ReviewBuilder.summary(input, week: week, in: calendar)
        #expect(summary.delivered.map(\.number) == [1])
        #expect(summary.created == 1)
        #expect(summary.reopened.map(\.number) == [3])
        #expect(summary.planChanges.map(\.reason) == ["Cliente adiou"])
        #expect(summary.blocked.map(\.number) == [4])
        #expect(summary.estimates.map(\.actualMinutes) == [90])
        #expect(summary.estimates.map(\.estimateMinutes) == [60])
        #expect(summary.suggestions.isEmpty)
        // Calendar time and effort are separate facts: 31 days of lead time, 4 of cycle, 90 minutes of work.
        let time = try #require(summary.deliveryTimes.first)
        #expect(time.leadDays == 31 && time.cycleDays == 4 && time.effortMinutes == 90)
    }

    @Test("suggestions come with their reason and only when the records support them")
    func suggestions() {
        let doing = WorkflowColumn(
            workflowId: workflow, name: "Fazendo", position: 1, semanticStatus: .active, wipLimit: 1)
        let quick = (10..<15).map { item($0, .finished, started: "2026-11-02", finished: "2026-11-04") }
        let old = item(1, .active, column: doing.id, started: "2026-11-20")
        let big = item(2, .active, column: doing.id, started: "2026-12-05", estimate: 1500)
        let history = Array(repeating: EstimateOutcome(estimateMinutes: 60, actualMinutes: 120), count: 5)
        let input = ReviewInput(
            tasks: quick + [old, big], columns: [doing],
            availability: Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0]), history: history)

        let kinds = ReviewBuilder.summary(input, week: week, in: calendar).suggestions.map(\.kind)
        #expect(kinds.contains(.wipLimit(column: "Fazendo", count: 2, limit: 1)))
        #expect(kinds.contains(.agingItem(old.task, days: 16, expectedDays: 2, sample: 5)))
        #expect(kinds.contains(.split(big.task, estimateMinutes: 1500, weeklyMinutes: 1200)))
        #expect(kinds.contains(.estimateBias(medianRatio: 2, sample: 5)))

        // Four finished tasks are not an expectation yet: no aging suggestion.
        var thin = input
        thin.tasks = Array(quick.prefix(4)) + [old]
        thin.history = []
        let none = ReviewBuilder.summary(thin, week: week, in: calendar).suggestions
        #expect(none.isEmpty)
    }
}
