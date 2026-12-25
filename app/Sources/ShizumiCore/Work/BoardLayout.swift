import Foundation

/// One vertical lane of the board: a real column, or a group of columns that share a stage.
public struct BoardLane: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case column(WorkflowColumn)
        case group(SummaryBucket)
    }

    public var kind: Kind
    public var rows: [TaskRow]

    public init(kind: Kind, rows: [TaskRow] = []) {
        self.kind = kind
        self.rows = rows
    }

    public var id: String {
        switch kind {
        case .column(let column): column.id.description
        case .group(let bucket): bucket.rawValue
        }
    }

    public var wipLimit: Int? {
        if case .column(let column) = kind { column.wipLimit } else { nil }
    }

    public var isOverLimit: Bool { wipLimit.map { rows.count > $0 } ?? false }
}

public enum BoardLayout {
    /// With one workflow in scope the board shows its real columns. With several it groups by stage,
    /// so different workflows are never presented as if they were the same.
    public static func lanes(rows: [TaskRow], columns: [WorkflowColumn], scope: Set<Workflow.ID>) -> [BoardLane] {
        let byID = Dictionary(uniqueKeysWithValues: columns.map { ($0.id, $0) })
        let position = { (row: TaskRow) in byID[row.task.columnId]?.position ?? 0 }
        let ordered = rows.sorted { (position($0), $0.task.rank) < (position($1), $1.task.rank) }

        if scope.count == 1, let workflow = scope.first {
            let grouped = Dictionary(grouping: ordered, by: \.task.columnId)
            return columns.filter { $0.workflowId == workflow }.sorted { $0.position < $1.position }
                .map { BoardLane(kind: .column($0), rows: grouped[$0.id] ?? []) }
        }

        let grouped = Dictionary(grouping: ordered) { byID[$0.task.columnId]?.bucket ?? .pending }
        var buckets: [SummaryBucket] = [.pending, .inProgress, .inReview, .done]
        // Canceled only takes space when there is something canceled to show.
        if grouped[.canceled] != nil { buckets.append(.canceled) }
        return buckets.map { BoardLane(kind: .group($0), rows: grouped[$0] ?? []) }
    }
}
