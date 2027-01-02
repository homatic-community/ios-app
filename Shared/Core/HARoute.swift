import Foundation
import Network

enum HAError: LocalizedError {
    case notConnected
    case authFailed(String)
    case server(String)
    /// `lovelace/config` on a dashboard with no stored config: the default one nobody took control of yet.
    case configNotFound
    case timeout
    case notHome
    /// HA's `unauthorized` (e.g. a `mobile_app` webhook of another user).
    case unauthorized(String)
    /// HA's `not_found` (e.g. a `mobile_app` webhook deleted in HA – the webhook itself still answers 200).
    case notFound(String)
    /// HA's `unknown_command`: an integration the command belongs to isn't installed (e.g. Homatic).
    case unknownCommand(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return String(localized: "Not connected")
        case .authFailed(let m): return String(localized: "Authentication failed: \(m)")
        case .server(let m): return m
        case .configNotFound: return String(localized: "No config found.")
        case .timeout: return String(localized: "The server is not responding")
        case .notHome: return String(localized: "The local address is unreachable and no remote address is set")
        case .unauthorized(let m), .notFound(let m), .unknownCommand(let m): return m
        }
    }
}

/// Local vs remote (Nabu Casa): shared by the app's socket (`HAConnection`) and the headless REST client
/// (`HAQuickClient`: Siri, widgets), which has no path monitor of its own – it passes a one-off path.
enum HARoute: Equatable {
    case local, remote

    var title: String { self == .local ? String(localized: "Local") : String(localized: "Remote") }

    /// The Wi-Fi name, where it can be read (the app sets this; the widget extension has no location access).
    @MainActor static var currentSSID: (@MainActor () async -> String?)?

    /// Local on a home Wi-Fi (by name, if set and readable); without a readable name, local when it answers like an
    /// HA server (checked without the token). Cellular, other Wi-Fi, or local failing → remote. Over a VPN: always local.
    @MainActor
    static func pick(_ c: Credentials, path: NWPath?, localFailedAt: Date? = nil) async -> (URL, HARoute)? {
        guard let local = c.localURL else { return c.remoteURL.map { ($0, .remote) } }
        if c.viaVPN { return (local, .local) }
        guard let remote = c.remoteURL else { return (local, .local) }
        if let p = path, p.status == .satisfied,
           !p.usesInterfaceType(.wifi), !p.usesInterfaceType(.wiredEthernet) { return (remote, .remote) }
        if let t = localFailedAt, Date().timeIntervalSince(t) < 60 { return (remote, .remote) }
        if !c.homeSSIDs.isEmpty, let ssid = await currentSSID?() {
            return c.homeSSIDs.contains(ssid) ? (local, .local) : (remote, .remote)
        }
        return await looksLikeHA(local) ? (local, .local) : (remote, .remote)
    }

    /// The token only goes to a local address that answers `GET /auth/providers` with HA's provider list within 2.5 s
    /// (a cold .local lookup can take ~1.6 s). Keeps it off random hosts on other networks, and decides local vs remote fast.
    /// Not `GET /api/` → 401: HA counts that as a failed login (log warning, "Login attempt failed", IP-ban counter).
    static func looksLikeHA(_ base: URL, timeout: TimeInterval = 2.5) async -> Bool {
        var req = URLRequest(url: base.appendingPathComponent("auth/providers"))
        req.timeoutInterval = timeout
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        let session = URLSession.ha(config)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return body["providers"] is [Any]
    }
}

/// Task delegate for requests that carry a token (header or form body): a redirect is followed only within the same
/// origin. URLSession would otherwise resend the `Authorization` header (and a 307's body) to wherever it points.
final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = SameOriginRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let from = task.originalRequest?.url, let to = request.url, Self.sameOrigin(from, to) else { return nil }
        return request
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased() && a.host()?.lowercased() == b.host()?.lowercased()
            && (a.port ?? defaultPort(a)) == (b.port ?? defaultPort(b))
    }

    private static func defaultPort(_ u: URL) -> Int { u.scheme?.lowercased() == "https" ? 443 : 80 }
}
