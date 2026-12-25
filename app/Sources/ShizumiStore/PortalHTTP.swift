import Foundation
import Security
import ShizumiCore

/// The owner token, in the Keychain only (generic password). It never goes to the database, the action log,
/// UserDefaults or any log line: the only thing that reads it is the transport that sends it.
public struct PortalKeychain: Sendable {
    public static let defaultService = "app.shizumi.mac.portal"
    let service: String
    let account = "owner-token"

    public init(service: String = PortalKeychain.defaultService) {
        self.service = service
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func token() -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public var hasToken: Bool { token() != nil }

    /// Replaces the stored token. An empty one removes it.
    public func save(_ token: String) throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        delete()
        guard !token.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw PortalTransportError.rejected("keychain \(status)") }
    }

    public func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// `/api/v1` over HTTPS (plain HTTP only to this Mac, for development). One request per operation, the
/// bytes exactly as queued, the token in the `Authorization` header and nowhere else.
public struct URLSessionPortalTransport: PortalTransport, PortalReader {
    public let address: URL
    let token: String
    let session: URLSession
    let timeout: TimeInterval

    public var baseURL: URL? { address }

    /// Nil when the address cannot carry the token (not https, nor http to this Mac) or the token is empty.
    public init?(settings: PortalSettings, token: String?, session: URLSession = .shared, timeout: TimeInterval = 20) {
        guard let address = settings.url, let token, !token.isEmpty else { return nil }
        self.address = address
        self.token = token
        self.session = session
        self.timeout = timeout
    }

    func request(_ path: String, query: [URLQueryItem] = [], authorized: Bool = true) -> URLRequest {
        var url = address.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if authorized { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    public func send(_ body: Data) async throws(PortalTransportError) -> WireAck {
        var request = request(PortalWire.operationsPath)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, status) = try await exchange(request)
        guard status == 200 || status == 201 else { throw Self.error(status: status, body: data) }
        do { return try PortalWire.decode(WireAck.self, from: data) } catch {
            // An answer that says nothing about the operation: it may or may not be applied, so it is sent again.
            throw .unreachable("unreadable acknowledgement")
        }
    }

    public func upload(_ attachment: WireAttachment, data: Data) async throws(PortalTransportError) {
        var request = request("\(PortalWire.attachmentsPath)/\(attachment.id)")
        request.httpMethod = "PUT"
        request.setValue(attachment.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(attachment.clientId, forHTTPHeaderField: "X-Client-Id")
        request.setValue(attachment.reportId, forHTTPHeaderField: "X-Report-Id")
        request.setValue(attachment.sha256, forHTTPHeaderField: "X-Content-SHA256")
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.setValue(
            attachment.fileName.addingPercentEncoding(withAllowedCharacters: unreserved),
            forHTTPHeaderField: "X-File-Name")
        request.httpBody = data
        let (body, status) = try await exchange(request)
        guard status == 200 || status == 201 else { throw Self.error(status: status, body: body) }
    }

    /// True when the portal answers its health route, which needs no credentials.
    public func health() async -> Bool {
        (try? await exchange(request(PortalWire.healthPath, authorized: false)))?.1 == 200
    }

    /// What the server holds, without content: used to check the token and to reconcile after a restore.
    public func state(clientId: String? = nil) async throws(PortalTransportError) -> WireState {
        let (data, status) = try await exchange(
            request(PortalWire.statePath, query: clientId.map { [URLQueryItem(name: "clientId", value: $0)] } ?? []))
        guard status == 200 else { throw Self.error(status: status, body: data) }
        do { return try PortalWire.decode(WireState.self, from: data) } catch {
            throw .rejected("unreadable state")
        }
    }

    /// The access or the administration log of one client, newest first.
    public func events(_ log: WireEvent.Log, clientId: String?, limit: Int) async throws(PortalTransportError)
        -> [WireEvent]
    {
        var query = [URLQueryItem(name: "log", value: log.rawValue), URLQueryItem(name: "limit", value: "\(limit)")]
        if let clientId { query.append(URLQueryItem(name: "clientId", value: clientId)) }
        let (data, status) = try await exchange(request(PortalWire.eventsPath, query: query))
        guard status == 200 else { throw Self.error(status: status, body: data) }
        do { return try PortalWire.decode(WireEvents.self, from: data).events } catch {
            throw .rejected("unreadable events")
        }
    }

    /// What one member would see now, built by the portal's own access module.
    public func preview(membershipId: String) async throws(PortalTransportError) -> WirePreview {
        let (data, status) = try await exchange(
            request(PortalWire.previewPath, query: [URLQueryItem(name: "membershipId", value: membershipId)]))
        guard status == 200 else { throw Self.error(status: status, body: data) }
        do { return try PortalWire.decode(WirePreview.self, from: data) } catch {
            throw .rejected("unreadable preview")
        }
    }

    /// Paths of the connected GitHub mode (docs/portal/api.md, Connected GitHub mode).
    static let repositoriesPath = "/api/v1/github/repositories"
    static let evidencePath = "/api/v1/github/evidence"
    static let authorizePath = "/api/v1/github/authorize"

    func exchange(_ request: URLRequest) async throws(PortalTransportError) -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request, delegate: SameHostRedirects.shared)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            // URLError text says what failed on the network side; it never contains the request headers.
            throw .unreachable((error as? URLError)?.code.rawValue.description ?? "network")
        }
    }

    struct ErrorBody: Decodable {
        struct Detail: Decodable {
            var code: String
            var details: [String: Int]?
        }
        var error: Detail
    }

    /// The portal's rules (docs/portal/api.md, Errors): retry only 429, 500 and network failures; a 409 about revision
    /// or policy means the operation is obsolete; every other 4xx needs a change on the Mac.
    static func error(status: Int, body: Data) -> PortalTransportError {
        let detail = try? JSONDecoder().decode(ErrorBody.self, from: body).error
        let code = detail?.code ?? "http_\(status)"
        switch status {
        case 401: return .unauthorized
        case 429, 500...599: return .unreachable(code)
        case 409 where code == "stale_revision" || code == "stale_policy":
            return .stale(currentRevision: detail?.details?["currentRevision"] ?? 0)
        default: return .rejected(code)
        }
    }
}

extension URLSessionPortalTransport: GitHubEvidenceSource {
    public func declare(_ repositories: [ConnectedRepository]) async throws(PortalTransportError) {
        struct Body: Encodable { var repositories: [ConnectedRepository] }
        var request = request(Self.repositoriesPath)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(Body(repositories: repositories))
        let (data, status) = try await exchange(request)
        guard status == 200 else { throw Self.error(status: status, body: data) }
    }

    public func evidence(after cursor: Int64, limit: Int) async throws(PortalTransportError) -> ConnectedEvidencePage {
        let (data, status) = try await exchange(
            request(
                Self.evidencePath,
                query: [
                    URLQueryItem(name: "cursor", value: "\(cursor)"), URLQueryItem(name: "limit", value: "\(limit)"),
                ]
            ))
        guard status == 200 else { throw Self.error(status: status, body: data) }
        do { return try ConnectedEvidencePage.decode(data) } catch { throw .rejected("unreadable evidence") }
    }

    public func authorizationURL() async throws(PortalTransportError) -> URL {
        struct Answer: Decodable { var url: URL }
        var request = request(Self.authorizePath)
        request.httpMethod = "POST"
        let (data, status) = try await exchange(request)
        guard status == 200 else { throw Self.error(status: status, body: data) }
        // Only GitHub's own authorisation page is opened, whatever the service answers.
        guard let url = try? JSONDecoder().decode(Answer.self, from: data).url, url.scheme == "https",
            url.host() == "github.com", url.path() == "/login/oauth/authorize"
        else { throw .rejected("unexpected authorization address") }
        return url
    }
}
