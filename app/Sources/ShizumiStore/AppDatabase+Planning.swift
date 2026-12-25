import Foundation
import GRDB
import ShizumiCore

/// Reads behind forecasts and the weekly review.
extension AppDatabase {
    /// Finished tasks with a first estimate and logged time: what forecasts learn from.
    public func estimateHistory(in workspaceID: Workspace.ID) throws -> [EstimateOutcome] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT t.kind, t.originalEstimateMinutes AS estimate, t.estimateLowMinutes AS low,
                        t.estimateHighMinutes AS high, SUM(e.minutes) AS actual
                    FROM task t
                    JOIN workflowColumn c ON c.id = t.columnId
                    JOIN timeEntry e ON e.taskId = t.id
                    WHERE t.workspaceId = ? AND c.semanticStatus = 'finished' AND t.originalEstimateMinutes > 0
                    GROUP BY t.id
                    HAVING actual > 0
                    """, arguments: [workspaceID]
            ).map { row in
                EstimateOutcome(
                    kind: (row["kind"] as String?).flatMap(TaskItem.Kind.init(rawValue:)),
                    estimateMinutes: row["estimate"], lowMinutes: row["low"], highMinutes: row["high"],
                    actualMinutes: row["actual"])
            }
        }
    }

    /// Every task of the workspace with its status, and the rest the weekly review reads.
    public func reviewInput(in workspaceID: Workspace.ID) throws -> ReviewInput {
        let history = try estimateHistory(in: workspaceID)
        return try read { db in
            let columns = try WorkflowColumn.fetchAll(
                db,
                sql: """
                    SELECT c.* FROM workflowColumn c JOIN workflow w ON w.id = c.workflowId WHERE w.workspaceId = ?
                    """, arguments: [workspaceID])
            let status = Dictionary(uniqueKeysWithValues: columns.map { ($0.id, $0.semanticStatus) })
            let tasks = try TaskItem.filter(Column("workspaceId") == workspaceID).fetchAll(db).compactMap { task in
                status[task.columnId].map { ScheduledTask(task: task, status: $0) }
            }
            let logged = try Row.fetchAll(
                db,
                sql: """
                    SELECT e.taskId, SUM(e.minutes) AS minutes FROM timeEntry e JOIN task t ON t.id = e.taskId
                    WHERE t.workspaceId = ? GROUP BY e.taskId
                    """, arguments: [workspaceID])
            let stored = try String.fetchOne(
                db, sql: "SELECT value FROM setting WHERE workspaceId = ? AND key = ?",
                arguments: [workspaceID, Self.availabilityKey])
            return ReviewInput(
                tasks: tasks, columns: columns,
                loggedMinutes: Dictionary(uniqueKeysWithValues: logged.map { ($0["taskId"], $0["minutes"]) }),
                planVersions: try PlanVersion.filter(Column("workspaceId") == workspaceID).fetchAll(db),
                availability: stored.flatMap { try? JSONDecoder().decode(Availability.self, from: Data($0.utf8)) }
                    ?? Availability(),
                history: history)
        }
    }

    /// Reviews of the workspace, the most recent week first.
    public func weeklyReviews(in workspaceID: Workspace.ID) throws -> [WeeklyReview] {
        try read { db in
            try WeeklyReview.filter(Column("workspaceId") == workspaceID).order(Column("weekStart").desc).fetchAll(db)
        }
    }

    /// Saves this week's review and, when given, the evaluation of the previous one, in one transaction.
    public func saveWeeklyReview(_ review: WeeklyReview, evaluating previous: WeeklyReview?, context: ChangeContext)
        throws
    {
        try write("review.save") { db in
            var review = review
            review.improvement = review.improvement.trimmingCharacters(in: .whitespacesAndNewlines)
            review.updatedAt = context.now
            try review.save(db)
            try Self.log(db, context, review.workspaceId, "weeklyReview", review.id.description, "review.save")
            if var previous {
                previous.evaluationNote = previous.evaluationNote.trimmingCharacters(in: .whitespacesAndNewlines)
                previous.updatedAt = context.now
                try previous.update(db)
                try Self.log(
                    db, context, previous.workspaceId, "weeklyReview", previous.id.description, "review.evaluate")
            }
        }
    }
}
