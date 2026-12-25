import Foundation
import Testing

@testable import ShizumiCore

@Suite("Forecasts and critical path")
struct ForecastTests {
    let workspace = Workspace.ID()
    let column = WorkflowColumn.ID()
    let created = Date(timeIntervalSince1970: 1_780_000_000)

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        calendar.firstWeekday = 2
        return calendar
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    /// Monday to Friday, four hours a day. 2026-12-07 is a Monday.
    var weekdays: Availability { Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0]) }

    func task(_ number: Int, estimate: Int?, low: Int? = nil, high: Int? = nil) -> TaskItem {
        TaskItem(
            workspaceId: workspace, number: number, columnId: column, title: "Tarefa \(number)",
            estimateMinutes: estimate, estimateLowMinutes: low, estimateHighMinutes: high, createdAt: created)
    }

    func input(_ tasks: [TaskItem], _ dependencies: [TaskDependency] = []) -> PlanInput {
        PlanInput(tasks: tasks, dependencies: dependencies, availability: weekdays, start: day("2026-12-07"))
    }

    func history(_ ratios: [Double]) -> [EstimateOutcome] {
        ratios.map { EstimateOutcome(estimateMinutes: 100, actualMinutes: Int(100 * $0)) }
    }

    @Test("the replan range runs every estimate at its lowest and highest; no range means the likely value")
    func endRange() throws {
        let ranged = task(1, estimate: 480, low: 240, high: 960)
        let plain = task(2, estimate: 240)
        let range = try ForecastEngine.endRange(
            input([ranged, plain], [TaskDependency(predecessorId: ranged.id, successorId: plain.id)]), in: calendar)
        #expect(range[ranged.id] == day("2026-12-07")...day("2026-12-10"))
        // The plain task follows the ranged one, so its end moves with it.
        #expect(range[plain.id] == day("2026-12-08")...day("2026-12-11"))
        #expect(try ForecastEngine.endRange(input([task(3, estimate: nil)]), in: calendar).isEmpty)
    }

    @Test("with thin history the forecast is the range the person gave, not percentiles")
    func heuristic() throws {
        let work = task(1, estimate: 480, low: 240, high: 960)
        let forecast = try ForecastEngine.forecast(input([work]), history: history([1, 2]), in: calendar)
        #expect(forecast.method == .heuristic(sample: 2))
        #expect(forecast.scenario(.p50) == nil)
        #expect(forecast.scenario(.optimistic)?.end == day("2026-12-07"))
        #expect(forecast.scenario(.likely)?.end == day("2026-12-08"))
        #expect(forecast.scenario(.pessimistic)?.end == day("2026-12-10"))
    }

    @Test("enough comparable history gives P50 and P85 from the simulation")
    func empirical() throws {
        let work = task(1, estimate: 480)
        let doubled = try ForecastEngine.forecast(
            input([work]), history: history(Array(repeating: 2, count: 20)), in: calendar)
        #expect(doubled.method == .empirical(sample: 20, runs: ForecastEngine.runs))
        #expect(doubled.scenario(.p50)?.end == day("2026-12-10"))
        #expect(doubled.scenario(.p85)?.end == day("2026-12-10"))

        let mixed = history(Array(repeating: 1, count: 10) + Array(repeating: 3, count: 10))
        let first = try ForecastEngine.forecast(input([work]), history: mixed, seed: 7, in: calendar)
        let again = try ForecastEngine.forecast(input([work]), history: mixed, seed: 7, in: calendar)
        #expect(first == again)
        let p50 = try #require(first.scenario(.p50)?.end)
        let p85 = try #require(first.scenario(.p85)?.end)
        #expect(p50 <= p85)
        #expect(p85 == day("2026-12-14"))
    }

    @Test("a kind with 20 finished tasks of its own is its comparable class; a thinner kind draws from all")
    func comparableClass() throws {
        var bug = task(1, estimate: 480)
        bug.kind = .bug
        var study = task(2, estimate: 480)
        study.kind = .study
        let history =
            Array(repeating: EstimateOutcome(kind: .bug, estimateMinutes: 100, actualMinutes: 200), count: 20)
            + Array(repeating: EstimateOutcome(kind: .feature, estimateMinutes: 100, actualMinutes: 100), count: 40)
        // Every bug took twice its estimate: two days of work become four.
        let forBug = try ForecastEngine.forecast(input([bug]), history: history, in: calendar)
        #expect(forBug.scenario(.p50)?.end == day("2026-12-10"))
        // Study has no class of its own, so a third of its draws double: P50 keeps two days, P85 takes four.
        let forStudy = try ForecastEngine.forecast(input([study]), history: history, in: calendar)
        #expect(forStudy.scenario(.p50)?.end == day("2026-12-08"))
        #expect(forStudy.scenario(.p85)?.end == day("2026-12-10"))
    }

    @Test("tasks without an estimate are named and kept out of the scenarios")
    func unestimated() throws {
        let vague = task(1, estimate: nil)
        let forecast = try ForecastEngine.forecast(input([vague]), history: [], in: calendar)
        #expect(forecast.unestimated == [vague.id])
        #expect(forecast.scenario(.likely)?.end == nil)
    }

    @Test("calibration counts the actual times that fell inside the range")
    func calibration() {
        let items = [
            EstimateOutcome(estimateMinutes: 60, lowMinutes: 30, highMinutes: 90, actualMinutes: 80),
            EstimateOutcome(estimateMinutes: 60, lowMinutes: 30, highMinutes: 90, actualMinutes: 120),
            EstimateOutcome(estimateMinutes: 60, actualMinutes: 60),
        ]
        let result = Calibration.of(items)
        #expect(result.sample == 3)
        #expect(result.withRange == 2)
        #expect(result.insideRange == 1)
        #expect(result.medianRatio.map { abs($0 - 80.0 / 60) < 0.001 } == true)
    }

    @Test("the critical path follows the dependency that ends last into the last end")
    func criticalPath() {
        let first = task(1, estimate: nil)
        let second = task(2, estimate: nil)
        let loose = task(3, estimate: nil)
        let spans = [
            first.id: PlannedSpan(start: day("2026-12-07"), end: day("2026-12-08")),
            second.id: PlannedSpan(start: day("2026-12-09"), end: day("2026-12-11")),
            loose.id: PlannedSpan(start: day("2026-12-07"), end: day("2026-12-09")),
        ]
        let link = TaskDependency(predecessorId: first.id, successorId: second.id)
        #expect(CriticalPath.chain(spans: spans, dependencies: [link]) == [first.id, second.id])
        #expect(CriticalPath.chain(spans: spans, dependencies: []).isEmpty)

        // The loose task now ends last: no dependency leads there, so there is no path to show.
        var later = spans
        later[loose.id] = PlannedSpan(start: day("2026-12-07"), end: day("2026-12-14"))
        #expect(CriticalPath.chain(spans: later, dependencies: [link]).isEmpty)
    }
}
