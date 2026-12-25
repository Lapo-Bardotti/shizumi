import Foundation
import Security

// The whole wire format of the portal lives in this file: what the Mac sends to `/api/v1`, and what it
// expects back. It mirrors `docs/portal/api.md` and `portal/src/lib/schemas.ts`, which are the contract: when
// they change, this is the file to change; nothing else knows field names.
//
// Every type here is a DTO with an explicit list of fields, and the portal refuses any field it does not
// name. No internal record is ever serialized, so a field added to a task or an activity cannot reach the
// outside without being added here on purpose. Optional values are omitted, never sent as null.

public enum PortalWire {
    public static let operationsPath = "/api/v1/operations"
    public static let statePath = "/api/v1/state"
    public static let attachmentsPath = "/api/v1/attachments"
    public static let eventsPath = "/api/v1/events"
    public static let previewPath = "/api/v1/preview"
    public static let healthPath = "/api/health"
    /// Where an invitation token is opened on the portal.
    public static let invitationPath = "/convite/"

    /// Stable bytes: sorted keys, ISO 8601 instants in UTC. The same value always encodes the same way,
    /// which is what lets a retry resend exactly what was queued.
    public static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    public static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            // The portal writes fractional seconds; the Mac writes whole ones. Both are ISO 8601.
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "date"))
        }
        return try decoder.decode(type, from: data)
    }

    /// Trimmed and cut to the portal's limit; nil when nothing is left, so an optional field is omitted
    /// instead of being refused as empty.
    public static func line(_ text: String?, max: Int) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count <= max
            ? trimmed : String(trimmed.prefix(max)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 32 random bytes as base64url, 43 characters: an invitation token (`[A-Za-z0-9_-]{43,128}`).
    public static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "the system random generator failed")
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Payloads, one per kind

public struct ClientPayload: Codable, Equatable, Sendable {
    public var slug: String
    public var name: String
    /// IANA zone used for "today" and "this week" in this client's portal.
    public var timezone: String
    public var logo: LogoPayload?

    public init(slug: String, name: String, timezone: String, logo: LogoPayload? = nil) {
        self.slug = slug
        self.name = name
        self.timezone = timezone
        self.logo = logo
    }
}

/// The client's logo inline, base64, at most `ClientLogo.maxBytes` before encoding.
public struct LogoPayload: Codable, Equatable, Sendable {
    /// `image/png` or `image/jpeg`, from the first bytes.
    public var contentType: String
    public var data: String

    public init(contentType: String, data: String) {
        self.contentType = contentType
        self.data = data
    }
}

public struct ProgressPayload: Codable, Equatable, Sendable {
    public var done: Int
    public var total: Int
    /// Says how it was counted, so the number can be explained.
    public var method: String

    public init(done: Int, total: Int, method: String) {
        self.done = done
        self.total = total
        self.method = method
    }
}

public struct ProjectPayload: Codable, Equatable, Sendable {
    public var name: String
    public var description: String?
    /// `todo`, `doing`, `review`, `done` or `waiting`.
    public var status: String
    public var nextSteps: [String]?
    public var progress: ProgressPayload?
    /// Archived and kept on the portal by choice. Only `true` is sent.
    public var archived: Bool?

    public init(
        name: String, description: String? = nil, status: String, nextSteps: [String]? = nil,
        progress: ProgressPayload? = nil, archived: Bool? = nil
    ) {
        self.name = name
        self.description = description
        self.status = status
        self.nextSteps = nextSteps
        self.progress = progress
        self.archived = archived
    }
}

/// A task as the outside sees it. It has no description field: a task description never leaves.
public struct TaskPayload: Codable, Equatable, Sendable {
    public var projectId: String
    public var title: String
    public var status: String
    /// A forecast, never a promise. Present only when the policy lets dates out.
    public var estimatedDate: String?

    public init(projectId: String, title: String, status: String, estimatedDate: String? = nil) {
        self.projectId = projectId
        self.title = title
        self.status = status
        self.estimatedDate = estimatedDate
    }
}

public struct ActivityPayload: Codable, Equatable, Sendable {
    public var projectId: String
    /// Other published projects of the same client this activity also served. It still counts once.
    public var additionalProjectIds: [String]?
    public var taskId: String?
    public var title: String
    public var type: String
    public var description: String?
    public var state: String
    public var outcome: String?
    /// The civil day it happened, where it happened.
    public var occurredOn: String
    public var durationMinutes: Int?
    /// True when this revision corrects something already published.
    public var corrected: Bool?

    public init(
        projectId: String, additionalProjectIds: [String]? = nil, taskId: String? = nil, title: String, type: String,
        description: String? = nil, state: String, outcome: String? = nil, occurredOn: String,
        durationMinutes: Int? = nil, corrected: Bool? = nil
    ) {
        self.projectId = projectId
        self.additionalProjectIds = additionalProjectIds
        self.taskId = taskId
        self.title = title
        self.type = type
        self.description = description
        self.state = state
        self.outcome = outcome
        self.occurredOn = occurredOn
        self.durationMinutes = durationMinutes
        self.corrected = corrected
    }
}

/// One mark on the external schedule. `end` exists only for an interval: a date without a duration is
/// never drawn as a bar.
public struct ScheduleItemPayload: Codable, Equatable, Sendable {
    public var projectId: String
    /// `milestone`, `delivery`, `interval` or `meeting`.
    public var kind: String
    public var title: String
    public var start: String
    public var end: String?
    /// `fixed` (a commitment) or `estimate` (a forecast).
    public var dateKind: String
    public var done: Bool
    /// The lowest level of detail at which it appears: `milestones`, `selected` or `all`.
    public var detail: String
    /// The owner's explanation of a change of forecast. Present only when the policy lets notes out.
    public var note: String?

    public init(
        projectId: String, kind: String, title: String, start: String, end: String? = nil, dateKind: String,
        done: Bool, detail: String, note: String? = nil
    ) {
        self.projectId = projectId
        self.kind = kind
        self.title = title
        self.start = start
        self.end = end
        self.dateKind = dateKind
        self.done = done
        self.detail = detail
        self.note = note
    }
}

public struct DependencyPayload: Codable, Equatable, Sendable {
    public var projectId: String
    public var fromId: String
    public var toId: String

    public init(projectId: String, fromId: String, toId: String) {
        self.projectId = projectId
        self.fromId = fromId
        self.toId = toId
    }
}

public struct ReportPeriod: Codable, Equatable, Sendable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct ReportSection: Codable, Equatable, Sendable {
    public var heading: String
    public var items: [String]

    public init(heading: String, items: [String]) {
        self.heading = heading
        self.items = items
    }
}

public struct ReportSource: Codable, Equatable, Sendable {
    public var kind: String
    public var id: String

    public init(kind: String, id: String) {
        self.kind = kind
        self.id = id
    }
}

public struct ReportPayload: Codable, Equatable, Sendable {
    public var projectIds: [String]
    public var title: String
    public var cadence: String
    public var period: ReportPeriod
    public var version: Int
    public var cutoffAt: Date
    public var sections: [ReportSection]
    /// The published items it was written from. If one is withdrawn, the portal withdraws the report.
    public var sources: [ReportSource]?
    /// Copies uploaded for this report, by public id and hash. Absent when there are none.
    public var attachments: [ReportAttachmentRef]?

    public init(
        projectIds: [String], title: String, cadence: String, period: ReportPeriod, version: Int, cutoffAt: Date,
        sections: [ReportSection], sources: [ReportSource]? = nil, attachments: [ReportAttachmentRef]? = nil
    ) {
        self.projectIds = projectIds
        self.title = title
        self.cadence = cadence
        self.period = period
        self.version = version
        self.cutoffAt = cutoffAt
        self.sections = sections
        self.sources = sources
        self.attachments = attachments
    }
}

public struct ReportAttachmentRef: Codable, Equatable, Sendable {
    public var id: String
    public var sha256: String

    public init(id: String, sha256: String) {
        self.id = id
        self.sha256 = sha256
    }
}

/// What travels with the bytes of one attachment upload (`PUT /api/v1/attachments/{id}`, docs/portal/api.md).
public struct WireAttachment: Equatable, Sendable {
    public var id: String
    public var clientId: String
    public var reportId: String
    public var fileName: String
    public var contentType: String
    public var sha256: String

    public init(id: String, clientId: String, reportId: String, fileName: String, contentType: String, sha256: String) {
        self.id = id
        self.clientId = clientId
        self.reportId = reportId
        self.fileName = fileName
        self.contentType = contentType
        self.sha256 = sha256
    }
}

public struct ScopeSections: Codable, Equatable, Sendable {
    public var activities: Bool
    public var schedule: Bool
    public var reports: Bool

    public init(activities: Bool, schedule: Bool, reports: Bool) {
        self.activities = activities
        self.schedule = schedule
        self.reports = reports
    }
}

public struct ScopeShow: Codable, Equatable, Sendable {
    public var durations: Bool
    public var estimatedDates: Bool
    public var dependencies: Bool
    public var meetings: Bool
    public var progress: Bool
    public var forecastNotes: Bool

    public init(
        durations: Bool, estimatedDates: Bool, dependencies: Bool, meetings: Bool, progress: Bool,
        forecastNotes: Bool = false
    ) {
        self.durations = durations
        self.estimatedDates = estimatedDates
        self.dependencies = dependencies
        self.meetings = meetings
        self.progress = progress
        self.forecastNotes = forecastNotes
    }
}

/// What one person may see of one project.
public struct ProjectScope: Codable, Equatable, Sendable {
    public var project: String
    public var sections: ScopeSections
    public var scheduleDetail: String
    public var show: ScopeShow

    public init(project: String, sections: ScopeSections, scheduleDetail: String, show: ScopeShow) {
        self.project = project
        self.sections = sections
        self.scheduleDetail = scheduleDetail
        self.show = show
    }
}

/// What one person may open. The portal applies it on every page, on top of what was published.
/// `sections`, `scheduleDetail` and `show` join every project and only pick the pages to list; each item is
/// filtered by the entry of its own projects in `byProject`.
public struct MemberScope: Codable, Equatable, Sendable {
    public var projects: [String]
    public var sections: ScopeSections
    public var scheduleDetail: String
    public var show: ScopeShow
    public var byProject: [ProjectScope]

    public init(
        projects: [String], sections: ScopeSections, scheduleDetail: String, show: ScopeShow,
        byProject: [ProjectScope] = []
    ) {
        self.projects = projects
        self.sections = sections
        self.scheduleDetail = scheduleDetail
        self.show = show
        self.byProject = byProject
    }
}

public struct MembershipPayload: Codable, Equatable, Sendable {
    public var email: String
    public var name: String
    /// `enabled`, `suspended` or `revoked`. Revoked is final on the server.
    public var access: String
    public var scope: MemberScope
    public var expiresAt: Date?

    public init(email: String, name: String, access: String, scope: MemberScope, expiresAt: Date? = nil) {
        self.email = email
        self.name = name
        self.access = access
        self.scope = scope
        self.expiresAt = expiresAt
    }
}

/// The token is minted here and travels once; the portal keeps only its hash.
public struct InvitationPayload: Codable, Equatable, Sendable {
    public var membershipId: String
    public var token: String
    public var sendEmail: Bool

    public init(membershipId: String, token: String, sendEmail: Bool) {
        self.membershipId = membershipId
        self.token = token
        self.sendEmail = sendEmail
    }
}

// MARK: - Operations

public enum WireKind: String, Codable, Sendable, CaseIterable {
    case client, project, task, activity, scheduleItem, dependency, report, membership, invitation
}

public enum WireType: String, Codable, Sendable {
    case upsert, withdraw, invite
}

/// How the outbox classifies an operation. `revoke` travels as an `upsert` of a membership with access
/// `revoked`; like `withdraw` it is a removal, sent before content and never canceled by it.
public enum OperationType: String, Codable, Sendable, CaseIterable {
    case upsert, withdraw, invite, revoke

    public var isTombstone: Bool { self == .withdraw || self == .revoke }

    public var wire: WireType {
        switch self {
        case .upsert, .revoke: .upsert
        case .withdraw: .withdraw
        case .invite: .invite
        }
    }
}

public enum WirePayload: Equatable, Sendable {
    case client(ClientPayload)
    case project(ProjectPayload)
    case task(TaskPayload)
    case activity(ActivityPayload)
    case scheduleItem(ScheduleItemPayload)
    case dependency(DependencyPayload)
    case report(ReportPayload)
    case membership(MembershipPayload)
    case invitation(InvitationPayload)

    public var kind: WireKind {
        switch self {
        case .client: .client
        case .project: .project
        case .task: .task
        case .activity: .activity
        case .scheduleItem: .scheduleItem
        case .dependency: .dependency
        case .report: .report
        case .membership: .membership
        case .invitation: .invitation
        }
    }
}

/// One request to `/api/v1/operations`.
public struct WireOperation: Codable, Equatable, Sendable {
    /// The idempotency key. Repeating it returns the same acknowledgement and changes nothing.
    public var operationId: String
    public var type: WireType
    public var kind: WireKind
    public var id: String
    public var clientId: String
    /// Grows by one per entity. The server refuses a revision lower than or equal to the one it holds.
    public var revision: Int
    /// The client's publication policy version when this was built. The server refuses an older one.
    public var policyVersion: Int
    /// Needed to publish again something that was withdrawn.
    public var republish: Bool?
    /// Absent for `withdraw`, present otherwise.
    public var payload: WirePayload?

    public init(
        operationId: String = "", type: WireType, id: String, clientId: String, revision: Int, policyVersion: Int,
        republish: Bool? = nil, payload: WirePayload
    ) {
        self.operationId = operationId
        self.type = type
        self.kind = payload.kind
        self.id = id
        self.clientId = clientId
        self.revision = revision
        self.policyVersion = policyVersion
        self.republish = republish
        self.payload = payload
    }

    /// A withdrawal: no payload, only the fact.
    public init(
        operationId: String = "", withdrawing kind: WireKind, id: String, clientId: String, revision: Int,
        policyVersion: Int
    ) {
        self.operationId = operationId
        self.type = .withdraw
        self.kind = kind
        self.id = id
        self.clientId = clientId
        self.revision = revision
        self.policyVersion = policyVersion
        self.republish = nil
        self.payload = nil
    }

    enum CodingKeys: String, CodingKey {
        case operationId, type, kind, id, clientId, revision, policyVersion, republish, payload
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        operationId = try container.decode(String.self, forKey: .operationId)
        type = try container.decode(WireType.self, forKey: .type)
        kind = try container.decode(WireKind.self, forKey: .kind)
        id = try container.decode(String.self, forKey: .id)
        clientId = try container.decode(String.self, forKey: .clientId)
        revision = try container.decode(Int.self, forKey: .revision)
        policyVersion = try container.decode(Int.self, forKey: .policyVersion)
        republish = try container.decodeIfPresent(Bool.self, forKey: .republish)
        guard container.contains(.payload) else {
            payload = nil
            return
        }
        payload =
            switch kind {
            case .client: .client(try container.decode(ClientPayload.self, forKey: .payload))
            case .project: .project(try container.decode(ProjectPayload.self, forKey: .payload))
            case .task: .task(try container.decode(TaskPayload.self, forKey: .payload))
            case .activity: .activity(try container.decode(ActivityPayload.self, forKey: .payload))
            case .scheduleItem: .scheduleItem(try container.decode(ScheduleItemPayload.self, forKey: .payload))
            case .dependency: .dependency(try container.decode(DependencyPayload.self, forKey: .payload))
            case .report: .report(try container.decode(ReportPayload.self, forKey: .payload))
            case .membership: .membership(try container.decode(MembershipPayload.self, forKey: .payload))
            case .invitation: .invitation(try container.decode(InvitationPayload.self, forKey: .payload))
            }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(operationId, forKey: .operationId)
        try container.encode(type, forKey: .type)
        try container.encode(kind, forKey: .kind)
        try container.encode(id, forKey: .id)
        try container.encode(clientId, forKey: .clientId)
        try container.encode(revision, forKey: .revision)
        try container.encode(policyVersion, forKey: .policyVersion)
        try container.encodeIfPresent(republish, forKey: .republish)
        switch payload {
        case .client(let value): try container.encode(value, forKey: .payload)
        case .project(let value): try container.encode(value, forKey: .payload)
        case .task(let value): try container.encode(value, forKey: .payload)
        case .activity(let value): try container.encode(value, forKey: .payload)
        case .scheduleItem(let value): try container.encode(value, forKey: .payload)
        case .dependency(let value): try container.encode(value, forKey: .payload)
        case .report(let value): try container.encode(value, forKey: .payload)
        case .membership(let value): try container.encode(value, forKey: .payload)
        case .invitation(let value): try container.encode(value, forKey: .payload)
        case nil: break
        }
    }
}

/// The server's confirmation, the same body on the first answer and on a replay.
public struct WireAck: Codable, Equatable, Sendable {
    public var operationId: String
    /// `applied`.
    public var status: String
    public var type: WireType
    public var kind: WireKind
    public var id: String
    public var revision: Int
    public var policyVersion: Int
    /// `published` or `withdrawn` for content and clients; the membership state for memberships;
    /// `invited` for invitations.
    public var state: String
    public var appliedAt: Date
    /// Only for invitations.
    public var expiresAt: Date?

    public init(
        operationId: String, status: String = "applied", type: WireType, kind: WireKind, id: String, revision: Int,
        policyVersion: Int, state: String, appliedAt: Date, expiresAt: Date? = nil
    ) {
        self.operationId = operationId
        self.status = status
        self.type = type
        self.kind = kind
        self.id = id
        self.revision = revision
        self.policyVersion = policyVersion
        self.state = state
        self.appliedAt = appliedAt
        self.expiresAt = expiresAt
    }

    /// The acknowledgement a portal gives for `operation`, for scripted transports in tests.
    public static func of(_ operation: WireOperation, at now: Date, state: String? = nil) -> WireAck {
        let fallback =
            switch (operation.type, operation.kind) {
            case (.withdraw, _): "withdrawn"
            case (.invite, _): "invited"
            case (_, .membership):
                if case .membership(let member) = operation.payload, member.access != "enabled" {
                    member.access
                } else {
                    "invited"
                }
            default: "published"
            }
        return WireAck(
            operationId: operation.operationId, type: operation.type, kind: operation.kind, id: operation.id,
            revision: operation.revision, policyVersion: operation.policyVersion, state: state ?? fallback,
            appliedAt: now)
    }
}

/// What the server holds, with no content (`GET /api/v1/state`).
public struct WireState: Codable, Equatable, Sendable {
    public struct Client: Codable, Equatable, Sendable {
        public var id: String
        public var slug: String
        public var revision: Int
        public var policyVersion: Int
        public var withdrawn: Bool

        public init(id: String, slug: String, revision: Int, policyVersion: Int, withdrawn: Bool) {
            self.id = id
            self.slug = slug
            self.revision = revision
            self.policyVersion = policyVersion
            self.withdrawn = withdrawn
        }
    }

    public struct Entity: Codable, Equatable, Sendable {
        public var kind: String
        public var id: String
        public var clientId: String
        public var revision: Int
        public var withdrawn: Bool

        public init(kind: String, id: String, clientId: String, revision: Int, withdrawn: Bool) {
            self.kind = kind
            self.id = id
            self.clientId = clientId
            self.revision = revision
            self.withdrawn = withdrawn
        }
    }

    public struct Membership: Codable, Equatable, Sendable {
        public struct Invitation: Codable, Equatable, Sendable {
            public var id: String
            public var expiresAt: Date

            public init(id: String, expiresAt: Date) {
                self.id = id
                self.expiresAt = expiresAt
            }
        }

        public var id: String
        public var clientId: String
        /// `invited`, `active`, `suspended` or `revoked`, as the server holds it.
        public var state: String
        public var revision: Int
        /// When the person proved the address and accepted. Nil until then.
        public var acceptedAt: Date?
        /// The last page the person opened, as the server logged it. A technical fact, not proof of reading.
        public var lastAccessAt: Date?
        public var expiresAt: Date?
        public var pendingInvitation: Invitation?

        public init(
            id: String, clientId: String, state: String, revision: Int, acceptedAt: Date? = nil,
            lastAccessAt: Date? = nil, expiresAt: Date? = nil, pendingInvitation: Invitation? = nil
        ) {
            self.id = id
            self.clientId = clientId
            self.state = state
            self.revision = revision
            self.acceptedAt = acceptedAt
            self.lastAccessAt = lastAccessAt
            self.expiresAt = expiresAt
            self.pendingInvitation = pendingInvitation
        }
    }

    public var clients: [Client]
    public var entities: [Entity]
    public var memberships: [Membership]

    public init(clients: [Client], entities: [Entity], memberships: [Membership]) {
        self.clients = clients
        self.entities = entities
        self.memberships = memberships
    }
}

/// One line of the portal's logs (`GET /api/v1/events`). Access lines say what a visitor did; administration
/// lines what this Mac's operations did. Neither carries content.
public struct WireEvent: Codable, Equatable, Sendable {
    public enum Log: String, Codable, Sendable {
        case access, admin
    }

    public var id: Int
    public var at: Date
    /// `sign_in`, `accept_invitation`, `view`, `denied` for access; `upsert:project`, `console:revoke`... for admin.
    public var action: String
    /// `projeto:<id>`, `relatorio:<id>`, `inicio`... for access; the entity id for admin.
    public var resource: String?
    /// `ok` or `denied` for access; `applied:<state>` or `refused:<code>` for admin.
    public var result: String
    public var membershipId: String?
    public var clientId: String?

    public init(
        id: Int, at: Date, action: String, resource: String? = nil, result: String, membershipId: String? = nil,
        clientId: String? = nil
    ) {
        self.id = id
        self.at = at
        self.action = action
        self.resource = resource
        self.result = result
        self.membershipId = membershipId
        self.clientId = clientId
    }
}

public struct WireEvents: Codable, Equatable, Sendable {
    public var log: WireEvent.Log
    public var events: [WireEvent]

    public init(log: WireEvent.Log, events: [WireEvent]) {
        self.log = log
        self.events = events
    }
}

/// "Ver como esta pessoa" (`GET /api/v1/preview`): what the portal itself would show one member now, built by
/// the same access module as its pages. Read only for display; only the fields shown are decoded.
public struct WirePreview: Codable, Equatable, Sendable {
    public struct Named: Codable, Equatable, Sendable {
        public var name: String
    }

    public struct Project: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var status: String
    }

    public struct Activity: Codable, Equatable, Sendable {
        public var id: String
        public var projectName: String
        public var title: String
        public var occurredOn: String
    }

    public struct Item: Codable, Equatable, Sendable {
        public var id: String
        public var projectName: String
        public var title: String
        public var start: String
        public var end: String?
        public var dateKind: String
        public var note: String?
    }

    public struct Schedule: Codable, Equatable, Sendable {
        public var items: [Item]
    }

    public struct Report: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
    }

    public struct Overview: Codable, Equatable, Sendable {
        public var lastPublishedAt: Date?
    }

    public var client: Named
    public var member: Named
    public var overview: Overview
    public var projects: [Project]
    public var activities: [Activity]
    public var schedule: Schedule
    public var reports: [Report]
}

public enum PortalTransportError: Error, Equatable, Sendable {
    /// No answer, or an answer that says nothing about the operation (network, 429, 5xx). Worth trying again.
    case unreachable(String)
    /// The owner token was refused (401). Nothing else is sent until it is fixed.
    case unauthorized
    /// The server already holds a newer revision of the entity, or a newer policy (409). Obsolete.
    case stale(currentRevision: Int)
    /// The server will never accept this as it is (422 and the other 4xx). Trying again changes nothing.
    case rejected(String)
}

/// The way out. The app talks to the portal only through this, so tests script it and never open a socket.
public protocol PortalTransport: Sendable {
    /// Sends the stored bytes of one operation, exactly as queued.
    func send(_ body: Data) async throws(PortalTransportError) -> WireAck
    /// Uploads one attachment copy. The same id with the same content is accepted again unchanged.
    func upload(_ attachment: WireAttachment, data: Data) async throws(PortalTransportError)
    /// The portal's address, used to build invitation links. Nil for transports that have none.
    var baseURL: URL? { get }
}

extension PortalTransport {
    public var baseURL: URL? { nil }
}

/// What the Mac reads back from the portal: state, logs and the preview as one person. Owner-only routes.
public protocol PortalReader: Sendable {
    func state(clientId: String?) async throws(PortalTransportError) -> WireState
    func events(_ log: WireEvent.Log, clientId: String?, limit: Int) async throws(PortalTransportError) -> [WireEvent]
    func preview(membershipId: String) async throws(PortalTransportError) -> WirePreview
}
