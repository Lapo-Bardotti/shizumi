import Foundation
import Testing

@testable import ShizumiCore

@Suite("Schedule rules")
struct ScheduleRulesTests {
    let workspace = Workspace.ID()
    let column = WorkflowColumn.ID()
    let created = Date(timeIntervalSince1970: 1_780_000_000)

    func calendar(_ zone: String = "America/Sao_Paulo") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = 2
        return calendar
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    func instant(_ iso: String, _ hour: Int, _ minute: Int = 0, in calendar: Calendar) -> Date {
        calendar.date(byAdding: DateComponents(hour: hour, minute: minute), to: day(iso).date(in: calendar))!
    }

    func task(
        _ number: Int, estimate: Int? = nil, from start: String? = nil, to end: String? = nil, due: String? = nil,
        fixed: Bool = false, project: Project.ID? = nil
    ) -> TaskItem {
        TaskItem(
            workspaceId: workspace, number: number, projectId: project, columnId: column, title: "Tarefa \(number)",
            estimateMinutes: estimate, plannedDate: start.map(day), plannedEndDate: end.map(day), isPlanFixed: fixed,
            dueDate: due.map(day), createdAt: created)
    }

    func commitment(_ iso: String, _ from: Int, _ to: Int, in calendar: Calendar) -> TimeBlock {
        .timed(
            workspaceId: workspace, kind: .commitment, title: "Compromisso",
            from: instant(iso, from, in: calendar), to: instant(iso, to, in: calendar),
            timeZoneIdentifier: calendar.timeZone.identifier, createdAt: created)
    }

    /// Monday to Friday, four hours a day. 2026-12-07 is a Monday.
    var weekdays: Availability { Availability(minutesByWeekday: [0, 240, 240, 240, 240, 240, 0]) }

    // MARK: Ranking

    @Test("ranking: nearest deadline or project target, then what unblocks more, then project risk, then priority")
    func ranking() {
        let site = Project.ID()
        let book = Project.ID()
        let target = task(1, project: site)
        let due = task(2, due: "2026-12-20")
        let blocker = task(3, project: book)
        let waiting = task(4, project: book)
        var risky = task(5)
        risky.projectId = Project.ID()
        var urgent = task(6)
        urgent.priority = .p1
        let plain = task(7)
        let risk = RiskItem(
            projectId: risky.projectId!, title: "Fornecedor atrasa", probability: 4, impact: 4, createdAt: created)
        let issue = RiskItem(projectId: book, kind: .issue, title: "Já aconteceu", createdAt: created)
        let facts = RankingFacts(
            open: Set([target, due, blocker, waiting, risky, urgent, plain].map(\.id)),
            dependencies: [TaskDependency(predecessorId: blocker.id, successorId: waiting.id)],
            risks: [risk, issue],
            projects: [
                Project(
                    id: site, workspaceId: workspace, name: "Site", targetDate: day("2026-12-15"),
                    workflowId: Workflow.ID(), createdAt: created),
                Project(
                    id: book, workspaceId: workspace, name: "Livro", targetDate: day("2026-12-01"), status: .paused,
                    workflowId: Workflow.ID(), createdAt: created),
            ])
        #expect(facts.dependents == [blocker.id: 1])
        #expect(facts.projectTargets == [site: day("2026-12-15")])
        #expect(facts.projectRisk == [risky.projectId!: 16])
        let order = WorkRanking.sorted([plain, urgent, risky, waiting, blocker, due, target], facts: facts)
        #expect(order.map(\.number) == [1, 2, 3, 5, 6, 4, 7])
    }

    // MARK: Availability and capacity

    @Test("availability follows the weekday and is zero on a holiday")
    func availability() {
        var availability = weekdays
        availability.holidays = [day("2026-12-08")]
        let minutes: [Int] = ["2026-12-06", "2026-12-07", "2026-12-08", "2026-12-12"].map {
            availability.grossMinutes(on: day($0), in: calendar())
        }
        let expected: [Int] = [0, 240, 0, 0]
        #expect(minutes == expected)
        #expect(!Availability().isConfigured)
    }

    @Test("overlapping commitments are counted once and never exceed the day")
    func unavailable() {
        let calendar = calendar()
        let monday = day("2026-12-07")
        let overlapping = [
            commitment("2026-12-07", 9, 11, in: calendar), commitment("2026-12-07", 10, 12, in: calendar),
        ]
        #expect(CapacityEngine.unavailableMinutes(on: monday, gross: 240, blocks: overlapping, in: calendar) == 180)

        let long = [commitment("2026-12-07", 8, 18, in: calendar)]
        #expect(CapacityEngine.unavailableMinutes(on: monday, gross: 240, blocks: long, in: calendar) == 240)

        let allDay = TimeBlock.allDay(
            workspaceId: workspace, kind: .commitment, title: "Viagem", from: monday, through: monday,
            timeZoneIdentifier: "America/Sao_Paulo", createdAt: created)
        #expect(CapacityEngine.unavailableMinutes(on: monday, gross: 240, blocks: [allDay], in: calendar) == 240)
    }

    @Test("a task with reserved blocks is counted by the blocks, not again by its estimate")
    func noDoubleCounting() {
        let calendar = calendar()
        let planned = task(1, estimate: 480, from: "2026-12-07", to: "2026-12-08")
        let block = TimeBlock.timed(
            workspaceId: workspace, kind: .execution, taskId: planned.id, title: "",
            from: instant("2026-12-07", 9, in: calendar),
            to: instant("2026-12-07", 10, 30, in: calendar), timeZoneIdentifier: "America/Sao_Paulo", createdAt: created
        )
        let days = [day("2026-12-07"), day("2026-12-08")]

        let withBlock = CapacityEngine.loads(
            for: days, availability: weekdays, blocks: [block], tasks: [planned], in: calendar)
        let reserved: [Int] = withBlock.map(\.plannedMinutes)
        #expect(reserved == [90, 0])

        let withoutBlock = CapacityEngine.loads(
            for: days, availability: weekdays, blocks: [], tasks: [planned], in: calendar)
        let spread: [Int] = withoutBlock.map(\.plannedMinutes)
        #expect(spread == [240, 240])
    }

    @Test("an estimate is spread over working days only, and unknown effort is reported apart")
    func spreadAndUnknown() {
        let calendar = calendar()
        // Friday to Monday: the weekend offers no time.
        let estimated = task(1, estimate: 300, from: "2026-12-11", to: "2026-12-14")
        let unknown = task(2, from: "2026-12-11", to: "2026-12-11")
        let days = ["2026-12-11", "2026-12-12", "2026-12-13", "2026-12-14"].map(day)
        let loads = CapacityEngine.loads(
            for: days, availability: weekdays, blocks: [], tasks: [estimated, unknown], in: calendar)
        let planned: [Int] = loads.map(\.plannedMinutes)
        let unknownCounts: [Int] = loads.map(\.unknownEffortTasks)
        #expect(planned == [150, 0, 0, 150])
        #expect(unknownCounts == [1, 0, 0, 0])
    }

    @Test("a week with slack can still hold an overloaded day")
    func weeklySlackIsNotDailyFeasibility() {
        let calendar = calendar()
        let heavy = task(1, estimate: 400, from: "2026-12-07")
        let days = (0..<5).map { day("2026-12-07").adding(days: $0, in: calendar) }
        let week = WeekLoad(
            days: CapacityEngine.loads(for: days, availability: weekdays, blocks: [], tasks: [heavy], in: calendar))
        #expect(week.slackMinutes == 800)
        #expect(!week.isOverloaded)
        #expect(week.overloadedDays == [day("2026-12-07")])
        #expect(week.days[0].slackMinutes == -160)
    }

    // MARK: Time zones, daylight saving and all-day blocks

    @Test("a day with 23 hours is measured as it is")
    func daylightSaving() {
        let newYork = calendar("America/New_York")
        let spring = day("2026-03-08")
        let allDay = TimeBlock.allDay(
            workspaceId: workspace, kind: .commitment, title: "", from: spring, through: spring,
            timeZoneIdentifier: "America/New_York", createdAt: created)
        #expect(allDay.minutes(on: spring, in: newYork)?.count == 23 * 60)

        // 01:00 to 04:00 on the clock skips the hour that does not exist: two real hours.
        let across = TimeBlock.timed(
            workspaceId: workspace, kind: .commitment, title: "", from: instant("2026-03-08", 1, in: newYork),
            to: newYork.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 4))!,
            timeZoneIdentifier: "America/New_York", createdAt: created)
        #expect(across.minutes(on: spring, in: newYork)?.count == 120)
    }

    @Test("dragging a block keeps its length and clock time across days; all-day and synced blocks stay")
    func shiftBlocks() throws {
        let newYork = calendar("America/New_York")
        let meeting = TimeBlock.timed(
            workspaceId: workspace, kind: .commitment, title: "Reunião", from: instant("2026-03-07", 10, in: newYork),
            to: instant("2026-03-07", 11, 30, in: newYork), timeZoneIdentifier: "America/New_York", createdAt: created)
        // Saturday to Monday over the spring change: still 10:00 on the clock, then 45 minutes later.
        let moved = try #require(meeting.shifted(byDays: 2, minutes: 45, in: newYork))
        #expect(moved.startsAt == instant("2026-03-09", 10, 45, in: newYork))
        #expect(moved.endsAt == instant("2026-03-09", 12, 15, in: newYork))
        #expect(moved.id == meeting.id)

        let allDay = TimeBlock.allDay(
            workspaceId: workspace, kind: .commitment, title: "", from: day("2026-03-07"), through: day("2026-03-07"),
            timeZoneIdentifier: "America/New_York", createdAt: created)
        #expect(allDay.shifted(byDays: 1, minutes: 0, in: newYork) == nil)
        var synced = meeting
        synced.externalSource = "eventkit"
        #expect(synced.shifted(byDays: 0, minutes: 15, in: newYork) == nil)
    }

    @Test("all-day blocks stay on their civil day; timed blocks follow the instant")
    func civilDays() {
        let saoPaulo = calendar()
        let tokyo = calendar("Asia/Tokyo")
        let monday = day("2026-12-07")
        let allDay = TimeBlock.allDay(
            workspaceId: workspace, kind: .commitment, title: "", from: monday, through: monday,
            timeZoneIdentifier: "America/Sao_Paulo", createdAt: created)
        #expect(allDay.days(in: tokyo) == PlannedSpan(start: monday, end: monday))

        let evening = commitment("2026-12-07", 21, 23, in: saoPaulo)
        #expect(evening.days(in: saoPaulo)?.start == monday)
        #expect(evening.days(in: tokyo)?.start == day("2026-12-08"))

        // A block that ends at midnight does not touch the next day.
        let untilMidnight = commitment("2026-12-07", 22, 24, in: saoPaulo)
        #expect(untilMidnight.days(in: saoPaulo) == PlannedSpan(start: monday, end: monday))
        #expect(untilMidnight.minutes(on: day("2026-12-08"), in: saoPaulo) == nil)
    }

    @Test("blocks are valid only with an end after the start")
    func validity() {
        let calendar = calendar()
        #expect(commitment("2026-12-07", 9, 10, in: calendar).isValid)
        #expect(!commitment("2026-12-07", 10, 10, in: calendar).isValid)
    }

    @Test("overlapping timed blocks collide; touching ones do not")
    func collisions() {
        let calendar = calendar()
        let first = commitment("2026-12-07", 9, 11, in: calendar)
        let second = commitment("2026-12-07", 10, 12, in: calendar)
        let third = commitment("2026-12-07", 12, 13, in: calendar)
        #expect(CapacityEngine.collisions(among: [first, second, third]) == [first.id, second.id])
    }

    // MARK: Planning engine

    @Test("14 hours of effort with 8 hours a week does not fit in one week")
    func specExample() throws {
        let calendar = calendar()
        // Monday and Wednesday, four hours each.
        let availability = Availability(minutesByWeekday: [0, 240, 0, 240, 0, 0, 0])
        let work = task(1, estimate: 14 * 60, due: "2026-12-11")
        let proposal = try PlanEngine.propose(
            PlanInput(tasks: [work], dependencies: [], availability: availability, start: day("2026-12-07")),
            in: calendar)

        #expect(proposal.spans[work.id] == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-16")))
        #expect(proposal.issues == [.missesDeadline(work.id, due: day("2026-12-11"), plannedEnd: day("2026-12-16"))])
        #expect(!proposal.isFeasible)
    }

    @Test("a task starts the day after what it depends on ends")
    func dependencies() throws {
        let calendar = calendar()
        let first = task(1, estimate: 360)
        let second = task(2, estimate: 120)
        // Given in the opposite order: the dependency decides.
        let proposal = try PlanEngine.propose(
            PlanInput(
                tasks: [second, first], dependencies: [TaskDependency(predecessorId: first.id, successorId: second.id)],
                availability: weekdays, start: day("2026-12-07")), in: calendar)
        #expect(proposal.spans[first.id] == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-08")))
        #expect(proposal.spans[second.id] == PlannedSpan(start: day("2026-12-09"), end: day("2026-12-09")))
        #expect(proposal.isFeasible)
    }

    @Test("a cycle or no availability is refused")
    func refusals() {
        let calendar = calendar()
        let first = task(1, estimate: 60)
        let second = task(2, estimate: 60)
        let loop = [
            TaskDependency(predecessorId: first.id, successorId: second.id),
            TaskDependency(predecessorId: second.id, successorId: first.id),
        ]
        #expect(throws: PlanError.cycle) {
            try PlanEngine.propose(
                PlanInput(
                    tasks: [first, second], dependencies: loop, availability: weekdays, start: day("2026-12-07")),
                in: calendar)
        }
        #expect(throws: PlanError.noAvailability) {
            try PlanEngine.propose(
                PlanInput(tasks: [first], dependencies: [], availability: Availability(), start: day("2026-12-07")),
                in: calendar)
        }
    }

    @Test("fixed dates stay, take capacity first, and commitments take capacity too")
    func fixedAndCommitments() throws {
        let calendar = calendar()
        let fixed = task(1, estimate: 240, from: "2026-12-07", to: "2026-12-07", fixed: true)
        let free = task(2, estimate: 240)
        // Two of Tuesday's four hours are taken.
        let busy = commitment("2026-12-08", 9, 11, in: calendar)
        let proposal = try PlanEngine.propose(
            PlanInput(
                tasks: [free, fixed], dependencies: [], availability: weekdays, blocks: [busy], start: day("2026-12-07")
            ),
            in: calendar)
        #expect(proposal.spans[fixed.id] == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-07")))
        #expect(proposal.spans[free.id] == PlannedSpan(start: day("2026-12-08"), end: day("2026-12-09")))
        let changed: [TaskItem.ID] = proposal.changes.map(\.taskId)
        #expect(changed == [free.id])
    }

    @Test("fixed work beyond capacity and fixed work before its predecessor are reported")
    func fixedConflicts() throws {
        let calendar = calendar()
        let heavy = task(1, estimate: 300, from: "2026-12-07", to: "2026-12-07", fixed: true)
        let early = task(2, estimate: 60, from: "2026-12-07", to: "2026-12-07", fixed: true)
        let proposal = try PlanEngine.propose(
            PlanInput(
                tasks: [heavy, early], dependencies: [TaskDependency(predecessorId: heavy.id, successorId: early.id)],
                availability: weekdays, start: day("2026-12-07")), in: calendar)
        #expect(proposal.issues.contains(.fixedOverload(day("2026-12-07"), minutesOver: 60)))
        #expect(proposal.issues.contains(.fixedBeforePredecessor(early.id, predecessor: heavy.id)))
        #expect(proposal.changes.isEmpty)
    }

    @Test("a task without estimate keeps its dates and is reported; nothing is invented")
    func noEstimate() throws {
        let calendar = calendar()
        let vague = task(1, from: "2026-12-09", to: "2026-12-10")
        let after = task(2, estimate: 60)
        let proposal = try PlanEngine.propose(
            PlanInput(
                tasks: [vague, after], dependencies: [TaskDependency(predecessorId: vague.id, successorId: after.id)],
                availability: weekdays, start: day("2026-12-07")), in: calendar)
        #expect(proposal.issues == [.noEstimate(vague.id)])
        #expect(proposal.isFeasible)
        #expect(proposal.spans[vague.id] == PlannedSpan(start: day("2026-12-09"), end: day("2026-12-10")))
        #expect(proposal.spans[after.id]?.start == day("2026-12-11"))
    }

    @Test("work that does not fit before the horizon is reported, and the same input gives the same plan")
    func horizonAndDeterminism() throws {
        let calendar = calendar()
        let huge = task(1, estimate: 100_000)
        let input = PlanInput(
            tasks: [huge, task(2, estimate: 60)], dependencies: [], availability: weekdays, start: day("2026-12-07"),
            horizonDays: 30)
        let first = try PlanEngine.propose(input, in: calendar)
        let second = try PlanEngine.propose(input, in: calendar)
        #expect(first == second)
        #expect(first.issues.contains(.beyondHorizon(huge.id)))
    }

    // MARK: Edit preview

    @Test("moving a task reports the deadline, the dependencies and the new overload it would cause")
    func editImpact() {
        let calendar = calendar()
        let before = task(1, estimate: 240, from: "2026-12-07", to: "2026-12-07")
        let moved = task(2, estimate: 240, from: "2026-12-09", to: "2026-12-09", due: "2026-12-10")
        let after = task(3, estimate: 60, from: "2026-12-11", to: "2026-12-11")
        let links = [
            TaskDependency(predecessorId: before.id, successorId: moved.id),
            TaskDependency(predecessorId: moved.id, successorId: after.id),
        ]
        func impact(_ start: String, _ end: String) -> EditImpact {
            PlanEdit.impact(
                moving: moved, to: PlannedSpan(start: day(start), end: day(end)), among: [before, moved, after],
                dependencies: links, availability: weekdays, blocks: [], in: calendar)
        }

        #expect(impact("2026-12-09", "2026-12-09").isEmpty)
        #expect(impact("2026-12-08", "2026-12-08").isEmpty)

        let onPredecessor = impact("2026-12-07", "2026-12-07")
        #expect(onPredecessor.unfinishedPredecessors == [before.id])
        #expect(onPredecessor.newlyOverloadedDays == [day("2026-12-07")])

        let late = impact("2026-12-10", "2026-12-11")
        #expect(late.missedDeadline == day("2026-12-10"))
        #expect(late.overtakenSuccessors == [after.id])
        #expect(late.newlyOverloadedDays.isEmpty)
    }

    @Test("moving fixed dates is flagged, and scheduling an undated task with no conflict is free")
    func editImpactFixedAndUnscheduled() {
        let calendar = calendar()
        let fixed = task(1, from: "2026-12-07", to: "2026-12-08", fixed: true)
        let moving = PlanEdit.impact(
            moving: fixed, to: PlannedSpan(start: day("2026-12-09"), end: day("2026-12-10")), among: [fixed],
            dependencies: [], availability: Availability(), blocks: [], in: calendar)
        #expect(moving.movesFixedPlan)

        let undated = task(2)
        let scheduling = PlanEdit.impact(
            moving: undated, to: PlannedSpan(start: day("2026-12-09"), end: day("2026-12-09")), among: [],
            dependencies: [], availability: weekdays, blocks: [], in: calendar)
        #expect(scheduling.isEmpty)
    }

    // MARK: iCalendar

    @Test("the export follows RFC 5545: exclusive all-day end, UTC instants, escaping, folding")
    func ics() {
        let calendar = calendar()
        let planned = task(1, from: "2026-12-07", to: "2026-12-08", due: "2026-12-10")
        let reserved = task(2, from: "2026-12-07")
        let block = TimeBlock.timed(
            workspaceId: workspace, kind: .execution, taskId: reserved.id, title: "",
            from: instant("2026-12-07", 9, in: calendar),
            to: instant("2026-12-07", 10, in: calendar), timeZoneIdentifier: "America/Sao_Paulo", createdAt: created)
        let milestone = Milestone(
            workspaceId: workspace, title: "Entrega; fase 1, final", day: day("2026-12-15"), createdAt: created)

        let events = ICSExporter.events(tasks: [planned, reserved], milestones: [milestone], blocks: [block])
        let uids: [String] = events.map(\.uid)
        // The reserved task appears once, through its block.
        #expect(uids == ["block-\(block.id)", "due-\(planned.id)", "plan-\(planned.id)", "milestone-\(milestone.id)"])

        let text = ICSExporter.calendar(events, now: created)
        #expect(text.hasPrefix("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"))
        #expect(text.hasSuffix("END:VCALENDAR\r\n"))
        #expect(text.contains("DTSTART:20261207T120000Z\r\nDTEND:20261207T130000Z"))
        #expect(text.contains("DTSTART;VALUE=DATE:20261207\r\nDTEND;VALUE=DATE:20261209"))
        #expect(text.contains("SUMMARY:Marco: Entrega\\; fase 1\\, final"))
        #expect(!text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }

    @Test("long lines fold at 75 octets without splitting a character")
    func folding() {
        let long = "SUMMARY:" + String(repeating: "ação ", count: 30)
        let folded = ICSExporter.fold(long)
        let lines = folded.components(separatedBy: "\r\n")
        #expect(lines.count > 1)
        #expect(lines.allSatisfy { $0.utf8.count <= 75 })
        #expect(lines.dropFirst().allSatisfy { $0.hasPrefix(" ") })
        let unfolded = lines.first! + lines.dropFirst().map { String($0.dropFirst()) }.joined()
        #expect(unfolded == long)
    }

    // MARK: Timeline

    @Test("the timeline keeps plan, actual and baseline apart and invents no bar")
    func timeline() {
        let calendar = calendar()
        let project = Project(workspaceId: workspace, name: "Site", workflowId: Workflow.ID(), createdAt: created)
        var bar = task(1, from: "2026-12-07", to: "2026-12-09", due: "2026-12-08", project: project.id)
        bar.startedAt = instant("2026-12-07", 10, in: calendar)
        let point = task(2, from: "2026-12-08", project: project.id)
        let undated = task(3)
        let loose = task(4, from: "2026-12-10", to: "2026-12-11")
        let baseline = PlanVersion(
            workspaceId: workspace, number: 1, reason: "", isBaseline: true,
            entries: [PlanVersion.Entry(task: task(1, from: "2026-12-01", to: "2026-12-03"))].map { entry in
                var entry = entry
                entry.taskId = bar.id
                return entry
            }, createdAt: created)
        let milestone = Milestone(
            workspaceId: workspace, projectId: project.id, title: "Entrega", day: day("2026-12-12"), createdAt: created)
        let all: [ScheduledTask] = [
            ScheduledTask(task: bar, status: .active), ScheduledTask(task: point, status: .notStarted),
            ScheduledTask(task: undated, status: .notStarted), ScheduledTask(task: loose, status: .notStarted),
        ]

        let groups = TimelineBuilder.groups(
            tasks: all, projects: [project], milestones: [milestone],
            dependencies: [TaskDependency(predecessorId: bar.id, successorId: point.id)], baseline: baseline,
            today: day("2026-12-08"), in: calendar)

        let names: [String?] = groups.map { $0.project?.name }
        #expect(names == ["Site", nil])
        let rows = groups[0].rows
        #expect(rows[0].planned == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-09")))
        #expect(rows[0].actual == PlannedSpan(start: day("2026-12-07"), end: day("2026-12-08")))
        #expect(rows[0].baseline == PlannedSpan(start: day("2026-12-01"), end: day("2026-12-03")))
        #expect(rows[0].isLate)
        #expect(rows[1].planned == nil)
        #expect(rows[1].plannedPoint == day("2026-12-08"))
        // Planned to start while the task it depends on is still running.
        #expect(rows[1].hasDependencyConflict)
        #expect(groups[0].milestones == [milestone])

        let waiting: [Int] = TimelineBuilder.unscheduled(tasks: all, blocks: []).map(\.number)
        #expect(waiting == [3])
    }

    @Test("zoom goes between and beyond the three scales, stops at a week and a year, and the scale follows")
    func zoom() throws {
        var layout = ScheduleLayout()
        #expect(layout.visibleTimelineDays == 56)
        layout.zoom(in: true)
        #expect(layout.timelineDays == 37 && layout.timelineScale == .week)
        layout.zoom(in: true)
        #expect(layout.timelineDays == 25 && layout.timelineScale == .day)
        for _ in 0..<5 { layout.zoom(in: true) }
        #expect(layout.timelineDays == 7 && !layout.canZoom(in: true))
        for _ in 0..<12 { layout.zoom(in: false) }
        #expect(layout.timelineDays == 366 && layout.timelineScale == .month && !layout.canZoom(in: false))
        // Without a zoom the key is not written, so a layout saved before zoom existed reads the same way.
        let old = try JSONEncoder().encode(ScheduleLayout(timelineScale: .month))
        #expect(!String(decoding: old, as: UTF8.self).contains("timelineDays"))
        let decoded = try JSONDecoder().decode(ScheduleLayout.self, from: old)
        #expect(decoded.timelineDays == nil && decoded.visibleTimelineDays == 183)
    }

    @Test("a project's timeline rows fall under their deliverables, in the deliverables' order")
    func timelineByDeliverable() {
        let calendar = calendar()
        let project = Project(workspaceId: workspace, name: "Site", workflowId: Workflow.ID(), createdAt: created)
        let first = Deliverable(projectId: project.id, title: "Layout", position: 0, createdAt: created)
        let second = Deliverable(projectId: project.id, title: "Conteúdo", position: 1, createdAt: created)
        var early = task(1, from: "2026-12-07", project: project.id)
        early.deliverableId = second.id
        var late = task(2, from: "2026-12-09", project: project.id)
        late.deliverableId = first.id
        let none = task(3, from: "2026-12-08", project: project.id)
        let plain = Project(workspaceId: workspace, name: "Outro", workflowId: Workflow.ID(), createdAt: created)
        let other = task(4, from: "2026-12-08", project: plain.id)
        let groups = TimelineBuilder.groups(
            tasks: [early, late, none, other].map { ScheduledTask(task: $0, status: .notStarted) },
            projects: [project, plain], milestones: [], dependencies: [], baseline: nil, today: day("2026-12-07"),
            in: calendar, deliverables: [second, first])

        let titles = groups[0].sections.map { $0.deliverable?.title ?? "-" }
        #expect(titles == ["Layout", "Conteúdo", "-"])
        #expect(groups[0].rows.map(\.task.number) == [2, 1, 3])
        // A project whose tasks have no deliverable gets no subheadings.
        #expect(groups[1].sections.isEmpty)
    }

    @Test("replanning leaves a single planned day as a point when the day does not change")
    func pointStaysPoint() throws {
        let calendar = calendar()
        let vague = task(1, from: "2026-12-09")
        let fits = task(2, estimate: 60, from: "2026-12-07")
        let proposal = try PlanEngine.propose(
            PlanInput(tasks: [vague, fits], dependencies: [], availability: weekdays, start: day("2026-12-07")),
            in: calendar)
        #expect(proposal.changes.isEmpty)
        #expect(proposal.issues == [.noEstimate(vague.id)])
    }

    @Test("a planned day gives way to a reserved block only on the day of the block")
    func plannedDaysAroundBlocks() {
        let calendar = calendar()
        let planned = task(1, estimate: 480, from: "2026-12-07", to: "2026-12-08")
        let block = TimeBlock.timed(
            workspaceId: workspace, kind: .execution, taskId: planned.id, title: "",
            from: instant("2026-12-07", 9, in: calendar), to: instant("2026-12-07", 10, in: calendar),
            timeZoneIdentifier: "America/Sao_Paulo", createdAt: created)
        let days = [day("2026-12-07"), day("2026-12-08")]
        let entries = CalendarBuilder.entries(
            for: days, tasks: [ScheduledTask(task: planned, status: .active)], milestones: [], blocks: [block],
            in: calendar)
        let monday: [String] = (entries[days[0]] ?? []).map(\.id)
        let tuesday: [String] = (entries[days[1]] ?? []).map(\.id)
        #expect(monday == ["block-\(block.id)"])
        #expect(tuesday == ["plan-\(planned.id)"])
    }
}
