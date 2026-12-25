import Foundation
import GRDB
import ShizumiCore

// Domain types stay free of GRDB; this file teaches the store how to persist them.

extension Identifier: DatabaseValueConvertible {
    public var databaseValue: DatabaseValue { rawValue.uuidString.databaseValue }

    public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> Identifier? {
        String.fromDatabaseValue(dbValue).flatMap(UUID.init(uuidString:)).map { Identifier($0) }
    }
}

extension ModuleID: DatabaseValueConvertible {}

extension Workspace: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "workspace"
}

extension ActionLogEntry: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "actionLog"
}

struct NavigationPreferenceRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "navigationPreference"
    /// Bump when the meaning of a stored layout changes and add the migration step in `AppDatabase.navigationLayout`.
    static let currentSchemaVersion = 1

    var workspaceId: Workspace.ID
    var moduleId: ModuleID
    var visible: Bool
    var rank: Int
    var explicitChoice: Bool
    var schemaVersion: Int
}

struct ModulePreferenceRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "modulePreference"

    var workspaceId: Workspace.ID
    var moduleId: ModuleID
    var operationalState: OperationalState
    var changedAt: Date
}

// MARK: - Work

extension Day: DatabaseValueConvertible {
    public var databaseValue: DatabaseValue { iso.databaseValue }

    public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> Day? {
        String.fromDatabaseValue(dbValue).flatMap(Day.init(iso:))
    }
}

extension Workflow: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "workflow"
}

extension WorkflowColumn: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "workflowColumn"
}

extension Project: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "project"
}

extension TaskItem: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "task"

    /// Read by hand: the Codable path took about 110 ms of the 150 ms target for 10 thousand rows.
    /// Writing still goes through Codable, so a new column must be added here too (`taskReadsEveryColumn`).
    public init(row: Row) throws {
        func json<T: Decodable>(_ type: T.Type, _ column: String) throws -> T? {
            // Most tasks have no tags or assignees; skipping the decoder for "[]" keeps 10 thousand reads cheap.
            guard let text: String = row[column], text != "[]" else { return nil }
            return try Self.databaseJSONDecoder(for: column).decode(type, from: Data(text.utf8))
        }
        self.init(
            id: row["id"], workspaceId: row["workspaceId"], number: row["number"], projectId: row["projectId"],
            deliverableId: row["deliverableId"], columnId: row["columnId"], title: row["title"],
            details: row["details"], priority: row["priority"], kind: row["kind"],
            tags: try json([String].self, "tags") ?? [], assignees: try json([String].self, "assignees") ?? [],
            estimateMinutes: row["estimateMinutes"],
            estimateLowMinutes: row["estimateLowMinutes"], estimateHighMinutes: row["estimateHighMinutes"],
            plannedDate: row["plannedDate"], plannedEndDate: row["plannedEndDate"], isPlanFixed: row["isPlanFixed"],
            dueDate: row["dueDate"], rank: row["rank"], evidenceState: row["evidenceState"], origin: row["origin"],
            blockedReason: row["blockedReason"], version: row["version"], createdAt: row["createdAt"],
            updatedAt: row["updatedAt"], startedAt: row["startedAt"], finishedAt: row["finishedAt"],
            cycle: row["cycle"], recurrence: try json(TaskRecurrence.self, "recurrence"))
        // The initializer fills a missing first estimate from the current one; the stored value wins.
        originalEstimateMinutes = row["originalEstimateMinutes"]
    }
}

extension TaskItem.Priority: DatabaseValueConvertible {}
extension TaskItem.Kind: DatabaseValueConvertible {}
extension TaskItem.EvidenceState: DatabaseValueConvertible {}
extension TaskItem.Origin: DatabaseValueConvertible {}

extension AcceptanceCriterion: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "acceptanceCriterion"
}

extension ChecklistItem: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "checklistItem"
}

extension TaskDecision: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "taskDecision"
}

extension TaskAttachment: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "taskAttachment"
}

extension TaskDependency: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "taskDependency"
}

extension TaskStatusChange: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "taskStatusChange"
}

extension SavedView: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "savedView"
}

extension TaskRow: FetchableRecord {
    public init(row: Row) throws {
        try self.init(
            task: TaskItem(row: row), checklistDone: row["checklistDone"], checklistTotal: row["checklistTotal"],
            unmetCriteria: row["unmetCriteria"], openPredecessors: row["openPredecessors"],
            dependencyCount: row["dependencyCount"])
    }
}

extension TaskLink: FetchableRecord {
    public init(row: Row) throws {
        self.init(
            id: row["id"], number: row["number"], title: row["title"], status: row["semanticStatus"],
            projectId: row["projectId"], projectName: row["projectName"])
    }
}

extension SemanticStatus: DatabaseValueConvertible {}

// MARK: - Home

extension InboxItem: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "inboxItem"
}

struct SettingRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "setting"

    var workspaceId: Workspace.ID
    var key: String
    /// JSON.
    var value: String
}

// MARK: - Schedule (migration 004)

extension TimeBlock: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "timeBlock"
}

extension Milestone: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "milestone"
}

extension TimeEntry: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "timeEntry"
}

extension PlanVersion: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "planVersion"
}

extension WeeklyReview: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "weeklyReview"
}

extension FeedSource: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "feedSource"
}

extension RadarItem: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "radarItem"
}
