import Foundation

public enum ClientError: Error, Equatable, Sendable {
    case emptyName
    case clientNotFound
    case contactNotFound
    case activityNotFound
    case membershipNotFound
    case reportNotFound
    /// A project has at most one client.
    case projectAlreadyLinked
    case projectNotLinked
    case invalidEmail
    case invalidTransition(from: EditorialState, to: EditorialState)
    /// The policy allows nothing, so there is nothing to send.
    case nothingToPublish
    /// A revoked access is never brought back; a new one is created and reviewed.
    case membershipRevoked
    /// Durations are whole minutes above zero, or absent.
    case invalidDuration
    /// Report attachments: unreadable file, type outside PDF, PNG and JPEG, over 10 MB, over 10.
    case attachmentUnreadable
    case attachmentUnsupported
    case attachmentTooLarge
    case tooManyAttachments
    /// A forecast note is at most `ForecastNote.maxLength` characters.
    case noteTooLong
    case logoUnreadable
    case logoTooLarge
    case wordingChangedFacts
}

/// Where a piece of content stands on its way out. Linking to a client is only classification:
/// everything starts private and leaves by explicit acts of the owner.
public enum EditorialState: String, Codable, Sendable, CaseIterable {
    case `private`, draft, approved, published, corrected, withdrawn

    /// The states the owner can move to by hand. Publishing and correcting happen through the publish action.
    public func canMove(to next: EditorialState) -> Bool {
        switch (self, next) {
        case (.private, .draft), (.draft, .private), (.draft, .approved), (.approved, .draft): true
        // Editing something already out sends it back to review; the published text stays as it was.
        case (.published, .draft), (.corrected, .draft): true
        case (.withdrawn, .draft): true
        default: false
        }
    }
}

/// An organization the owner works for. Not a person, and not an account on the portal.
public struct ClientOrganization: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ClientOrganization>

    public enum Status: String, Codable, Sendable, CaseIterable {
        case active, paused, ended
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var name: String
    /// Name shown on the portal when it differs from the internal one.
    public var displayBrand: String?
    /// Last segment of the portal address. The address is not a credential.
    public var slug: String
    public var status: Status
    /// Private notes about the relationship. Never published.
    public var notes: String
    /// Opaque identifier used outside. Internal ids never leave.
    public var publicId: String
    /// IANA zone of the client: "today" and "this week" on their portal follow it.
    public var timeZoneIdentifier: String
    /// Grows whenever a publication policy of this client changes. The portal refuses anything prepared under
    /// an older one, so a tightened policy wins over what was already queued.
    public var policyVersion: Int
    /// PNG or JPEG shown on the client's portal, already small: see `ClientLogo`.
    public var logo: Data?
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, name: String, displayBrand: String? = nil, slug: String = "",
        status: Status = .active, notes: String = "", publicId: String = UUID().uuidString.lowercased(),
        timeZoneIdentifier: String = TimeZone.current.identifier, policyVersion: Int = 1, logo: Data? = nil,
        version: Int = 1, createdAt: Date, updatedAt: Date? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.name = name
        self.displayBrand = displayBrand
        self.slug = slug
        self.status = status
        self.notes = notes
        self.publicId = publicId
        self.timeZoneIdentifier = timeZoneIdentifier
        self.policyVersion = policyVersion
        self.logo = logo
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// Lowercase letters, digits and hyphens, from the name when nothing was typed.
    public static func slug(from text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let pieces = folded.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return pieces.joined(separator: "-")
    }
}

/// A person at the client. A contact can exist without any access to the portal.
public struct ClientContact: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ClientContact>

    public var id: ID
    public var clientId: ClientOrganization.ID
    public var name: String
    public var email: String?
    public var role: String?
    public var createdAt: Date

    public init(
        id: ID = ID(), clientId: ClientOrganization.ID, name: String, email: String? = nil, role: String? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.clientId = clientId
        self.name = name
        self.email = email
        self.role = role
        self.createdAt = createdAt
    }
}

/// A project that belongs to a client. Linking publishes nothing.
public struct ClientProjectLink: Identifiable, Equatable, Codable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Linked and not shared: the default, and where a new link always starts.
        case `private`
        case published
        case withdrawn
    }

    public var clientId: ClientOrganization.ID
    public var projectId: Project.ID
    public var state: State
    /// The project as the outside knows it.
    public var publicId: String
    public var publishedAt: Date?
    public var createdAt: Date

    public var id: Project.ID { projectId }

    public init(
        clientId: ClientOrganization.ID, projectId: Project.ID, state: State = .private,
        publicId: String = UUID().uuidString.lowercased(), publishedAt: Date? = nil, createdAt: Date
    ) {
        self.clientId = clientId
        self.projectId = projectId
        self.state = state
        self.publicId = publicId
        self.publishedAt = publishedAt
        self.createdAt = createdAt
    }
}

/// Work that happened, told apart from the task and from its technical history.
/// A planned task, work done, a finished task and an accepted delivery are four different facts.
public struct WorkActivity: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<WorkActivity>

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case implementation, fix, maintenance, meeting, training, research, support, review, delivery, other
    }

    public enum State: String, Codable, Sendable, CaseIterable {
        case planned, done, canceled
    }

    public enum Outcome: String, Codable, Sendable, CaseIterable {
        case progress, completion, blocker, decision, meetingHeld
    }

    public enum Origin: String, Codable, Sendable {
        case manual, calendar, github, assistant
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    /// Set for an activity with no project; otherwise the client is the one of the project.
    public var clientId: ClientOrganization.ID?
    public var projectId: Project.ID?
    /// Other projects of the same client it also concerns. It still counts once.
    public var additionalProjectIds: [Project.ID]
    public var taskIds: [TaskItem.ID]
    public var title: String
    public var kind: Kind
    /// For the owner only. No projection reads it.
    public var privateSummary: String
    /// What the client reads. Written apart from the private summary.
    public var publicDescription: String
    public var state: State
    public var outcome: Outcome?
    public var occurredAt: Date
    public var timeZoneIdentifier: String
    /// Time the person entered or confirmed. Never inferred, and never proof of presence.
    public var durationMinutes: Int?
    public var origin: Origin
    /// Who did the work, when it was not the owner. Nil means the owner. Never published.
    public var author: String?
    /// Internal evidence: a link, a file path, a note. For the owner only; no projection reads it.
    public var evidence: String?
    /// The calendar commitment or outside event it was logged from.
    /// For the owner only; no projection reads it. Cleared when the block is deleted.
    public var timeBlockId: TimeBlock.ID?
    public var editorial: EditorialState
    public var publicId: String
    /// How many times it went out. Zero means the client never saw it.
    public var publishedRevision: Int
    /// The activity exactly as last published, kept so an edit under review never changes what is out.
    public var publishedCopy: Data?
    public var publishedAt: Date?
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, clientId: ClientOrganization.ID? = nil,
        projectId: Project.ID? = nil, additionalProjectIds: [Project.ID] = [], taskIds: [TaskItem.ID] = [],
        title: String, kind: Kind = .implementation, privateSummary: String = "", publicDescription: String = "",
        state: State = .done, outcome: Outcome? = nil, occurredAt: Date, timeZoneIdentifier: String,
        durationMinutes: Int? = nil, origin: Origin = .manual, editorial: EditorialState = .private,
        publicId: String = UUID().uuidString.lowercased(), publishedRevision: Int = 0, publishedCopy: Data? = nil,
        publishedAt: Date? = nil, version: Int = 1, createdAt: Date, updatedAt: Date? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.clientId = clientId
        self.projectId = projectId
        self.additionalProjectIds = additionalProjectIds
        self.taskIds = taskIds
        self.title = title
        self.kind = kind
        self.privateSummary = privateSummary
        self.publicDescription = publicDescription
        self.state = state
        self.outcome = outcome
        self.occurredAt = occurredAt
        self.timeZoneIdentifier = timeZoneIdentifier
        self.durationMinutes = durationMinutes
        self.origin = origin
        self.editorial = editorial
        self.publicId = publicId
        self.publishedRevision = publishedRevision
        self.publishedCopy = publishedCopy
        self.publishedAt = publishedAt
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// The day it happened, in the activity's own time zone.
    public var day: Day {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .gmt
        return Day(occurredAt, in: calendar)
    }

    /// What the outside may see of this activity right now: the current text while it is published,
    /// the last published copy while an edit waits for review, nothing otherwise.
    public var external: WorkActivity? {
        switch editorial {
        case .published, .corrected: return self
        case .withdrawn, .private: return nil
        case .draft, .approved:
            guard publishedRevision > 0, let publishedCopy else { return nil }
            return try? JSONDecoder().decode(WorkActivity.self, from: publishedCopy)
        }
    }

    /// What publishing does to an approved activity: first time it becomes published, later ones corrected,
    /// each with a new revision and a copy of what went out. Anything not approved is returned untouched.
    public func promoted(at now: Date) throws -> WorkActivity {
        guard editorial == .approved else { return self }
        var next = self
        next.publishedRevision += 1
        next.editorial = next.publishedRevision == 1 ? .published : .corrected
        next.publishedAt = publishedAt ?? now
        next.publishedCopy = nil
        next.publishedCopy = try next.frozen()
        return next
    }

    /// The bytes kept as `publishedCopy`: this activity, without a copy inside the copy.
    public func frozen() throws -> Data {
        var copy = self
        copy.publishedCopy = nil
        return try JSONEncoder().encode(copy)
    }

    /// The fields that matter to a reader. A change in any of them after publication is a correction.
    public func sameContent(as other: WorkActivity) -> Bool {
        title == other.title && kind == other.kind && publicDescription == other.publicDescription
            && state == other.state && outcome == other.outcome && occurredAt == other.occurredAt
            && timeZoneIdentifier == other.timeZoneIdentifier && durationMinutes == other.durationMinutes
            && projectId == other.projectId && taskIds == other.taskIds
    }
}

/// One person's access to one client on the portal. Identity lives on the server;
/// this is what the owner authorized, and it is the record used to reconcile after a restore.
public struct PortalMembership: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<PortalMembership>

    public enum State: String, Codable, Sendable {
        /// Written down, nothing sent.
        case draft
        /// An invitation was queued or sent. Whether it was accepted is the server's knowledge.
        case invited
        case suspended
        case revoked
    }

    public var id: ID
    public var clientId: ClientOrganization.ID
    public var name: String
    public var email: String
    /// The projects this person may see. Empty means none.
    public var projectIds: Set<Project.ID>
    /// End of the access itself, when it has one.
    public var expiresAt: Date?
    /// End of the pending invitation.
    public var inviteExpiresAt: Date?
    public var state: State
    public var publicId: String
    public var revokedAt: Date?
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), clientId: ClientOrganization.ID, name: String, email: String,
        projectIds: Set<Project.ID> = [], expiresAt: Date? = nil, inviteExpiresAt: Date? = nil,
        state: State = .draft, publicId: String = UUID().uuidString.lowercased(), revokedAt: Date? = nil,
        version: Int = 1, createdAt: Date, updatedAt: Date? = nil
    ) {
        self.id = id
        self.clientId = clientId
        self.name = name
        self.email = email
        self.projectIds = projectIds
        self.expiresAt = expiresAt
        self.inviteExpiresAt = inviteExpiresAt
        self.state = state
        self.publicId = publicId
        self.revokedAt = revokedAt
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// Whether content may still be prepared for this person. False from the moment of revocation,
    /// before the server knows.
    public var receivesPublications: Bool { state == .invited }

    /// An invitation lasts 72 hours unless the owner says otherwise.
    public static let inviteLifetime: TimeInterval = 72 * 3600

    public static func normalized(email: String) -> String? {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."),
            !parts[1].hasSuffix("."), !trimmed.contains(" ")
        else { return nil }
        return trimmed
    }
}

/// A report for a client: a period, a scope, a version and the moment its content was cut.
public struct ClientReport: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ClientReport>

    public var id: ID
    public var clientId: ClientOrganization.ID
    public var title: String
    public var periodStart: Day
    public var periodEnd: Day
    public var projectIds: Set<Project.ID>
    /// Grows each time the content is cut again.
    public var version: Int
    /// The content reflects what was published up to this instant.
    public var cutoffAt: Date
    /// The frozen content, as it goes out.
    public var document: ReportDocument
    public var editorial: EditorialState
    public var publicId: String
    public var publishedRevision: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), clientId: ClientOrganization.ID, title: String, periodStart: Day, periodEnd: Day,
        projectIds: Set<Project.ID>, version: Int = 1, cutoffAt: Date, document: ReportDocument,
        editorial: EditorialState = .draft, publicId: String = UUID().uuidString.lowercased(),
        publishedRevision: Int = 0, createdAt: Date, updatedAt: Date? = nil
    ) {
        self.id = id
        self.clientId = clientId
        self.title = title
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.projectIds = projectIds
        self.version = version
        self.cutoffAt = cutoffAt
        self.document = document
        self.editorial = editorial
        self.publicId = publicId
        self.publishedRevision = publishedRevision
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

/// The client's logo as the portal shows it: PNG or JPEG, recognised by its first bytes.
public enum ClientLogo {
    /// Small enough to travel inside the client record and be drawn inline on every portal page.
    public static let maxBytes = 48 * 1024
    /// Longest side, in pixels, after the Mac shrinks the chosen image.
    public static let maxSide = 256

    public static func contentType(of data: Data) -> String? {
        let type = ReportAttachmentRules.contentType(of: data)
        return type == "application/pdf" ? nil : type
    }

    public static func checked(_ data: Data) throws -> Data {
        guard contentType(of: data) != nil else { throw ClientError.logoUnreadable }
        guard data.count <= maxBytes else { throw ClientError.logoTooLarge }
        return data
    }
}
