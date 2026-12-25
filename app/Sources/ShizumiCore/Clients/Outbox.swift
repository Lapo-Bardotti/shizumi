import Foundation

/// One operation waiting to reach the portal, or the record that it did.
/// Its bytes are frozen when it is queued: a retry sends exactly the same thing with the same id.
public struct OutboxOperation: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<OutboxOperation>

    public enum State: String, Codable, Sendable {
        case pending
        /// Sent, with no answer yet. After a crash it is sent again; the id makes that harmless.
        case sending
        case acked
        /// Replaced by something newer of the same entity before it was confirmed. Never sent again.
        case superseded
        /// Refused for good by the server. Kept so the owner sees why.
        case failed
    }

    /// Also the operation id on the wire.
    public var id: ID
    /// Order of queuing, given by the store. Operations queued together keep the order they were written in.
    public var sequence: Int
    public var workspaceId: Workspace.ID
    public var clientId: ClientOrganization.ID
    public var type: OperationType
    public var entity: String
    public var revision: Int
    public var policyVersion: Int
    public var body: Data
    public var state: State
    public var attempts: Int
    public var nextAttemptAt: Date
    public var lastError: String?
    public var createdAt: Date
    public var ackedAt: Date?

    public init(
        id: ID = ID(), sequence: Int = 0, workspaceId: Workspace.ID, clientId: ClientOrganization.ID,
        type: OperationType,
        entity: String, revision: Int, policyVersion: Int = 0, body: Data, state: State = .pending,
        attempts: Int = 0, nextAttemptAt: Date, lastError: String? = nil, createdAt: Date, ackedAt: Date? = nil
    ) {
        self.id = id
        self.sequence = sequence
        self.workspaceId = workspaceId
        self.clientId = clientId
        self.type = type
        self.entity = entity
        self.revision = revision
        self.policyVersion = policyVersion
        self.body = body
        self.state = state
        self.attempts = attempts
        self.nextAttemptAt = nextAttemptAt
        self.lastError = lastError
        self.createdAt = createdAt
        self.ackedAt = ackedAt
    }

    /// Still owed to the server.
    public var isOpen: Bool { state == .pending || state == .sending }
}

public enum OutboxRules {
    /// Seconds to wait after a failed attempt: 5, 10, 20 and so on, up to an hour.
    public static func delay(afterAttempts attempts: Int) -> TimeInterval {
        min(5 * pow(2, Double(max(attempts, 1) - 1)), 3600)
    }

    /// What to send now, in order: removals and revocations first, then the oldest.
    /// The queue stops at the first operation still waiting after a failure: what comes after it may
    /// depend on it, so nothing overtakes it, including a later revision of the same entity.
    public static func due(_ operations: [OutboxOperation], at now: Date) -> [OutboxOperation] {
        Array(
            operations
                .filter(\.isOpen)
                .sorted {
                    ($0.type.isTombstone ? 0 : 1, $0.sequence, $0.id.description)
                        < ($1.type.isTombstone ? 0 : 1, $1.sequence, $1.id.description)
                }
                .prefix { $0.nextAttemptAt <= now })
    }

    /// Open operations a new one makes pointless. A newer revision replaces an older one of the same
    /// entity; a revocation also cancels the invitation on its way to that person. Removals are never
    /// canceled by content.
    public static func superseded(by new: OutboxOperation, among open: [OutboxOperation]) -> [OutboxOperation.ID] {
        open.filter { old in
            guard old.isOpen, old.id != new.id, !old.type.isTombstone else { return false }
            if old.entity == new.entity { return old.revision < new.revision }
            guard new.type == .revoke else { return false }
            return old.entity == "invitation:" + new.entity.dropFirst("membership:".count)
        }.map(\.id)
    }
}

/// What the owner is told about one thing that can be shared.
public enum PublicationStatus: Equatable, Sendable {
    case `private`
    case draft
    case approved
    /// Queued, the server has not confirmed it.
    case pendingSend
    case published(at: Date)
    case error(String)
    /// Taken back here, the server has not confirmed it yet. Until then it may still be visible there.
    case withdrawalPending
    case withdrawn

    /// - Parameter latest: the newest operation of the entity that was not superseded.
    public static func of(_ latest: OutboxOperation?) -> PublicationStatus? {
        guard let latest else { return nil }
        switch (latest.state, latest.type.isTombstone) {
        case (.failed, _): return .error(latest.lastError ?? "")
        case (.acked, true): return .withdrawn
        case (.acked, false): return .published(at: latest.ackedAt ?? latest.createdAt)
        case (_, true): return .withdrawalPending
        default: return latest.lastError.map(PublicationStatus.error) ?? .pendingSend
        }
    }
}

/// Where the portal is. The owner token is not here: it lives in the Keychain.
public struct PortalSettings: Equatable, Codable, Sendable {
    /// Base address of the portal, such as `https://portal.example.com`. Empty means not configured.
    public var baseURL: String

    public init(baseURL: String = "") {
        self.baseURL = baseURL
    }

    /// The address when it can carry the owner token: https, or plain http to this Mac only, for development.
    public var url: URL? {
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespaces)), let host = url.host,
            url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host))
        else { return nil }
        return url
    }
}

/// Everything the Clients area shows, read in one transaction.
public struct ClientsSnapshot: Equatable, Sendable {
    public var clients: [ClientOrganization] = []
    public var contacts: [ClientContact] = []
    public var links: [ClientProjectLink] = []
    public var projects: [Project] = []
    public var activities: [WorkActivity] = []
    public var policies: [PublicationPolicy] = []
    public var memberships: [PortalMembership] = []
    public var reports: [ClientReport] = []
    /// Copies attached to the reports above, oldest first.
    public var reportAttachments: [ReportAttachment] = []
    public var schedules: [ReportSchedule] = []
    /// Every operation still owed, plus the latest of each entity.
    public var outbox: [OutboxOperation] = []
    public var settings = PortalSettings()

    public init() {}

    public func client(of project: Project.ID) -> ClientOrganization.ID? {
        links.first { $0.projectId == project }?.clientId
    }

    /// Newest operation of an entity that still stands.
    public func latest(_ entity: String) -> OutboxOperation? {
        outbox.filter { $0.entity == entity && $0.state != .superseded }
            .max { ($0.revision, $0.sequence) < ($1.revision, $1.sequence) }
    }

    public var openOperations: [OutboxOperation] { outbox.filter(\.isOpen) }
}

/// Names of the entities the outbox counts revisions for: the portal's kind and id. Invitations are
/// counted per person, since a new one replaces the one before.
public enum EntityKey {
    public static func of(_ kind: WireKind, _ id: String) -> String { "\(kind.rawValue):\(id)" }
    public static func client(_ client: ClientOrganization) -> String { of(.client, client.publicId) }
    public static func membership(_ membership: PortalMembership) -> String { of(.membership, membership.publicId) }
    public static func invitation(_ membership: PortalMembership) -> String { of(.invitation, membership.publicId) }
    public static func project(_ link: ClientProjectLink) -> String { of(.project, link.publicId) }
    public static func activity(_ activity: WorkActivity) -> String { of(.activity, activity.publicId) }
    public static func report(_ report: ClientReport) -> String { of(.report, report.publicId) }
}
