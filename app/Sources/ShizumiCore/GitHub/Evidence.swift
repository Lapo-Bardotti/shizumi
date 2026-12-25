import Foundation

/// Who the work in a piece of evidence belongs to, as far as it can be shown.
public enum Attribution: String, Codable, Sendable, CaseIterable {
    /// The person's own work, by a verified account or an e-mail they confirmed.
    case own
    /// Progress of the project made by someone else.
    case team
    /// Shared work: counted once, with the co-authorship stated.
    case coauthored
    /// The person reviewed or merged. That is an action of theirs, not authorship of the code.
    case review
    case bot
    /// Not enough to say. Nothing is attributed until the person decides.
    case ambiguous

    /// What the classification rests on, shown next to it.
    public enum Basis: String, Codable, Sendable {
        case accountId, confirmedEmail, coAuthorTrailer, otherAccount, botAccount, reviewAction, mergeAction
        /// The commit carries an e-mail GitHub linked to no account.
        case unlinkedEmail
        /// The person corrected the classification by hand.
        case corrected
    }
}

/// Something GitHub shows that bears on a task: a commit, a pull request, a review, a check or an issue.
/// It is a record of what was read, never a decision about the task.
public struct Evidence: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<Evidence>

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case commit, pullRequest, review, checkRun, issue
    }

    public enum State: String, Codable, Sendable {
        case none, open, draft, closed, merged
        case success, failure, pending
        case approved, changesRequested, commented
    }

    /// What the checks of a pull request's head say, as a whole.
    public enum CheckSummary: String, Codable, Sendable {
        case passing, failing, pending
        /// GitHub answered and there is no check on that commit.
        case absent
        /// The checks could not be read (permission, error). Never treated as passing.
        case unreadable
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var repositoryId: ExternalRepository.ID
    public var kind: Kind
    /// Identity of the object inside the repository: the SHA of a commit, GitHub's ID for the others.
    public var externalId: String
    /// Number of the pull request or issue. For a review or a check, the pull request it belongs to.
    public var number: Int?
    public var title: String
    public var url: String
    public var state: State
    public var branch: String?
    public var baseBranch: String?
    public var sha: String?
    public var checkSummary: CheckSummary?
    /// When it happened at GitHub.
    public var occurredAt: Date
    /// Version of the object that was read. An older read never replaces a newer one.
    public var sourceUpdatedAt: Date
    /// When this app first read it. Kept apart from `occurredAt`.
    public var ingestedAt: Date
    public var authorId: Int64?
    public var authorLogin: String?
    public var authorEmail: String?
    public var mergedById: Int64?
    public var coAuthors: [String]
    public var attribution: Attribution
    public var attributionBasis: Attribution.Basis
    /// SHA this commit says it reverts.
    public var revertsSha: String?
    /// Task numbers written explicitly in the branch, title or message.
    public var taskNumbers: [Int]

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, repositoryId: ExternalRepository.ID, kind: Kind, externalId: String,
        number: Int? = nil, title: String, url: String = "", state: State = .none, branch: String? = nil,
        baseBranch: String? = nil, sha: String? = nil, checkSummary: CheckSummary? = nil, occurredAt: Date,
        sourceUpdatedAt: Date? = nil, ingestedAt: Date, authorId: Int64? = nil, authorLogin: String? = nil,
        authorEmail: String? = nil, mergedById: Int64? = nil, coAuthors: [String] = [],
        attribution: Attribution = .ambiguous, attributionBasis: Attribution.Basis = .unlinkedEmail,
        revertsSha: String? = nil, taskNumbers: [Int] = []
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.repositoryId = repositoryId
        self.kind = kind
        self.externalId = externalId
        self.number = number
        self.title = title
        self.url = url
        self.state = state
        self.branch = branch
        self.baseBranch = baseBranch
        self.sha = sha
        self.checkSummary = checkSummary
        self.occurredAt = occurredAt
        self.sourceUpdatedAt = sourceUpdatedAt ?? occurredAt
        self.ingestedAt = ingestedAt
        self.authorId = authorId
        self.authorLogin = authorLogin
        self.authorEmail = authorEmail
        self.mergedById = mergedById
        self.coAuthors = coAuthors
        self.attribution = attribution
        self.attributionBasis = attributionBasis
        self.revertsSha = revertsSha
        self.taskNumbers = taskNumbers
    }

    /// What decides whether a second read of the same object says anything new.
    var revision: String { "\(state.rawValue)|\(checkSummary?.rawValue ?? "")|\(sha ?? "")|\(title)" }

    public var shortSha: String? { sha.map { String($0.prefix(7)) } }
}

/// The link between a piece of evidence and a task. Kept apart from both, so one pull request can serve
/// two tasks and one task can have several pull requests.
public struct EvidenceLink: Equatable, Codable, Sendable {
    public enum Origin: String, Codable, Sendable {
        /// The task number is written in the branch, the title or the message.
        case reference
        /// The person linked it by hand.
        case manual
    }

    public var evidenceId: Evidence.ID
    public var taskId: TaskItem.ID
    public var origin: Origin
    public var createdAt: Date

    public init(evidenceId: Evidence.ID, taskId: TaskItem.ID, origin: Origin, createdAt: Date) {
        self.evidenceId = evidenceId
        self.taskId = taskId
        self.origin = origin
        self.createdAt = createdAt
    }
}

/// The explicit reference to a task: `TASK-12`, in a branch name, a title or a message.
/// `#12` is not used because GitHub already gives that form to its own issues and pull requests.
public enum TaskReference {
    public static let prefix = "TASK-"

    public static func text(for number: Int) -> String { "\(prefix)\(number)" }

    /// Task numbers cited in the texts, each once, in order of appearance.
    public static func numbers(in texts: String?...) -> [Int] {
        var seen: [Int] = []
        for text in texts.compactMap({ $0 }) {
            // The character before the prefix is matched instead of looked behind, which the regex
            // literal does not support.
            for match in text.matches(of: /(?i)(?:^|[^A-Za-z0-9])TASK-(\d{1,9})(?![A-Za-z0-9])/) {
                if let number = Int(match.1), !seen.contains(number) { seen.append(number) }
            }
        }
        return seen
    }
}

// MARK: - What was read

/// An account as GitHub names it on an object. `id` is nil when GitHub linked the object to no account.
public struct RemoteActor: Equatable, Sendable {
    public var id: Int64?
    public var login: String?
    public var isBot: Bool

    public init(id: Int64? = nil, login: String? = nil, isBot: Bool = false) {
        self.id = id
        self.login = login
        // GitHub marks app accounts by type; the suffix covers objects that only carry the login.
        self.isBot = isBot || (login?.hasSuffix("[bot]") ?? false)
    }
}

public struct RemoteCommit: Equatable, Sendable {
    public var sha: String
    public var message: String
    public var authoredAt: Date
    public var author: RemoteActor
    public var authorEmail: String?
    public var committer: RemoteActor
    public var url: String
    /// The branch it was read from.
    public var branch: String
    /// Paths it changed, when they were read. Only needed to apply excluded paths; nil means unknown.
    public var files: [String]?

    public init(
        sha: String, message: String, authoredAt: Date, author: RemoteActor, authorEmail: String? = nil,
        committer: RemoteActor = RemoteActor(), url: String = "", branch: String, files: [String]? = nil
    ) {
        self.sha = sha
        self.message = message
        self.authoredAt = authoredAt
        self.author = author
        self.authorEmail = authorEmail
        self.committer = committer
        self.url = url
        self.branch = branch
        self.files = files
    }
}

public struct RemoteReview: Equatable, Sendable {
    public var id: Int64
    /// GitHub's word: APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED, PENDING.
    public var state: String
    public var author: RemoteActor
    public var submittedAt: Date
    public var url: String

    public init(id: Int64, state: String, author: RemoteActor, submittedAt: Date, url: String = "") {
        self.id = id
        self.state = state
        self.author = author
        self.submittedAt = submittedAt
        self.url = url
    }
}

public struct RemoteCheck: Equatable, Sendable {
    public var id: Int64
    public var name: String
    /// queued, in_progress or completed.
    public var status: String
    /// success, failure, neutral, cancelled, skipped, timed_out, action_required; nil while running.
    public var conclusion: String?
    public var headSha: String
    public var updatedAt: Date
    public var url: String

    public init(
        id: Int64, name: String, status: String, conclusion: String?, headSha: String, updatedAt: Date,
        url: String = ""
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.conclusion = conclusion
        self.headSha = headSha
        self.updatedAt = updatedAt
        self.url = url
    }

    var state: Evidence.State {
        guard status == "completed" else { return .pending }
        return ["success", "neutral", "skipped"].contains(conclusion ?? "") ? .success : .failure
    }
}

public struct RemotePull: Equatable, Sendable {
    public var id: Int64
    public var number: Int
    public var title: String
    public var body: String?
    public var isOpen: Bool
    public var isDraft: Bool
    public var isMerged: Bool
    public var mergedBy: RemoteActor?
    public var mergeCommitSha: String?
    public var headRef: String
    public var headSha: String
    public var baseRef: String
    public var author: RemoteActor
    public var createdAt: Date
    public var updatedAt: Date
    public var url: String
    public var reviews: [RemoteReview]
    public var checks: [RemoteCheck]
    /// False when the checks could not be read. Then nothing is concluded from their absence.
    public var checksReadable: Bool

    public init(
        id: Int64, number: Int, title: String, body: String? = nil, isOpen: Bool, isDraft: Bool = false,
        isMerged: Bool = false, mergedBy: RemoteActor? = nil, mergeCommitSha: String? = nil, headRef: String,
        headSha: String, baseRef: String, author: RemoteActor, createdAt: Date, updatedAt: Date, url: String = "",
        reviews: [RemoteReview] = [], checks: [RemoteCheck] = [], checksReadable: Bool = true
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.body = body
        self.isOpen = isOpen
        self.isDraft = isDraft
        self.isMerged = isMerged
        self.mergedBy = mergedBy
        self.mergeCommitSha = mergeCommitSha
        self.headRef = headRef
        self.headSha = headSha
        self.baseRef = baseRef
        self.author = author
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.url = url
        self.reviews = reviews
        self.checks = checks
        self.checksReadable = checksReadable
    }
}

public struct RemoteIssue: Equatable, Sendable {
    public var id: Int64
    public var number: Int
    public var title: String
    public var body: String?
    public var isOpen: Bool
    public var author: RemoteActor
    public var createdAt: Date
    public var updatedAt: Date
    public var url: String

    public init(
        id: Int64, number: Int, title: String, body: String? = nil, isOpen: Bool, author: RemoteActor,
        createdAt: Date, updatedAt: Date, url: String = ""
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.body = body
        self.isOpen = isOpen
        self.author = author
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.url = url
    }
}

/// One read of one repository. The current state of what was read, not a list of events: order and
/// completeness are never assumed.
public struct RemoteBatch: Equatable, Sendable {
    public var commits: [RemoteCommit]
    public var pulls: [RemotePull]
    public var issues: [RemoteIssue]
    public var readAt: Date

    public init(commits: [RemoteCommit] = [], pulls: [RemotePull] = [], issues: [RemoteIssue] = [], readAt: Date) {
        self.commits = commits
        self.pulls = pulls
        self.issues = issues
        self.readAt = readAt
    }
}

// MARK: - Rules

public enum AttributionRules {
    /// E-mails of `Co-authored-by:` trailers, lowercased. A signal of attribution, not proof.
    public static func coAuthors(in message: String) -> [String] {
        message.matches(of: /(?im)^co-authored-by:[^<\n]*<([^>\s]+)>\s*$/).map { String($0.1).lowercased() }
    }

    /// The SHA a revert commit names, in the sentence Git writes.
    public static func revertedSha(in message: String) -> String? {
        message.firstMatch(of: /(?i)this reverts commit ([0-9a-f]{7,40})/).map { String($0.1).lowercased() }
    }

    /// The account ID inside a GitHub noreply address: `123+login@users.noreply.github.com`.
    static func noreplyAccount(_ email: String) -> Int64? {
        email.firstMatch(of: /^(\d+)\+[^@]+@users\.noreply\.github\.com$/).flatMap { Int64($0.1) }
    }

    static func isOwn(_ actor: RemoteActor, _ identities: [DeveloperIdentity]) -> Bool {
        guard let id = actor.id else { return false }
        return identities.contains { $0.isTrusted && $0.externalUserId == id }
    }

    static func isOwn(email: String, _ identities: [DeveloperIdentity]) -> Bool {
        let email = email.lowercased()
        if let account = noreplyAccount(email),
            identities.contains(where: { $0.isTrusted && $0.externalUserId == account })
        {
            return true
        }
        return identities.contains { $0.isTrusted && $0.emailAlias == email }
    }

    /// Authorship of a commit. The committer and whoever pushed are ignored on purpose: neither proves
    /// who wrote the code.
    public static func commit(
        author: RemoteActor, email: String?, coAuthors: [String], identities: [DeveloperIdentity]
    ) -> (Attribution, Attribution.Basis) {
        if author.isBot { return (.bot, .botAccount) }
        let sharesWithMe = coAuthors.contains { isOwn(email: $0, identities) }
        if isOwn(author, identities) {
            return coAuthors.isEmpty ? (.own, .accountId) : (.coauthored, .coAuthorTrailer)
        }
        if author.id != nil {
            return sharesWithMe ? (.coauthored, .coAuthorTrailer) : (.team, .otherAccount)
        }
        // No account behind the commit: only an e-mail the person confirmed counts, and it says so.
        if let email, isOwn(email: email, identities) {
            return coAuthors.isEmpty ? (.own, .confirmedEmail) : (.coauthored, .coAuthorTrailer)
        }
        return sharesWithMe ? (.coauthored, .coAuthorTrailer) : (.ambiguous, .unlinkedEmail)
    }

    /// A pull request or an issue: the account that opened it; merging someone else's is a review action.
    public static func opened(by author: RemoteActor, mergedBy: RemoteActor? = nil, identities: [DeveloperIdentity])
        -> (Attribution, Attribution.Basis)
    {
        if author.isBot { return (.bot, .botAccount) }
        if isOwn(author, identities) { return (.own, .accountId) }
        if let mergedBy, isOwn(mergedBy, identities) { return (.review, .mergeAction) }
        return author.id == nil ? (.ambiguous, .unlinkedEmail) : (.team, .otherAccount)
    }

    public static func review(by author: RemoteActor, identities: [DeveloperIdentity]) -> (
        Attribution, Attribution.Basis
    ) {
        if author.isBot { return (.bot, .botAccount) }
        if isOwn(author, identities) { return (.review, .reviewAction) }
        return author.id == nil ? (.ambiguous, .unlinkedEmail) : (.team, .otherAccount)
    }

    /// Classifies stored evidence again, after the person added or removed an identity. A correction made
    /// by hand and a bot stay as they are.
    public static func reclassified(_ evidence: Evidence, identities: [DeveloperIdentity])
        -> (Attribution, Attribution.Basis)
    {
        guard evidence.attributionBasis != .corrected, evidence.attribution != .bot else {
            return (evidence.attribution, evidence.attributionBasis)
        }
        let author = RemoteActor(id: evidence.authorId, login: evidence.authorLogin)
        switch evidence.kind {
        case .commit:
            return commit(
                author: author, email: evidence.authorEmail, coAuthors: evidence.coAuthors, identities: identities)
        case .pullRequest, .issue:
            return opened(by: author, mergedBy: evidence.mergedById.map { RemoteActor(id: $0) }, identities: identities)
        case .review:
            return review(by: author, identities: identities)
        case .checkRun:
            return (.bot, .botAccount)
        }
    }
}

public enum EvidenceBuilder {
    /// Turns one read of a repository into evidence. Pure: the same read gives the same evidence.
    public static func evidence(
        from batch: RemoteBatch, repository: ExternalRepository, identities: [DeveloperIdentity]
    ) -> [Evidence] {
        func make(
            _ kind: Evidence.Kind, _ externalId: String, title: String, occurredAt: Date, updatedAt: Date? = nil,
            _ who: (Attribution, Attribution.Basis), author: RemoteActor
        ) -> Evidence {
            Evidence(
                workspaceId: repository.workspaceId, repositoryId: repository.id, kind: kind, externalId: externalId,
                title: title, occurredAt: occurredAt, sourceUpdatedAt: updatedAt, ingestedAt: batch.readAt,
                authorId: author.id, authorLogin: author.login, attribution: who.0, attributionBasis: who.1)
        }
        var result: [Evidence] = []
        for commit in batch.commits {
            let coAuthors = AttributionRules.coAuthors(in: commit.message)
            var item = make(
                .commit, commit.sha.lowercased(),
                title: commit.message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "",
                occurredAt: commit.authoredAt,
                AttributionRules.commit(
                    author: commit.author, email: commit.authorEmail, coAuthors: coAuthors, identities: identities),
                author: commit.author)
            item.url = commit.url
            item.branch = commit.branch
            item.sha = commit.sha.lowercased()
            item.authorEmail = commit.authorEmail?.lowercased()
            item.coAuthors = coAuthors
            item.revertsSha = AttributionRules.revertedSha(in: commit.message)
            item.taskNumbers = TaskReference.numbers(in: commit.message)
            result.append(item)
        }
        for pull in batch.pulls {
            let cited = TaskReference.numbers(in: pull.headRef, pull.title, pull.body)
            var item = make(
                .pullRequest, String(pull.id), title: pull.title, occurredAt: pull.createdAt,
                updatedAt: pull.updatedAt,
                AttributionRules.opened(by: pull.author, mergedBy: pull.mergedBy, identities: identities),
                author: pull.author)
            item.number = pull.number
            item.url = pull.url
            item.state = pull.isMerged ? .merged : pull.isOpen ? (pull.isDraft ? .draft : .open) : .closed
            item.branch = pull.headRef
            item.baseBranch = pull.baseRef
            item.sha = pull.headSha.lowercased()
            item.mergedById = pull.mergedBy?.id
            item.checkSummary = summary(of: pull)
            item.taskNumbers = cited
            result.append(item)

            for review in pull.reviews {
                var entry = make(
                    .review, String(review.id), title: pull.title, occurredAt: review.submittedAt,
                    AttributionRules.review(by: review.author, identities: identities), author: review.author)
                entry.number = pull.number
                entry.url = review.url
                entry.state =
                    switch review.state.uppercased() {
                    case "APPROVED": .approved
                    case "CHANGES_REQUESTED": .changesRequested
                    default: .commented
                    }
                entry.taskNumbers = cited
                result.append(entry)
            }
            for check in pull.checks {
                var entry = make(
                    .checkRun, String(check.id), title: check.name, occurredAt: check.updatedAt,
                    (.bot, .botAccount), author: RemoteActor())
                entry.number = pull.number
                entry.url = check.url
                entry.state = check.state
                entry.sha = check.headSha.lowercased()
                entry.taskNumbers = cited
                result.append(entry)
            }
        }
        for issue in batch.issues {
            var item = make(
                .issue, String(issue.id), title: issue.title, occurredAt: issue.createdAt, updatedAt: issue.updatedAt,
                AttributionRules.opened(by: issue.author, identities: identities), author: issue.author)
            item.number = issue.number
            item.url = issue.url
            item.state = issue.isOpen ? .open : .closed
            item.taskNumbers = TaskReference.numbers(in: issue.title, issue.body)
            result.append(item)
        }
        return result
    }

    public static func summary(of pull: RemotePull) -> Evidence.CheckSummary {
        guard pull.checksReadable else { return .unreadable }
        // Only the checks of the current head say anything about what would be merged.
        let states = pull.checks.filter { $0.headSha.lowercased() == pull.headSha.lowercased() }.map(\.state)
        if states.isEmpty { return .absent }
        if states.contains(.failure) { return .failing }
        return states.contains(.pending) ? .pending : .passing
    }

    /// What to store when the same object is read again. Nil means "nothing new": a replay, or a read
    /// older than the one already stored, changes nothing.
    public static func merged(stored: Evidence?, incoming: Evidence) -> Evidence? {
        guard let stored else { return incoming }
        // Older reads never win; a newer one always does (a push, a review, a comment are news even when the
        // fields kept here look the same); a read of the same instant only when its content differs.
        let isNewer = incoming.sourceUpdatedAt > stored.sourceUpdatedAt
        let isSameInstantChange =
            incoming.sourceUpdatedAt == stored.sourceUpdatedAt && incoming.revision != stored.revision
        // A commit read first from a local clone moves to the GitHub repository that also has it.
        let movesRepository = incoming.repositoryId != stored.repositoryId
        guard isNewer || isSameInstantChange || movesRepository else { return nil }
        var result = incoming
        result.id = stored.id
        result.ingestedAt = stored.ingestedAt
        // A correction made by the person outlives new reads.
        if stored.attributionBasis == .corrected {
            result.attribution = stored.attribution
            result.attributionBasis = .corrected
        }
        return result
    }
}
