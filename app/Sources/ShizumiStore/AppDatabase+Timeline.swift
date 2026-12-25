import Foundation
import GRDB
import ShizumiCore

// The activity timeline over the action log.

extension AppDatabase {
    /// Newest first. Every source is here, GitHub and agents included, with or without a linked task.
    public func timeline(_ query: TimelineQuery) throws -> [TimelineEntry] {
        try read { db in
            var conditions = ["workspaceId = ?"]
            var arguments: StatementArguments = [query.workspaceID]
            if !query.categories.isEmpty {
                conditions.append(
                    "category IN (\(Array(repeating: "?", count: query.categories.count).joined(separator: ", ")))")
                arguments += StatementArguments(query.categories.map(\.rawValue).sorted())
            }
            if !query.includesFinance { conditions.append("category <> 'finance'") }
            let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                let escaped = ["\\", "%", "_"].reduce(text) { $0.replacingOccurrences(of: $1, with: "\\" + $1) }
                let pattern = "%\(escaped)%"
                conditions.append(
                    "("
                        + ["action", "source", "reason", "diff", "subject"].map { "\($0) LIKE ? ESCAPE '\\'" }
                        .joined(separator: " OR ") + ")")
                arguments += StatementArguments(Array(repeating: pattern, count: 5))
            }
            arguments += [max(query.limit, 1)]
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT * FROM (
                        SELECT actionLog.*, actionLog.rowid AS position, \(TimelineRules.sqlCase) AS category,
                        CASE actionLog.entityType
                            WHEN 'task' THEN (SELECT '#' || number || ' ' || title FROM task WHERE id = actionLog.entityId)
                            WHEN 'project' THEN (SELECT name FROM project WHERE id = actionLog.entityId)
                        END AS subject
                        FROM actionLog
                    )
                    WHERE \(conditions.joined(separator: " AND "))
                    ORDER BY occurredAt DESC, position DESC LIMIT ?
                    """, arguments: arguments)
            return try rows.map { row in
                TimelineEntry(
                    entry: try ActionLogEntry(row: row),
                    category: TimelineCategory(rawValue: row["category"]) ?? .manual, subject: row["subject"])
            }
        }
    }
}
