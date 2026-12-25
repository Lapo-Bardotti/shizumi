import Foundation
import GRDB
import ShizumiCore

// Persistence of the client records of migration 009.

extension ClientOrganization: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "clientOrganization"
}

extension ClientContact: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "clientContact"
}

extension ClientProjectLink: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "clientProjectLink"
}

extension WorkActivity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "workActivity"
}

extension PortalMembership: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "portalMembership"
}

extension PublicationPolicy: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "publicationPolicy"
}

extension ReportSchedule: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "reportSchedule"
}

extension ClientReport: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "clientReport"
}

extension ReportAttachment: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "clientReportAttachment"
}

extension OutboxOperation: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "publicationOutbox"
}

/// One published version of a report.
struct ClientReportRevisionRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "clientReportRevision"

    var reportId: ClientReport.ID
    var version: Int
    var cutoffAt: Date
    var document: ReportDocument
    var publishedAt: Date
}
