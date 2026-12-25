import Foundation

/// One audited change: every action carries ID, author, source, justification, date and policy.
public struct ActionLogEntry: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ActionLogEntry>

    public enum Actor: String, Codable, Sendable {
        case user, agent, automation, system
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var occurredAt: Date
    public var actor: Actor
    /// Where it came from: "sidebar", "github", "assistant" and so on.
    public var source: String
    public var entityType: String
    public var entityId: String
    public var action: String
    /// JSON of the changed fields. Never secrets or financial values.
    public var diff: String?
    public var reason: String?
    public var policyVersion: Int?
    /// Replays with the same key are ignored, so retries never duplicate an entry.
    public var idempotencyKey: String?

    public init(
        id: ID = ID(),
        workspaceId: Workspace.ID,
        occurredAt: Date,
        actor: Actor,
        source: String,
        entityType: String,
        entityId: String,
        action: String,
        diff: String? = nil,
        reason: String? = nil,
        policyVersion: Int? = nil,
        idempotencyKey: String? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.occurredAt = occurredAt
        self.actor = actor
        self.source = source
        self.entityType = entityType
        self.entityId = entityId
        self.action = action
        self.diff = diff
        self.reason = reason
        self.policyVersion = policyVersion
        self.idempotencyKey = idempotencyKey
    }
}
