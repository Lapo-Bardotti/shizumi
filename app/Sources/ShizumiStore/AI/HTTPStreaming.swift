import Foundation
import Security
import ShizumiCore

/// Where the remote provider's key lives. The key never goes into settings, logs or the database.
public protocol SecretStore: Sendable {
    func secret(named name: String) -> String?
    func setSecret(_ value: String?, named name: String) throws
}

public enum SecretName {
    public static let remoteAPIKey = "assistant.remote-api-key"
}

/// The login keychain, under the app's own service name.
public struct KeychainSecretStore: SecretStore {
    private let service = "app.shizumi.mac"

    public init() {}

    private func query(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: name,
        ]
    }

    public func secret(named name: String) -> String? {
        var query = query(name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func setSecret(_ value: String?, named name: String) throws {
        SecItemDelete(query(name) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var item = query(name)
        item[kSecValueData as String] = Data(value.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}

/// Keeps secrets in memory. For tests and for profiles that must not touch the real keychain.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public func secret(named name: String) -> String? { lock.withLock { values[name] } }
    public func setSecret(_ value: String?, named name: String) throws { lock.withLock { values[name] = value } }
}

enum HTTPStreaming {
    /// Posts JSON and yields every line of the response body. A status outside 2xx ends the stream
    /// with the provider's own message, when it sent one; the request is never echoed.
    static func lines(_ request: URLRequest, session: URLSession) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request, delegate: SameHostRedirects.shared)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        var body = ""
                        for try await line in bytes.lines { body += line }
                        let message =
                            JSONValue(text: body)?["error"]?["message"]?.string ?? JSONValue(text: body)?["error"]?
                            .string
                            ?? String(body.prefix(200))
                        throw ProviderError.http(status: status, message: message)
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The payload of every `data:` line of an event stream. The APIs used here put one JSON document
    /// per data line and repeat its type inside it, so the `event:` and blank lines carry nothing needed.
    static func events(_ request: URLRequest, session: URLSession) -> AsyncThrowingStream<String, any Error> {
        let lines = lines(request, session: session)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in lines where line.hasPrefix("data:") {
                        continuation.yield(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func post(_ url: URL, body: JSONValue, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(body.text.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }
}
