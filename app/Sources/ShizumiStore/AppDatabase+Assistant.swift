import Foundation
import GRDB
import ShizumiCore
import ShizumiLocalization

// Storage behind the assistant: conversations, proposals, memory, the companion's records and the
// assistant's settings.

extension AppDatabase {
    static let assistantConfigKey = "assistant.config"
    static let autonomyKey = "assistant.autonomy"
    static let pausedKey = "assistant.paused"
    static let followKey = "assistant.follow"
    static let policyVersionKey = "assistant.policyVersion"
    static let assistedActionsKey = "assistant.assistedActions"

    // MARK: Settings

    public func assistantConfig(for workspaceID: Workspace.ID) throws -> AssistantConfig {
        try setting(Self.assistantConfigKey, for: workspaceID) ?? AssistantConfig()
    }

    public func save(_ config: AssistantConfig, for workspaceID: Workspace.ID) throws {
        try saveSetting(config, key: Self.assistantConfigKey, for: workspaceID)
    }

    /// Projects without an entry are consultive, the default.
    public func autonomy(for workspaceID: Workspace.ID) throws -> [Project.ID: AutonomyLevel] {
        let stored: [String: AutonomyLevel] = try setting(Self.autonomyKey, for: workspaceID) ?? [:]
        return Dictionary(
            uniqueKeysWithValues: stored.compactMap { key, level in
                UUID(uuidString: key).map { (Project.ID($0), level) }
            })
    }

    public func setAutonomy(
        _ level: AutonomyLevel, for projectID: Project.ID, in workspaceID: Workspace.ID, context: ChangeContext
    )
        throws
    {
        var stored: [String: AutonomyLevel] = try setting(Self.autonomyKey, for: workspaceID) ?? [:]
        stored[projectID.description] = level
        try saveSetting(stored, key: Self.autonomyKey, for: workspaceID)
        try bumpPolicyVersion(in: workspaceID)
        try logAssistant(context, workspaceID, "project", projectID.description, "assistant.autonomy.\(level.rawValue)")
    }

    /// What each assisted project lets through. A project without an entry uses `AssistedAction.defaults`.
    public func assistedActions(for workspaceID: Workspace.ID) throws -> [Project.ID: Set<AssistedAction>] {
        let stored: [String: Set<AssistedAction>] = try setting(Self.assistedActionsKey, for: workspaceID) ?? [:]
        return Dictionary(
            uniqueKeysWithValues: stored.compactMap { key, actions in
                UUID(uuidString: key).map { (Project.ID($0), actions) }
            })
    }

    public func setAssistedActions(
        _ actions: Set<AssistedAction>, for projectID: Project.ID, in workspaceID: Workspace.ID,
        context: ChangeContext
    ) throws {
        var stored: [String: Set<AssistedAction>] = try setting(Self.assistedActionsKey, for: workspaceID) ?? [:]
        stored[projectID.description] = actions
        try saveSetting(stored, key: Self.assistedActionsKey, for: workspaceID)
        try bumpPolicyVersion(in: workspaceID)
        let names = actions.map(\.rawValue).sorted().joined(separator: "+")
        try logAssistant(
            context, workspaceID, "project", projectID.description,
            "assistant.assisted.\(names.isEmpty ? "none" : names)")
    }

    /// Starts at 1 and goes up with each change the person makes to what agents may do.
    public func policyVersion(in workspaceID: Workspace.ID) throws -> Int {
        try setting(Self.policyVersionKey, for: workspaceID) ?? 1
    }

    private func bumpPolicyVersion(in workspaceID: Workspace.ID) throws {
        try saveSetting(try policyVersion(in: workspaceID) + 1, key: Self.policyVersionKey, for: workspaceID)
    }

    public func areAgentsPaused(in workspaceID: Workspace.ID) throws -> Bool {
        try setting(Self.pausedKey, for: workspaceID) ?? false
    }

    public func setAgentsPaused(_ paused: Bool, in workspaceID: Workspace.ID, context: ChangeContext) throws {
        try saveSetting(paused, key: Self.pausedKey, for: workspaceID)
        try logAssistant(
            context, workspaceID, "assistant", workspaceID.description, paused ? "assistant.pause" : "assistant.resume")
    }

    public func followPreferences(for workspaceID: Workspace.ID) throws -> FollowPreferences {
        try setting(Self.followKey, for: workspaceID) ?? FollowPreferences()
    }

    public func save(_ preferences: FollowPreferences, for workspaceID: Workspace.ID) throws {
        try saveSetting(preferences, key: Self.followKey, for: workspaceID)
    }

    // MARK: Conversations

    /// The clients a conversation can be cut to, by name.
    public func chatClients(for workspaceID: Workspace.ID) throws -> [ClientOrganization] {
        try read { db in
            try ClientOrganization.filter(Column("workspaceId") == workspaceID)
                .order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll(db)
        }
    }

    public func conversations(for workspaceID: Workspace.ID) throws -> [Conversation] {
        try read { db in
            try Conversation.filter(Column("workspaceId") == workspaceID).order(Column("updatedAt").desc).fetchAll(db)
        }
    }

    public func messages(in conversationID: Conversation.ID) throws -> [ChatMessage] {
        try read { db in
            try ChatMessage.filter(Column("conversationId") == conversationID)
                .order(Column("createdAt"), Column.rowID).fetchAll(db)
        }
    }

    /// Creates or updates. The draft is part of the conversation, so it survives closing the panel and quitting.
    public func save(_ conversation: Conversation) throws {
        try write("conversation.save") { db in try conversation.save(db) }
    }

    /// Removes the conversation and its messages. Proposals it produced stay in the history.
    public func deleteConversation(_ id: Conversation.ID) throws {
        try write("conversation.delete") { db in
            guard try Conversation.deleteOne(db, id: id) else { throw AssistantError.conversationNotFound }
        }
    }

    public func save(_ message: ChatMessage) throws {
        try write("chatMessage.save") { db in try message.save(db) }
    }

    /// Where a cited record lives: its project, nil when it has none. Throws when the record is gone.
    public func project(citedBy target: Citation.Target) throws -> Project.ID? {
        try read { db in
            switch target {
            case .task(let id):
                guard let task = try TaskItem.fetchOne(db, id: id) else { throw AssistantError.citationNotFound }
                return task.projectId
            case .file(let id):
                guard let file = try ProjectFile.fetchOne(db, id: id) else { throw AssistantError.citationNotFound }
                return file.projectId
            case .note(let id):
                guard let note = try ProjectNote.fetchOne(db, id: id) else { throw AssistantError.citationNotFound }
                return note.projectId
            }
        }
    }

    /// Takes an answer out so it can be asked again. Proposals it produced stay in the history.
    public func deleteMessage(_ id: ChatMessage.ID) throws {
        try write("chatMessage.delete") { db in _ = try ChatMessage.deleteOne(db, id: id) }
    }

    /// Messages of this workspace that contain `query`, newest first, ignoring case and accents.
    public func searchConversations(_ query: String, in workspaceID: Workspace.ID, limit: Int = 50) throws
        -> [ConversationMatch]
    {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let messages = try read { db in
            try ChatMessage.fetchAll(
                db,
                sql: """
                    SELECT m.* FROM chatMessage m JOIN conversation c ON c.id = m.conversationId
                    WHERE c.workspaceId = ? ORDER BY m.createdAt DESC
                    """, arguments: [workspaceID])
        }
        // Matched in Swift because SQLite folds only ASCII case.
        return Array(
            messages.lazy.compactMap { message in
                message.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]).map {
                    ConversationMatch(
                        conversationId: message.conversationId, messageId: message.id,
                        snippet: ConversationMatch.snippet(of: message.text, around: $0))
                }
            }
            .prefix(limit))
    }

    static let attachmentByteLimit = 10 * 1024 * 1024
    static let attachmentCharacterLimit = 40_000

    /// Reads a file the person attaches to a message: text, Markdown, code or PDF, up to 10 MB. The text goes
    /// through the same secret filter as anything sent to a cloud model, and is cut at 40 thousand characters.
    public static func chatAttachment(at url: URL) throws -> ChatAttachment {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= attachmentByteLimit else { throw AssistantError.attachmentTooLarge }
        let data = try Data(contentsOf: url)
        let text: String
        switch ProjectFile.Format(fileName: url.lastPathComponent) {
        case .pdf:
            guard let chunks = chunks(of: data, format: .pdf), !chunks.isEmpty else {
                throw AssistantError.unreadableAttachment
            }
            text = chunks.map(\.text).joined(separator: "\n\n")
        case .image, .office:
            throw AssistantError.unreadableAttachment
        case .markdown, .text, .other:
            // Code, CSV, JSON and other plain text; a NUL byte means a binary file.
            guard !data.contains(0), let decoded = String(data: data, encoding: .utf8) else {
                throw AssistantError.unreadableAttachment
            }
            text = decoded
        }
        let masked = SecretFilter.redactCounting(text)
        return ChatAttachment(
            name: url.lastPathComponent, text: String(masked.text.prefix(attachmentCharacterLimit)),
            maskedSecrets: masked.count, isTruncated: masked.text.count > attachmentCharacterLimit)
    }

    /// An answer that was being written when the app quit is marked as interrupted, with what it had.
    public func closeInterruptedMessages(in workspaceID: Workspace.ID) throws {
        try write("chatMessage.interrupt") { db in
            try db.execute(
                sql: """
                    UPDATE chatMessage SET status = 'canceled', failure = 'Interrompida ao encerrar o aplicativo.'
                    WHERE status = 'streaming' AND conversationId IN (SELECT id FROM conversation WHERE workspaceId = ?)
                    """, arguments: [workspaceID])
        }
    }

    // MARK: Proposals

    public func proposals(for workspaceID: Workspace.ID, status: AgentProposal.Status? = nil) throws -> [AgentProposal]
    {
        try read { db in
            var request = AgentProposal.filter(Column("workspaceId") == workspaceID)
            if let status { request = request.filter(Column("status") == status.rawValue) }
            return try request.order(Column("createdAt").desc, Column.rowID.desc).fetchAll(db)
        }
    }

    public func proposal(_ id: AgentProposal.ID) throws -> AgentProposal? {
        try read { db in try AgentProposal.fetchOne(db, id: id) }
    }

    /// Stores a proposal and logs where it came from. The payload itself is the diff.
    @discardableResult
    public func save(_ proposal: AgentProposal, context: ChangeContext) throws -> AgentProposal {
        try write("proposal.save") { db in
            let isNew = try !AgentProposal.exists(db, id: proposal.id)
            try proposal.save(db)
            if isNew {
                try Self.log(
                    db, context, proposal.workspaceId, "proposal", proposal.id.description,
                    proposal.wasAutomatic ? "proposal.applied.automatic" : "proposal.created",
                    policyVersion: proposal.policyVersion)
            }
            return proposal
        }
    }

    /// Records the person's decision, once. `edited` replaces the payload when they changed it before applying.
    @discardableResult
    public func decide(
        _ id: AgentProposal.ID, as status: AgentProposal.Status, edited: ProposalPayload? = nil, context: ChangeContext
    ) throws -> AgentProposal {
        try write("proposal.decide") { db in
            guard var proposal = try AgentProposal.fetchOne(db, id: id) else { throw AssistantError.proposalNotFound }
            guard proposal.status == .pending else { throw AssistantError.proposalAlreadyDecided }
            proposal.status = status
            proposal.decidedAt = context.now
            if let edited { proposal.payload = edited }
            try proposal.update(db)
            try Self.log(
                db, context, proposal.workspaceId, "proposal", id.description,
                "proposal.\(status.rawValue)\(edited == nil ? "" : ".edited")", policyVersion: proposal.policyVersion)
            return proposal
        }
    }

    /// Takes back a change an assisted policy applied by itself, with the inverse it recorded, once.
    /// The inverse goes through the same checked path as any change: a task edited since is not overwritten.
    @discardableResult
    public func undoAutomatic(
        _ id: AgentProposal.ID, today: Day, calendar: Calendar, context: ChangeContext
    ) throws -> AgentProposal {
        guard let found = try proposal(id) else { throw AssistantError.proposalNotFound }
        guard found.wasAutomatic, found.status == .applied, let undo = found.undo else {
            throw AssistantError.notUndoable
        }
        try apply(undo, in: found.workspaceId, today: today, calendar: calendar, context: context)
        return try write("proposal.undo") { db in
            var proposal = found
            proposal.status = .undone
            proposal.decidedAt = context.now
            try proposal.update(db)
            try Self.log(
                db, context, proposal.workspaceId, "proposal", id.description, "proposal.undone",
                policyVersion: proposal.policyVersion)
            return proposal
        }
    }

    /// Takes back an approved plan with new writes, never a rewind, in one transaction: the tasks it
    /// created go, the deliverables it created go when no task uses them and nobody delivered them, the proposal
    /// is marked undone and the plan gets a version. A task changed after `versions` refuses the whole undo, so
    /// work done in between is never lost. Once only: an undone proposal is not applied again.
    @discardableResult
    public func undoPlan(
        _ id: AgentProposal.ID, applied: AppliedChange, expecting versions: [TaskItem.ID: Int], context: ChangeContext
    ) throws -> AgentProposal {
        try write("proposal.plan.undo") { db in
            guard var proposal = try AgentProposal.fetchOne(db, id: id) else { throw AssistantError.proposalNotFound }
            guard proposal.status == .applied, case .plan(let plan) = proposal.payload else {
                throw AssistantError.notUndoable
            }
            for taskID in applied.createdTasks {
                guard let task = try TaskItem.fetchOne(db, id: taskID) else { continue }
                guard task.version == versions[taskID] else { throw WorkError.versionConflict }
                try task.delete(db)
                try Self.log(db, context, task.workspaceId, "task", taskID.description, "task.delete")
            }
            for deliverableID in applied.deliverables {
                guard let deliverable = try Deliverable.fetchOne(db, id: deliverableID), deliverable.state == .planned,
                    try TaskItem.filter(Column("deliverableId") == deliverableID).fetchCount(db) == 0
                else { continue }
                try deliverable.delete(db)
                try Self.log(
                    db, context, proposal.workspaceId, "project", deliverable.projectId.description,
                    "deliverable.delete")
            }
            proposal.status = .undone
            proposal.decidedAt = context.now
            try proposal.update(db)
            try Self.log(
                db, context, proposal.workspaceId, "proposal", id.description, "proposal.undone",
                policyVersion: proposal.policyVersion)
            _ = try Self.recordPlan(
                db, reason: L("Plano desfeito: {1}", plan.goal), isBaseline: false, in: proposal.workspaceId,
                context: context)
            return proposal
        }
    }

    /// Output the executor refused. Nothing was stored as a proposal; the refusal itself is auditable.
    public func logRefusedOutput(_ reason: String, tool: String, in workspaceID: Workspace.ID, context: ChangeContext)
        throws
    {
        try write("proposal.refused") { db in
            try ActionLogEntry(
                workspaceId: workspaceID, occurredAt: context.now, actor: context.actor, source: context.source,
                entityType: "assistant", entityId: tool, action: "proposal.refused", reason: reason
            ).insert(db)
        }
    }

    /// What agents did and what was done with it, newest first.
    public func automationLog(for workspaceID: Workspace.ID, limit: Int = 200) throws -> [ActionLogEntry] {
        try read { db in
            try ActionLogEntry
                .filter(Column("workspaceId") == workspaceID)
                .filter(
                    Column("actor") == ActionLogEntry.Actor.agent.rawValue || Column("entityType") == "proposal"
                        || Column("entityType") == "assistant" || Column("action").like("assistant.%")
                )
                .order(Column("occurredAt").desc, Column.rowID.desc).limit(limit).fetchAll(db)
        }
    }

    private func logAssistant(
        _ context: ChangeContext, _ workspaceID: Workspace.ID, _ entityType: String, _ entityID: String,
        _ action: String
    ) throws {
        try write("assistant.log") { db in try Self.log(db, context, workspaceID, entityType, entityID, action) }
    }

    // MARK: Memory

    public func memory(for workspaceID: Workspace.ID) throws -> [MemoryItem] {
        try read { db in
            try MemoryItem.filter(Column("workspaceId") == workspaceID).order(Column("createdAt")).fetchAll(db)
        }
    }

    @discardableResult
    public func save(_ item: MemoryItem, context: ChangeContext) throws -> MemoryItem {
        var item = item
        item.text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.text.isEmpty else { throw AssistantError.emptyText }
        let saved = item
        return try write("memory.save") { db in
            var item = saved
            if let old = try MemoryItem.fetchOne(db, id: item.id) {
                guard old.text != item.text || old.kind != item.kind || old.validUntil != item.validUntil else {
                    return old
                }
                item.version = old.version + 1
                item.updatedAt = context.now
            }
            try item.save(db)
            // The text is the person's own; the log only says that it changed.
            try Self.log(db, context, item.workspaceId, "memory", item.id.description, "memory.save")
            return item
        }
    }

    public func deleteMemory(_ id: MemoryItem.ID, context: ChangeContext) throws {
        try write("memory.delete") { db in
            guard let item = try MemoryItem.fetchOne(db, id: id) else { throw AssistantError.memoryNotFound }
            try item.delete(db)
            try Self.log(db, context, item.workspaceId, "memory", id.description, "memory.delete")
        }
    }

    // MARK: Companion

    public func nudgeRecords(for workspaceID: Workspace.ID) throws -> [NudgeRecord] {
        try read { db in try NudgeRecord.filter(Column("workspaceId") == workspaceID).fetchAll(db) }
    }

    /// One row per subject. A new fact about the same subject starts over as "shown today".
    public func record(
        _ nudge: Nudge, as state: NudgeRecord.State, until: Date? = nil, in workspaceID: Workspace.ID, today: Day,
        now: Date
    )
        throws
    {
        try write("nudge.record") { db in
            let existing = try NudgeRecord.filter(
                Column("workspaceId") == workspaceID && Column("topic") == nudge.topic
            ).fetchOne(db)
            var record =
                existing
                ?? NudgeRecord(
                    workspaceId: workspaceID, topic: nudge.topic, fact: nudge.fact, day: today, updatedAt: now)
            if record.fact != nudge.fact || (state == .shown && record.state != .shown) { record.day = today }
            record.fact = nudge.fact
            record.state = state
            record.isUrgent = nudge.isUrgent
            record.until = until
            record.updatedAt = now
            try record.save(db)
        }
    }
}
