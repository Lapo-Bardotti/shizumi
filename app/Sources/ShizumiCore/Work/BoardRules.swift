import Foundation

/// Something the person should know before a move. None of them forbids the move.
public enum TransitionWarning: Equatable, Sendable {
    case wipLimitReached(limit: Int, current: Int)
    case acceptanceCriteriaIncomplete(unmet: Int)
    case openPredecessors(count: Int)
    case blocked(reason: String)
    /// A rule of the column the card enters is not met.
    case entryRule(ColumnRequirement, column: String)
    /// A rule of the column the card leaves is not met.
    case exitRule(ColumnRequirement, column: String)
}

public enum BoardRules {
    /// Warnings for moving `task` into `destination`.
    /// - Parameters:
    ///   - occupancy: cards already in the destination column, not counting `task`.
    ///   - unmetCriteria: acceptance criteria of the task not yet met.
    ///   - openPredecessors: tasks it depends on that are neither finished nor canceled.
    ///   - openChecklist: checklist items not yet done.
    public static func warnings(
        moving task: TaskItem, from origin: WorkflowColumn?, to destination: WorkflowColumn, occupancy: Int,
        unmetCriteria: Int, openPredecessors: Int, openChecklist: Int = 0
    ) -> [TransitionWarning] {
        guard origin?.id != destination.id else { return [] }
        var warnings: [TransitionWarning] = []
        if let limit = destination.wipLimit, occupancy >= limit {
            warnings.append(.wipLimitReached(limit: limit, current: occupancy))
        }
        let advances = destination.semanticStatus == .active || destination.semanticStatus == .finished
        if advances, let reason = task.blockedReason {
            warnings.append(.blocked(reason: reason))
        }
        if advances, openPredecessors > 0 {
            warnings.append(.openPredecessors(count: openPredecessors))
        }
        if destination.semanticStatus == .finished, unmetCriteria > 0 {
            warnings.append(.acceptanceCriteriaIncomplete(unmet: unmetCriteria))
        }
        func unmet(_ rule: ColumnRequirement) -> Bool {
            !rule.isMet(
                by: task, unmetCriteria: unmetCriteria, openPredecessors: openPredecessors,
                openChecklist: openChecklist)
        }
        // A rule already said by the warnings above is not repeated.
        let said: Set<ColumnRequirement> = Set(
            warnings.compactMap {
                switch $0 {
                case .blocked, .openPredecessors: .unblocked
                case .acceptanceCriteriaIncomplete: .criteriaMet
                default: nil
                }
            })
        if let origin {
            for rule in origin.exitRules where unmet(rule) && !said.contains(rule) {
                warnings.append(.exitRule(rule, column: origin.name))
            }
        }
        for rule in destination.entryRules where unmet(rule) && !said.contains(rule) {
            warnings.append(.entryRule(rule, column: destination.name))
        }
        return warnings
    }

    /// Columns of one workflow that a card can land in when dropped on a group of the global board.
    /// More than one means the app must ask instead of choosing silently.
    public static func destinations(for bucket: SummaryBucket, in columns: [WorkflowColumn]) -> [WorkflowColumn] {
        columns.filter { $0.bucket == bucket }.sorted { $0.position < $1.position }
    }

    /// A rank between two neighbours. Either side may be missing at the edges of a column.
    public static func rank(after previous: Double?, before next: Double?) -> Double {
        switch (previous, next) {
        case (nil, nil): rankStep
        case (let previous?, nil): previous + rankStep
        case (nil, let next?): next - rankStep
        case (let previous?, let next?): (previous + next) / 2
        }
    }

    public static let rankStep: Double = 1024
}

/// Counts behind the four indicators. Canceled is kept apart so it is never silently dropped.
public struct TaskSummary: Equatable, Sendable {
    public var counts: [SummaryBucket: Int]

    public init(counts: [SummaryBucket: Int] = [:]) {
        self.counts = counts
    }

    public subscript(bucket: SummaryBucket) -> Int { counts[bucket] ?? 0 }

    public var total: Int { counts.values.reduce(0, +) }
}
