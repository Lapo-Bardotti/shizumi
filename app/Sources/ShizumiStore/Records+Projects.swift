import Foundation
import GRDB
import ShizumiCore

// Persistence of the project records of migration 005.

extension Deliverable: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "deliverable"
}

extension RiskItem: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "risk"
}

extension ProjectNote: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "projectNote"
}

extension ProjectFile: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "projectFile"
}

extension ProjectLink: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "projectLink"
}

extension ProjectFolderLink: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "projectFolderLink"
}

extension ScheduledTask: FetchableRecord {
    /// A task row joined with the `semanticStatus` of its column.
    public init(row: Row) throws {
        self.init(task: try TaskItem(row: row), status: row["semanticStatus"])
    }
}

/// One piece of indexed text. Either `fileId` or `noteId` says where it came from.
struct DocumentChunkRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "documentChunk"

    var id: Int64?
    var projectId: Project.ID
    var fileId: ProjectFile.ID?
    var noteId: ProjectNote.ID?
    var ordinal: Int
    var location: String?
    var text: String
    var revision: Int
}
