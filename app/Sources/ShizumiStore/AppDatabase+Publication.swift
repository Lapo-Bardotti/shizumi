import Foundation
import GRDB
import ShizumiCore

/// What would be sent of one project, and under which policy.
public struct AudienceDocument: Equatable, Sendable {
    /// `Audience.everyone`: content is published once per client; each person's scope is applied by the portal.
    public var audience: String
    public var policy: PublicationPolicy
    public var document: ProjectDocument
}

public enum Audience {
    public static let everyone = "all"
}

/// What a delivery run did.
public struct DeliveryReport: Equatable, Sendable {
    public var acknowledged = 0
    public var retrying = 0
    public var failed = 0
    /// Set when the run stopped early: the server did not answer, or refused the owner token.
    public var stoppedBy: PortalTransportError?
    /// Invitation addresses by membership public id, built from the token once the server confirmed it.
    /// Held in memory only: the token is scrubbed from the outbox at the same moment.
    public var inviteURLs: [String: String] = [:]

    public init() {}
}

/// Publication: building projections, queuing them item by item, and delivering the queue
///. The preview and the queued payloads come from the same `plan`.
extension ClientReport {
    func workspaceId(_ db: Database) throws -> Workspace.ID { try AppDatabase.client(db, clientId).workspaceId }
}

extension AppDatabase {
    // MARK: Outbox primitives

    /// Queues one operation with the client's current policy version. Its bytes are fixed here; open
    /// operations it makes pointless are canceled.
    @discardableResult
    static func enqueue(
        _ db: Database, client: ClientOrganization, now: Date, type: OperationType, entity: String,
        _ wire: WireOperation
    ) throws -> OutboxOperation {
        let id = OutboxOperation.ID()
        var wire = wire
        wire.operationId = id.description
        wire.policyVersion =
            try Int.fetchOne(
                db, sql: "SELECT policyVersion FROM clientOrganization WHERE id = ?", arguments: [client.id])
            ?? client.policyVersion
        let sequence = (try Int.fetchOne(db, sql: "SELECT MAX(sequence) FROM publicationOutbox") ?? 0) + 1
        let operation = OutboxOperation(
            id: id, sequence: sequence, workspaceId: client.workspaceId, clientId: client.id, type: type,
            entity: entity, revision: wire.revision, policyVersion: wire.policyVersion,
            body: try PortalWire.encode(wire), nextAttemptAt: now, createdAt: now)
        let open = try OutboxOperation.filter(["pending", "sending"].contains(Column("state"))).fetchAll(db)
        for old in OutboxRules.superseded(by: operation, among: open) {
            try db.execute(sql: "UPDATE publicationOutbox SET state = 'superseded' WHERE id = ?", arguments: [old])
        }
        try operation.insert(db)
        return operation
    }

    /// Newest operation of an entity that still stands. Its revision is the entity's current revision.
    static func latest(_ db: Database, _ entity: String) throws -> OutboxOperation? {
        try OutboxOperation.filter(Column("entity") == entity && Column("state") != "superseded")
            .order(Column("revision").desc, Column("sequence").desc).fetchOne(db)
    }

    static func wire(of operation: OutboxOperation?) -> WireOperation? {
        operation.flatMap { try? PortalWire.decode(WireOperation.self, from: $0.body) }
    }

    /// Queues `payload` when it differs from what stands for the entity. After a withdrawal it goes out as a
    /// republication, which is the only way the portal takes it back.
    /// - Returns: the revision queued, nil when nothing changed.
    @discardableResult
    static func put(
        _ db: Database, client: ClientOrganization, now: Date, id: String, payload: WirePayload,
        type: OperationType = .upsert, entity: String? = nil, force: Bool = false
    ) throws -> Int? {
        let entity = entity ?? EntityKey.of(payload.kind, id)
        let latest = try latest(db, entity)
        if !force, let latest, latest.state != .failed, latest.type == type, wire(of: latest)?.payload == payload {
            return nil
        }
        let revision = (latest?.revision ?? 0) + 1
        let republish = latest?.type == .withdraw ? true : nil
        try enqueue(
            db, client: client, now: now, type: type, entity: entity,
            WireOperation(
                type: type.wire, id: id, clientId: client.publicId, revision: revision, policyVersion: 0,
                republish: republish, payload: payload))
        return revision
    }

    /// Queues a withdrawal for what stands and is not withdrawn yet.
    @discardableResult
    static func remove(_ db: Database, client: ClientOrganization, now: Date, kind: WireKind, id: String) throws
        -> Bool
    {
        let entity = EntityKey.of(kind, id)
        guard let latest = try latest(db, entity), !latest.type.isTombstone else { return false }
        try enqueue(
            db, client: client, now: now, type: .withdraw, entity: entity,
            WireOperation(
                withdrawing: kind, id: id, clientId: client.publicId, revision: latest.revision + 1, policyVersion: 0))
        return true
    }

    /// Queues the client's public record when the server does not have this version of it, or an older policy.
    static func enqueueClient(_ db: Database, _ client: ClientOrganization, now: Date) throws {
        let client = try ClientOrganization.fetchOne(db, id: client.id) ?? client
        let latest = try latest(db, EntityKey.of(.client, client.publicId))
        try put(
            db, client: client, now: now, id: client.publicId, payload: .client(client.payload),
            force: latest.map { $0.policyVersion < client.policyVersion } ?? false)
    }

    /// Queues who the person is and which projects they may open, when that changed. A revoked person is
    /// sent once more, as revoked; the portal makes it final.
    static func enqueueMembership(_ db: Database, _ membership: PortalMembership, client: ClientOrganization, now: Date)
        throws
    {
        guard membership.state != .draft else { return }
        let links = try ClientProjectLink.filter(Column("clientId") == client.id && Column("state") == "published")
            .fetchAll(db)
        var projects: [(publicId: String, policy: PublicationPolicy)] = []
        for link in links where membership.projectIds.contains(link.projectId) {
            // Content is cut by the project's policy before it is sent; the person's own policy can only narrow
            // what their scope opens of it.
            let personal = try Self.policy(db, project: link.projectId, membership: membership.id)
            let policy = try Self.policy(db, project: link.projectId, membership: nil)?.narrowed(by: personal)
            if let policy, !policy.isPrivate { projects.append((link.publicId, policy)) }
        }
        let payload = MembershipPayload(
            email: membership.email, name: PortalWire.line(membership.name, max: 120) ?? membership.email,
            access: membership.access, scope: membership.scope(projects: projects), expiresAt: membership.expiresAt)
        try put(
            db, client: client, now: now, id: membership.publicId, payload: .membership(payload),
            type: membership.state == .revoked ? .revoke : .upsert)
    }

    /// Queues the access again for everyone of the client who can open `projectID`: their scope lists only
    /// published projects, so it follows publications and withdrawals.
    static func refreshMemberships(_ db: Database, client: ClientOrganization, project projectID: Project.ID, now: Date)
        throws
    {
        for membership in try PortalMembership.filter(Column("clientId") == client.id).fetchAll(db)
        where membership.projectIds.contains(projectID) && membership.state != .revoked {
            try enqueueMembership(db, membership, client: client, now: now)
        }
    }

    /// Public identifiers for records with no column for one, created on first use.
    static func publicIDs(_ db: Database, for keys: [String]) throws -> [String: String] {
        var result: [String: String] = [:]
        for key in keys {
            if let known = try String.fetchOne(
                db, sql: "SELECT publicId FROM portalPublicId WHERE entityKey = ?", arguments: [key])
            {
                result[key] = known
            } else {
                let fresh = UUID().uuidString.lowercased()
                try db.execute(
                    sql: "INSERT INTO portalPublicId (entityKey, publicId) VALUES (?, ?)", arguments: [key, fresh])
                result[key] = fresh
            }
        }
        return result
    }

    // MARK: Building projections

    static func projectionSource(_ db: Database, link: ClientProjectLink) throws -> ProjectionSource {
        let project = try project(db, link.projectId)
        let owned = Column("projectId") == link.projectId
        let tasks = try Row.fetchAll(
            db,
            sql: """
                SELECT t.*, c.semanticStatus AS columnStatus, c.isReviewStage AS columnReview
                FROM task t JOIN workflowColumn c ON c.id = t.columnId WHERE t.projectId = ? ORDER BY t.number
                """, arguments: [link.projectId]
        ).map { row -> PublishableTask in
            let status: SemanticStatus = row["columnStatus"]
            let review: Bool = row["columnReview"]
            let bucket: SummaryBucket =
                switch status {
                case .notStarted: .pending
                case .active: review ? .inReview : .inProgress
                case .finished: .done
                case .canceled: .canceled
                }
            return PublishableTask(task: try TaskItem(row: row), bucket: bucket)
        }
        let deliverables = try Deliverable.filter(owned).fetchAll(db)
        let milestones = try Milestone.filter(owned).fetchAll(db)
        // Activities of the client that name this project, as the main one or as an additional one.
        let activities = try WorkActivity.filter(Column("clientId") == link.clientId).fetchAll(db)
            .filter { $0.projectId == link.projectId || $0.additionalProjectIds.contains(link.projectId) }
        let keys =
            tasks.map { ItemKey.task($0.task.id) } + deliverables.map { ItemKey.deliverable($0.id) }
            + milestones.map { ItemKey.milestone($0.id) }
        // Projects an activity may name: published ones of the client, and this one, that let activities out.
        var activityProjects: [Project.ID: String] = [:]
        for other in try ClientProjectLink.filter(Column("clientId") == link.clientId).fetchAll(db)
        where other.projectId == link.projectId || other.state == .published {
            if try Self.policy(db, project: other.projectId, membership: nil)?.allows(.activities) == true {
                activityProjects[other.projectId] = other.publicId
            }
        }
        return ProjectionSource(
            link: link, project: project, tasks: tasks, deliverables: deliverables, milestones: milestones,
            dependencies: try TaskDependency.fetchAll(
                db,
                sql: """
                    SELECT d.* FROM taskDependency d JOIN task t ON t.id = d.successorId WHERE t.projectId = ?
                    """, arguments: [link.projectId]),
            activities: activities, publicIds: try publicIDs(db, for: keys), activityProjects: activityProjects,
            forecastNotes: try forecastNotes(db, project: link.projectId))
    }

    struct Plan {
        /// Nil when the project's policy lets nothing out.
        var document: AudienceDocument?
        /// Approved activities as they become when this plan is published.
        var promoted: [WorkActivity] = []
    }

    /// What publishing the project now would send. It reads and builds; it changes nothing that can be
    /// seen. `promote` says whether approved activities go out with it (publishing) or stay as they are
    /// (re-sending after a withdrawal). Content follows the project's policy for everyone; a person's own
    /// policy can only narrow the sections their scope opens.
    static func plan(_ db: Database, link: ClientProjectLink, now: Date, promote: Bool) throws -> Plan {
        var source = try projectionSource(db, link: link)
        var plan = Plan()
        guard let policy = try Self.policy(db, project: link.projectId, membership: nil), !policy.isPrivate else {
            return plan
        }
        if promote, policy.allows(.activities) {
            source.activities = try source.activities.map { activity in
                let next = try activity.promoted(at: now)
                if next != activity { plan.promoted.append(next) }
                return next
            }
        }
        plan.document = AudienceDocument(
            audience: Audience.everyone, policy: policy, document: ProjectionBuilder.document(source, policy: policy))
        return plan
    }

    /// Makes the outbox say what `document` says about the project: changed items are queued, items of the
    /// project that are no longer in it are withdrawn. Nil withdraws the project and everything under it.
    /// - Returns: how many operations were queued.
    static func sync(
        _ db: Database, link: ClientProjectLink, client: ClientOrganization, document: ProjectDocument?, now: Date
    ) throws -> Int {
        var queued = 0
        var kept: Set<String> = []
        for item in document?.items ?? [] {
            kept.insert(EntityKey.of(item.payload.kind, item.id))
            if try put(db, client: client, now: now, id: item.id, payload: item.payload) != nil { queued += 1 }
        }
        // What stands for this project and is not in the document goes. An activity belongs to its main project.
        let entities = try String.fetchAll(
            db, sql: "SELECT DISTINCT entity FROM publicationOutbox WHERE clientId = ? ORDER BY entity",
            arguments: [client.id])
        var stale: [(WireKind, String)] = []
        for entity in entities where !kept.contains(entity) {
            guard let latest = try latest(db, entity), !latest.type.isTombstone, let wire = wire(of: latest),
                Self.project(of: wire) == link.publicId
            else { continue }
            stale.append((wire.kind, wire.id))
        }
        // Lines before their ends, items before their project.
        let order: [WireKind] = [.dependency, .scheduleItem, .activity, .task, .project]
        for (kind, id) in stale.sorted(by: {
            (order.firstIndex(of: $0.0) ?? 9, $0.1) < (order.firstIndex(of: $1.0) ?? 9, $1.1)
        }) where try remove(db, client: client, now: now, kind: kind, id: id) {
            queued += 1
        }
        return queued
    }

    /// The project an item is shown under, for the kinds that belong to one.
    static func project(of wire: WireOperation) -> String? {
        switch wire.payload {
        case .project: wire.id
        case .task(let task): task.projectId
        case .activity(let activity): activity.projectId
        case .scheduleItem(let item): item.projectId
        case .dependency(let edge): edge.projectId
        default: nil
        }
    }

    static func withdrawProject(_ db: Database, link: ClientProjectLink, client: ClientOrganization, now: Date)
        throws
    {
        _ = try sync(db, link: link, client: client, document: nil, now: now)
    }

    // MARK: Preview and publish

    /// What the portal would hold of the project if it were published now. Built by the same code that
    /// builds the payloads; it logs nothing as a visit and sends nothing. Empty means "nothing".
    public func previewDocuments(for projectID: Project.ID, now: Date) throws -> [AudienceDocument] {
        // A write only because public identifiers are created on first use; they are local.
        try write("client.preview") { db in
            guard let link = try ClientProjectLink.fetchOne(db, id: projectID) else {
                throw ClientError.projectNotLinked
            }
            return [try Self.plan(db, link: link, now: now, promote: true).document].compactMap { $0 }
        }
    }

    /// Confirms the publication of a project: approved activities go out, and every item that changed gets a
    /// new revision in the outbox. Nothing leaves the Mac here; delivery is a separate step.
    /// - Returns: how many operations were queued.
    @discardableResult
    public func publish(_ projectID: Project.ID, context: ChangeContext) throws -> Int {
        try write("client.publish") { db in
            guard var link = try ClientProjectLink.fetchOne(db, id: projectID) else {
                throw ClientError.projectNotLinked
            }
            let client = try Self.client(db, link.clientId)
            let plan = try Self.plan(db, link: link, now: context.now, promote: true)
            guard let document = plan.document else { throw ClientError.nothingToPublish }
            try Self.enqueueClient(db, client, now: context.now)
            for var activity in plan.promoted {
                activity.version += 1
                activity.updatedAt = context.now
                try activity.update(db)
                let diff = try Self.json(["revision": [nil, String(activity.publishedRevision)]])
                try Self.log(
                    db, context, activity.workspaceId, "workActivity", activity.id.description, "activity.publish",
                    diff: diff)
            }
            let queued = try Self.sync(db, link: link, client: client, document: document.document, now: context.now)
            if link.state != .published || link.publishedAt == nil {
                link.state = .published
                link.publishedAt = link.publishedAt ?? context.now
                try link.update(db)
            }
            try Self.refreshMemberships(db, client: client, project: projectID, now: context.now)
            let diff = try Self.json(["project": [link.publicId], "operations": [String(queued)]])
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "client.publish", diff: diff)
            return queued
        }
    }

    /// Takes a project back from the portal: the project and everything under it are withdrawn.
    public func withdraw(_ projectID: Project.ID, context: ChangeContext) throws {
        try write("client.withdraw") { db in
            guard var link = try ClientProjectLink.fetchOne(db, id: projectID) else {
                throw ClientError.projectNotLinked
            }
            let client = try Self.client(db, link.clientId)
            try Self.withdrawProject(db, link: link, client: client, now: context.now)
            link.state = .withdrawn
            try link.update(db)
            try Self.refreshMemberships(db, client: client, project: projectID, now: context.now)
            let diff = try Self.json(["project": [link.publicId]])
            try Self.log(
                db, context, client.workspaceId, "client", client.id.description, "client.withdraw", diff: diff)
        }
    }

    /// Archives a project that is on a client's portal, in the same transaction as the portal side:
    /// kept, it is sent again marked archived; withdrawn, it leaves the portal like `withdraw`.
    public func archiveProject(_ id: Project.ID, keepOnPortal: Bool, context: ChangeContext) throws {
        try write("project.archive") { db in
            _ = try Self.updateProject(db, id, context: context) { $0.status = .archived }
            guard var link = try ClientProjectLink.fetchOne(db, id: id), link.state == .published else { return }
            let client = try Self.client(db, link.clientId)
            if keepOnPortal {
                let plan = try Self.plan(db, link: link, now: context.now, promote: false)
                _ = try Self.sync(db, link: link, client: client, document: plan.document?.document, now: context.now)
            } else {
                try Self.withdrawProject(db, link: link, client: client, now: context.now)
                link.state = .withdrawn
                try link.update(db)
                try Self.refreshMemberships(db, client: client, project: id, now: context.now)
            }
            let diff = try Self.json(["project": [link.publicId], "keptOnPortal": [String(keepOnPortal)]])
            try Self.log(
                db, context, client.workspaceId, "client", client.id.description, "client.archiveProject", diff: diff)
        }
    }

    /// Takes one published activity back. It leaves a removal that cannot be undone by anything older, and
    /// every project that showed it is sent again without it.
    @discardableResult
    public func withdrawActivity(_ id: WorkActivity.ID, context: ChangeContext) throws -> WorkActivity {
        try write("activity.withdraw") { db in
            guard var activity = try WorkActivity.fetchOne(db, id: id) else { throw ClientError.activityNotFound }
            guard activity.publishedRevision > 0, activity.editorial != .withdrawn else {
                throw ClientError.invalidTransition(from: activity.editorial, to: .withdrawn)
            }
            activity.editorial = .withdrawn
            activity.publishedRevision += 1
            activity.publishedCopy = nil
            activity.version += 1
            activity.updatedAt = context.now
            try activity.update(db)
            try Self.log(db, context, activity.workspaceId, "workActivity", id.description, "activity.withdraw")
            guard let clientID = activity.clientId, let client = try ClientOrganization.fetchOne(db, id: clientID)
            else {
                return activity
            }
            try Self.remove(db, client: client, now: context.now, kind: .activity, id: activity.publicId)
            for projectID in [activity.projectId].compactMap({ $0 }) + activity.additionalProjectIds {
                guard let link = try ClientProjectLink.fetchOne(db, id: projectID), link.state == .published else {
                    continue
                }
                let plan = try Self.plan(db, link: link, now: context.now, promote: false)
                _ = try Self.sync(db, link: link, client: client, document: plan.document?.document, now: context.now)
            }
            return activity
        }
    }

    // MARK: Reports

    /// Keeps the assistant's wording of a report as a draft. The facts must be the report's own,
    /// and nothing is queued: publishing stays the owner's act.
    @discardableResult
    public func wordReport(_ id: ClientReport.ID, as document: ReportDocument, context: ChangeContext) throws
        -> ClientReport
    {
        try write("report.word") { db in
            guard var report = try ClientReport.fetchOne(db, id: id) else { throw ClientError.reportNotFound }
            guard [.private, .draft, .approved].contains(report.editorial) else {
                throw ClientError.invalidTransition(from: report.editorial, to: .draft)
            }
            guard ClientReporter.sameFacts(report.document, document) else { throw ClientError.wordingChangedFacts }
            report.document = document
            report.editorial = .draft
            report.updatedAt = context.now
            try report.update(db)
            let diff = try Self.json(["wordedBy": [document.wordedBy]])
            try Self.log(
                db, context, try report.workspaceId(db), "clientReport", id.description, "report.word", diff: diff)
            return report
        }
    }

    /// Cuts a report from what is out now: published activities of the period, by day and project.
    /// Projects whose policy does not allow reports are left out of it.
    @discardableResult
    public func draftReport(
        for clientID: ClientOrganization.ID, title: String, from start: Day, through end: Day,
        projects: Set<Project.ID>, context: ChangeContext
    ) throws -> ClientReport {
        try write("report.draft") { db in
            let report = try Self.cutReport(
                db, for: clientID, title: title, from: start, through: end, projects: projects, context: context)
            try report.insert(db)
            try Self.log(db, context, report.workspaceId(db), "client", clientID.description, "report.draft")
            return report
        }
    }

    /// A report cut from what is out now, not yet stored.
    static func cutReport(
        _ db: Database, for clientID: ClientOrganization.ID, title: String, from start: Day, through end: Day,
        projects: Set<Project.ID>, context: ChangeContext
    ) throws -> ClientReport {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw WorkError.emptyTitle }
        let client = try Self.client(db, clientID)
        let (scope, documents) = try Self.reportDocuments(db, client: client, projects: projects, now: context.now)
        guard !scope.isEmpty else { throw ClientError.nothingToPublish }
        return ClientReport(
            clientId: clientID, title: title, periodStart: min(start, end), periodEnd: max(start, end),
            projectIds: scope, cutoffAt: context.now,
            document: ReportBuilder.document(
                title: title, from: min(start, end), through: max(start, end), version: 1, cutoffAt: context.now,
                projects: documents), createdAt: context.now)
    }

    /// Cuts the report again from what is out now, as a new version. A published one goes back to review;
    /// the version that is out stays out until the new one is published.
    @discardableResult
    public func recutReport(_ id: ClientReport.ID, context: ChangeContext) throws -> ClientReport {
        try write("report.recut") { db in
            guard var report = try ClientReport.fetchOne(db, id: id) else { throw ClientError.reportNotFound }
            let client = try Self.client(db, report.clientId)
            let (scope, documents) = try Self.reportDocuments(
                db, client: client, projects: report.projectIds, now: context.now)
            report.version += 1
            report.cutoffAt = context.now
            report.projectIds = scope
            report.document = ReportBuilder.document(
                title: report.title, from: report.periodStart, through: report.periodEnd, version: report.version,
                cutoffAt: context.now, projects: documents)
            if report.editorial != .withdrawn { report.editorial = .draft }
            report.updatedAt = context.now
            try report.update(db)
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "report.recut")
            return report
        }
    }

    static func reportDocuments(_ db: Database, client: ClientOrganization, projects: Set<Project.ID>, now: Date)
        throws -> (Set<Project.ID>, [ProjectDocument])
    {
        var scope: Set<Project.ID> = []
        var documents: [ProjectDocument] = []
        for link in try ClientProjectLink.filter(Column("clientId") == client.id).fetchAll(db)
        where projects.contains(link.projectId) {
            guard let planned = try plan(db, link: link, now: now, promote: false).document,
                planned.policy.allows(.reports)
            else { continue }
            scope.insert(link.projectId)
            documents.append(planned.document)
        }
        return (scope, documents)
    }

    @discardableResult
    public func setEditorial(_ state: EditorialState, ofReport id: ClientReport.ID, context: ChangeContext) throws
        -> ClientReport
    {
        try write("report.editorial") { db in
            guard var report = try ClientReport.fetchOne(db, id: id) else { throw ClientError.reportNotFound }
            guard report.editorial != state else { return report }
            guard report.editorial.canMove(to: state), state != .private else {
                throw ClientError.invalidTransition(from: report.editorial, to: state)
            }
            report.editorial = state
            report.updatedAt = context.now
            try report.update(db)
            return report
        }
    }

    /// Publishes an approved report as a new revision and keeps that version for the record.
    @discardableResult
    public func publishReport(_ id: ClientReport.ID, context: ChangeContext) throws -> ClientReport {
        try write("report.publish") { db in
            guard var report = try ClientReport.fetchOne(db, id: id) else { throw ClientError.reportNotFound }
            try Self.publish(db, &report, context: context)
            return report
        }
    }

    static func publish(_ db: Database, _ report: inout ClientReport, context: ChangeContext) throws {
        guard report.editorial == .approved else {
            throw ClientError.invalidTransition(from: report.editorial, to: .published)
        }
        let client = try Self.client(db, report.clientId)
        try Self.enqueueClient(db, client, now: context.now)
        let links = try ClientProjectLink.filter(Column("clientId") == client.id).fetchAll(db)
        var payload = report.document.payload(
            projectIds: links.filter { report.projectIds.contains($0.projectId) }.map(\.publicId).sorted())
        payload.attachments = try Self.attachmentRefs(db, of: report.id)
        let revision =
            try Self.put(db, client: client, now: context.now, id: report.publicId, payload: .report(payload))
            ?? Self.latest(db, EntityKey.of(.report, report.publicId))?.revision ?? report.publishedRevision
        report.publishedRevision = revision
        report.editorial = revision == 1 ? .published : .corrected
        report.updatedAt = context.now
        try report.update(db)
        try ClientReportRevisionRecord(
            reportId: report.id, version: report.version, cutoffAt: report.cutoffAt, document: report.document,
            publishedAt: context.now
        ).save(db)
        try Self.log(db, context, client.workspaceId, "client", client.id.description, "report.publish")
    }

    @discardableResult
    public func withdrawReport(_ id: ClientReport.ID, context: ChangeContext) throws -> ClientReport {
        try write("report.withdraw") { db in
            guard var report = try ClientReport.fetchOne(db, id: id) else { throw ClientError.reportNotFound }
            guard report.publishedRevision > 0, report.editorial != .withdrawn else {
                throw ClientError.invalidTransition(from: report.editorial, to: .withdrawn)
            }
            let client = try Self.client(db, report.clientId)
            try Self.remove(db, client: client, now: context.now, kind: .report, id: report.publicId)
            report.editorial = .withdrawn
            report.publishedRevision = try Self.latest(db, EntityKey.of(.report, report.publicId))?.revision ?? 0
            report.updatedAt = context.now
            try report.update(db)
            try Self.log(db, context, client.workspaceId, "client", client.id.description, "report.withdraw")
            return report
        }
    }

    // MARK: Delivery

    /// - Parameter kinds: only operations of these kinds; nil sends everything due.
    public func dueOperations(for workspaceID: Workspace.ID, at now: Date, kinds: Set<WireKind>? = nil) throws
        -> [OutboxOperation]
    {
        try read { db in
            OutboxRules.due(
                try OutboxOperation.filter(
                    Column("workspaceId") == workspaceID && ["pending", "sending"].contains(Column("state"))
                ).fetchAll(db).filter { operation in
                    kinds.map { $0.contains { operation.entity.hasPrefix($0.rawValue + ":") } } ?? true
                }, at: now)
        }
    }

    /// Sends what is due, one operation at a time, in order. An operation is marked as being sent before
    /// the request and as acknowledged only after the server's answer, so a crash in between leaves it to
    /// be sent again with the same id, which the server answers without applying it twice. The run stops
    /// at the first operation the server does not answer: later ones may depend on it.
    /// - Parameter kinds: only operations of these kinds, as Settings does for access while Clients is off.
    public func deliverOutbox(
        for workspaceID: Workspace.ID, using transport: any PortalTransport, kinds: Set<WireKind>? = nil,
        now: @Sendable () -> Date = { Date() }
    ) async -> DeliveryReport {
        var report = DeliveryReport()
        guard let due = try? dueOperations(for: workspaceID, at: now(), kinds: kinds) else { return report }
        for candidate in due {
            guard let operation = try? beginSending(candidate.id) else { continue }
            do throws(PortalTransportError) {
                let sent = Self.wire(of: operation)
                // A report's copies go first: the portal refuses a report that lists a file it does not hold.
                // Uploading again what it holds is answered without change, so a retry or a reconcile is safe.
                if let sent, case .report(let payload) = sent.payload, let refs = payload.attachments {
                    guard let uploads = uploads(for: refs, clientId: sent.clientId, reportId: sent.id) else {
                        throw PortalTransportError.rejected("attachment_missing")
                    }
                    for (attachment, data) in uploads { try await transport.upload(attachment, data: data) }
                }
                let ack = try await transport.send(operation.body)
                guard ack.operationId == operation.id.description, ack.revision == operation.revision,
                    ack.id == sent?.id, ack.kind == sent?.kind
                else { throw PortalTransportError.rejected("ack") }
                // The token of an invitation leaves the Mac once: it is not kept after the server has it.
                var scrubbed: Data?
                if case .invitation(let invitation) = sent?.payload {
                    if let base = transport.baseURL {
                        report.inviteURLs[invitation.membershipId] =
                            base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                            + PortalWire.invitationPath + invitation.token
                    }
                    scrubbed = Data()
                }
                try? settle(
                    operation.id, state: .acked, error: nil, nextAttemptAt: now(), ackedAt: now(), body: scrubbed)
                report.acknowledged += 1
            } catch {
                switch error {
                case .unreachable, .unauthorized:
                    let wait = OutboxRules.delay(afterAttempts: operation.attempts)
                    try? settle(
                        operation.id, state: .pending, error: error == .unauthorized ? "unauthorized" : "unreachable",
                        nextAttemptAt: now().addingTimeInterval(wait), ackedAt: nil)
                    report.retrying += 1
                    report.stoppedBy = error
                    return report
                case .stale:
                    try? settle(operation.id, state: .superseded, error: "stale", nextAttemptAt: now(), ackedAt: nil)
                case .rejected(let reason):
                    try? settle(
                        operation.id, state: .failed, error: "rejected:\(reason)", nextAttemptAt: now(), ackedAt: nil)
                    report.failed += 1
                }
            }
        }
        return report
    }

    /// Marks an operation as being sent and counts the attempt. Nil when it is no longer owed.
    func beginSending(_ id: OutboxOperation.ID) throws -> OutboxOperation? {
        try write("outbox.send") { db in
            guard var operation = try OutboxOperation.fetchOne(db, id: id), operation.isOpen else { return nil }
            operation.state = .sending
            operation.attempts += 1
            try operation.update(db)
            return operation
        }
    }

    func settle(
        _ id: OutboxOperation.ID, state: OutboxOperation.State, error: String?, nextAttemptAt: Date, ackedAt: Date?,
        body: Data? = nil
    ) throws {
        try write("outbox.settle") { db in
            // Canceled while the request was in flight: the answer changes nothing.
            guard var operation = try OutboxOperation.fetchOne(db, id: id), operation.state == .sending else { return }
            operation.state = state
            operation.lastError = error
            operation.nextAttemptAt = nextAttemptAt
            operation.ackedAt = ackedAt
            if let body { operation.body = body }
            try operation.update(db)
        }
    }

    /// After the server was restored from a backup: queues again, with new operation ids and the same
    /// revisions, the current state of everything the server had confirmed, so a restored copy cannot bring
    /// back a revoked access or withdrawn content. Removals go first. Invitations are not sent again:
    /// inviting is always an explicit act.
    /// - Parameter server: what the server says it holds (`GET /api/v1/state`). Entities it already holds at
    ///   the same revision are skipped; without it, everything confirmed is sent again.
    /// - Returns: how many operations were queued.
    @discardableResult
    public func reconcile(for workspaceID: Workspace.ID, server: WireState? = nil, context: ChangeContext) throws
        -> Int
    {
        try write("outbox.reconcile") { db in
            let standing = try OutboxOperation.filter(
                Column("workspaceId") == workspaceID && !["superseded", "failed"].contains(Column("state"))
            ).order(Column("sequence")).fetchAll(db)
            var latest: [String: OutboxOperation] = [:]
            for operation in standing {
                if let known = latest[operation.entity],
                    (known.revision, known.sequence) > (operation.revision, operation.sequence)
                {
                    continue
                }
                latest[operation.entity] = operation
            }
            var held: [String: Int] = [:]
            for client in server?.clients ?? [] { held[EntityKey.of(.client, client.id)] = client.revision }
            for entity in server?.entities ?? [] { held["\(entity.kind):\(entity.id)"] = entity.revision }
            for member in server?.memberships ?? [] { held[EntityKey.of(.membership, member.id)] = member.revision }
            var queued = 0
            for operation in latest.values.sorted(by: { $0.sequence < $1.sequence })
            where operation.state == .acked && operation.type != .invite {
                if let revision = held[operation.entity], revision >= operation.revision { continue }
                guard let wire = Self.wire(of: operation),
                    let client = try ClientOrganization.fetchOne(db, id: operation.clientId)
                else { continue }
                try Self.enqueue(
                    db, client: client, now: context.now, type: operation.type, entity: operation.entity, wire)
                queued += 1
            }
            try Self.log(db, context, workspaceID, "portal", workspaceID.description, "portal.reconcile")
            return queued
        }
    }
}
