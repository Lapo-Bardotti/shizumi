import Foundation
import Security
import ShizumiCore

/// The one door to the network for GitHub. Tests put fixtures behind it; nothing else opens a socket.
public protocol GitHubTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: GitHubTransport {
    private let session: URLSession

    public init() {
        // No cookies and no cache on disk: responses of private repositories are not left behind.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: SameHostRedirects.shared)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.malformed }
        return (data, http)
    }
}

public enum GitHubAPIError: Error, Equatable, Sendable {
    /// The token expired or was revoked.
    case unauthorized
    /// GitHub refuses this resource to the token: missing permission or an approval that is pending.
    case forbidden
    case notFound
    /// GitHub's rate limit, with the wait it named: `retry-after` in seconds, or the reset of a spent quota.
    case rateLimited(retryAfter: TimeInterval?, reset: Date?)
    /// The name now belongs to another repository than the one that was linked.
    case repositoryChanged
    case http(Int)
    case malformed

    /// When reading may start again after a rate limit, following GitHub's REST guidance: `retry-after`
    /// first, then the reset of a spent quota, otherwise at least a minute. Never sooner than `now`.
    public static func resume(retryAfter: TimeInterval?, reset: Date?, now: Date) -> Date {
        if let retryAfter { return now.addingTimeInterval(retryAfter) }
        if let reset { return max(reset, now) }
        return now.addingTimeInterval(60)
    }
}

/// Reads GitHub's REST API with one token. Every request to the API is a GET: there is no code path
/// here that can change anything at GitHub (read-only).
public struct GitHubClient: Sendable {
    private let transport: any GitHubTransport
    private let api: URL
    private let token: String
    /// How many pages of one list are followed.
    /// A fixed cap keeps a first sync of a large repository bounded.
    static let pageLimit = 5

    public init(transport: any GitHubTransport, token: String, host: String = "github.com") {
        self.transport = transport
        self.token = token
        api = URL(string: host == "github.com" ? "https://api.github.com" : "https://\(host)/api/v3")!
    }

    // MARK: Access

    /// Who the token is and which repositories it reaches, grouped by owner.
    public func access(method: IntegrationConnection.Method) async throws -> RemoteAccess {
        let (data, response) = try await get("user")
        let user = try decode(Account.self, data)
        // Classic and OAuth tokens list their scopes here; fine-grained and app tokens send nothing.
        let scopes = response.value(forHTTPHeaderField: "x-oauth-scopes").map {
            $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var grants: [RemoteAccess.Grant] = []
        if method == .deviceFlow {
            let installations = try await pages("user/installations") {
                try self.decode(Installations.self, $0).installations
            }
            for installation in installations {
                var status: InstallationGrant.Status = installation.suspendedAt == nil ? .active : .suspended
                var repositories: [Repository] = []
                if status == .active {
                    do {
                        repositories = try await pages("user/installations/\(installation.id)/repositories") {
                            try self.decode(Repositories.self, $0).repositories
                        }
                    } catch GitHubAPIError.forbidden {
                        // Installed, but this token may not read it yet.
                        status = .pendingApproval
                    }
                }
                grants.append(
                    RemoteAccess.Grant(
                        installationId: installation.id, ownerAccountId: installation.account.id,
                        ownerLogin: installation.account.login ?? "", ownerType: installation.account.ownerType,
                        status: status, permissions: installation.permissions ?? [:],
                        repositories: repositories.map(\.remote)))
            }
        } else {
            let repositories = try await pages("user/repos", [URLQueryItem(name: "per_page", value: "100")]) {
                try self.decode([Repository].self, $0)
            }
            for (owner, owned) in Dictionary(grouping: repositories, by: \.owner.id).sorted(by: { $0.key < $1.key }) {
                guard let account = owned.first?.owner else { continue }
                grants.append(
                    RemoteAccess.Grant(
                        ownerAccountId: owner, ownerLogin: account.login ?? "", ownerType: account.ownerType,
                        repositories: owned.map(\.remote)))
            }
        }
        return RemoteAccess(userId: user.id, login: user.login ?? "", scopes: scopes, grants: grants)
    }

    // MARK: One repository

    /// Reads what changed in a repository since `since`: commits of the chosen branches and paths, pull
    /// requests with their reviews and checks, and issues.
    public func batch(for target: SyncTarget, since: Date?, now: Date) async throws -> RemoteBatch {
        let name = target.repository.fullName
        // The link is to GitHub's ID. If the name now answers with another ID, nothing of it is read.
        let found = try decode(Repository.self, try await get("repos/\(name)").0)
        guard found.id == target.repository.externalId else { throw GitHubAPIError.repositoryChanged }
        let window = since.map { [URLQueryItem(name: "since", value: Self.stamp($0))] } ?? []

        var commits: [RemoteCommit] = []
        for branch in target.branches {
            for path in target.paths.isEmpty ? [String?.none] : target.paths.map(Optional.some) {
                var query =
                    window + [URLQueryItem(name: "sha", value: branch), URLQueryItem(name: "per_page", value: "100")]
                if let path { query.append(URLQueryItem(name: "path", value: path)) }
                let found = try await pages("repos/\(name)/commits", query) { try self.decode([Commit].self, $0) }
                // A commit reachable from two read branches keeps the first branch it was seen on.
                commits += found.filter { commit in !commits.contains { $0.sha == commit.sha && $0.branch == branch } }
                    .map { $0.remote(branch: branch) }
            }
        }
        // The list does not say which files a commit changed; only one commit's own answer does. Read only
        // when a binding excludes paths, one request per new commit of the window.
        if target.needsFiles {
            for index in commits.indices {
                let detail = try decode(Commit.self, try await get("repos/\(name)/commits/\(commits[index].sha)").0)
                commits[index].files = detail.files?.map(\.filename)
            }
        }

        let listed = try await pages(
            "repos/\(name)/pulls",
            [
                URLQueryItem(name: "state", value: "all"), URLQueryItem(name: "sort", value: "updated"),
                URLQueryItem(name: "direction", value: "desc"), URLQueryItem(name: "per_page", value: "50"),
            ], limit: since == nil ? 1 : Self.pageLimit
        ) { try self.decode([Pull].self, $0) }
        var pulls: [RemotePull] = []
        for pull in listed where since.map({ pull.updatedAt >= $0 }) ?? true {
            // Only the single-pull answer says who merged it.
            let detail =
                pull.mergedAt == nil
                ? pull : try decode(Pull.self, try await get("repos/\(name)/pulls/\(pull.number)").0)
            let reviews = try await pages("repos/\(name)/pulls/\(pull.number)/reviews") {
                try self.decode([Review].self, $0)
            }
            var checks: [CheckRun] = []
            var readable = true
            do {
                checks = try await pages("repos/\(name)/commits/\(pull.head.sha)/check-runs") {
                    try self.decode(CheckRuns.self, $0).checkRuns
                }
            } catch GitHubAPIError.forbidden, GitHubAPIError.notFound {
                // Without permission to read checks nothing is concluded from their absence.
                readable = false
            }
            pulls.append(
                detail.remote(reviews: reviews.compactMap(\.remote), checks: checks.map(\.remote), readable: readable))
        }

        let issues = try await pages(
            "repos/\(name)/issues",
            window + [URLQueryItem(name: "state", value: "all"), URLQueryItem(name: "per_page", value: "100")]
        ) { try self.decode([Issue].self, $0) }
        // The issues list also returns pull requests; those were read above.
        return RemoteBatch(
            commits: commits, pulls: pulls, issues: issues.filter { $0.pullRequest == nil }.map(\.remote), readAt: now)
    }

    // MARK: Requests

    static func stamp(_ date: Date) -> String { date.formatted(.iso8601) }

    private func get(_ path: String, _ query: [URLQueryItem] = []) async throws -> (Data, HTTPURLResponse) {
        var components = URLComponents(url: api.appending(path: path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw GitHubAPIError.malformed }
        return try await get(url)
    }

    private func get(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        // The token only ever travels to the API host it was issued for, over TLS.
        guard url.scheme == "https", url.host() == api.host() else { throw GitHubAPIError.malformed }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Shizumi", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transport.send(request)
        switch response.statusCode {
        case 200..<300:
            return (data, response)
        case 401:
            throw GitHubAPIError.unauthorized
        case 403, 429:
            let retry = response.value(forHTTPHeaderField: "retry-after").flatMap(TimeInterval.init).map { max($0, 0) }
            let exhausted = response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0"
            let reset =
                exhausted
                ? response.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(TimeInterval.init)
                    .map(Date.init(timeIntervalSince1970:)) : nil
            // A secondary limit may come as a bare 403 whose message names it; any other 403 is a permission.
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = body?["message"] as? String ?? ""
            guard exhausted || retry != nil || response.statusCode == 429 || message.lowercased().contains("rate limit")
            else { throw GitHubAPIError.forbidden }
            throw GitHubAPIError.rateLimited(retryAfter: retry, reset: reset)
        case 404:
            throw GitHubAPIError.notFound
        default:
            throw GitHubAPIError.http(response.statusCode)
        }
    }

    /// Follows `Link: <…>; rel="next"` up to the page cap.
    private func pages<Item>(
        _ path: String, _ query: [URLQueryItem] = [], limit: Int = pageLimit, _ items: (Data) throws -> [Item]
    ) async throws -> [Item] {
        var (data, response) = try await get(path, query)
        var result = try items(data)
        var page = 1
        // A next page on another host ends the list: the token is never sent there.
        while page < limit, let next = Self.nextPage(response), next.scheme == "https", next.host() == api.host() {
            (data, response) = try await get(next)
            result += try items(data)
            page += 1
        }
        return result
    }

    static func nextPage(_ response: HTTPURLResponse) -> URL? {
        guard let link = response.value(forHTTPHeaderField: "link") else { return nil }
        return link.split(separator: ",").first { $0.contains("rel=\"next\"") }
            .flatMap { $0.firstMatch(of: /<([^>]+)>/) }.flatMap { URL(string: String($0.1)) }
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(type, from: data) } catch { throw GitHubAPIError.malformed }
    }
}

// MARK: - What GitHub answers

private struct Account: Decodable {
    var id: Int64
    var login: String?
    var type: String?

    var actor: RemoteActor { RemoteActor(id: id, login: login, isBot: type == "Bot") }
    var ownerType: InstallationGrant.OwnerType { type == "Organization" ? .organization : .user }
}

private struct Installations: Decodable {
    struct Installation: Decodable {
        var id: Int64
        var account: Account
        var suspendedAt: Date?
        var permissions: [String: String]?
    }
    var installations: [Installation]
}

private struct Repositories: Decodable {
    var repositories: [Repository]
}

private struct Repository: Decodable {
    var id: Int64
    var fullName: String
    var isPrivate: Bool
    var defaultBranch: String?
    var owner: Account

    enum CodingKeys: String, CodingKey {
        case id, fullName, owner, defaultBranch
        case isPrivate = "private"
    }

    var remote: RemoteAccess.Repository {
        RemoteAccess.Repository(
            externalId: id, fullName: fullName, ownerAccountId: owner.id, isPrivate: isPrivate,
            defaultBranch: defaultBranch ?? "main")
    }
}

private struct Commit: Decodable {
    struct Detail: Decodable {
        struct Person: Decodable {
            var email: String?
            var date: Date?
        }
        var message: String
        var author: Person?
    }
    var sha: String
    var htmlUrl: String?
    var commit: Detail
    /// The accounts GitHub linked to the commit. Null when the e-mail belongs to no account.
    var author: Account?
    var committer: Account?
    /// Only in the answer for one commit.
    var files: [File]?

    struct File: Decodable {
        var filename: String
    }

    func remote(branch: String) -> RemoteCommit {
        RemoteCommit(
            sha: sha, message: commit.message, authoredAt: commit.author?.date ?? .distantPast,
            author: author?.actor ?? RemoteActor(), authorEmail: commit.author?.email,
            committer: committer?.actor ?? RemoteActor(), url: htmlUrl ?? "", branch: branch)
    }
}

private struct Pull: Decodable {
    struct Ref: Decodable {
        var ref: String
        var sha: String
    }
    /// Only the branch name of the base is used; a base without its SHA still decodes.
    struct Base: Decodable {
        var ref: String
    }
    var id: Int64
    var number: Int
    var title: String
    var body: String?
    var state: String
    var draft: Bool?
    var mergedAt: Date?
    var mergedBy: Account?
    var mergeCommitSha: String?
    var htmlUrl: String?
    var createdAt: Date
    var updatedAt: Date
    var user: Account?
    var head: Ref
    var base: Base

    func remote(reviews: [RemoteReview], checks: [RemoteCheck], readable: Bool) -> RemotePull {
        RemotePull(
            id: id, number: number, title: title, body: body, isOpen: state == "open", isDraft: draft ?? false,
            isMerged: mergedAt != nil, mergedBy: mergedBy?.actor, mergeCommitSha: mergeCommitSha, headRef: head.ref,
            headSha: head.sha, baseRef: base.ref, author: user?.actor ?? RemoteActor(), createdAt: createdAt,
            updatedAt: updatedAt, url: htmlUrl ?? "", reviews: reviews, checks: checks, checksReadable: readable)
    }
}

private struct Review: Decodable {
    var id: Int64
    var user: Account?
    var state: String
    var submittedAt: Date?
    var htmlUrl: String?

    /// A review still being written has no submission date and is not evidence yet.
    var remote: RemoteReview? {
        submittedAt.map {
            RemoteReview(
                id: id, state: state, author: user?.actor ?? RemoteActor(), submittedAt: $0, url: htmlUrl ?? "")
        }
    }
}

private struct CheckRuns: Decodable {
    var checkRuns: [CheckRun]
}

private struct CheckRun: Decodable {
    var id: Int64
    var name: String
    var status: String
    var conclusion: String?
    var headSha: String
    var startedAt: Date?
    var completedAt: Date?
    var htmlUrl: String?

    var remote: RemoteCheck {
        RemoteCheck(
            id: id, name: name, status: status, conclusion: conclusion, headSha: headSha,
            updatedAt: completedAt ?? startedAt ?? .distantPast, url: htmlUrl ?? "")
    }
}

private struct Issue: Decodable {
    struct Marker: Decodable {}
    var id: Int64
    var number: Int
    var title: String
    var body: String?
    var state: String
    var htmlUrl: String?
    var createdAt: Date
    var updatedAt: Date
    var user: Account?
    var pullRequest: Marker?

    var remote: RemoteIssue {
        RemoteIssue(
            id: id, number: number, title: title, body: body, isOpen: state == "open",
            author: user?.actor ?? RemoteActor(), createdAt: createdAt, updatedAt: updatedAt, url: htmlUrl ?? "")
    }
}

// MARK: - Device flow

/// What the person types at GitHub to authorise this app, and until when.
public struct DeviceCode: Equatable, Sendable {
    public var deviceCode: String
    public var userCode: String
    public var verificationURL: URL
    public var expiresAt: Date
    public var interval: TimeInterval
}

public enum DevicePoll: Equatable, Sendable {
    case pending
    /// GitHub asks for a longer wait between polls.
    case slowDown
    case denied
    case expired
    case token(String)
}

/// GitHub's device flow for a GitHub App. It needs the app's client ID, which is public, and no client
/// secret: nothing secret is ever part of this app.
public enum DeviceFlow {
    public static func start(clientID: String, host: String = "github.com", transport: any GitHubTransport, now: Date)
        async throws -> DeviceCode
    {
        struct Answer: Decodable {
            var deviceCode: String
            var userCode: String
            var verificationUri: String
            var expiresIn: TimeInterval
            var interval: TimeInterval?
        }
        let answer: Answer = try await post("login/device/code", ["client_id": clientID], host, transport)
        // The address the person is sent to must be GitHub's own, over TLS.
        guard let url = URL(string: answer.verificationUri), url.scheme == "https", url.host() == host else {
            throw GitHubAPIError.malformed
        }
        return DeviceCode(
            deviceCode: answer.deviceCode, userCode: answer.userCode, verificationURL: url,
            expiresAt: now.addingTimeInterval(answer.expiresIn), interval: answer.interval ?? 5)
    }

    public static func poll(
        clientID: String, deviceCode: String, host: String = "github.com", transport: any GitHubTransport
    ) async throws -> DevicePoll {
        struct Answer: Decodable {
            var accessToken: String?
            var error: String?
        }
        let answer: Answer = try await post(
            "login/oauth/access_token",
            [
                "client_id": clientID, "device_code": deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ], host, transport)
        if let token = answer.accessToken, !token.isEmpty { return .token(token) }
        switch answer.error {
        case "authorization_pending": return .pending
        case "slow_down": return .slowDown
        case "access_denied": return .denied
        case "expired_token": return .expired
        default: throw GitHubAPIError.malformed
        }
    }

    private static func post<Answer: Decodable>(
        _ path: String, _ form: [String: String], _ host: String, _ transport: any GitHubTransport
    ) async throws -> Answer {
        guard let url = URL(string: "https://\(host)/\(path)") else { throw GitHubAPIError.malformed }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((body.percentEncodedQuery ?? "").utf8)
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else { throw GitHubAPIError.http(response.statusCode) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(Answer.self, from: data) } catch { throw GitHubAPIError.malformed }
    }
}

// MARK: - Credentials

/// Where tokens live. The database only knows the name of the item.
public protocol CredentialStore: Sendable {
    func token(for reference: String) throws -> String?
    func save(_ token: String, for reference: String) throws
    func delete(_ reference: String) throws
}

/// The login Keychain, one generic password per connection, readable only on this device.
public struct KeychainCredentialStore: CredentialStore {
    private static let service = "app.shizumi.mac.github"

    public init() {}

    private func query(_ reference: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
            kSecAttrAccount as String: reference,
        ]
    }

    public func token(for reference: String) throws -> String? {
        var query = query(reference)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    public func save(_ token: String, for reference: String) throws {
        try delete(reference)
        var item = query(reference)
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete(_ reference: String) throws {
        let status = SecItemDelete(query(reference) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

public struct KeychainError: Error, Equatable, Sendable {
    public var status: OSStatus
}

/// Tokens kept in memory only. For tests and for the screens rendered off-screen.
public final class MemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    public init() {}

    public func token(for reference: String) throws -> String? { lock.withLock { tokens[reference] } }
    public func save(_ token: String, for reference: String) throws { lock.withLock { tokens[reference] = token } }
    public func delete(_ reference: String) throws { lock.withLock { tokens[reference] = nil } }
}
