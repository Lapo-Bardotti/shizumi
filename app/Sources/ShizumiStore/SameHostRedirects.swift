import Foundation

/// Follows a redirect only to the same scheme, host and port. URLSession copies the request's headers to the
/// redirected request, so a token in `Authorization` or `x-api-key` would otherwise go wherever a server, or
/// someone in the middle of it, points. A refused redirect hands back the 3xx answer to the caller.
final class SameHostRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = SameHostRedirects()

    static func allows(from origin: URL?, to target: URL?) -> Bool {
        guard let origin, let target, let host = origin.host()?.lowercased() else { return false }
        return target.scheme?.lowercased() == origin.scheme?.lowercased()
            && target.host()?.lowercased() == host && target.port == origin.port
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        Self.allows(from: task.originalRequest?.url, to: request.url) ? request : nil
    }
}
