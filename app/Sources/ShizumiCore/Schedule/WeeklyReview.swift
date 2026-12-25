import Foundation

/// What the person decided in one weekly review, and later how it went. Optional and private.
public struct WeeklyReview: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<WeeklyReview>

    public enum Evaluation: String, Codable, Sendable, CaseIterable {
        case helped, partly, didNotHelp, notTried
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    /// First day of the week reviewed. One review per week.
    public var weekStart: Day
    /// The one improvement chosen for the next week.
    public var improvement: String
    /// Filled in at the next review.
    public var evaluation: Evaluation?
    public var evaluationNote: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, weekStart: Day, improvement: String = "",
        evaluation: Evaluation? = nil, evaluationNote: String = "", createdAt: Date, updatedAt: Date? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.weekStart = weekStart
        self.improvement = improvement
        self.evaluation = evaluation
        self.evaluationNote = evaluationNote
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

/// Everything the review reads, for the whole workspace: a review is about the person's week, not a filter.
public struct ReviewInput: Equatable, Sendable {
    public var tasks: [ScheduledTask]
    public var columns: [WorkflowColumn]
    public var loggedMinutes: [TaskItem.ID: Int]
    public var planVersions: [PlanVersion]
    public var availability: Availability
    public var history: [EstimateOutcome]

    public init(
        tasks: [ScheduledTask] = [], columns: [WorkflowColumn] = [], loggedMinutes: [TaskItem.ID: Int] = [:],
        planVersions: [PlanVersion] = [], availability: Availability = Availability(), history: [EstimateOutcome] = []
    ) {
        self.tasks = tasks
        self.columns = columns
        self.loggedMinutes = loggedMinutes
        self.planVersions = planVersions
        self.availability = availability
        self.history = history
    }
}

/// A change the review proposes. Never applied by itself: the person decides.
public struct ReviewSuggestion: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case wipLimit(column: String, count: Int, limit: Int)
        case agingItem(TaskItem, days: Int, expectedDays: Int, sample: Int)
        case split(TaskItem, estimateMinutes: Int, weeklyMinutes: Int)
        case estimateBias(medianRatio: Double, sample: Int)
    }

    public var kind: Kind
}

/// The facts of one week, computed from records only.
public struct ReviewSummary: Equatable, Sendable {
    public struct EstimateCheck: Equatable, Sendable {
        public var task: TaskItem
        public var estimateMinutes: Int
        public var actualMinutes: Int
    }

    /// Calendar time and effort of one delivered task, kept apart: a task can wait weeks and take an hour.
    public struct DeliveryTime: Equatable, Sendable {
        public var task: TaskItem
        /// Creation to finish, in days.
        public var leadDays: Double
        /// Start to finish of the last cycle. Nil when the task was finished without being started.
        public var cycleDays: Double?
        /// Time logged by hand. Nil when none was logged: unknown, not zero.
        public var effortMinutes: Int?
    }

    public var week: PlannedSpan
    public var delivered: [TaskItem]
    public var deliveryTimes: [DeliveryTime] = []
    public var created: Int
    public var reopened: [TaskItem]
    public var planChanges: [PlanVersion]
    public var blocked: [TaskItem]
    public var estimates: [EstimateCheck]
    public var suggestions: [ReviewSuggestion]
}

public enum ReviewBuilder {
    /// Finished tasks needed before item age is compared with history. Below that, no expectation exists.
    public static let agingSample = 5

    /// - Parameter week: the seven days reviewed, the last one included.
    public static func summary(_ input: ReviewInput, week: PlannedSpan, in calendar: Calendar) -> ReviewSummary {
        let start = week.start.date(in: calendar)
        let end = week.end.adding(days: 1, in: calendar).date(in: calendar)
        let window = DateInterval(start: start, end: end)
        let delivered = input.tasks.filter { item in
            item.status == .finished && item.task.finishedAt.map(window.contains) == true
        }.map(\.task).sorted { $0.number < $1.number }
        let open = input.tasks.filter(\.isOpen)

        let estimates = delivered.compactMap { task -> ReviewSummary.EstimateCheck? in
            guard let estimate = task.originalEstimateMinutes, estimate > 0,
                let actual = input.loggedMinutes[task.id], actual > 0
            else { return nil }
            return ReviewSummary.EstimateCheck(task: task, estimateMinutes: estimate, actualMinutes: actual)
        }

        let times = delivered.compactMap { task -> ReviewSummary.DeliveryTime? in
            guard let finished = task.finishedAt else { return nil }
            return ReviewSummary.DeliveryTime(
                task: task, leadDays: finished.timeIntervalSince(task.createdAt) / 86_400,
                cycleDays: task.startedAt.map { finished.timeIntervalSince($0) / 86_400 },
                effortMinutes: input.loggedMinutes[task.id])
        }

        return ReviewSummary(
            week: week, delivered: delivered, deliveryTimes: times,
            created: input.tasks.filter { window.contains($0.task.createdAt) }.count,
            reopened: open.filter { $0.task.cycle > 1 && $0.task.startedAt.map(window.contains) == true }.map(\.task),
            planChanges: input.planVersions.filter { window.contains($0.createdAt) }.sorted { $0.number < $1.number },
            blocked: open.filter(\.task.isBlocked).map(\.task).sorted { $0.number < $1.number },
            estimates: estimates, suggestions: suggestions(input, now: end))
    }

    static func suggestions(_ input: ReviewInput, now: Date) -> [ReviewSuggestion] {
        var result: [ReviewSuggestion] = []
        let open = input.tasks.filter(\.isOpen)

        let occupancy = Dictionary(grouping: open, by: \.task.columnId).mapValues(\.count)
        for column in input.columns.sorted(by: { $0.position < $1.position }) {
            if let limit = column.wipLimit, let count = occupancy[column.id], count > limit {
                result.append(.init(kind: .wipLimit(column: column.name, count: count, limit: limit)))
            }
        }

        let finished = input.tasks.filter { $0.status == .finished }
        let cycles = FlowRules.cycleDays(of: finished)
        if cycles.count >= agingSample, let expected = FlowRules.percentile(85, of: cycles) {
            let active = input.tasks.filter { $0.status == .active }
            for age in FlowRules.ages(of: active, now: now) where Double(age.days) > expected {
                result.append(
                    .init(
                        kind: .agingItem(
                            age.task, days: age.days, expectedDays: Int(expected.rounded(.up)), sample: cycles.count)))
            }
        }

        let weekly = input.availability.minutesByWeekday.reduce(0, +)
        if weekly > 0 {
            for item in open.sorted(by: { $0.task.number < $1.task.number }) {
                if let estimate = item.task.estimateMinutes, estimate > weekly {
                    result.append(.init(kind: .split(item.task, estimateMinutes: estimate, weeklyMinutes: weekly)))
                }
            }
        }

        let calibration = Calibration.of(input.history)
        // Off by half or more, on a sample big enough to be more than one bad week.
        if calibration.sample >= agingSample, let ratio = calibration.medianRatio, ratio >= 1.5 || ratio <= 0.67 {
            result.append(.init(kind: .estimateBias(medianRatio: ratio, sample: calibration.sample)))
        }
        return result
    }
}
