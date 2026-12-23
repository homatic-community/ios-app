import Foundation

/// Minimal authenticated REST client for integration profiles (`POST /api/<path>`), over the same route as the
/// WebSocket (local / remote). Only `IntegrationProfiles` uses it.
///
/// - The URL is always the connected HA origin + `/api/` + a path that must exactly match a profile entry
///   (normalized: lowercase segments of [a-z0-9_], no `..`, `%`, `//`, query or fragment).
/// - Redirects are refused, so the bearer token never follows one.
/// - Responses over 256 KB or slower than 10 s fail. The token never appears in anything returned.
@MainActor
enum HARest {
    static let maxResponse = 262_144
    static let timeout: TimeInterval = 10

    enum Failure: Error, Equatable { case badPath, redirect, tooLarge, http(Int), notConnected, badResponse }

    static func isValidPath(_ p: String) -> Bool {
        p.range(of: "^[a-z0-9_]+(/[a-z0-9_]+)*$", options: .regularExpression) != nil
    }

    static func post(_ connection: HAConnection, path: String, body: JSON) async throws -> JSON {
        guard isValidPath(path) else { throw Failure.badPath }
        #if DEBUG
        if let mock = connection.mock { return try mock.rest(method: "POST", path: path, body: body) }
        #endif
        guard let base = connection.baseURL else { throw Failure.notConnected }
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw Failure.badPath }
        c.path = "/api/" + path
        c.query = nil
        c.fragment = nil
        guard let url = c.url, url.host == base.host, url.scheme == base.scheme, url.port == base.port else { throw Failure.badPath }
        let token = try await connection.frontendAccessToken(force: false).token
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpShouldHandleCookies = false
        req.httpBody = try body.data()
        let (data, resp) = try await session.data(for: req, delegate: NoRedirects.shared)
        guard let http = resp as? HTTPURLResponse else { throw Failure.badResponse }
        if (300..<400).contains(http.statusCode) { throw Failure.redirect }
        guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
        guard data.count <= maxResponse else { throw Failure.tooLarge }
        return data.isEmpty ? .null : ((try? JSON.from(data: data)) ?? .null)
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = timeout
        return URLSession(configuration: c, delegate: NoRedirects.shared, delegateQueue: nil)
    }()

    /// Refuses every redirect (the task then completes with the 3xx response, which `post` rejects); presents the client certificate.
    final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        static let shared = NoRedirects()
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) { HATLSDelegate.answer(challenge) }
    }
}
