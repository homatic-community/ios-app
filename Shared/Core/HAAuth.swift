import AuthenticationServices
import Foundation

/// The public demo home (`demo-server/`, a mock HA on Cloudflare) and its published, shared account.
enum DemoServer {
    static let url = URL(string: "https://demo.homatic.app")!
    static let username = "demo"
    static let password = "homatic-demo"
}

/// HA login (OAuth / IndieAuth) and access tokens. Long-lived tokens are used as is; with OAuth a 30-minute access
/// token is fetched with the refresh token and kept in memory only.
/// The refresh token goes only where the access token would: the route `HAConnection.pickRoute` chose
/// (https remote, or a local address that answered as HA).
@MainActor
final class HAAuth {
    enum Failure: LocalizedError {
        /// `invalid_grant`: the refresh token was revoked (HA → Profile → Security) or the user was removed.
        case revoked
        case badState
        case http(Int)

        var errorDescription: String? {
            switch self {
            case .revoked: return String(localized: "The session has expired. Please sign in again.")
            case .badState: return String(localized: "Sign-in failed. Please try again.")
            case .http(let code): return String(localized: "Sign-in failed (HTTP \(code))")
            }
        }
    }

    struct Token {
        let value: String
        let expires: Date
    }

    private(set) var auth: Credentials.Auth
    private var access: Token?
    /// The refresh in flight and the address it went to.
    private var refreshing: (base: URL, task: Task<Token, Error>)?

    #if DEBUG
    /// `HA_AUTH_EXPIRED=1`: the cached access token always counts as expired (every connect refreshes).
    private static let forceExpired = ProcessInfo.processInfo.environment["HA_AUTH_EXPIRED"] == "1"
    #endif

    /// Access tokens from a login that just happened, so the first connect doesn't refresh again. Keyed by refresh token.
    private static var handoff: [String: Token] = [:]

    init(_ auth: Credentials.Auth) {
        self.auth = auth
        if case .oauth(let r) = auth { access = Self.handoff.removeValue(forKey: r) }
    }

    /// Seconds the cached access token is still valid for (nil: none / long-lived).
    var validFor: TimeInterval? { access?.expires.timeIntervalSinceNow }

    /// The server rejected the access token: the next call refreshes.
    func forgetAccessToken() { access = nil }

    /// A usable access token: the cached one if valid for > `minValidity` s more, else one refresh (concurrent callers on the
    /// same address share it; a caller on another route doesn't wait for one stuck on the old, e.g. a dead local address).
    func accessToken(base: URL, minValidity: TimeInterval = 60) async throws -> String {
        guard case .oauth(let refresh) = auth else {
            if case .longLived(let t) = auth { return t }
            throw Failure.revoked
        }
        if let access, access.expires.timeIntervalSinceNow > minValidity, !Self.expiredForDebug { return access.value }
        if let refreshing, refreshing.base == base { return try await refreshing.task.value.value }
        let t = Task { try await Self.refresh(refresh, base: base) }
        refreshing = (base, t)
        defer { if refreshing?.task == t { refreshing = nil } }
        let token = try await t.value
        access = token
        return token.value
    }

    private static var expiredForDebug: Bool {
        #if DEBUG
        return forceExpired
        #else
        return false
        #endif
    }

    // MARK: - Login

    /// Browser login on `base` (`/auth/authorize`, password + MFA), then code → tokens.
    /// `authenticate` presents the web session and returns the callback URL (SwiftUI `webAuthenticationSession`).
    static func login(base: URL, authenticate: (URL) async throws -> URL) async throws -> Credentials.Auth {
        let state = UUID().uuidString
        var c = URLComponents(url: base.appendingPathComponent("auth/authorize"), resolvingAgainstBaseURL: false)!
        c.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: Credentials.clientID),
            URLQueryItem(name: "redirect_uri", value: Credentials.redirect),
            URLQueryItem(name: "state", value: state),
        ]
        let callback = try await authenticate(c.url!)
        return try await exchange(callback, state: state, base: base)
    }

    /// The demo server's shared account, signed in without a browser: its login page is a plain form, so the app posts
    /// the published demo credentials itself and reads the code from the redirect. Only ever sent to `DemoServer.url`.
    static func demoLogin() async throws -> Credentials.Auth {
        let base = DemoServer.url
        let state = UUID().uuidString
        var req = URLRequest(url: base.appendingPathComponent("auth/authorize"))
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "client_id", value: Credentials.clientID),
                           URLQueryItem(name: "redirect_uri", value: Credentials.redirect),
                           URLQueryItem(name: "state", value: state),
                           URLQueryItem(name: "username", value: DemoServer.username),
                           URLQueryItem(name: "password", value: DemoServer.password)]
        req.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (_, resp) = try await session.data(for: req, delegate: NoRedirects())
        guard let http = resp as? HTTPURLResponse, http.statusCode == 302,
              let location = http.value(forHTTPHeaderField: "Location"), let callback = URL(string: location),
              location.hasPrefix(Credentials.redirect) else { throw Failure.http((resp as? HTTPURLResponse)?.statusCode ?? 0) }
        return try await exchange(callback, state: state, base: base)
    }

    /// Callback (`homatic://auth?code=…&state=…`) → tokens; the fresh access token is handed to the first connect.
    private static func exchange(_ callback: URL, state: String, base: URL) async throws -> Credentials.Auth {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value else { throw Failure.badState }
        let json = try await post(base, "auth/token", ["grant_type": "authorization_code", "code": code,
                                                       "client_id": Credentials.clientID])
        guard let refresh = json["refresh_token"]?.string, let token = Self.token(json) else { throw Failure.badState }
        handoff = [refresh: token]
        return .oauth(refresh: refresh)
    }

    /// Keeps the 302 to `homatic://auth` as the answer instead of following it.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// Sign out: deletes the refresh token on the server (and every access token made with it). Best effort.
    func revoke(base: URL) async {
        guard case .oauth(let refresh) = auth else { return }
        _ = try? await Self.post(base, "auth/revoke", ["token": refresh], timeout: 5)
        access = nil
    }

    // MARK: - HTTP

    private static func refresh(_ refresh: String, base: URL) async throws -> Token {
        let started = Date()
        let json = try await post(base, "auth/token", ["grant_type": "refresh_token", "refresh_token": refresh,
                                                       "client_id": Credentials.clientID])
        guard let token = token(json) else { throw Failure.badState }
        AppLog.connection.notice("token refreshed via \(base.host() ?? "?", privacy: .public) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return token
    }

    private static func token(_ json: JSON) -> Token? {
        guard let t = json["access_token"]?.string else { return nil }
        return Token(value: t, expires: Date().addingTimeInterval(json["expires_in"]?.double ?? 1800))
    }

    private static func post(_ base: URL, _ path: String, _ form: [String: String], timeout: TimeInterval = 10) async throws -> JSON {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents()
        c.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        // `+` would read as a space in a form body.
        req.httpBody = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        let session = URLSession.ha(config)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: req, delegate: SameOriginRedirects.shared)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSON.from(data: data)) ?? .null
        if status == 400 || status == 403, json["error"]?.string == "invalid_grant" { throw Failure.revoked }
        guard status == 200 else { throw Failure.http(status) }
        return json
    }
}
