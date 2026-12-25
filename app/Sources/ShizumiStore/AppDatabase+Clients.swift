import Foundation
import GRDB
import ImageIO
import ShizumiCore
import UniformTypeIdentifiers

/// Persistence for the Clients area: organizations, contacts, project links, the work log, publication
/// policies and portal access. Nothing here sends anything: sharing is written to the outbox by
/// `AppDatabase+Publication`, and only `deliverOutbox` talks to a transport.
extension AppDatabase {
    static let portalSettingsKey = "portal.settings"

    // MARK: Read

    public func clients(for workspaceID: Workspace.ID) throws -> ClientsSnapshot {
        try read { db in try Self.clients(db, workspaceID) }
    }

    @MainActor
    public func observeClients(
        for workspaceID: Workspace.ID, onError: @escaping @MainActor (any Error) -> Void,
        onChange: @escaping @MainActor (ClientsSnapshot) -> Void
    ) -> ObservationToken {
        let observation = ValueObservation.tracking { db in try Self.clients(db, workspaceID) }.removeDuplicates()
        return ObservationToken(
            observation.start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange))
    }

    static func clients(_ db: Database, _ workspaceID: Workspace.ID) throws -> ClientsSnapshot {
        let workspace = Column("workspaceId") == workspaceID
        func owned<Record: FetchableRecord>(_ table: String, order: String) throws -> [Record] {
            try Record.fetchAll(
                db,
                sql: """
                    SELECT x.* FROM \(table) x JOIN clientOrganization c ON c.id = x.clientId
                    WHERE c.workspaceId = ? ORDER BY \(order)
                    """, arguments: [workspaceID])
        }
        var snapshot = ClientsSnapshot()
        snapshot.clients = try ClientOrganization.filter(workspace)
            .order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll(db)
        snapshot.contacts = try owned("clientContact", order: "x.name COLLATE NOCASE")
        snapshot.links = try owned("clientProjectLink", order: "x.createdAt")
        snapshot.projects = try Project.filter(workspace)
            .order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll(db)
        snapshot.activities = try WorkActivity.filter(workspace)
            .order(Column("occurredAt").desc, Column("createdAt").desc).fetchAll(db)
        snapshot.policies = try owned("publicationPolicy", order: "x.updatedAt")
        snapshot.memberships = try owned("portalMembership", order: "x.name COLLATE NOCASE")
        snapshot.reports = try owned("clientReport", order: "x.periodEnd DESC, x.createdAt DESC")
        snapshot.reportAttachments = try ReportAttachment.fetchAll(
            db,
            sql: """
                SELECT a.* FROM clientReportAttachment a JOIN clientReport r ON r.id = a.reportId
                JOIN clientOrganization c ON c.id = r.clientId WHERE c.workspaceId = ? ORDER BY a.createdAt
                """, arguments: [workspaceID])
        snapshot.schedules = try owned("reportSchedule", order: "x.createdAt")
        // The whole outbox is read: it holds a few rows per published entity.
        snapshot.outbox = try OutboxOperation.filter(workspace).order(Column("sequence")).fetchAll(db)
        let stored = try String.fetchOne(
            db, sql: "SELECT value FROM setting WHERE workspaceId = ? AND key = ?",
            arguments: [workspaceID, portalSettingsKey])
        snapshot.settings =
            stored.flatMap { try? JSONDecoder().decode(PortalSettings.self, from: Data($0.utf8)) } ?? PortalSettings()
        return snapshot
    }

    public func savePortalSettings(_ settings: PortalSettings, for workspaceID: Workspace.ID) throws {
        try saveSetting(settings, key: Self.portalSettingsKey, for: workspaceID)
    }

    // MARK: Clients and contacts

    /// Creates the client or replaces the stored one with the same id.
    @discardableResult
    public func saveClient(_ client: ClientOrganization, context: ChangeContext) throws -> ClientOrganization {
        var client = client
        client.name = client.name.trimmingCharacters(in: .whitespacesAndNewlines)
        client.displayBrand = Self.filled(client.displayBrand)
        client.notes = client.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        client.slug = ClientOrganization.slug(from: client.slug.isEmpty ? client.name : client.slug)
        guard !client.name.isEmpty, !client.slug.isEmpty else { throw ClientError.emptyName }
        return try write("client.save") { [client] db in
            var client = client
            if let old = try ClientOrganization.fetchOne(db, id: client.id) {
                client.workspaceId = old.workspaceId
                client.publicId = old.publicId
                client.policyVersion = old.policyVersion
                client.createdAt = old.createdAt
                client.version = old.version
                client.updatedAt = old.updatedAt
                guard client != old else { return old }
                client.version = old.version + 1
                client.updatedAt = context.now
                try client.update(db)
                try Self.log(db, context, client.workspaceId, "client", client.id.description, "client.update")
            } else {
                client.version = 1
                client.policyVersion = 1
                client.createdAt = context.now
                client.updatedAt = context.now
                try client.insert(db)
                try Self.log(db, context, client.workspaceId, "client", client.id.description, "client.create")
            }
            return client
        }
    }

    /// Sets or removes the client's logo. Any image ImageIO reads is shrunk to
    /// `ClientLogo.maxSide` and stored as PNG, or JPEG when the PNG is still too big. It goes out with the next
    /// publication or invitation, like the name.
    @discardableResult
    public func setLogo(_ image: Data?, of clientID: ClientOrganization.ID, context: ChangeContext) throws
        -> ClientOrganization
    {
        let logo = try image.map(Self.shrunkLogo)
        return try write("client.logo") { db in
            guard var client = try ClientOrganization.fetchOne(db, id: clientID) else {
                throw ClientError.clientNotFound
            }
            guard client.logo != logo else { return client }
            client.logo = logo
            client.version += 1
            client.updatedAt = context.now
            try client.update(db)
            try Self.log(db, context, client.workspaceId, "client", clientID.description, "client.logo")
            return client
        }
    }

    static func shrunkLogo(_ image: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: ClientLogo.maxSide,
                ] as CFDictionary)
        else { throw ClientError.logoUnreadable }
        for (type, options) in [
            (UTType.png, [:] as [CFString: Any]), (UTType.jpeg, [kCGImageDestinationLossyCompressionQuality: 0.8]),
        ] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
            else { continue }
            CGImageDestinationAddImage(destination, thumbnail, options as CFDictionary)
            if CGImageDestinationFinalize(destination), output.length <= ClientLogo.maxBytes {
                return try ClientLogo.checked(output as Data)
            }
        }
        throw ClientError.logoTooLarge
    }

    @discardableResult
    public func saveContact(_ contact: ClientContact, context: ChangeContext) throws -> ClientContact {
        var contact = contact
        contact.name = contact.name.trimmingCharacters(in: .whitespacesAndNewlines)
        contact.role = Self.filled(contact.role)
        guard !contact.name.isEmpty else { throw ClientError.emptyName }
        if let email = Self.filled(contact.email) {
            guard let normalized = PortalMembership.normalized(email: email) else { throw ClientError.invalidEmail }
            contact.email = normalized
        } else {
            contact.email = nil
        }
        return try write("client.contact.save") { [contact] db in
            let client = try Self.client(db, contact.clientId)
            try contact.save(db)
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "client.contact.save")
            return contact
        }
    }

    @discardableResult
    public func deleteContact(_ id: ClientContact.ID, context: ChangeContext) throws -> ClientContact {
        try write("client.contact.delete") { db in
            guard let contact = try ClientContact.fetchOne(db, id: id) else { throw ClientError.contactNotFound }
            let client = try Self.client(db, contact.clientId)
            try contact.delete(db)
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "client.contact.delete")
            return contact
        }
    }

    // MARK: Projects of a client

    /// Says the project belongs to the client. It stays private: publishing is a separate, explicit act.
    @discardableResult
    public func linkProject(_ projectID: Project.ID, to clientID: ClientOrganization.ID, context: ChangeContext)
        throws -> ClientProjectLink
    {
        try write("client.project.link") { db in
            let client = try Self.client(db, clientID)
            _ = try Self.project(db, projectID)
            if let existing = try ClientProjectLink.fetchOne(db, id: projectID) {
                guard existing.clientId == clientID else { throw ClientError.projectAlreadyLinked }
                return existing
            }
            let link = ClientProjectLink(clientId: clientID, projectId: projectID, createdAt: context.now)
            try link.insert(db)
            let diff = try Self.json(["project": [nil, projectID.description]])
            try Self.log(
                db, context, client.workspaceId, "client", clientID.description, "client.project.link", diff: diff)
            return link
        }
    }

    /// Takes the project away from the client. What was published is withdrawn first, and what members
    /// could see of it goes with it; nothing is handed over to another client.
    public func unlinkProject(_ projectID: Project.ID, context: ChangeContext) throws {
        try write("client.project.unlink") { db in
            guard let link = try ClientProjectLink.fetchOne(db, id: projectID) else {
                throw ClientError.projectNotLinked
            }
            let client = try Self.client(db, link.clientId)
            try Self.withdrawProject(db, link: link, client: client, now: context.now)
            try PublicationPolicy.filter(Column("projectId") == projectID).deleteAll(db)
            try Self.raisePolicyVersion(db, client.id)
            for var membership in try PortalMembership.filter(Column("clientId") == client.id).fetchAll(db)
            where membership.projectIds.contains(projectID) {
                membership.projectIds.remove(projectID)
                membership.version += 1
                membership.updatedAt = context.now
                try membership.update(db)
                try Self.enqueueMembership(db, membership, client: client, now: context.now)
            }
            try link.delete(db)
            let diff = try Self.json(["project": [projectID.description, nil]])
            try Self.log(
                db, context, client.workspaceId, "client", client.id.description, "client.project.unlink", diff: diff)
        }
    }

    // MARK: Work log

    /// Creates the activity or replaces the stored one with the same id. A new one is private or a draft.
    /// Changing what a reader sees of a published activity sends it back to review; what is out stays as it was
    /// until the correction is published.
    @discardableResult
    public func saveActivity(_ activity: WorkActivity, context: ChangeContext) throws -> WorkActivity {
        var activity = activity
        activity.title = activity.title.trimmingCharacters(in: .whitespacesAndNewlines)
        activity.privateSummary = activity.privateSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        activity.publicDescription = activity.publicDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        activity.author = Self.filled(activity.author)
        activity.evidence = Self.filled(activity.evidence)
        guard !activity.title.isEmpty else { throw WorkError.emptyTitle }
        if let minutes = activity.durationMinutes, minutes <= 0 { throw ClientError.invalidDuration }
        return try write("activity.save") { [activity] db in
            var activity = activity
            // The client of an activity with a project is the client of the project, whatever was passed.
            if let projectID = activity.projectId {
                activity.clientId = try ClientProjectLink.fetchOne(db, id: projectID)?.clientId
            }
            // Other projects must be of the same client, and the main one is not repeated.
            let siblings = Set(
                try ClientProjectLink.filter(Column("clientId") == activity.clientId).fetchAll(db).map(\.projectId))
            var seen: Set<Project.ID> = []
            activity.additionalProjectIds = activity.additionalProjectIds.filter {
                $0 != activity.projectId && siblings.contains($0) && seen.insert($0).inserted
            }
            if let old = try WorkActivity.fetchOne(db, id: activity.id) {
                activity.workspaceId = old.workspaceId
                activity.publicId = old.publicId
                activity.publishedRevision = old.publishedRevision
                activity.publishedCopy = old.publishedCopy
                activity.publishedAt = old.publishedAt
                activity.createdAt = old.createdAt
                activity.origin = old.origin
                activity.editorial = old.editorial
                activity.version = old.version
                activity.updatedAt = old.updatedAt
                guard activity != old else { return old }
                if old.editorial == .published || old.editorial == .corrected, !activity.sameContent(as: old) {
                    activity.editorial = .draft
                }
                activity.version = old.version + 1
                activity.updatedAt = context.now
                try activity.update(db)
                try Self.log(db, context, old.workspaceId, "workActivity", activity.id.description, "activity.update")
            } else {
                activity.editorial = activity.editorial == .draft ? .draft : .private
                activity.publishedRevision = 0
                activity.publishedCopy = nil
                activity.publishedAt = nil
                activity.version = 1
                activity.createdAt = context.now
                activity.updatedAt = context.now
                try activity.insert(db)
                try Self.log(
                    db, context, activity.workspaceId, "workActivity", activity.id.description, "activity.create")
            }
            return activity
        }
    }

    /// Moves an activity along the editorial flow by hand. Publishing is not one of these moves.
    @discardableResult
    public func setEditorial(_ state: EditorialState, of id: WorkActivity.ID, context: ChangeContext) throws
        -> WorkActivity
    {
        try write("activity.editorial") { db in
            guard var activity = try WorkActivity.fetchOne(db, id: id) else { throw ClientError.activityNotFound }
            guard activity.editorial != state else { return activity }
            // Something that is out cannot be made private by a flag: that would remove it without a trace.
            // It is withdrawn, which leaves a tombstone.
            guard activity.editorial.canMove(to: state), !(state == .private && activity.publishedRevision > 0) else {
                throw ClientError.invalidTransition(from: activity.editorial, to: state)
            }
            let diff = try Self.json(["editorial": [activity.editorial.rawValue, state.rawValue]])
            activity.editorial = state
            activity.version += 1
            activity.updatedAt = context.now
            try activity.update(db)
            try Self.log(
                db, context, activity.workspaceId, "workActivity", id.description, "activity.editorial", diff: diff)
            return activity
        }
    }

    /// Removes an activity that never left. One that was published is withdrawn instead.
    @discardableResult
    public func deleteActivity(_ id: WorkActivity.ID, context: ChangeContext) throws -> WorkActivity {
        try write("activity.delete") { db in
            guard let activity = try WorkActivity.fetchOne(db, id: id) else { throw ClientError.activityNotFound }
            guard activity.publishedRevision == 0 else {
                throw ClientError.invalidTransition(from: activity.editorial, to: .private)
            }
            try activity.delete(db)
            try Self.log(db, context, activity.workspaceId, "workActivity", id.description, "activity.delete")
            return activity
        }
    }

    // MARK: Publication policy

    /// Stores what one audience may see of one project. There is one policy for everyone and at most one
    /// per person; saving the same audience again replaces it and raises its version.
    @discardableResult
    public func savePolicy(_ policy: PublicationPolicy, context: ChangeContext) throws -> PublicationPolicy {
        try write("policy.save") { db in
            var policy = policy
            guard let link = try ClientProjectLink.fetchOne(db, id: policy.projectId) else {
                throw ClientError.projectNotLinked
            }
            let client = try Self.client(db, link.clientId)
            policy.clientId = link.clientId
            if let memberID = policy.membershipId {
                guard let member = try PortalMembership.fetchOne(db, id: memberID), member.clientId == link.clientId
                else { throw ClientError.membershipNotFound }
            }
            // Tasks of other projects cannot be selected into this one.
            let own = Set(
                try TaskItem.ID.fetchAll(
                    db, sql: "SELECT id FROM task WHERE projectId = ?", arguments: [policy.projectId]))
            policy.selectedTaskIds.formIntersection(own)
            let old = try Self.policy(db, project: policy.projectId, membership: policy.membershipId)
            if let old {
                policy.id = old.id
                policy.version = old.version
                policy.updatedAt = old.updatedAt
                guard policy != old else { return old }
                policy.version = old.version + 1
            } else {
                policy.version = 1
            }
            policy.updatedAt = context.now
            try policy.save(db)
            try Self.raisePolicyVersion(db, client.id)
            // The portal learns the new version with the client record; what was queued under the old one is
            // then refused there. Only for a client the portal already knows.
            if try Self.latest(db, EntityKey.client(client)) != nil {
                try Self.enqueueClient(db, client, now: context.now)
            }
            // What a person may open follows the policy at once: a narrower one must not wait for a publication.
            if link.state == .published {
                try Self.refreshScopes(
                    db, client: client, project: link.projectId, member: policy.membershipId, now: context.now)
            }
            // The log says which fields changed, never their content.
            let diff = try Self.json([
                "fields": [
                    old.map { $0.allowedFields.map(\.rawValue).sorted().joined(separator: ",") },
                    policy.allowedFields.map(\.rawValue).sorted().joined(separator: ","),
                ],
                "schedule": [old?.scheduleDetail?.rawValue, policy.scheduleDetail?.rawValue],
            ])
            try ActionLogEntry(
                workspaceId: client.workspaceId, occurredAt: context.now, actor: context.actor, source: context.source,
                entityType: "client", entityId: client.id.description, action: "policy.save", diff: diff,
                policyVersion: policy.version
            ).insert(db)
            return policy
        }
    }

    /// The project's tasks, by number, and its milestones, by day: what the owner picks one by one.
    public func publicationItems(of projectID: Project.ID) throws -> PublicationItems {
        try read { db in
            PublicationItems(
                tasks: try TaskItem.filter(Column("projectId") == projectID).order(Column("number")).fetchAll(db),
                milestones: try Milestone.filter(Column("projectId") == projectID).order(Column("day")).fetchAll(db),
                notes: try Self.forecastNotes(db, project: projectID))
        }
    }

    static func forecastNotes(_ db: Database, project: Project.ID) throws -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: try Row.fetchAll(
                db, sql: "SELECT itemKey, text FROM forecastNote WHERE projectId = ?", arguments: [project]
            ).map { ($0["itemKey"] as String, $0["text"] as String) })
    }

    /// Keeps the owner's note about a changed forecast of one task or milestone of the project; an empty one
    /// removes it. Nothing is sent: the note goes out with the next publication, if the policy lets notes out.
    public func saveForecastNote(_ text: String, for itemKey: String, in projectID: Project.ID, context: ChangeContext)
        throws
    {
        let text = try ForecastNote.checked(text)
        try write("forecast.note") { db in
            let project = try Self.project(db, projectID)
            let owned =
                try TaskItem.filter(Column("projectId") == projectID).fetchAll(db).map { ItemKey.task($0.id) }
                + Milestone.filter(Column("projectId") == projectID).fetchAll(db).map { ItemKey.milestone($0.id) }
            guard owned.contains(itemKey) else { throw WorkError.taskNotFound }
            if let text {
                try db.execute(
                    sql: """
                        INSERT INTO forecastNote (itemKey, projectId, text, updatedAt) VALUES (?, ?, ?, ?)
                        ON CONFLICT(itemKey) DO UPDATE SET text = excluded.text, updatedAt = excluded.updatedAt
                        """, arguments: [itemKey, projectID, text, context.now])
            } else {
                try db.execute(sql: "DELETE FROM forecastNote WHERE itemKey = ?", arguments: [itemKey])
            }
            // The log says that a note changed, never what it says.
            try Self.log(db, context, project.workspaceId, "project", projectID.description, "forecast.note")
        }
    }

    /// Puts one person back on the project's policy. Their scope is sent again when the project is out.
    public func deletePolicy(project: Project.ID, member: PortalMembership.ID, context: ChangeContext) throws {
        try write("policy.delete") { db in
            guard let policy = try Self.policy(db, project: project, membership: member) else { return }
            let client = try Self.client(db, policy.clientId)
            try policy.delete(db)
            try Self.raisePolicyVersion(db, client.id)
            if try Self.latest(db, EntityKey.client(client)) != nil {
                try Self.enqueueClient(db, client, now: context.now)
            }
            if try ClientProjectLink.fetchOne(db, id: project)?.state == .published {
                try Self.refreshScopes(db, client: client, project: project, member: member, now: context.now)
            }
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "policy.delete")
        }
    }

    /// Sends again the scope of one person, or of everyone who can open the project.
    static func refreshScopes(
        _ db: Database, client: ClientOrganization, project: Project.ID, member: PortalMembership.ID?, now: Date
    ) throws {
        guard let member else {
            return try refreshMemberships(db, client: client, project: project, now: now)
        }
        let person = try Self.membership(db, member)
        if person.state != .revoked { try enqueueMembership(db, person, client: client, now: now) }
    }

    static func policy(_ db: Database, project: Project.ID, membership: PortalMembership.ID?) throws
        -> PublicationPolicy?
    {
        try PublicationPolicy.filter(Column("projectId") == project && Column("membershipId") == membership).fetchOne(
            db)
    }

    // MARK: Access

    /// Writes down who may see what. Nothing is sent while the access is a draft; once invited, a change
    /// of scope is queued for the server.
    @discardableResult
    public func saveMembership(_ membership: PortalMembership, context: ChangeContext) throws -> PortalMembership {
        var membership = membership
        membership.name = membership.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !membership.name.isEmpty else { throw ClientError.emptyName }
        guard let email = PortalMembership.normalized(email: membership.email) else { throw ClientError.invalidEmail }
        membership.email = email
        return try write("membership.save") { [membership] db in
            var membership = membership
            let client = try Self.client(db, membership.clientId)
            let linked = Set(
                try ClientProjectLink.filter(Column("clientId") == client.id).fetchAll(db).map(\.projectId))
            membership.projectIds.formIntersection(linked)
            if let old = try PortalMembership.fetchOne(db, id: membership.id) {
                guard old.state != .revoked else { throw ClientError.membershipRevoked }
                membership.clientId = old.clientId
                membership.publicId = old.publicId
                membership.state = old.state
                membership.inviteExpiresAt = old.inviteExpiresAt
                membership.revokedAt = nil
                membership.createdAt = old.createdAt
                membership.version = old.version
                membership.updatedAt = old.updatedAt
                guard membership != old else { return old }
                // The invitation is bound to the address; a new address needs a new invitation.
                if old.state != .draft, old.email != membership.email { throw ClientError.invalidEmail }
                membership.version = old.version + 1
                membership.updatedAt = context.now
                try membership.update(db)
                if membership.state != .draft {
                    try Self.enqueueMembership(db, membership, client: client, now: context.now)
                }
            } else {
                membership.state = .draft
                membership.inviteExpiresAt = nil
                membership.revokedAt = nil
                membership.version = 1
                membership.createdAt = context.now
                membership.updatedAt = context.now
                try membership.insert(db)
            }
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "membership.save")
            return membership
        }
    }

    /// Queues the access and a fresh invitation. Inviting again replaces the earlier invitation.
    @discardableResult
    public func invite(_ id: PortalMembership.ID, context: ChangeContext) throws -> PortalMembership {
        try write("membership.invite") { db in
            var membership = try Self.membership(db, id)
            guard membership.state != .revoked else { throw ClientError.membershipRevoked }
            let client = try Self.client(db, membership.clientId)
            membership.state = .invited
            membership.inviteExpiresAt = context.now.addingTimeInterval(PortalMembership.inviteLifetime)
            membership.version += 1
            membership.updatedAt = context.now
            try membership.update(db)
            try Self.enqueueClient(db, client, now: context.now)
            try Self.enqueueMembership(db, membership, client: client, now: context.now)
            // Each invitation is new on the server, with a token minted here and sent once. The outbox counts
            // them per person, so a newer one replaces one still waiting to go.
            try Self.put(
                db, client: client, now: context.now, id: "inv-" + UUID().uuidString.lowercased(),
                payload: .invitation(
                    InvitationPayload(membershipId: membership.publicId, token: PortalWire.newToken(), sendEmail: true)),
                type: .invite, entity: EntityKey.invitation(membership), force: true)
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "membership.invite")
            return membership
        }
    }

    /// Suspends or resumes an access. A suspended person keeps the link but sees nothing.
    @discardableResult
    public func setSuspended(_ suspended: Bool, _ id: PortalMembership.ID, context: ChangeContext) throws
        -> PortalMembership
    {
        try write("membership.suspend") { db in
            var membership = try Self.membership(db, id)
            guard membership.state != .revoked else { throw ClientError.membershipRevoked }
            let next: PortalMembership.State = suspended ? .suspended : .invited
            guard membership.state != .draft, membership.state != next else { return membership }
            let client = try Self.client(db, membership.clientId)
            membership.state = next
            membership.version += 1
            membership.updatedAt = context.now
            try membership.update(db)
            try Self.enqueueMembership(db, membership, client: client, now: context.now)
            let action = suspended ? "membership.suspend" : "membership.resume"
            try Self.log(db, context, client.workspaceId, "client", client.id.description, action)
            return membership
        }
    }

    /// Ends an access for good. From this moment nothing more is prepared for the person, and whatever was
    /// on its way to them is canceled. On the server it takes effect when the revocation is acknowledged;
    /// until then it shows as pending, never as done.
    @discardableResult
    public func revoke(_ id: PortalMembership.ID, context: ChangeContext) throws -> PortalMembership {
        try write("membership.revoke") { db in
            var membership = try Self.membership(db, id)
            guard membership.state != .revoked else { return membership }
            let client = try Self.client(db, membership.clientId)
            let wasSent = membership.state != .draft
            membership.state = .revoked
            membership.revokedAt = context.now
            membership.inviteExpiresAt = nil
            membership.version += 1
            membership.updatedAt = context.now
            try membership.update(db)
            if wasSent {
                try Self.enqueueMembership(db, membership, client: client, now: context.now)
            }
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "membership.revoke")
            return membership
        }
    }

    // MARK: Helpers

    /// Every policy change of a client raises the client's policy version: the portal then refuses what was
    /// prepared under the older one.
    static func raisePolicyVersion(_ db: Database, _ clientID: ClientOrganization.ID) throws {
        try db.execute(
            sql: "UPDATE clientOrganization SET policyVersion = policyVersion + 1 WHERE id = ?", arguments: [clientID])
    }

    static func client(_ db: Database, _ id: ClientOrganization.ID) throws -> ClientOrganization {
        guard let client = try ClientOrganization.fetchOne(db, id: id) else { throw ClientError.clientNotFound }
        return client
    }

    static func membership(_ db: Database, _ id: PortalMembership.ID) throws -> PortalMembership {
        guard let membership = try PortalMembership.fetchOne(db, id: id) else { throw ClientError.membershipNotFound }
        return membership
    }
}
