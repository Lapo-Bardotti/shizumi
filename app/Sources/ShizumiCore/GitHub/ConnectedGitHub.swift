import Foundation

/// A repository the Mac asks the connected service to monitor. GitHub's numeric ids, never the
/// name: names change on rename or transfer.
public struct ConnectedRepository: Equatable, Codable, Sendable {
    public var id: Int64
    public var installationId: Int64
    public var fullName: String

    public init(id: Int64, installationId: Int64, fullName: String) {
        self.id = id
        self.installationId = installationId
        self.fullName = fullName
    }
}

/// One object as the connected service last saw it (`GET /api/v1/github/evidence`, docs/portal/api.md).
public struct ConnectedEvidence: Equatable, Decodable, Sendable {
    public var cursor: Int64
    public var installationId: Int64
    public var repositoryId: Int64
    public var kind: Evidence.Kind
    public var externalId: String
    public var sourceUpdatedAt: Date
    /// `webhook` or `api`. A webhook-only state is a signal, not proof.
    public var source: String
    public var needsReconcile: Bool
    public var fields: JSONValue

    public init(
        cursor: Int64, installationId: Int64, repositoryId: Int64, kind: Evidence.Kind, externalId: String,
        sourceUpdatedAt: Date, source: String = "api", needsReconcile: Bool = false, fields: JSONValue
    ) {
        self.cursor = cursor
        self.installationId = installationId
        self.repositoryId = repositoryId
        self.kind = kind
        self.externalId = externalId
        self.sourceUpdatedAt = sourceUpdatedAt
        self.source = source
        self.needsReconcile = needsReconcile
        self.fields = fields
    }
}

public struct ConnectedEvidencePage: Equatable, Decodable, Sendable {
    public struct Queue: Equatable, Decodable, Sendable {
        public var queued: Int
        public var dead: Int

        public init(queued: Int, dead: Int) {
            self.queued = queued
            self.dead = dead
        }
    }

    public var items: [ConnectedEvidence]
    public var nextCursor: Int64
    public var queue: Queue

    public init(items: [ConnectedEvidence], nextCursor: Int64, queue: Queue = Queue(queued: 0, dead: 0)) {
        self.items = items
        self.nextCursor = nextCursor
        self.queue = queue
    }

    /// The service writes dates with `toISOString()`, milliseconds included.
    public static func decode(_ data: Data) throws -> ConnectedEvidencePage {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(
                text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))
            {
                return date
            }
            return try Date(text, strategy: .iso8601)
        }
        return try decoder.decode(ConnectedEvidencePage.self, from: data)
    }
}

/// The connected service, seen from the Mac: declare what it monitors, pull what it saw.
public protocol GitHubEvidenceSource: Sendable {
    /// The service's address. The pull position is kept per address.
    var baseURL: URL? { get }
    /// Replaces the whole monitored list. Anything left out loses its data on the service.
    func declare(_ repositories: [ConnectedRepository]) async throws(PortalTransportError)
    func evidence(after cursor: Int64, limit: Int) async throws(PortalTransportError) -> ConnectedEvidencePage
    /// A GitHub address where the owner authorises the App in the browser. The service issues the single-use
    /// `state` and checks it on GitHub's callback; the client secret never reaches this Mac.
    func authorizationURL() async throws(PortalTransportError) -> URL
}

/// Turns what the service saw of one repository into a read the existing rules understand. The service keeps
/// reviews and checks as their own objects; the rules want them on their pull request, so each pull request
/// gets the reviews and checks of this page plus those already stored. A review or check whose pull request is
/// not in the page rebuilds that pull request from what is stored, so its check summary follows.
public enum ConnectedBatch {
    public static func make(from items: [ConnectedEvidence], stored: [Evidence], readAt: Date) -> RemoteBatch {
        var batch = RemoteBatch(readAt: readAt)
        let reviews = items.filter { $0.kind == .review }
        let checks = items.filter { $0.kind == .checkRun }

        var pulls: [Int: (pull: RemotePull, reconciled: Bool)] = [:]
        for item in items where item.kind == .pullRequest {
            guard let pull = pull(item) else { continue }
            pulls[pull.number] = (pull, item.source == "api")
        }
        // Pull requests touched only through a review or a check.
        let touched =
            reviews.compactMap { $0.fields["pullRequestNumber"]?.int }
            + checks.flatMap { ($0.fields["pullRequestNumbers"]?.array ?? []).compactMap(\.int) }
        for number in Set(touched) where pulls[number] == nil {
            if let known = stored.first(where: { $0.kind == .pullRequest && $0.number == number }),
                let pull = pull(known)
            {
                pulls[number] = (pull, known.checkSummary != .unreadable)
            }
        }

        for (number, entry) in pulls.sorted(by: { $0.key < $1.key }) {
            var pull = entry.pull
            let head = pull.headSha.lowercased()
            var byReview: [Int64: RemoteReview] = [:]
            for old in stored where old.kind == .review && old.number == number {
                if let review = review(old) { byReview[review.id] = review }
            }
            for item in reviews where item.fields["pullRequestNumber"]?.int == number {
                if let review = review(item) { byReview[review.id] = review }
            }
            var byCheck: [Int64: RemoteCheck] = [:]
            for old in stored where old.kind == .checkRun && (old.number == number || old.sha == head) {
                if let check = check(old) { byCheck[check.id] = check }
            }
            for item in checks {
                let numbers = (item.fields["pullRequestNumbers"]?.array ?? []).compactMap(\.int)
                guard numbers.contains(number) || item.fields["sha"]?.string?.lowercased() == head else { continue }
                if let check = check(item) { byCheck[check.id] = check }
            }
            pull.reviews = byReview.values.sorted { $0.id < $1.id }
            pull.checks = byCheck.values.sorted { $0.id < $1.id }
            // A webhook alone does not say which checks exist: no check known is "unreadable", never "absent".
            pull.checksReadable = !pull.checks.isEmpty || entry.reconciled
            batch.pulls.append(pull)
        }

        for item in items {
            switch item.kind {
            case .commit: if let commit = commit(item) { batch.commits.append(commit) }
            case .issue: if let issue = issue(item) { batch.issues.append(issue) }
            case .pullRequest, .review, .checkRun: break
            }
        }
        return batch
    }

    // MARK: From the service

    static func actor(_ value: JSONValue?) -> RemoteActor {
        RemoteActor(
            id: value?["id"]?.double.flatMap { Int64(exactly: $0) }, login: value?["login"]?.string,
            isBot: value?["isBot"]?.bool ?? false)
    }

    static func date(_ value: JSONValue?) -> Date? {
        value?.string.flatMap {
            try? Date($0, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))
        }
            ?? value?.string.flatMap { try? Date($0, strategy: .iso8601) }
    }

    static func commit(_ item: ConnectedEvidence) -> RemoteCommit? {
        let fields = item.fields
        guard let sha = fields["sha"]?.string else { return nil }
        // A push names no account for the author: the login and e-mail are signals, not proof.
        return RemoteCommit(
            sha: sha, message: fields["message"]?.string ?? "",
            authoredAt: date(fields["occurredAt"]) ?? item.sourceUpdatedAt,
            author: RemoteActor(login: fields["author"]?["login"]?.string),
            authorEmail: fields["author"]?["email"]?.string, url: fields["url"]?.string ?? "",
            branch: fields["branch"]?.string ?? "", files: fields["files"]?.array?.compactMap(\.string))
    }

    static func pull(_ item: ConnectedEvidence) -> RemotePull? {
        let fields = item.fields
        guard let id = Int64(item.externalId), let number = fields["number"]?.int else { return nil }
        let state = fields["state"]?.string ?? "open"
        return RemotePull(
            id: id, number: number, title: fields["title"]?.string ?? "", body: fields["body"]?.string,
            isOpen: state == "open" || state == "draft", isDraft: state == "draft", isMerged: state == "merged",
            mergedBy: fields["mergedBy"].flatMap { $0 == .null ? nil : actor($0) },
            headRef: fields["branch"]?.string ?? "",
            headSha: fields["sha"]?.string ?? "", baseRef: fields["baseBranch"]?.string ?? "",
            author: actor(fields["author"]), createdAt: date(fields["createdAt"]) ?? item.sourceUpdatedAt,
            updatedAt: item.sourceUpdatedAt, url: fields["url"]?.string ?? "")
    }

    static func review(_ item: ConnectedEvidence) -> RemoteReview? {
        guard let id = Int64(item.externalId) else { return nil }
        return RemoteReview(
            id: id, state: item.fields["state"]?.string ?? "commented", author: actor(item.fields["author"]),
            submittedAt: date(item.fields["submittedAt"]) ?? item.sourceUpdatedAt)
    }

    static func check(_ item: ConnectedEvidence) -> RemoteCheck? {
        guard let id = Int64(item.externalId) else { return nil }
        return RemoteCheck(
            id: id, name: item.fields["name"]?.string ?? "", status: item.fields["status"]?.string ?? "queued",
            conclusion: item.fields["conclusion"]?.string, headSha: item.fields["sha"]?.string ?? "",
            updatedAt: item.sourceUpdatedAt)
    }

    static func issue(_ item: ConnectedEvidence) -> RemoteIssue? {
        let fields = item.fields
        guard let id = Int64(item.externalId), let number = fields["number"]?.int else { return nil }
        return RemoteIssue(
            id: id, number: number, title: fields["title"]?.string ?? "", body: fields["body"]?.string,
            isOpen: fields["state"]?.string != "closed", author: actor(fields["author"]),
            createdAt: item.sourceUpdatedAt, updatedAt: item.sourceUpdatedAt, url: fields["url"]?.string ?? "")
    }

    // MARK: From what is stored

    static func pull(_ stored: Evidence) -> RemotePull? {
        guard let id = Int64(stored.externalId), let number = stored.number else { return nil }
        return RemotePull(
            id: id, number: number, title: stored.title,
            // The body is not stored; its task references are, and they are all the body is read for.
            body: stored.taskNumbers.map(TaskReference.text(for:)).joined(separator: " "),
            isOpen: stored.state == .open || stored.state == .draft, isDraft: stored.state == .draft,
            isMerged: stored.state == .merged, mergedBy: stored.mergedById.map { RemoteActor(id: $0) },
            headRef: stored.branch ?? "", headSha: stored.sha ?? "", baseRef: stored.baseBranch ?? "",
            author: RemoteActor(id: stored.authorId, login: stored.authorLogin, isBot: stored.attribution == .bot),
            createdAt: stored.occurredAt, updatedAt: stored.sourceUpdatedAt, url: stored.url)
    }

    static func review(_ stored: Evidence) -> RemoteReview? {
        guard let id = Int64(stored.externalId) else { return nil }
        let state =
            switch stored.state {
            case .approved: "APPROVED"
            case .changesRequested: "CHANGES_REQUESTED"
            default: "COMMENTED"
            }
        return RemoteReview(
            id: id, state: state, author: RemoteActor(id: stored.authorId, login: stored.authorLogin),
            submittedAt: stored.occurredAt, url: stored.url)
    }

    static func check(_ stored: Evidence) -> RemoteCheck? {
        guard let id = Int64(stored.externalId) else { return nil }
        let running = stored.state == .pending
        return RemoteCheck(
            id: id, name: stored.title, status: running ? "in_progress" : "completed",
            conclusion: running ? nil : stored.state == .success ? "success" : "failure", headSha: stored.sha ?? "",
            updatedAt: stored.sourceUpdatedAt, url: stored.url)
    }
}
