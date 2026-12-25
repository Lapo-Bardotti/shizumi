import Foundation

/// One authenticated GitHub account. The integration is centred on projects and repositories, so a
/// workspace can hold several of these at the same time.
public struct IntegrationConnection: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<IntegrationConnection>

    public enum Status: String, Codable, Sendable, CaseIterable {
        case active, pendingApproval, suspended, revoked, needsReconnect
    }

    /// How the token was obtained. Neither way puts a client secret in the app.
    public enum Method: String, Codable, Sendable {
        /// Device flow of a GitHub App: the person types a code on github.com.
        case deviceFlow
        /// A fine-grained personal access token the person created and pasted.
        case pastedToken
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    /// Part of every external key, so the same numeric ID on another host is another account.
    public var host: String
    /// The account ID GitHub returned for the token. Stable across renames of the login.
    public var externalUserId: Int64
    public var login: String
    /// Name the person gives the connection. Editable; never used as a key.
    public var nickname: String
    public var method: Method
    /// Name of the Keychain item holding the token. The token itself is never stored in the database.
    public var credentialRef: String
    public var status: Status
    /// Scopes GitHub reported for the token. Empty when GitHub does not say (fine-grained and app tokens).
    public var grantedScopes: [String]
    public var lastSyncAt: Date?
    /// Why the last sync stopped. Never a token or a response body.
    public var lastError: String?
    public var rateLimitedUntil: Date?
    public var version: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, host: String = "github.com", externalUserId: Int64, login: String,
        nickname: String? = nil, method: Method, status: Status = .active, grantedScopes: [String] = [],
        lastSyncAt: Date? = nil, lastError: String? = nil, rateLimitedUntil: Date? = nil, version: Int = 1,
        createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.host = host
        self.externalUserId = externalUserId
        self.login = login
        self.nickname = nickname ?? login
        self.method = method
        credentialRef = "github.\(id)"
        self.status = status
        self.grantedScopes = grantedScopes
        self.lastSyncAt = lastSyncAt
        self.lastError = lastError
        self.rateLimitedUntil = rateLimitedUntil
        self.version = version
        self.createdAt = createdAt
    }
}

/// Access one connection has to the repositories of one owner: a personal account or an organisation.
/// With a GitHub App token it mirrors an installation; with a pasted token there is no installation ID.
public struct InstallationGrant: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<InstallationGrant>

    public enum OwnerType: String, Codable, Sendable {
        case user, organization
    }

    public enum Status: String, Codable, Sendable, CaseIterable {
        case active, pendingApproval, suspended, revoked
    }

    public var id: ID
    public var connectionId: IntegrationConnection.ID
    public var installationId: Int64?
    public var ownerAccountId: Int64
    public var ownerLogin: String
    public var ownerType: OwnerType
    public var status: Status
    /// Permission name to level ("contents": "read"), as GitHub reported them. Empty when unknown.
    public var permissions: [String: String]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: ID = ID(), connectionId: IntegrationConnection.ID, installationId: Int64? = nil, ownerAccountId: Int64,
        ownerLogin: String, ownerType: OwnerType, status: Status = .active, permissions: [String: String] = [:],
        createdAt: Date
    ) {
        self.id = id
        self.connectionId = connectionId
        self.installationId = installationId
        self.ownerAccountId = ownerAccountId
        self.ownerLogin = ownerLogin
        self.ownerType = ownerType
        self.status = status
        self.permissions = permissions
        self.createdAt = createdAt
        updatedAt = createdAt
    }

    /// Any permission above read is more than this integration asks for.
    public var writePermissions: [String] {
        permissions.filter { $0.value != "read" }.keys.sorted()
    }
}

/// A repository as the workspace knows it. One row per repository, however many connections reach it,
/// so the same repository never produces evidence twice.
public struct ExternalRepository: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<ExternalRepository>

    public var id: ID
    public var workspaceId: Workspace.ID
    public var host: String
    /// GitHub's numeric repository ID: the key. The name changes on rename and transfer.
    public var externalId: Int64
    public var fullName: String
    public var ownerAccountId: Int64
    public var isPrivate: Bool
    public var defaultBranch: String
    /// The person chose to read it. Authorised repositories are listed, only chosen ones are read.
    public var isMonitored: Bool
    /// Some active grant of an active connection reaches it. Evidence of a repository without access
    /// is neither shown nor used.
    public var isAccessible: Bool
    public var lastSyncAt: Date?
    /// Commits are read from this instant on at the next sync.
    public var syncCursor: Date?
    public var lastError: String?
    public var createdAt: Date
    /// Security-scoped bookmark of the folder of a local repository. Nil for GitHub.
    public var bookmark: Data?
    /// Where the folder of a local repository was when it was linked, to show. Nil for GitHub.
    public var originPath: String?

    /// Host of a repository read with git from a folder of this Mac instead of from GitHub. Its
    /// `externalId` is negative, so it never meets one of GitHub's IDs.
    public static let localHost = "local"
    public var isLocal: Bool { host == Self.localHost }

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, host: String = "github.com", externalId: Int64, fullName: String,
        ownerAccountId: Int64, isPrivate: Bool, defaultBranch: String, isMonitored: Bool = false,
        isAccessible: Bool = true, lastSyncAt: Date? = nil, syncCursor: Date? = nil, lastError: String? = nil,
        createdAt: Date, bookmark: Data? = nil, originPath: String? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.host = host
        self.externalId = externalId
        self.fullName = fullName
        self.ownerAccountId = ownerAccountId
        self.isPrivate = isPrivate
        self.defaultBranch = defaultBranch
        self.isMonitored = isMonitored
        self.isAccessible = isAccessible
        self.lastSyncAt = lastSyncAt
        self.syncCursor = syncCursor
        self.lastError = lastError
        self.createdAt = createdAt
        self.bookmark = bookmark
        self.originPath = originPath
    }
}

/// A repository serving a project. N:N: a repository can serve several projects and a project can read
/// several repositories.
public struct RepositoryBinding: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<RepositoryBinding>

    public var id: ID
    public var repositoryId: ExternalRepository.ID
    public var projectId: Project.ID
    /// Branches whose commits are read. Empty means the default branch only.
    public var branches: [String]
    /// Branches a merge must land on to count for conclusion. Empty means the default branch.
    public var targetBranches: [String]
    /// Only commits touching these paths are read. Empty means the whole repository.
    public var includePaths: [String]
    /// A commit whose every changed file is under these paths is not read ("incluir/excluir paths").
    public var excludePaths: [String]
    public var version: Int
    public var createdAt: Date

    public init(
        id: ID = ID(), repositoryId: ExternalRepository.ID, projectId: Project.ID, branches: [String] = [],
        targetBranches: [String] = [], includePaths: [String] = [], excludePaths: [String] = [], version: Int = 1,
        createdAt: Date
    ) {
        self.id = id
        self.repositoryId = repositoryId
        self.projectId = projectId
        self.branches = branches
        self.targetBranches = targetBranches
        self.includePaths = includePaths
        self.excludePaths = excludePaths
        self.version = version
        self.createdAt = createdAt
    }

    public func readsBranch(_ branch: String, default defaultBranch: String) -> Bool {
        branches.isEmpty ? branch == defaultBranch : branches.contains(branch)
    }

    /// Whether a commit that changed these files is read for this project: it touches an included path (any,
    /// without includes) and not only excluded ones. Unknown files (nil) are read: nothing says otherwise.
    public func readsFiles(_ files: [String]?) -> Bool {
        guard let files, !files.isEmpty else { return true }
        func under(_ paths: [String], _ file: String) -> Bool {
            paths.contains { path in
                let path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                return path.isEmpty || file == path || file.hasPrefix(path + "/")
            }
        }
        if !includePaths.isEmpty, !files.contains(where: { under(includePaths, $0) }) { return false }
        return excludePaths.isEmpty || !files.allSatisfy { under(excludePaths, $0) }
    }

    public func isTarget(_ branch: String, default defaultBranch: String) -> Bool {
        targetBranches.isEmpty ? branch == defaultBranch : targetBranches.contains(branch)
    }
}

/// One way the person appears in Git history: a GitHub account or a commit e-mail.
public struct DeveloperIdentity: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<DeveloperIdentity>

    public enum Verification: String, Codable, Sendable {
        /// GitHub authenticated this account for a connection of the workspace.
        case account
        /// The person said this account or e-mail is theirs.
        case confirmed
        /// Recorded, waiting for the person to confirm. Never counts as own work.
        case unverified
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    /// Nil applies to the whole workspace; otherwise only to repositories bound to this project.
    public var projectId: Project.ID?
    public var externalUserId: Int64?
    public var login: String?
    /// Lowercased commit e-mail, including GitHub's noreply form.
    public var emailAlias: String?
    public var verification: Verification
    public var createdAt: Date

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, projectId: Project.ID? = nil, externalUserId: Int64? = nil,
        login: String? = nil, emailAlias: String? = nil, verification: Verification, createdAt: Date
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.projectId = projectId
        self.externalUserId = externalUserId
        self.login = login
        self.emailAlias = emailAlias?.lowercased()
        self.verification = verification
        self.createdAt = createdAt
    }

    public var isTrusted: Bool { verification != .unverified }
}

public enum GitHubError: Error, Equatable, Sendable {
    case connectionNotFound
    case repositoryNotFound
    case bindingNotFound
    case evidenceNotFound
    case proposalNotFound
    case ruleNotFound
    /// The repository has no active grant: nothing is read, shown or applied for it.
    case notAuthorized
    /// The token can do more than read. The scopes are named so the person can make a smaller one.
    case excessiveScope([String])
    /// The token belongs to another account than the connection it was offered for.
    case identityMismatch
    case emptyIdentity
    /// The task changed after the proposal was made, or the person moved it later.
    case proposalOutdated
    /// The task changed after the automation moved it; undoing would overwrite that.
    case cannotUndo
    case invalidRule
    /// The task's workflow has no column with the meaning the change needs (a review stage, for instance).
    case noMatchingStage
    /// Automatic conclusion was asked for before the shadow mode showed it agrees with the person.
    case autoConclusionNotEvaluated
    /// The folder is not a Git repository with a branch checked out.
    case notAGitRepository
}

/// How much the integration may do in one project.
public struct ProjectGitHubPolicy: Equatable, Codable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        /// Nothing of this project is processed.
        case off
        /// Evidence only.
        case observer
        /// Evidence and proposals the person approves. The default.
        case assisted
        /// Active rules may apply non-terminal transitions. Conclusion and reopening stay proposals.
        case autonomous
    }

    /// Concluding without the person. Off by default; shadow only records what it would do.
    public enum AutoConclusion: String, Codable, Sendable, CaseIterable {
        case off
        /// Marks the proposals it would have applied and leaves them to the person, to measure agreement.
        case shadow
        /// Applies, in an autonomous project, the conclusions that pass every gate. Undo stays available.
        case active
    }

    public var mode: Mode
    /// A merge only counts for conclusion with every check of its head passing.
    public var requiresPassingChecks: Bool
    public var requiresApprovedReview: Bool
    public var autoConclusion: AutoConclusion

    public init(
        mode: Mode = .assisted, requiresPassingChecks: Bool = true, requiresApprovedReview: Bool = false,
        autoConclusion: AutoConclusion = .off
    ) {
        self.mode = mode
        self.requiresPassingChecks = requiresPassingChecks
        self.requiresApprovedReview = requiresApprovedReview
        self.autoConclusion = autoConclusion
    }

    // Policies saved before automatic conclusion have no `autoConclusion`; they must keep their mode, not fall back.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(Mode.self, forKey: .mode)
        requiresPassingChecks = try container.decode(Bool.self, forKey: .requiresPassingChecks)
        requiresApprovedReview = try container.decode(Bool.self, forKey: .requiresApprovedReview)
        autoConclusion = try container.decodeIfPresent(AutoConclusion.self, forKey: .autoConclusion) ?? .off
    }
}

/// How the shadow verdicts of a project fared against what the person then decided.
public struct AutoConclusionEvaluation: Equatable, Sendable {
    /// Verdicts the person confirmed by concluding the task.
    public var agreed: Int
    /// Verdicts the person rejected, or conclusions that were undone.
    public var disagreed: Int

    /// A fixed bar of agreements.
    public static let requiredAgreements = 5

    public init(agreed: Int = 0, disagreed: Int = 0) {
        self.agreed = agreed
        self.disagreed = disagreed
    }

    /// One false conclusion is enough to keep the automation off.
    public var allowsActivation: Bool { agreed >= Self.requiredAgreements && disagreed == 0 }
}

/// The labelled set of automatic-conclusion verdicts, measured: how often a conclusion
/// would be right, how often it abstains, and how many undelivered tasks it would have concluded.
public struct AutoConclusionReport: Equatable, Sendable {
    /// Verdicts with a label. Unlabelled ones do not count.
    public var labeled = 0
    /// Labelled verdicts that would conclude.
    public var concluded = 0
    /// Would conclude, and the task was delivered.
    public var correct = 0
    /// Would conclude, and the task was not delivered.
    public var wrongful = 0
    /// Labelled tasks that were not delivered, concluded or not.
    public var notDone = 0

    /// Wrong automatic conclusions the threshold tolerates, as a share of all of them, and how sure the
    /// set must make us of it.
    public static let maxWrongfulShare = 0.05
    public static let confidence = 0.95

    public init(_ proposals: [StatusProposal]) {
        for proposal in proposals {
            guard let label = proposal.label else { continue }
            labeled += 1
            if label == .notDone { notDone += 1 }
            guard proposal.wouldAutoConclude else { continue }
            concluded += 1
            if label == .done { correct += 1 } else { wrongful += 1 }
        }
    }

    public var abstained: Int { labeled - concluded }
    /// Nil while there is nothing to divide by.
    public var precision: Double? { concluded == 0 ? nil : Double(correct) / Double(concluded) }
    public var abstentionRate: Double? { labeled == 0 ? nil : Double(abstained) / Double(labeled) }
    /// Share of the undelivered tasks it would have concluded.
    public var wrongfulCompletionRate: Double? { notDone == 0 ? nil : Double(wrongful) / Double(notDone) }

    /// Lowest number of right conclusions, with no wrong one, that keeps the share of wrong ones under
    /// `maxWrongfulShare` with `confidence`: zero failures in n has probability (1 − share)ⁿ.
    public static func requiredConclusions(maxWrongfulShare: Double = maxWrongfulShare, confidence: Double = confidence)
        -> Int
    {
        precondition(maxWrongfulShare > 0 && maxWrongfulShare < 1 && confidence > 0 && confidence < 1)
        var count = 1
        while pow(1 - maxWrongfulShare, Double(count)) > 1 - confidence { count += 1 }
        return count
    }

    /// Zero wrongful conclusions in the set, and enough right ones for the threshold.
    public var meetsThreshold: Bool { wrongful == 0 && correct >= Self.requiredConclusions() }
}
