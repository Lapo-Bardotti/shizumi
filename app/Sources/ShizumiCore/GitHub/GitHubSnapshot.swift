import Foundation

/// The little of a task the integration screens show next to evidence.
public struct GitHubTaskRef: Identifiable, Equatable, Sendable {
    public var id: TaskItem.ID
    public var number: Int
    public var title: String
    public var projectId: Project.ID?

    public init(id: TaskItem.ID, number: Int, title: String, projectId: Project.ID?) {
        self.id = id
        self.number = number
        self.title = title
        self.projectId = projectId
    }
}

/// Everything the integration screens read, in one consistent picture.
public struct GitHubSnapshot: Equatable, Sendable {
    public var connections: [IntegrationConnection] = []
    public var grants: [InstallationGrant] = []
    public var repositories: [ExternalRepository] = []
    /// Which grants reach each repository.
    public var access: [ExternalRepository.ID: [InstallationGrant.ID]] = [:]
    public var bindings: [RepositoryBinding] = []
    public var identities: [DeveloperIdentity] = []
    public var rules: [AutomationRule] = []
    public var policies: [Project.ID: ProjectGitHubPolicy] = [:]
    public var projects: [Project] = []
    /// The latest evidence of reachable repositories, newest first.
    public var evidence: [Evidence] = []
    public var links: [EvidenceLink] = []
    /// Pending proposals and the latest decided ones.
    public var proposals: [StatusProposal] = []
    public var tasks: [TaskItem.ID: GitHubTaskRef] = [:]
    /// Shadow verdicts of automatic conclusion against the person's decisions, by project.
    public var evaluations: [Project.ID: AutoConclusionEvaluation] = [:]
    /// The verdicts that make up the labelled set of automatic conclusion, newest first.
    public var shadowVerdicts: [StatusProposal] = []
    /// The client of each project that has one, and the clients' names, for the development panel.
    public var projectClients: [Project.ID: ClientOrganization.ID] = [:]
    public var clientNames: [ClientOrganization.ID: String] = [:]

    public init() {}

    public func evaluation(for project: Project.ID) -> AutoConclusionEvaluation {
        evaluations[project] ?? AutoConclusionEvaluation()
    }

    public func shadowVerdicts(in project: Project.ID) -> [StatusProposal] {
        shadowVerdicts.filter { tasks[$0.taskId]?.projectId == project }
    }

    public func policy(for project: Project.ID) -> ProjectGitHubPolicy { policies[project] ?? ProjectGitHubPolicy() }

    public func repository(_ id: ExternalRepository.ID) -> ExternalRepository? {
        repositories.first { $0.id == id }
    }

    public func evidence(for task: TaskItem.ID) -> [Evidence] {
        let ids = Set(links.filter { $0.taskId == task }.map(\.evidenceId))
        return evidence.filter { ids.contains($0.id) }
    }

    public func tasks(of evidence: Evidence.ID) -> [GitHubTaskRef] {
        links.filter { $0.evidenceId == evidence }.compactMap { tasks[$0.taskId] }.sorted { $0.number < $1.number }
    }

    /// Evidence of the repositories bound to a project, linked to one of its tasks or to none.
    public func evidence(in project: Project.ID) -> [Evidence] {
        let repositories = Set(bindings.filter { $0.projectId == project }.map(\.repositoryId))
        let linkedElsewhere = Set(links.filter { tasks[$0.taskId]?.projectId != project }.map(\.evidenceId))
        let linkedHere = Set(links.filter { tasks[$0.taskId]?.projectId == project }.map(\.evidenceId))
        return evidence.filter {
            repositories.contains($0.repositoryId) && (linkedHere.contains($0.id) || !linkedElsewhere.contains($0.id))
        }
    }

    /// Evidence no task claims: kept findable, never dropped.
    public var unlinkedEvidence: [Evidence] {
        let linked = Set(links.map(\.evidenceId))
        // Reviews and checks follow their pull request, so only the objects a person would link are listed.
        return evidence.filter { !linked.contains($0.id) && $0.kind != .review && $0.kind != .checkRun }
    }

    public func pendingProposals(for task: TaskItem.ID? = nil, in project: Project.ID? = nil) -> [StatusProposal] {
        proposals.filter { proposal in
            proposal.state == .pending && (task == nil || proposal.taskId == task)
                && (project == nil || tasks[proposal.taskId]?.projectId == project)
        }
    }
}

/// What reconciling a connection found at GitHub: who the token is and what it reaches.
public struct RemoteAccess: Equatable, Sendable {
    public struct Repository: Equatable, Sendable {
        public var externalId: Int64
        public var fullName: String
        public var ownerAccountId: Int64
        public var isPrivate: Bool
        public var defaultBranch: String

        public init(externalId: Int64, fullName: String, ownerAccountId: Int64, isPrivate: Bool, defaultBranch: String)
        {
            self.externalId = externalId
            self.fullName = fullName
            self.ownerAccountId = ownerAccountId
            self.isPrivate = isPrivate
            self.defaultBranch = defaultBranch
        }
    }

    public struct Grant: Equatable, Sendable {
        public var installationId: Int64?
        public var ownerAccountId: Int64
        public var ownerLogin: String
        public var ownerType: InstallationGrant.OwnerType
        public var status: InstallationGrant.Status
        public var permissions: [String: String]
        public var repositories: [Repository]

        public init(
            installationId: Int64? = nil, ownerAccountId: Int64, ownerLogin: String,
            ownerType: InstallationGrant.OwnerType, status: InstallationGrant.Status = .active,
            permissions: [String: String] = [:], repositories: [Repository]
        ) {
            self.installationId = installationId
            self.ownerAccountId = ownerAccountId
            self.ownerLogin = ownerLogin
            self.ownerType = ownerType
            self.status = status
            self.permissions = permissions
            self.repositories = repositories
        }
    }

    public var userId: Int64
    public var login: String
    /// Nil when GitHub does not report scopes for this kind of token.
    public var scopes: [String]?
    public var grants: [Grant]

    public init(userId: Int64, login: String, scopes: [String]? = nil, grants: [Grant] = []) {
        self.userId = userId
        self.login = login
        self.scopes = scopes
        self.grants = grants
    }

    /// Classic scopes that only read. Anything else is more than this integration may hold.
    public static let readOnlyScopes: Set<String> = ["read:user", "user:email", "read:org", "read:project"]

    public var excessiveScopes: [String] {
        (scopes ?? []).filter { !Self.readOnlyScopes.contains($0) }.sorted()
    }
}
