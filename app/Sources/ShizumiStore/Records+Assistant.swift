import GRDB
import ShizumiCore

// Persistence of the assistant records of migration 007. Nested values (scope, payload, citations)
// are stored as JSON text by GRDB's Codable support.

extension Conversation: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "conversation"
}

extension ChatMessage: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "chatMessage"
}

extension AgentProposal: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "agentProposal"
}

extension MemoryItem: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "memoryItem"
}

extension NudgeRecord: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "nudgeRecord"
}
