import Foundation
import Network
import os

/// The app's live connection, while it has one (`AppIntentsBridge`): Siri / Shortcuts use it instead of opening a
/// second one. Never set in the widget extension.
@MainActor
protocol HALiveSource: AnyObject {
    func callService(_ call: EntityService.Call, entityID: String) async throws
    func existingEntity(_ id: String) -> EntityModel?
    func allEntities() -> [EntityModel]
}

/// One-shot Home Assistant calls for Siri / Shortcuts and widgets, which can run with no UI (app in the background,
/// phone locked, widget extension). Uses the foreground app's socket if it is up (`liveSource`); otherwise one REST
/// request over the route `HARoute.pick` picks, with the saved credentials. Service calls are sent **once** (never resent after a timeout, like `performService`).
@MainActor
enum HAQuickClient {
    enum Failure: LocalizedError {
        case signedOut
        case http(Int, String?)

        var errorDescription: String? {
            switch self {
            case .signedOut: return String(localized: "Sign in to Homatic first.")
            case .http(let code, let message): return message ?? String(localized: "Home Assistant error (HTTP \(code))")
            }
        }
    }

    /// Reused across intents while the process lives, so OAuth refreshes the access token only when it expires.
    private static var auth: HAAuth?

    static func callService(_ call: EntityService.Call, entityID: String) async throws {
        if let live = liveSource?() {
            try await live.callService(call, entityID: entityID)
            return
        }
        let body = try JSON.object(["entity_id": .string(entityID)]).data()
        _ = try await request("api/services/\(call.domain)/\(call.service)", method: "POST", body: body)
    }

    /// The entity's current state (nil: no such entity).
    static func state(_ entityID: String) async throws -> EntityModel? {
        if let live = liveSource?() { return live.existingEntity(entityID) }
        do {
            return entity(from: try await request("api/states/\(entityID)"))
        } catch Failure.http(404, _) {
            return nil
        }
    }

    /// Every entity's state – builds the Siri catalog when the app hasn't saved one yet.
    static func allStates() async throws -> [EntityModel] {
        if let live = liveSource?() { return live.allEntities() }
        return (try await request("api/states").array ?? []).compactMap(entity(from:))
    }

    /// A JSON POST (mobile_app registration, webhooks), over the same route and auth as everything else here.
    @discardableResult
    static func post(_ path: String, _ body: JSON) async throws -> JSON {
        try await request(path, method: "POST", body: try body.data())
    }

    /// Any REST call (`method`: GET / POST / DELETE), e.g. the doorbell's automation config.
    @discardableResult
    static func send(_ path: String, method: String, body: JSON? = nil) async throws -> JSON {
        try await request(path, method: method, body: try body?.data())
    }

    /// The server and a valid access token over the picked route, plus a session that presents the client
    /// certificate – for connections this client doesn't make itself (the doorbell's call signalling WebSocket).
    static func endpoint() async throws -> (base: URL, token: String, session: URLSession) {
        guard let c = Credentials.load() else { throw Failure.signedOut }
        if auth?.auth != c.auth { auth = HAAuth(c.auth) }
        guard let auth, let (base, _) = await route(c) else { throw HAError.notHome }
        return (base, try await auth.accessToken(base: base), .haShared)
    }

    /// Raw bytes (notification images: `camera_proxy`, `/api/image/...`).
    static func data(_ path: String) async throws -> Data {
        try await raw(path, method: "GET", body: nil)
    }

    /// Set by the app: its store while foreground and connected (`AppIntentsBridge`).
    static var liveSource: (@MainActor () -> HALiveSource?)?

    /// Several entities' states, by id (missing ones left out). Few: one request each; many: one `api/states`.
    static func states(_ ids: [String]) async throws -> [String: EntityModel] {
        let wanted = Set(ids)
        if let live = liveSource?() {
            return Dictionary(uniqueKeysWithValues: wanted.compactMap { live.existingEntity($0) }.map { ($0.id, $0) })
        }
        if wanted.count > 3 {
            let all = (try await request("api/states").array ?? []).filter { wanted.contains($0["entity_id"]?.string ?? "") }
            return Dictionary(all.compactMap(entity(from:)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        return try await withThrowingTaskGroup(of: EntityModel?.self) { group in
            for id in wanted { group.addTask { try await state(id) } }
            var out: [String: EntityModel] = [:]
            for try await e in group { if let e { out[e.id] = e } }
            return out
        }
    }

    private static func entity(from j: JSON) -> EntityModel? {
        guard let id = j["entity_id"]?.string else { return nil }
        let e = EntityModel(id: id)
        e.exists = true
        e.state = j["state"]?.string ?? "unknown"
        e.attributes = j["attributes"]?.object ?? [:]
        if let d = j["last_changed"]?.string.flatMap(parseDate) { e.lastChanged = d }
        if let d = j["last_updated"]?.string.flatMap(parseDate) { e.lastUpdated = d } else { e.lastUpdated = e.lastChanged }
        return e
    }

    /// HA's ISO 8601 timestamps, with or without fractional seconds.
    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: - REST

    private static func request(_ path: String, method: String = "GET", body: Data? = nil) async throws -> JSON {
        (try? JSON.from(data: try await raw(path, method: method, body: body))) ?? .null
    }

    private static func raw(_ path: String, method: String, body: Data?) async throws -> Data {
        guard let c = Credentials.load() else { throw Failure.signedOut }
        if auth?.auth != c.auth { auth = HAAuth(c.auth) }
        guard let auth, let (base, route) = await route(c) else { throw HAError.notHome }
        do {
            return try await send(path, method: method, body: body, base: base, route: route, auth: auth)
        } catch Failure.http(401, _) where route == .local && c.remoteURL != nil {
            // Another HA on the "local" address (someone else's network): ours is the remote one.
            return try await send(path, method: method, body: body, base: c.remoteURL!, route: .remote, auth: auth)
        } catch Failure.http(401, _) {
            // OAuth: the cached access token may have been revoked – once more with a fresh one.
            guard case .oauth = c.auth else { throw HAError.authFailed("HTTP 401") }
            auth.forgetAccessToken()
            return try await send(path, method: method, body: body, base: base, route: route, auth: auth)
        } catch {
            lastRoute = nil // e.g. just left the Wi-Fi: pick again next time
            throw error
        }
    }

    /// The last pick, reused for a few seconds: a widget refreshing several entities probes the local address once.
    private static var lastRoute: (credentials: Credentials, base: URL, route: HARoute, at: Date)?
    private static var picking: Task<(URL, HARoute)?, Never>?

    private static func route(_ c: Credentials) async -> (URL, HARoute)? {
        if let r = lastRoute, r.credentials == c, Date().timeIntervalSince(r.at) < 15 { return (r.base, r.route) }
        if let picking { return await picking.value }
        let t = Task { await HARoute.pick(c, path: await currentPath()) }
        picking = t
        defer { picking = nil }
        let picked = await t.value
        lastRoute = picked.map { (c, $0.0, $0.1, Date()) }
        return picked
    }

    private static func send(_ path: String, method: String, body: Data?, base: URL, route: HARoute,
                             auth: HAAuth) async throws -> Data {
        // Only to the route just picked: https remote, or a local address that answered as HA.
        let token = try await auth.accessToken(base: base)
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = method
        req.httpBody = body
        req.timeoutInterval = route == .remote ? 10 : 6
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        let session = URLSession.ha(config)
        defer { session.finishTasksAndInvalidate() }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req, delegate: SameOriginRedirects.shared) }
        catch let e as URLError where e.code == .timedOut { throw HAError.timeout }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw Failure.http(status, (try? JSON.from(data: data))?["message"]?.string)
        }
        return data
    }

    /// The network right now (Wi-Fi / cellular) – a monitor reports it at once, then is dropped.
    private static func currentPath() async -> NWPath? {
        await withCheckedContinuation { c in
            let queue = DispatchQueue(label: "homatic.quick-path")
            let m = NWPathMonitor()
            let resumed = OSAllocatedUnfairLock(initialState: false)
            m.pathUpdateHandler = { p in
                guard resumed.withLock({ done in defer { done = true }; return !done }) else { return }
                m.cancel()
                c.resume(returning: p)
            }
            m.start(queue: queue)
        }
    }
}
