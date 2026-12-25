import Foundation
import GRDB
import ShizumiCore

/// What one ingestion did, in counts. A replay reports everything as unchanged.
public struct IngestResult: Equatable, Sendable {
    public var new = 0
    public var updated = 0
    public var unchanged = 0
    public var proposed = 0
    /// Proposals a rule applied by itself.
    public var applied = 0

    public init() {}
}

/// One repository a sync should read, and how much of it.
public struct SyncTarget: Equatable, Sendable {
    public var repository: ExternalRepository
    public var branches: [String]
    /// Empty reads the whole repository.
    public var paths: [String]
    /// Some binding excludes paths, so the files of each commit must be read to apply it.
    public var needsFiles = false
}

/// Persistence of the GitHub integration. Everything GitHub says enters through `reconcile` and
/// `ingest`; both check access again inside the transaction, and nothing here ever writes to GitHub.
extension AppDatabase {
    // MARK: Read

    public func github(for workspaceID: Workspace.ID) throws -> GitHubSnapshot {
        try read { db in try Self.github(db, workspaceID) }
    }

    @MainActor
    public func observeGitHub(
        for workspaceID: Workspace.ID, onError: @escaping @MainActor (any Error) -> Void,
        onChange: @escaping @MainActor (GitHubSnapshot) -> Void
    ) -> ObservationToken {
        let observation = ValueObservation.tracking { db in try Self.github(db, workspaceID) }.removeDuplicates()
        return ObservationToken(
            observation.start(in: writer, scheduling: .immediate, onError: onError, onChange: onChange))
    }

    /// How many recent pieces of evidence the screens load.
    /// A fixed window.
    static let evidenceWindow = 500

    static func github(_ db: Database, _ workspaceID: Workspace.ID) throws -> GitHubSnapshot {
        let workspace = Column("workspaceId") == workspaceID
        var snapshot = GitHubSnapshot()
        snapshot.connections = try IntegrationConnection.filter(workspace).order(Column("createdAt")).fetchAll(db)
        snapshot.grants = try InstallationGrant.fetchAll(
            db,
            sql: """
                SELECT g.* FROM installationGrant g JOIN integrationConnection c ON c.id = g.connectionId
                WHERE c.workspaceId = ? ORDER BY g.ownerLogin COLLATE NOCASE
                """, arguments: [workspaceID])
        snapshot.repositories = try ExternalRepository.filter(workspace)
            .order(Column("fullName").collating(.nocase)).fetchAll(db)
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT a.repositoryId, a.grantId FROM repositoryAccess a
                JOIN externalRepository r ON r.id = a.repositoryId WHERE r.workspaceId = ?
                """, arguments: [workspaceID])
        {
            snapshot.access[row["repositoryId"], default: []].append(row["grantId"])
        }
        snapshot.bindings = try RepositoryBinding.fetchAll(
            db,
            sql: """
                SELECT b.* FROM repositoryBinding b JOIN externalRepository r ON r.id = b.repositoryId
                WHERE r.workspaceId = ? ORDER BY b.createdAt
                """, arguments: [workspaceID])
        snapshot.identities = try DeveloperIdentity.filter(workspace).order(Column("createdAt")).fetchAll(db)
        snapshot.rules = try AutomationRule.fetchAll(
            db,
            sql: """
                SELECT a.* FROM automationRule a JOIN project p ON p.id = a.projectId
                WHERE p.workspaceId = ? ORDER BY a.createdAt
                """, arguments: [workspaceID])
        snapshot.projects = try Project.filter(workspace)
            .order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll(db)
        for project in snapshot.projects {
            if let stored = try policy(db, project.id, stored: true) { snapshot.policies[project.id] = stored }
        }
        snapshot.evidence = try Evidence.fetchAll(
            db,
            sql: """
                SELECT e.* FROM evidence e JOIN externalRepository r ON r.id = e.repositoryId
                WHERE e.workspaceId = ? AND r.isAccessible ORDER BY e.occurredAt DESC, e.id LIMIT ?
                """, arguments: [workspaceID, evidenceWindow])
        snapshot.links = try EvidenceLink.fetchAll(
            db,
            sql: """
                SELECT l.* FROM evidenceLink l JOIN evidence e ON e.id = l.evidenceId
                JOIN externalRepository r ON r.id = e.repositoryId
                WHERE e.workspaceId = ? AND r.isAccessible
                """, arguments: [workspaceID])
        snapshot.proposals = try StatusProposal.fetchAll(
            db,
            sql: """
                SELECT * FROM statusProposal WHERE workspaceId = ? AND state = 'pending'
                UNION ALL
                SELECT * FROM (SELECT * FROM statusProposal WHERE workspaceId = ? AND state IN ('applied', 'rejected', 'undone')
                    ORDER BY decidedAt DESC LIMIT 50)
                """, arguments: [workspaceID, workspaceID]
        ).sorted { ($1.createdAt, $1.id.description) < ($0.createdAt, $0.id.description) }
        for (projectID, evaluation) in try evaluations(db, workspaceID) { snapshot.evaluations[projectID] = evaluation }
        snapshot.shadowVerdicts = try StatusProposal.fetchAll(
            db, sql: "SELECT * FROM statusProposal WHERE workspaceId = ? AND \(shadowVerdict) ORDER BY createdAt DESC",
            arguments: [workspaceID])
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT l.projectId, c.id, c.name FROM clientProjectLink l
                JOIN clientOrganization c ON c.id = l.clientId WHERE c.workspaceId = ?
                """, arguments: [workspaceID])
        {
            snapshot.projectClients[row["projectId"]] = row["id"]
            snapshot.clientNames[row["id"]] = row["name"]
        }
        let taskIDs = Set(
            snapshot.links.map(\.taskId) + snapshot.proposals.map(\.taskId) + snapshot.shadowVerdicts.map(\.taskId))
        for task in try TaskItem.filter(ids: taskIDs).fetchAll(db) {
            snapshot.tasks[task.id] = GitHubTaskRef(
                id: task.id, number: task.number, title: task.title, projectId: task.projectId)
        }
        return snapshot
    }

    static func policyKey(_ projectID: Project.ID) -> String { "github.policy.\(projectID)" }

    /// The labelled set of automatic conclusion: conclusions proposed while automatic conclusion was on, whether it
    /// would have concluded or abstained. Withdrawn ones never stood, so they stay out.
    static let shadowVerdict = """
        kind = 'conclude' AND state NOT IN ('superseded', 'canceled')
            AND json_extract(policy, '$.autoConclusion') IN ('shadow', 'active')
        """

    /// Agreement of the shadow verdicts with the person, by project. A conclusion the person applied
    /// agrees; one rejected, or applied and then undone, disagrees.
    static func evaluations(_ db: Database, _ workspaceID: Workspace.ID, project: Project.ID? = nil) throws
        -> [Project.ID: AutoConclusionEvaluation]
    {
        var result: [Project.ID: AutoConclusionEvaluation] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT t.projectId, SUM(p.state = 'applied' AND p.decidedBy = 'user') AS agreed,
                    SUM(p.state IN ('rejected', 'undone')) AS disagreed
                FROM statusProposal p JOIN task t ON t.id = p.taskId
                WHERE p.workspaceId = ? AND p.wouldAutoConclude AND t.projectId IS NOT NULL
                    AND (? IS NULL OR t.projectId = ?)
                GROUP BY t.projectId
                """, arguments: [workspaceID, project, project])
        {
            result[row["projectId"]] = AutoConclusionEvaluation(agreed: row["agreed"], disagreed: row["disagreed"])
        }
        return result
    }

    /// The policy of a project. With `stored`, nil when the person never changed it.
    static func policy(_ db: Database, _ projectID: Project.ID, stored: Bool = false) throws -> ProjectGitHubPolicy? {
        let json = try String.fetchOne(
            db,
            sql: """
                SELECT s.value FROM setting s JOIN project p ON p.workspaceId = s.workspaceId
                WHERE p.id = ? AND s.key = ?
                """, arguments: [projectID, policyKey(projectID)])
        let decoded = json.flatMap { try? JSONDecoder().decode(ProjectGitHubPolicy.self, from: Data($0.utf8)) }
        return decoded ?? (stored ? nil : ProjectGitHubPolicy())
    }

    /// Whether something may be read or applied for the repository right now: an active grant of an
    /// active connection reaches it, or it is a local repository, which needs no grant. An expired token
    /// keeps what was read visible but stops this.
    static func isLive(_ db: Database, _ repositoryID: ExternalRepository.ID) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(SELECT 1 FROM externalRepository WHERE id = ?1 AND host = ?2)
                OR EXISTS(SELECT 1 FROM repositoryAccess a
                    JOIN installationGrant g ON g.id = a.grantId
                    JOIN integrationConnection c ON c.id = g.connectionId
                    WHERE a.repositoryId = ?1 AND g.status = 'active' AND c.status = 'active')
                """, arguments: [repositoryID, ExternalRepository.localHost]) ?? false
    }

    /// The repositories a sync of this connection reads: monitored, reachable through it, and serving
    /// at least one project.
    public func syncTargets(for connectionID: IntegrationConnection.ID) throws -> [SyncTarget] {
        try read { db in
            let repositories = try ExternalRepository.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT r.* FROM externalRepository r
                    JOIN repositoryAccess a ON a.repositoryId = r.id
                    JOIN installationGrant g ON g.id = a.grantId
                    WHERE g.connectionId = ? AND g.status = 'active' AND r.isMonitored
                    ORDER BY r.fullName
                    """, arguments: [connectionID])
            return try repositories.compactMap { try Self.target(db, $0) }
        }
    }

    /// What to read of a repository for the projects it serves. Nil when it serves none.
    static func target(_ db: Database, _ repository: ExternalRepository) throws -> SyncTarget? {
        let bindings = try RepositoryBinding.filter(Column("repositoryId") == repository.id).fetchAll(db)
        guard !bindings.isEmpty else { return nil }
        let branches = Set(bindings.flatMap { $0.branches.isEmpty ? [repository.defaultBranch] : $0.branches })
        // One binding without paths reads everything, so the others' paths stop mattering.
        let paths =
            bindings.contains { $0.includePaths.isEmpty } ? [] : Set(bindings.flatMap(\.includePaths)).sorted()
        return SyncTarget(
            repository: repository, branches: branches.sorted(), paths: paths,
            needsFiles: bindings.contains { !$0.excludePaths.isEmpty })
    }

    // MARK: Connections

    /// Records an authenticated account and what it reaches. A token that can write is refused here,
    /// before anything about it is stored. Connecting the same account again reactivates it.
    public func saveConnection(
        _ access: RemoteAccess, method: IntegrationConnection.Method, host: String = "github.com",
        in workspaceID: Workspace.ID, context: ChangeContext
    ) throws -> IntegrationConnection {
        guard access.excessiveScopes.isEmpty else { throw GitHubError.excessiveScope(access.excessiveScopes) }
        return try write("github.connect") { db in
            var connection =
                try IntegrationConnection
                .filter(
                    Column("workspaceId") == workspaceID && Column("host") == host
                        && Column("externalUserId") == access.userId
                )
                .fetchOne(db)
                ?? IntegrationConnection(
                    workspaceId: workspaceID, host: host, externalUserId: access.userId, login: access.login,
                    method: method, createdAt: context.now)
            connection.method = method
            connection.status = .active
            try connection.save(db)
            // The account GitHub authenticated is the person's, verified by that authentication.
            let known = try DeveloperIdentity.filter(
                Column("workspaceId") == workspaceID && Column("externalUserId") == access.userId
            ).fetchCount(db)
            if known == 0 {
                try DeveloperIdentity(
                    workspaceId: workspaceID, externalUserId: access.userId, login: access.login,
                    verification: .account, createdAt: context.now
                ).insert(db)
            }
            try Self.log(db, context, workspaceID, "github.connection", connection.id.description, "github.connect")
            try Self.reconcile(db, &connection, with: access, context: context)
            return connection
        }
    }

    /// Brings grants and repositories in line with what GitHub says now (reconcile on open).
    public func reconcile(
        _ connectionID: IntegrationConnection.ID, with access: RemoteAccess, context: ChangeContext
    ) throws {
        guard access.excessiveScopes.isEmpty else { throw GitHubError.excessiveScope(access.excessiveScopes) }
        try write("github.reconcile") { db in
            guard var connection = try IntegrationConnection.fetchOne(db, id: connectionID) else {
                throw GitHubError.connectionNotFound
            }
            try Self.reconcile(db, &connection, with: access, context: context)
        }
    }

    static func reconcile(
        _ db: Database, _ connection: inout IntegrationConnection, with access: RemoteAccess, context: ChangeContext
    ) throws {
        // The token must still belong to the account this connection was made for.
        guard access.userId == connection.externalUserId else { throw GitHubError.identityMismatch }
        guard connection.status != .revoked else { throw GitHubError.notAuthorized }
        connection.login = access.login
        connection.grantedScopes = access.scopes ?? []
        connection.status = .active
        connection.lastError = nil
        connection.version += 1
        try connection.update(db)

        let stored = try InstallationGrant.filter(Column("connectionId") == connection.id).fetchAll(db)
        var seen: Set<InstallationGrant.ID> = []
        for remote in access.grants {
            var grant =
                stored.first { $0.ownerAccountId == remote.ownerAccountId }
                ?? InstallationGrant(
                    connectionId: connection.id, ownerAccountId: remote.ownerAccountId, ownerLogin: remote.ownerLogin,
                    ownerType: remote.ownerType, createdAt: context.now)
            grant.installationId = remote.installationId
            grant.ownerLogin = remote.ownerLogin
            grant.ownerType = remote.ownerType
            grant.status = remote.status
            grant.permissions = remote.permissions
            grant.updatedAt = context.now
            try grant.save(db)
            seen.insert(grant.id)

            try db.execute(sql: "DELETE FROM repositoryAccess WHERE grantId = ?", arguments: [grant.id])
            for found in remote.repositories {
                // Matched by GitHub's ID: a rename or a transfer keeps the row, the bindings and the evidence.
                var repository =
                    try ExternalRepository
                    .filter(
                        Column("workspaceId") == connection.workspaceId && Column("host") == connection.host
                            && Column("externalId") == found.externalId
                    )
                    .fetchOne(db)
                    ?? ExternalRepository(
                        workspaceId: connection.workspaceId, host: connection.host, externalId: found.externalId,
                        fullName: found.fullName, ownerAccountId: found.ownerAccountId, isPrivate: found.isPrivate,
                        defaultBranch: found.defaultBranch, createdAt: context.now)
                if repository.fullName != found.fullName {
                    let diff = try json(["fullName": [repository.fullName, found.fullName]])
                    try log(
                        db, context, connection.workspaceId, "github.repository", repository.id.description,
                        "github.repository.rename", diff: diff)
                }
                repository.fullName = found.fullName
                repository.ownerAccountId = found.ownerAccountId
                repository.isPrivate = found.isPrivate
                repository.defaultBranch = found.defaultBranch
                try repository.save(db)
                try db.execute(
                    sql: "INSERT OR IGNORE INTO repositoryAccess (repositoryId, grantId) VALUES (?, ?)",
                    arguments: [repository.id, grant.id])
            }
        }
        // A grant GitHub no longer lists was removed there: it stops giving access here.
        for var gone in stored where !seen.contains(gone.id) && gone.status != .revoked {
            gone.status = .revoked
            gone.updatedAt = context.now
            try gone.update(db)
            try db.execute(sql: "DELETE FROM repositoryAccess WHERE grantId = ?", arguments: [gone.id])
        }
        try refreshAccess(db, connection.workspaceId, context: context)
    }

    /// Recomputes which repositories are reachable and withdraws pending proposals that lost their evidence.
    static func refreshAccess(_ db: Database, _ workspaceID: Workspace.ID, context: ChangeContext) throws {
        try db.execute(
            sql: """
                UPDATE externalRepository SET isAccessible = EXISTS(SELECT 1 FROM repositoryAccess a
                    JOIN installationGrant g ON g.id = a.grantId
                    JOIN integrationConnection c ON c.id = g.connectionId
                    WHERE a.repositoryId = externalRepository.id AND g.status = 'active'
                        AND c.status IN ('active', 'needsReconnect'))
                WHERE workspaceId = ? AND host <> ?
                """, arguments: [workspaceID, ExternalRepository.localHost])
        let pending = try TaskItem.ID.fetchSet(
            db, sql: "SELECT DISTINCT taskId FROM statusProposal WHERE workspaceId = ? AND state = 'pending'",
            arguments: [workspaceID])
        _ = try refreshProposals(db, for: pending, context: context, stale: .canceled, proposes: false)
    }

    /// Records why a connection stopped: token expired, rate limit, an error. Never presumes success.
    public func markConnection(
        _ id: IntegrationConnection.ID, status: IntegrationConnection.Status? = nil, error: String?,
        rateLimitedUntil: Date? = nil, syncedAt: Date? = nil, context: ChangeContext
    ) throws {
        try write("github.connection.mark") { db in
            guard var connection = try IntegrationConnection.fetchOne(db, id: id) else {
                throw GitHubError.connectionNotFound
            }
            if let status, connection.status != .revoked { connection.status = status }
            connection.lastError = error
            connection.rateLimitedUntil = rateLimitedUntil
            if let syncedAt { connection.lastSyncAt = syncedAt }
            try connection.update(db)
            if status != nil { try Self.refreshAccess(db, connection.workspaceId, context: context) }
        }
    }

    public func renameConnection(_ id: IntegrationConnection.ID, to nickname: String) throws {
        let nickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        try write("github.connection.rename") { db in
            guard var connection = try IntegrationConnection.fetchOne(db, id: id) else {
                throw GitHubError.connectionNotFound
            }
            connection.nickname = nickname.isEmpty ? connection.login : nickname
            try connection.update(db)
        }
    }

    /// What disconnecting would take away, to be shown before it is done.
    public func disconnectImpact(_ id: IntegrationConnection.ID) throws -> (repositories: Int, projects: Int) {
        try read { db in
            // Repositories that only this connection reaches.
            let only = """
                SELECT r.id FROM externalRepository r WHERE r.isAccessible
                AND EXISTS(SELECT 1 FROM repositoryAccess a JOIN installationGrant g ON g.id = a.grantId
                    WHERE a.repositoryId = r.id AND g.connectionId = ?1)
                AND NOT EXISTS(SELECT 1 FROM repositoryAccess a JOIN installationGrant g ON g.id = a.grantId
                    JOIN integrationConnection c ON c.id = g.connectionId
                    WHERE a.repositoryId = r.id AND g.connectionId <> ?1 AND g.status = 'active'
                        AND c.status IN ('active', 'needsReconnect'))
                """
            let repositories = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM (\(only))", arguments: [id]) ?? 0
            let projects =
                try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(DISTINCT projectId) FROM repositoryBinding WHERE repositoryId IN (\(only))",
                    arguments: [id]) ?? 0
            return (repositories, projects)
        }
    }

    /// Ends a connection of this workspace. Its grants stop giving access, reads for its repositories are
    /// refused from now on and pending proposals that depended on them are withdrawn. Other connections
    /// are untouched, and nothing is uninstalled at GitHub. Returns the Keychain item to delete.
    @discardableResult
    public func disconnect(_ id: IntegrationConnection.ID, context: ChangeContext) throws -> String {
        try write("github.disconnect") { db in
            guard var connection = try IntegrationConnection.fetchOne(db, id: id) else {
                throw GitHubError.connectionNotFound
            }
            connection.status = .revoked
            connection.lastError = nil
            connection.version += 1
            try connection.update(db)
            try db.execute(
                sql: "UPDATE installationGrant SET status = 'revoked', updatedAt = ? WHERE connectionId = ?",
                arguments: [context.now, id])
            try Self.log(db, context, connection.workspaceId, "github.connection", id.description, "github.disconnect")
            try Self.refreshAccess(db, connection.workspaceId, context: context)
            return connection.credentialRef
        }
    }

    public func setMonitored(_ repositoryID: ExternalRepository.ID, _ isMonitored: Bool) throws {
        try write("github.repository.monitor") { db in
            guard var repository = try ExternalRepository.fetchOne(db, id: repositoryID) else {
                throw GitHubError.repositoryNotFound
            }
            repository.isMonitored = isMonitored
            try repository.update(db)
        }
    }

    public func noteSyncFailure(_ repositoryID: ExternalRepository.ID, _ message: String) throws {
        try write("github.repository.error") { db in
            try db.execute(
                sql: "UPDATE externalRepository SET lastError = ? WHERE id = ?", arguments: [message, repositoryID])
        }
    }

    // MARK: Project integrations

    /// Links a repository to a project, or changes which branches and paths are read for it.
    @discardableResult
    public func saveBinding(_ binding: RepositoryBinding, context: ChangeContext) throws -> RepositoryBinding {
        try write("github.binding.save") { db in
            guard var repository = try ExternalRepository.fetchOne(db, id: binding.repositoryId) else {
                throw GitHubError.repositoryNotFound
            }
            let project = try Self.project(db, binding.projectId)
            // A project only reads repositories of its own workspace, and only reachable ones.
            guard repository.workspaceId == project.workspaceId, repository.isAccessible else {
                throw GitHubError.notAuthorized
            }
            var binding = binding
            binding.branches = Self.cleaned(binding.branches)
            binding.targetBranches = Self.cleaned(binding.targetBranches)
            binding.includePaths = Self.cleaned(binding.includePaths)
            binding.excludePaths = Self.cleaned(binding.excludePaths)
            if let old = try RepositoryBinding.filter(
                Column("repositoryId") == binding.repositoryId && Column("projectId") == binding.projectId
            ).fetchOne(db) {
                binding.id = old.id
                binding.createdAt = old.createdAt
                binding.version = old.version + 1
            }
            try binding.save(db)
            // Choosing a repository for a project is choosing to read it.
            repository.isMonitored = true
            try repository.update(db)
            try Self.log(
                db, context, project.workspaceId, "project", project.id.description, "github.binding.save",
                diff: try Self.json(["repository": [nil, repository.fullName]]))
            try Self.relink(db, repository, context: context)
            return binding
        }
    }

    public func removeBinding(_ id: RepositoryBinding.ID, context: ChangeContext) throws {
        try write("github.binding.remove") { db in
            guard let binding = try RepositoryBinding.fetchOne(db, id: id),
                let repository = try ExternalRepository.fetchOne(db, id: binding.repositoryId)
            else { throw GitHubError.bindingNotFound }
            try binding.delete(db)
            try Self.log(
                db, context, repository.workspaceId, "project", binding.projectId.description,
                "github.binding.remove", diff: try Self.json(["repository": [repository.fullName, nil]]))
            try Self.relink(db, repository, context: context)
        }
    }

    public func savePolicy(_ policy: ProjectGitHubPolicy, for projectID: Project.ID, context: ChangeContext) throws {
        try write("github.policy.save") { db in
            let project = try Self.project(db, projectID)
            let old = try Self.policy(db, projectID) ?? ProjectGitHubPolicy()
            guard old != policy else { return }
            if policy.autoConclusion == .active, old.autoConclusion != .active {
                let evaluation = try Self.evaluations(db, project.workspaceId, project: projectID)[projectID]
                guard evaluation?.allowsActivation == true else { throw GitHubError.autoConclusionNotEvaluated }
            }
            let json = String(decoding: try JSONEncoder().encode(policy), as: UTF8.self)
            try SettingRecord(workspaceId: project.workspaceId, key: Self.policyKey(projectID), value: json).save(db)
            try Self.log(
                db, context, project.workspaceId, "project", projectID.description, "github.policy.save",
                diff: try Self.json([
                    "mode": [old.mode.rawValue, policy.mode.rawValue],
                    "autoConclusion": [old.autoConclusion.rawValue, policy.autoConclusion.rawValue],
                ]))
            // Turning the integration off for a project stops its links; turning it on brings them back.
            for repository in try ExternalRepository.fetchAll(
                db,
                sql: """
                    SELECT r.* FROM externalRepository r JOIN repositoryBinding b ON b.repositoryId = r.id
                    WHERE b.projectId = ?
                    """, arguments: [projectID])
            {
                try Self.relink(db, repository, context: context)
            }
        }
    }

    static func cleaned(_ values: [String]) -> [String] {
        var seen: [String] = []
        for value in values.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        where !value.isEmpty && !seen.contains(value) {
            seen.append(value)
        }
        return seen
    }

    // MARK: Identities

    @discardableResult
    public func saveIdentity(_ identity: DeveloperIdentity, context: ChangeContext) throws -> DeveloperIdentity {
        var identity = identity
        identity.emailAlias = identity.emailAlias?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if identity.emailAlias?.isEmpty == true { identity.emailAlias = nil }
        guard identity.externalUserId != nil || identity.emailAlias != nil else { throw GitHubError.emptyIdentity }
        return try write("github.identity.save") { [identity] db in
            try identity.save(db)
            // The log says which kind of identity changed, never the address.
            try Self.log(
                db, context, identity.workspaceId, "github.identity", identity.id.description, "github.identity.save",
                diff: try Self.json(["verification": [nil, identity.verification.rawValue]]))
            try Self.reattribute(db, identity.workspaceId)
            return identity
        }
    }

    public func removeIdentity(_ id: DeveloperIdentity.ID, context: ChangeContext) throws {
        try write("github.identity.remove") { db in
            guard let identity = try DeveloperIdentity.fetchOne(db, id: id) else { return }
            try identity.delete(db)
            try Self.log(
                db, context, identity.workspaceId, "github.identity", id.description, "github.identity.remove")
            try Self.reattribute(db, identity.workspaceId)
        }
    }

    /// The person says whose work a piece of evidence is. Git is not rewritten; the correction is logged
    /// and survives later reads.
    public func correctAttribution(_ id: Evidence.ID, to attribution: Attribution, context: ChangeContext) throws {
        try write("github.attribution.correct") { db in
            guard var evidence = try Evidence.fetchOne(db, id: id) else { throw GitHubError.evidenceNotFound }
            guard evidence.attribution != attribution else { return }
            let diff = try Self.json(["attribution": [evidence.attribution.rawValue, attribution.rawValue]])
            evidence.attribution = attribution
            evidence.attributionBasis = .corrected
            try evidence.update(db)
            try Self.log(
                db, context, evidence.workspaceId, "github.evidence", id.description, "github.attribution.correct",
                diff: diff)
        }
    }

    /// Identities that count for a repository: those of the workspace and those scoped to a project it serves.
    static func identities(_ db: Database, for repository: ExternalRepository) throws -> [DeveloperIdentity] {
        try DeveloperIdentity.fetchAll(
            db,
            sql: """
                SELECT i.* FROM developerIdentity i WHERE i.workspaceId = ? AND (i.projectId IS NULL
                    OR EXISTS(SELECT 1 FROM repositoryBinding b WHERE b.repositoryId = ? AND b.projectId = i.projectId))
                """, arguments: [repository.workspaceId, repository.id])
    }

    static func reattribute(_ db: Database, _ workspaceID: Workspace.ID) throws {
        for repository in try ExternalRepository.filter(Column("workspaceId") == workspaceID).fetchAll(db) {
            let identities = try identities(db, for: repository)
            for var evidence in try Evidence.filter(Column("repositoryId") == repository.id).fetchAll(db) {
                let (attribution, basis) = AttributionRules.reclassified(evidence, identities: identities)
                guard attribution != evidence.attribution || basis != evidence.attributionBasis else { continue }
                evidence.attribution = attribution
                evidence.attributionBasis = basis
                try evidence.update(db)
            }
        }
    }

    // MARK: Ingestion

    /// Stores one read of a repository as evidence, links it to tasks by explicit reference and computes
    /// proposals. Idempotent: the same read twice, or an older read after a newer one, changes nothing.
    /// - Parameter deliveryID: the webhook delivery of the connected mode. Reads of the local mode have none.
    @discardableResult
    public func ingest(
        _ batch: RemoteBatch, into repositoryID: ExternalRepository.ID, deliveryID: String? = nil, now: Date
    ) throws -> IngestResult {
        let context = ChangeContext(now: now, actor: .automation, source: "github")
        return try write("github.ingest") { db in
            guard var repository = try ExternalRepository.fetchOne(db, id: repositoryID) else {
                throw GitHubError.repositoryNotFound
            }
            // Checked again inside the transaction: a read that was on its way when access was revoked is dropped.
            guard repository.isMonitored, try Self.isLive(db, repositoryID) else { throw GitHubError.notAuthorized }
            var result = IngestResult()
            if let deliveryID {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO githubDelivery (source, deliveryId, receivedAt) VALUES (?, ?, ?)",
                    arguments: [repository.host, deliveryID, now])
                if db.changesCount == 0 { return result }
            }
            let identities = try Self.identities(db, for: repository)
            // A commit no project reads by its paths is not stored at all, in either mode.
            // Decided per repository; a commit read for one project also links in another project of
            // the same repository that excludes its paths.
            let bindings = try RepositoryBinding.filter(Column("repositoryId") == repositoryID).fetchAll(db)
            var batch = batch
            batch.commits = batch.commits.filter { commit in
                bindings.isEmpty || bindings.contains { $0.readsFiles(commit.files) }
            }
            var changed: [Evidence] = []
            for incoming in EvidenceBuilder.evidence(from: batch, repository: repository, identities: identities) {
                var stored = try Evidence.filter(
                    Column("repositoryId") == repositoryID && Column("kind") == incoming.kind.rawValue
                        && Column("externalId") == incoming.externalId
                ).fetchOne(db)
                // One commit is one piece of evidence, whether read from a local clone or from GitHub.
                if stored == nil, incoming.kind == .commit,
                    let other = try Self.sameCommit(db, incoming, besides: repository)
                {
                    if repository.isLocal {
                        result.unchanged += 1
                        continue
                    }
                    // GitHub takes over a commit read locally first: same row, so its links and proposals stay.
                    stored = other
                }
                guard let merged = EvidenceBuilder.merged(stored: stored, incoming: incoming) else {
                    result.unchanged += 1
                    continue
                }
                try merged.save(db)
                if stored == nil { result.new += 1 } else { result.updated += 1 }
                changed.append(merged)
            }
            let tasks = try Self.link(db, changed, in: repository, now: now)
            let outcome = try Self.refreshProposals(db, for: tasks, context: context, stale: .superseded)
            result.proposed = outcome.proposed
            result.applied = outcome.applied
            // A delivery of the connected mode is not a read of the repository: the local read keeps its window.
            if deliveryID == nil {
                repository.lastSyncAt = batch.readAt
                repository.syncCursor = batch.readAt
                repository.lastError = nil
                try repository.update(db)
            }
            return result
        }
    }

    /// The commit stored for another repository of the workspace: any other one for a local read, only a
    /// local one for a GitHub read (two GitHub repositories, a fork for instance, each keep their own).
    static func sameCommit(_ db: Database, _ commit: Evidence, besides repository: ExternalRepository) throws
        -> Evidence?
    {
        try Evidence.fetchOne(
            db,
            sql: """
                SELECT e.* FROM evidence e JOIN externalRepository r ON r.id = e.repositoryId
                WHERE e.workspaceId = ? AND e.kind = 'commit' AND e.externalId = ? AND e.repositoryId <> ?
                AND (? OR r.host = ?) LIMIT 1
                """,
            arguments: [
                commit.workspaceId, commit.externalId, repository.id, repository.isLocal, ExternalRepository.localHost,
            ])
    }

    // MARK: Connected mode

    /// What the connected service should monitor: repositories read here, serving a project, reachable
    /// through an active installation. A token without installation (fine-grained token) has none to name.
    public func connectedRepositories(in workspaceID: Workspace.ID) throws -> [ConnectedRepository] {
        try read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT r.externalId, MIN(g.installationId) AS installationId, r.fullName FROM externalRepository r
                    JOIN repositoryAccess a ON a.repositoryId = r.id
                    JOIN installationGrant g ON g.id = a.grantId
                    JOIN integrationConnection c ON c.id = g.connectionId
                    WHERE r.workspaceId = ? AND r.isMonitored AND g.status = 'active' AND c.status = 'active'
                    AND g.installationId IS NOT NULL
                    AND EXISTS (SELECT 1 FROM repositoryBinding b WHERE b.repositoryId = r.id)
                    GROUP BY r.id ORDER BY r.fullName
                    """, arguments: [workspaceID]
            ).map {
                ConnectedRepository(
                    id: $0["externalId"], installationId: $0["installationId"], fullName: $0["fullName"])
            }
        }
    }

    /// Stores what the connected service saw, through the same rules as a local read. Evidence of a
    /// repository this workspace does not read, or no longer may read, is dropped.
    @discardableResult
    public func ingestConnected(_ items: [ConnectedEvidence], in workspaceID: Workspace.ID, now: Date) throws
        -> IngestResult
    {
        var total = IngestResult()
        for (externalID, group) in Dictionary(grouping: items, by: \.repositoryId) {
            let found = try read { db in
                try ExternalRepository.filter(
                    Column("workspaceId") == workspaceID && Column("externalId") == externalID
                ).fetchOne(db)
            }
            guard let repository = found, !repository.isLocal, let last = group.map(\.cursor).max() else { continue }
            // Reads every stored pull request, review and check of the repository.
            let stored = try read { db in
                try Evidence.filter(
                    Column("repositoryId") == repository.id
                        && [Evidence.Kind.pullRequest, .review, .checkRun].map(\.rawValue).contains(Column("kind"))
                ).fetchAll(db)
            }
            let batch = ConnectedBatch.make(from: group, stored: stored, readAt: now)
            do {
                let result = try ingest(
                    batch, into: repository.id, deliveryID: "connected:\(externalID):\(last)", now: now)
                total.new += result.new
                total.updated += result.updated
                total.unchanged += result.unchanged
                total.proposed += result.proposed
                total.applied += result.applied
            } catch GitHubError.notAuthorized {
                continue
            }
        }
        return total
    }

    /// Links evidence to the tasks it cites, when the task's project reads this repository. A citation of
    /// a task of another project links nothing: the evidence stays findable and unlinked. Returns every
    /// task whose links may have changed.
    static func link(_ db: Database, _ evidence: [Evidence], in repository: ExternalRepository, now: Date) throws
        -> Set<TaskItem.ID>
    {
        var affected: Set<TaskItem.ID> = []
        let bindings = try RepositoryBinding.filter(Column("repositoryId") == repository.id).fetchAll(db)
        for item in evidence {
            let before = try TaskItem.ID.fetchSet(
                db, sql: "SELECT taskId FROM evidenceLink WHERE evidenceId = ?", arguments: [item.id])
            affected.formUnion(before)
            try db.execute(
                sql: "DELETE FROM evidenceLink WHERE evidenceId = ? AND origin = 'reference'", arguments: [item.id])
            for number in item.taskNumbers {
                guard
                    let task = try TaskItem.filter(
                        Column("workspaceId") == repository.workspaceId && Column("number") == number
                    ).fetchOne(db), let projectID = task.projectId,
                    let binding = bindings.first(where: { $0.projectId == projectID }),
                    try policy(db, projectID)?.mode != .off
                else { continue }
                // A commit only counts on a branch the project reads.
                if item.kind == .commit,
                    !binding.readsBranch(item.branch ?? repository.defaultBranch, default: repository.defaultBranch)
                {
                    continue
                }
                try db.execute(
                    sql:
                        "INSERT OR IGNORE INTO evidenceLink (evidenceId, taskId, origin, createdAt) VALUES (?, ?, ?, ?)",
                    arguments: [item.id, task.id, EvidenceLink.Origin.reference.rawValue, now])
                affected.insert(task.id)
            }
            // A revert rarely cites a task; it belongs to the tasks of the commit it reverts.
            if let reverted = item.revertsSha {
                let tasks = try TaskItem.ID.fetchSet(
                    db,
                    sql: """
                        SELECT l.taskId FROM evidenceLink l JOIN evidence e ON e.id = l.evidenceId
                        WHERE e.repositoryId = ? AND e.kind = 'commit' AND e.id != ? AND e.sha LIKE ? || '%'
                        """, arguments: [repository.id, item.id, reverted])
                for task in tasks {
                    try db.execute(
                        sql:
                            "INSERT OR IGNORE INTO evidenceLink (evidenceId, taskId, origin, createdAt) VALUES (?, ?, ?, ?)",
                        arguments: [item.id, task, EvidenceLink.Origin.reference.rawValue, now])
                    affected.insert(task)
                }
            }
        }
        return affected
    }

    /// Recomputes the reference links of a whole repository, after its bindings or a project policy changed.
    static func relink(_ db: Database, _ repository: ExternalRepository, context: ChangeContext) throws {
        let evidence = try Evidence.filter(Column("repositoryId") == repository.id).fetchAll(db)
        let tasks = try link(db, evidence, in: repository, now: context.now)
        _ = try refreshProposals(db, for: tasks, context: context, stale: .superseded)
    }

    /// The person links a piece of evidence to a task by hand (manual link).
    public func linkEvidence(_ evidenceID: Evidence.ID, to taskID: TaskItem.ID, context: ChangeContext) throws {
        try write("github.evidence.link") { db in
            guard let evidence = try Evidence.fetchOne(db, id: evidenceID) else { throw GitHubError.evidenceNotFound }
            guard let task = try TaskItem.fetchOne(db, id: taskID) else { throw WorkError.taskNotFound }
            guard task.workspaceId == evidence.workspaceId else { throw GitHubError.notAuthorized }
            try EvidenceLink(evidenceId: evidenceID, taskId: taskID, origin: .manual, createdAt: context.now).save(db)
            try Self.log(db, context, task.workspaceId, "task", taskID.description, "github.evidence.link")
            _ = try Self.refreshProposals(db, for: [taskID], context: context, stale: .superseded)
        }
    }

    public func unlinkEvidence(_ evidenceID: Evidence.ID, from taskID: TaskItem.ID, context: ChangeContext) throws {
        try write("github.evidence.unlink") { db in
            try db.execute(
                sql: "DELETE FROM evidenceLink WHERE evidenceId = ? AND taskId = ?", arguments: [evidenceID, taskID])
            guard db.changesCount > 0, let task = try TaskItem.fetchOne(db, id: taskID) else { return }
            try Self.log(db, context, task.workspaceId, "task", taskID.description, "github.evidence.unlink")
            _ = try Self.refreshProposals(db, for: [taskID], context: context, stale: .superseded)
        }
    }

    // MARK: Proposals and automation

    /// Each task with what the status rules read about it. Only evidence of reachable repositories counts,
    /// and a reference only counts while the task's project reads the repository.
    static func contexts(_ db: Database, for taskIDs: Set<TaskItem.ID>) throws -> [TaskEvidenceContext] {
        try taskIDs.sorted { $0.description < $1.description }.compactMap { id in
            guard let task = try TaskItem.fetchOne(db, id: id),
                let column = try WorkflowColumn.fetchOne(db, id: task.columnId)
            else { return nil }
            let evidence = try Evidence.fetchAll(
                db,
                sql: """
                    SELECT e.* FROM evidence e JOIN evidenceLink l ON l.evidenceId = e.id
                    JOIN externalRepository r ON r.id = e.repositoryId
                    WHERE l.taskId = ? AND r.isAccessible AND (l.origin = 'manual' OR EXISTS(
                        SELECT 1 FROM repositoryBinding b WHERE b.repositoryId = e.repositoryId AND b.projectId = ?))
                    ORDER BY e.occurredAt, e.id
                    """, arguments: [id, task.projectId])
            var targets: [ExternalRepository.ID: [String]] = [:]
            if let projectID = task.projectId {
                for row in try Row.fetchAll(
                    db,
                    sql: """
                        SELECT b.*, r.defaultBranch FROM repositoryBinding b
                        JOIN externalRepository r ON r.id = b.repositoryId WHERE b.projectId = ?
                        """, arguments: [projectID])
                {
                    let binding = try RepositoryBinding(row: row)
                    targets[binding.repositoryId] =
                        binding.targetBranches.isEmpty ? [row["defaultBranch"]] : binding.targetBranches
                }
            }
            return TaskEvidenceContext(
                task: task, status: column.semanticStatus,
                isInReview: column.semanticStatus == .active && column.isReviewStage,
                unmetCriteria: try AcceptanceCriterion.filter(Column("taskId") == id && Column("isMet") == false)
                    .fetchCount(db),
                criteria: try AcceptanceCriterion.filter(Column("taskId") == id).fetchCount(db),
                lastManualMoveAt: try Date.fetchOne(
                    db, sql: "SELECT MAX(occurredAt) FROM taskStatusChange WHERE taskId = ? AND actor = 'user'",
                    arguments: [id]),
                evidenceConclusionAt: try Date.fetchOne(
                    db,
                    sql: """
                        SELECT MAX(decidedAt) FROM statusProposal WHERE taskId = ? AND kind = 'conclude'
                        AND state = 'applied'
                        """, arguments: [id]),
                criteriaChangedAt: try Date.fetchOne(
                    db,
                    sql: """
                        SELECT MAX(occurredAt) FROM actionLog WHERE entityType = 'task' AND entityId = ?
                        AND action = 'task.criteria.change'
                        """, arguments: [id.description]),
                evidence: evidence, targetBranches: targets,
                policy: try task.projectId.flatMap { try policy(db, $0) } ?? ProjectGitHubPolicy())
        }
    }

    /// Brings the proposals of these tasks in line with the evidence: withdraws the ones the evidence no
    /// longer supports, stores the new ones and lets an active rule of an autonomous project apply the
    /// non-terminal ones.
    static func refreshProposals(
        _ db: Database, for taskIDs: Set<TaskItem.ID>, context: ChangeContext, stale: StatusProposal.State,
        proposes: Bool = true
    ) throws -> (proposed: Int, applied: Int) {
        var outcome = (proposed: 0, applied: 0)
        let automation = ChangeContext(now: context.now, actor: .automation, source: "github")
        for context in try contexts(db, for: taskIDs) {
            let task = context.task
            let drafts = StatusRules.proposals(for: context)
            let existing = try StatusProposal.filter(Column("taskId") == task.id).fetchAll(db)
            let supported = Set(drafts.map(\.idempotencyKey))
            for var proposal in existing
            where proposal.state == .pending && !supported.contains(proposal.idempotencyKey) {
                proposal.state = stale
                try proposal.update(db)
            }
            guard proposes else { continue }
            let rules =
                try task.projectId.map {
                    try AutomationRule.filter(Column("projectId") == $0).order(Column("createdAt")).fetchAll(db)
                } ?? []
            for draft in drafts {
                if var known = existing.first(where: { $0.idempotencyKey == draft.idempotencyKey }) {
                    // The evidence came back to a state it had before: the withdrawn proposal stands again.
                    if known.state == .superseded || known.state == .canceled {
                        known.state = .pending
                        known.missing = draft.missing
                        known.expectedTaskVersion = task.version
                        try known.update(db)
                    } else if known.state == .pending, known.missing != draft.missing {
                        known.missing = draft.missing
                        try known.update(db)
                    }
                    continue
                }
                var proposal = StatusProposal(
                    workspaceId: task.workspaceId, taskId: task.id, kind: draft.kind, reason: draft.reason,
                    missing: draft.missing,
                    evidenceIds: [draft.evidence.id] + draft.supporting.filter { $0 != draft.evidence.id },
                    expectedTaskVersion: task.version, idempotencyKey: draft.idempotencyKey, createdAt: automation.now)
                proposal.policy = StatusProposal.Policy(context.policy)
                try proposal.insert(db)
                outcome.proposed += 1
                if draft.kind == .conclude, context.policy.autoConclusion != .off,
                    StatusRules.autoConclusionBlockers(for: draft, in: context).isEmpty,
                    try isLive(db, draft.evidence.repositoryId)
                {
                    proposal.wouldAutoConclude = true
                    try proposal.update(db)
                    // Shadow mode, or a project that is not autonomous, stops here: the person decides.
                    if context.policy.autoConclusion == .active, context.policy.mode == .autonomous,
                        try apply(db, &proposal, rule: nil, context: automation)
                    {
                        outcome.applied += 1
                    }
                    continue
                }
                guard let rule = StatusRules.rule(for: draft, among: rules, policy: context.policy),
                    try isLive(db, draft.evidence.repositoryId)
                else { continue }
                // A workflow without the stage the rule needs leaves the proposal for the person.
                if try apply(db, &proposal, rule: rule, context: automation) { outcome.applied += 1 }
            }
        }
        return outcome
    }

    /// The column a proposal moves the task to, found by what the column means, never by its name.
    static func stage(_ db: Database, for task: TaskItem, _ kind: StatusProposal.Kind) throws -> WorkflowColumn? {
        guard let origin = try WorkflowColumn.fetchOne(db, id: task.columnId) else { return nil }
        let columns = try WorkflowColumn.filter(Column("workflowId") == origin.workflowId).order(Column("position"))
            .fetchAll(db)
        return switch kind {
        case .start, .reopen: columns.first { $0.semanticStatus == .active && !$0.isReviewStage }
        case .review: columns.first { $0.semanticStatus == .active && $0.isReviewStage }
        case .conclude: columns.first { $0.semanticStatus == .finished }
        case .block: nil
        }
    }

    /// Puts the task at the end of `destination`, with the status change in its history.
    /// Repeats the bookkeeping of `moveTasks` for one card, at the end of a column, inside a transaction.
    static func place(_ db: Database, _ task: inout TaskItem, in destination: WorkflowColumn, context: ChangeContext)
        throws
    {
        guard task.columnId != destination.id else { return }
        let origin = try WorkflowColumn.fetchOne(db, id: task.columnId)
        let last = try Double.fetchOne(
            db, sql: "SELECT MAX(rank) FROM task WHERE columnId = ?", arguments: [destination.id])
        task.rank = (last ?? 0) + BoardRules.rankStep
        task.enter(destination, from: origin?.semanticStatus, at: context.now)
        try TaskStatusChange(
            taskId: task.id, from: origin, to: destination, cycle: task.cycle, occurredAt: context.now,
            actor: context.actor
        ).insert(db)
        try log(
            db, context, task.workspaceId, "task", task.id.description, "task.move",
            diff: try json(["column": [origin?.name, destination.name]]))
    }

    /// Makes the change a proposal describes and records what undoing needs. False when the task's
    /// workflow has no column for it.
    static func apply(
        _ db: Database, _ proposal: inout StatusProposal, rule: AutomationRule?, context: ChangeContext
    ) throws -> Bool {
        guard var task = try TaskItem.fetchOne(db, id: proposal.taskId) else { throw WorkError.taskNotFound }
        proposal.previousColumnId = task.columnId
        proposal.previousBlockedReason = task.blockedReason
        if proposal.kind == .block {
            task.blockedReason = proposal.reason
        } else {
            guard let destination = try stage(db, for: task, proposal.kind) else { return false }
            try place(db, &task, in: destination, context: context)
        }
        task.version += 1
        task.updatedAt = context.now
        try task.update(db)
        proposal.state = .applied
        proposal.ruleId = rule?.id
        if let rule {
            // The rule as it was when it acted: a later edit or deletion does not rewrite who was responsible.
            let project = try task.projectId.flatMap { try policy(db, $0) } ?? ProjectGitHubPolicy()
            proposal.policy = StatusProposal.Policy(project, rule: rule)
        }
        proposal.decidedBy = context.actor
        proposal.decidedAt = context.now
        proposal.appliedTaskVersion = task.version
        try proposal.update(db)
        try log(
            db, context, task.workspaceId, "task", task.id.description, "github.proposal.apply",
            diff: try json(["proposal": [nil, proposal.kind.rawValue]]))
        return true
    }

    /// The person accepts a proposal. It is checked against the task and the evidence as they are now:
    /// if the evidence stopped supporting it, or the person moved the card since, nothing is changed.
    public func applyProposal(_ id: StatusProposal.ID, context: ChangeContext) throws {
        let stillSupported = try write("github.proposal.apply") { db in
            guard var proposal = try StatusProposal.fetchOne(db, id: id), proposal.state == .pending else {
                throw GitHubError.proposalNotFound
            }
            let current = try Self.contexts(db, for: [proposal.taskId]).first
            let drafts = current.map(StatusRules.proposals(for:)) ?? []
            guard let draft = drafts.first(where: { $0.idempotencyKey == proposal.idempotencyKey }) else {
                // Withdrawn and committed: the proposal no longer stands, and the caller is told below.
                proposal.state = .superseded
                try proposal.update(db)
                return false
            }
            // Expired permission or a failed read suspends the change; it never presumes success.
            guard try Self.isLive(db, draft.evidence.repositoryId) else { throw GitHubError.notAuthorized }
            guard try Self.apply(db, &proposal, rule: nil, context: context) else {
                throw GitHubError.noMatchingStage
            }
            return true
        }
        if !stillSupported { throw GitHubError.proposalOutdated }
    }

    public func rejectProposal(_ id: StatusProposal.ID, context: ChangeContext) throws {
        try write("github.proposal.reject") { db in
            guard var proposal = try StatusProposal.fetchOne(db, id: id), proposal.state == .pending else {
                throw GitHubError.proposalNotFound
            }
            proposal.state = .rejected
            proposal.decidedBy = context.actor
            proposal.decidedAt = context.now
            try proposal.update(db)
            try Self.log(
                db, context, proposal.workspaceId, "task", proposal.taskId.description, "github.proposal.reject",
                diff: try Self.json(["proposal": [proposal.kind.rawValue, nil]]))
        }
    }

    /// Says whether the task of a verdict in the labelled set was delivered; nil takes the label back.
    public func labelVerdict(_ id: StatusProposal.ID, as label: StatusProposal.Label?, context: ChangeContext) throws {
        try write("github.proposal.label") { db in
            guard
                var proposal = try StatusProposal.fetchOne(
                    db, sql: "SELECT * FROM statusProposal WHERE id = ? AND \(Self.shadowVerdict)", arguments: [id])
            else { throw GitHubError.proposalNotFound }
            guard proposal.label != label else { return }
            let old = proposal.label?.rawValue
            proposal.label = label
            try proposal.update(db)
            try Self.log(
                db, context, proposal.workspaceId, "task", proposal.taskId.description, "github.proposal.label",
                diff: try Self.json(["label": [old, label?.rawValue]]))
        }
    }

    /// Takes back a change a proposal or a rule made, while the task is still as that change left it.
    public func undoProposal(_ id: StatusProposal.ID, context: ChangeContext) throws {
        try write("github.proposal.undo") { db in
            guard var proposal = try StatusProposal.fetchOne(db, id: id), proposal.state == .applied else {
                throw GitHubError.proposalNotFound
            }
            guard var task = try TaskItem.fetchOne(db, id: proposal.taskId) else { throw WorkError.taskNotFound }
            // Anything done to the task since then is a later decision, and it wins.
            guard task.version == proposal.appliedTaskVersion else { throw GitHubError.cannotUndo }
            if proposal.kind == .block {
                task.blockedReason = proposal.previousBlockedReason
            } else if let previous = try proposal.previousColumnId.flatMap({ try WorkflowColumn.fetchOne(db, id: $0) })
            {
                try Self.place(db, &task, in: previous, context: context)
            }
            task.version += 1
            task.updatedAt = context.now
            try task.update(db)
            // An automatic conclusion taken back was a false one: the project returns to shadow mode.
            if proposal.wouldAutoConclude, proposal.decidedBy == .automation, let projectID = task.projectId,
                var policy = try Self.policy(db, projectID), policy.autoConclusion == .active
            {
                policy.autoConclusion = .shadow
                let json = String(decoding: try JSONEncoder().encode(policy), as: UTF8.self)
                try SettingRecord(workspaceId: task.workspaceId, key: Self.policyKey(projectID), value: json).save(db)
                try Self.log(
                    db, context, task.workspaceId, "project", projectID.description, "github.policy.save",
                    diff: try Self.json(["autoConclusion": ["active", "shadow"]]))
            }
            proposal.state = .undone
            proposal.decidedAt = context.now
            try proposal.update(db)
            try Self.log(
                db, context, task.workspaceId, "task", task.id.description, "github.proposal.undo",
                diff: try Self.json(["proposal": [proposal.kind.rawValue, nil]]))
        }
    }

    @discardableResult
    public func saveRule(_ rule: AutomationRule, context: ChangeContext) throws -> AutomationRule {
        try write("github.rule.save") { db in
            let project = try Self.project(db, rule.projectId)
            var rule = rule
            rule.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
            rule.branchPattern = rule.branchPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            rule.taskStates = AutomationRule.filterableStates.filter(rule.taskStates.contains)
            // A rule can only name a repository its project reads.
            if let repositoryID = rule.repositoryId {
                let bound = try RepositoryBinding.filter(
                    Column("repositoryId") == repositoryID && Column("projectId") == rule.projectId
                ).fetchCount(db)
                guard bound > 0 else { throw GitHubError.invalidRule }
            }
            let old = try AutomationRule.fetchOne(db, id: rule.id)
            if let old {
                guard old.projectId == rule.projectId else { throw GitHubError.invalidRule }
                rule.createdAt = old.createdAt
                rule.version = old.version + 1
            }
            try rule.save(db)
            try Self.log(
                db, context, project.workspaceId, "project", project.id.description, "github.rule.save",
                diff: try Self.json(["enabled": [old.map { String($0.isEnabled) }, String(rule.isEnabled)]]))
            return rule
        }
    }

    public func deleteRule(_ id: AutomationRule.ID, context: ChangeContext) throws {
        try write("github.rule.delete") { db in
            guard let rule = try AutomationRule.fetchOne(db, id: id) else { throw GitHubError.ruleNotFound }
            let project = try Self.project(db, rule.projectId)
            try rule.delete(db)
            try Self.log(db, context, project.workspaceId, "project", project.id.description, "github.rule.delete")
        }
    }

    /// What the rule would change right now. Reads only: nothing is stored and no task moves.
    public func previewRule(_ rule: AutomationRule) throws -> [ProposalDraft] {
        try read { db in
            let tasks = try TaskItem.ID.fetchSet(
                db,
                sql: """
                    SELECT DISTINCT l.taskId FROM evidenceLink l JOIN task t ON t.id = l.taskId WHERE t.projectId = ?
                    """, arguments: [rule.projectId])
            let decided = try String.fetchSet(
                db,
                sql: """
                    SELECT p.idempotencyKey FROM statusProposal p JOIN task t ON t.id = p.taskId
                    WHERE t.projectId = ? AND p.state IN ('applied', 'rejected', 'undone')
                    """, arguments: [rule.projectId])
            // What was already decided for the same evidence would not be done again.
            return StatusRules.preview(rule, over: try Self.contexts(db, for: tasks))
                .filter { !decided.contains($0.idempotencyKey) }
        }
    }
}
