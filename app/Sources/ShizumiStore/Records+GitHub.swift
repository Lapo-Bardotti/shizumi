import Foundation
import GRDB
import ShizumiCore

// Persistence of the GitHub records of migration 008.

extension IntegrationConnection: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "integrationConnection"
}

extension InstallationGrant: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "installationGrant"
}

extension ExternalRepository: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "externalRepository"
}

extension RepositoryBinding: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "repositoryBinding"
}

extension DeveloperIdentity: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "developerIdentity"
}

extension Evidence: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "evidence"
}

extension EvidenceLink: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "evidenceLink"
}

extension AutomationRule: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "automationRule"
}

extension StatusProposal: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "statusProposal"
}
