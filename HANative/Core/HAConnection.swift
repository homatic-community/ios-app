import Foundation
import Network
import Observation
import UIKit

/// Home Assistant WebSocket API client: commands, subscriptions, automatic reconnect,
/// and local ↔ remote (Nabu Casa) switching when the network changes.
@Observable
@MainActor
final class HAConnection {
    enum Status: Equatable { case disconnected, connecting, connected, failed(String) }
    /// Connected, but not usable / settled yet: checking a socket that may have died in the background,
    /// or still loading states, dashboards and registries after a (re)connect.
    enum Busy: Equatable { case verifying, syncing }
    struct LogEntry: Identifiable {
        let id: Int
        let date: Date
        let text: String
    }
    typealias Route = HARoute

    private(set) var status: Status = .disconnected
    private(set) var credentials: Credentials
    /// Route / base URL of the current (or last) connection.
    private(set) var route: Route?
    /// From `auth_ok` (e.g. "2026.12.1"), for the feedback form's metadata.
    private(set) var haVersion: String?
    private(set) var baseURL: URL?
    /// The refresh token was revoked: stopped until the user signs in again.
    private(set) var needsLogin = false
    private(set) var busy: Busy?
    /// The last events of the connection (route picks, token, auth, drops, timeouts) for Server settings – hosts only.
    private(set) var log: [LogEntry] = []

    /// Called after every (re)connect so the store can resubscribe.
    @ObservationIgnored var onConnected: (() async -> Void)?
    #if DEBUG
    /// Offline backend (catalog, fixtures): no socket, every command / subscription is answered locally.
    @ObservationIgnored var mock: MockBackend?
    #endif

    @ObservationIgnored private var task: URLSessionWebSocketTask?
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var pending: [Int: CheckedContinuation<JSON, Error>] = [:]
    @ObservationIgnored private var subscriptions: [Int: (JSON) -> Void] = [:]
    @ObservationIgnored private var authContinuation: CheckedContinuation<Void, Error>?
    @ObservationIgnored private var reconnectDelay: UInt64 = 1
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var stopped = true
    /// Local failed recently (e.g. HA restarting, or the Wi-Fi name was right but the server isn't there) → use remote for a while.
    @ObservationIgnored private var localFailedAt: Date?
    @ObservationIgnored private var lastPong = Date.distantPast
    /// Any message: a socket that is still delivering is alive, even if the pong is queued behind a big answer.
    @ObservationIgnored private var lastReceived = Date.distantPast
    @ObservationIgnored private var logID = 0
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var pathSignature: String?
    @ObservationIgnored private var auth: HAAuth
    /// Access token for the current connect attempt, fetched while the socket opens.
    @ObservationIgnored private var pendingToken: Task<String, Error>?
    /// While connected: refreshes the access token before it expires, so a route switch never waits for it.
    @ObservationIgnored private var tokenKeeper: Task<Void, Never>?

    init(credentials: Credentials) {
        self.credentials = credentials
        auth = HAAuth(credentials.auth)
        baseURL = credentials.localURL ?? credentials.remoteURL
    }

    func start() {
        #if DEBUG
        if mock != nil { startMock(); return }
        #endif
        startPathMonitor()
        guard !needsLogin, stopped || (task == nil && reconnectTask == nil && status != .connecting) else { return }
        stopped = false
        reconnectNow()
    }

    func stop() {
        stopped = true
        reconnectTask?.cancel(); reconnectTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        failAll(HAError.notConnected)
        status = .disconnected
        busy = nil
        tokenKeeper?.cancel(); tokenKeeper = nil
        pathMonitor?.cancel(); pathMonitor = nil; pathSignature = nil
    }

    /// Drops the socket and connects again (pull-to-refresh).
    func restart() {
        #if DEBUG
        if let mock { mock.dropSubscriptions(); startMock(); return } // a new socket has no subscriptions, like real HA
        #endif
        guard !needsLogin else { return }
        stopped = false
        localFailedAt = nil
        startPathMonitor()
        reconnectNow()
    }

    /// New addresses / home networks: saved, then reconnect over the right route.
    func update(_ c: Credentials) {
        #if DEBUG
        if mock != nil { return } // never touch the real saved credentials from an offline session
        #endif
        c.save()
        if c.auth != credentials.auth { auth = HAAuth(c.auth) }
        credentials = c
        restart()
    }

    /// App came to the foreground: the socket may have died in the background, or we may have left / arrived home.
    func appBecameActive() {
        #if DEBUG
        if mock != nil { return }
        #endif
        guard !needsLogin else { return }
        guard !stopped else { start(); return }
        Task {
            guard status == .connected, let t = task else {
                note("foreground: \(status == .connecting ? "connecting" : "not connected")")
                if task == nil || status != .connecting { reconnectNow() }
                return
            }
            // Until the pong: shown as connecting, and user actions wait instead of going into a dead socket.
            busy = .verifying
            let sent = Date()
            sendRaw(withID(["type": "ping"]).1)
            let wanted = await pickRoute()?.1
            guard task === t else { return }
            if wanted != route { note("foreground: route \(wanted.map { "\($0)" } ?? "none") wanted"); reconnectNow(); return }
            let window: TimeInterval = route == .remote ? 4 : 2
            while lastPong < sent, Date().timeIntervalSince(sent) < window {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard task === t, status == .connected else { return }
            if busy == .verifying { busy = nil }
            if lastPong < sent {
                note("foreground: no pong in \(Int(window)) s, reconnecting")
                reconnectNow()
            } else {
                note("foreground: socket alive (pong \(Self.ms(since: sent)) ms)")
            }
        }
    }

    /// Sign out: revokes the refresh token where it is safe to send it (the connected server, else the https remote).
    func signOut() async {
        let base = status == .connected ? baseURL : credentials.remoteURL
        stop()
        if let base { await auth.revoke(base: base) }
    }

    #if DEBUG
    private func startMock() {
        stopped = false
        route = .local
        baseURL = URL(string: "http://mock.local")
        status = .connected
        Task { await onConnected?() }
    }
    #endif

    // MARK: - Route selection

    /// Local on a home Wi-Fi (by name, if set and readable); without a readable name, local when it answers like an
    /// HA server (checked without the token). Cellular, other Wi-Fi, or local failing → remote.
    private func pickRoute() async -> (URL, Route)? {
        await Self.pickRoute(credentials, path: pathMonitor?.currentPath, localFailedAt: localFailedAt)
    }

    /// Shared with the headless clients (`HAQuickClient`: Siri, widgets).
    static func pickRoute(_ c: Credentials, path: NWPath?, localFailedAt: Date? = nil) async -> (URL, Route)? {
        await HARoute.pick(c, path: path, localFailedAt: localFailedAt)
    }

    static func looksLikeHA(_ base: URL, timeout: TimeInterval = 2.5) async -> Bool {
        await HARoute.looksLikeHA(base, timeout: timeout)
    }

    private func startPathMonitor() {
        guard pathMonitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.pathChanged(path) }
        }
        m.start(queue: .main)
        pathMonitor = m
    }

    /// Wi-Fi ↔ cellular, another Wi-Fi, network back: re-pick the route right away instead of waiting for the socket to time out.
    private func pathChanged(_ p: NWPath) {
        let sig = "\(p.status)|\(p.usesInterfaceType(.wifi))|\(p.usesInterfaceType(.cellular))|\(p.availableInterfaces.map(\.name))"
        let first = pathSignature == nil
        guard sig != pathSignature else { return }
        pathSignature = sig
        guard !first, !stopped, p.status == .satisfied else { return }
        note("network: \(p.usesInterfaceType(.wifi) ? "Wi-Fi" : p.usesInterfaceType(.cellular) ? "cellular" : "other")")
        localFailedAt = nil
        Task {
            await reevaluateRoute()
            // A fresh Wi-Fi can need a moment before the local server is reachable.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await reevaluateRoute()
        }
    }

    private func reevaluateRoute() async {
        guard !stopped else { return }
        let wanted = await pickRoute()?.1
        if status != .connected || wanted != route { reconnectNow() }
    }

    // MARK: - Socket

    private func reconnectNow() {
        reconnectTask?.cancel(); reconnectTask = nil
        reconnectDelay = 1
        Task { await connect() }
    }

    private func connect() async {
        guard !stopped else { return }
        task?.cancel(with: .goingAway, reason: nil); task = nil
        failAll(HAError.notConnected)
        status = .connecting
        busy = nil
        let picking = Date()
        guard let (url, r) = await pickRoute() else {
            note("no route")
            status = .failed(HAError.notHome.localizedDescription)
            return
        }
        guard !stopped, task == nil else { return }
        route = r
        baseURL = url
        note("connecting \(r) \(url.host() ?? "?") (route picked in \(Self.ms(since: picking)) ms)")
        let started = Date()
        // Only to the route just picked: https remote, or a local address that answered as HA.
        let auth = self.auth
        let tokenTask = Task {
            do {
                let token = try await auth.accessToken(base: url)
                self.note("token ready in \(Self.ms(since: started)) ms")
                return token
            } catch {
                self.note("token failed after \(Self.ms(since: started)) ms: \(error.localizedDescription)")
                throw error
            }
        }
        pendingToken = tokenTask
        var req = URLRequest(url: Credentials.websocketURL(url))
        req.timeoutInterval = r == .local ? 4 : 12
        let t = URLSession.haShared.webSocketTask(with: req)
        t.maximumMessageSize = 64 * 1024 * 1024
        task = t
        nextID = 1
        t.resume()
        receiveLoop(t)
        let timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: (r == .local ? 4 : 12) * 1_000_000_000)
            guard !Task.isCancelled, let self, self.task === t, self.status != .connected else { return }
            self.handleDisconnect(HAError.timeout)
        }
        do {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                authContinuation = c
            }
            timeout.cancel()
            guard task === t else { return }
            status = .connected
            busy = .syncing
            reconnectDelay = 1
            note("connected via \(r) in \(Self.ms(since: started)) ms")
            Telemetry.once("Connection.connected", key: "connected.\(r)", ["route": "\(r)"], value: Double(Self.ms(since: started)))
            keepTokenFresh()
            await onConnected?()
            if task === t, busy == .syncing {
                busy = nil
                note("synced in \(Self.ms(since: started)) ms")
            }
        } catch {
            timeout.cancel()
            guard task === t else { return }
            if case HAAuth.Failure.revoked = error { signedOutByServer(); return }
            handleDisconnect(error)
        }
    }

    /// The refresh token is gone (revoked in HA): nothing to retry until the user signs in again.
    private func signedOutByServer() {
        stopped = true
        needsLogin = true
        busy = nil
        note("refresh token revoked: sign-in needed")
        Telemetry.signal("Connection.signedOutByServer")
        task?.cancel(with: .goingAway, reason: nil); task = nil
        failAll(HAError.notConnected)
        tokenKeeper?.cancel(); tokenKeeper = nil
        status = .failed(HAAuth.Failure.revoked.localizedDescription)
    }

    /// Foreground only (tasks don't run while suspended): 5 min before the access token expires (~25 min after
    /// each refresh) fetch the next one.
    private func keepTokenFresh() {
        guard case .oauth = credentials.auth, tokenKeeper == nil else { return }
        tokenKeeper = Task { [weak self] in
            while !Task.isCancelled {
                let wait = max(30, (self?.auth.validFor ?? 0) - 300)
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled, let self, !self.stopped else { return }
                guard self.status == .connected, let base = self.baseURL else { continue }
                do { _ = try await self.auth.accessToken(base: base, minValidity: 360) }
                catch HAAuth.Failure.revoked { self.signedOutByServer(); return }
                catch {}
            }
        }
    }

    private func receiveLoop(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.task === t else { return }
                switch result {
                case .success(let msg):
                    self.lastReceived = Date()
                    let data: Data?
                    switch msg {
                    case .string(let s): data = s.data(using: .utf8)
                    case .data(let d): data = d
                    @unknown default: data = nil
                    }
                    if let data, let json = try? JSON.from(data: data) {
                        if case .array(let batch) = json { batch.forEach(self.handle) } else { self.handle(json) }
                    }
                    self.receiveLoop(t)
                case .failure(let error):
                    self.handleDisconnect(error)
                }
            }
        }
    }

    private func handle(_ msg: JSON) {
        switch msg["type"]?.string {
        case "auth_required":
            guard let tokenTask = pendingToken, let t = task else { return }
            Task {
                do {
                    let token = try await tokenTask.value
                    guard self.task === t else { return }
                    self.sendRaw(["type": "auth", "access_token": .string(token)])
                } catch {
                    guard self.task === t else { return }
                    self.authContinuation?.resume(throwing: error); self.authContinuation = nil
                }
            }
        case "auth_ok":
            haVersion = msg["ha_version"]?.string
            authContinuation?.resume(); authContinuation = nil
        case "auth_invalid":
            let m = msg["message"]?.string ?? "invalid token"
            // Another HA on a "local" address (someone else's network): not our server, go remote.
            if route == .local, credentials.remoteURL != nil {
                authContinuation?.resume(throwing: HAError.authFailed(m)); authContinuation = nil
                return
            }
            // OAuth: retry with a fresh access token – a revoked refresh token then ends in `needsLogin`.
            if case .oauth = credentials.auth {
                auth.forgetAccessToken()
                authContinuation?.resume(throwing: HAError.authFailed(m)); authContinuation = nil
                return
            }
            stopped = true
            authContinuation?.resume(throwing: HAError.authFailed(m)); authContinuation = nil
            status = .failed(String(localized: "Authentication failed: \(m)"))
        case "result":
            guard let id = msg["id"]?.int, let c = pending.removeValue(forKey: id) else { return }
            if msg["success"]?.bool == true { c.resume(returning: msg["result"] ?? .null) }
            else {
                let code = msg["error"]?["code"]?.string ?? "?", m = msg["error"]?["message"]?.string ?? ""
                AppLog.connection.error("command #\(id) failed (\(code, privacy: .public)): \(m, privacy: .public)")
                let message = m.isEmpty ? String(localized: "Unknown error") : m
                c.resume(throwing: code == "config_not_found" ? HAError.configNotFound
                         : code == "unauthorized" ? HAError.unauthorized(message)
                         : code == "not_found" ? HAError.notFound(message)
                         : code == "unknown_command" ? HAError.unknownCommand(message) : HAError.server(message))
            }
        case "event":
            if let id = msg["id"]?.int, let h = subscriptions[id] { h(msg["event"] ?? .null) }
        case "pong":
            lastPong = Date()
            if let id = msg["id"]?.int { pending.removeValue(forKey: id)?.resume(returning: .null) }
        default: break
        }
    }

    private func failAll(_ error: Error) {
        pending.values.forEach { $0.resume(throwing: error) }
        pending.removeAll()
        subscriptions.removeAll()
        authContinuation?.resume(throwing: error); authContinuation = nil
    }

    private func handleDisconnect(_ error: Error) {
        let wasRoute = route
        task?.cancel(); task = nil
        failAll(error)
        busy = nil
        guard !stopped else { return }
        note("dropped (\(wasRoute.map { "\($0)" } ?? "?")): \(error.localizedDescription)")
        // phase: drops while in the background are mostly iOS closing the socket, the active ones are the real problems.
        let phase = switch UIApplication.shared.applicationState {
        case .active: "active"
        case .background: "background"
        default: "inactive"
        }
        Telemetry.once("Connection.dropped", key: "dropped.\(Telemetry.kind(error)).\(phase)",
                       ["route": wasRoute.map { "\($0)" } ?? "-", "kind": Telemetry.kind(error), "phase": phase])
        status = .failed(ClientCertificate.explain(error) ?? error.localizedDescription)
        // Local didn't work: go remote immediately instead of backing off.
        if wasRoute == .local, credentials.remoteURL != nil {
            localFailedAt = Date()
            reconnectNow()
            return
        }
        let delay = reconnectDelay
        reconnectDelay = min(reconnectDelay * 2, 30)
        note("retry in \(delay) s")
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.reconnectTask = nil
            await self.connect()
        }
    }

    /// Adds a line to `log` (newest last, the last 60).
    private func note(_ text: String) {
        logID += 1
        log.append(LogEntry(id: logID, date: Date(), text: text))
        if log.count > 60 { log.removeFirst(log.count - 60) }
        AppLog.connection.notice("\(text, privacy: .public)")
    }

    private static func ms(since d: Date) -> Int { Int(Date().timeIntervalSince(d) * 1000) }

    private func sendRaw(_ msg: JSON) {
        guard let t = task, let d = try? msg.data(), let s = String(data: d, encoding: .utf8) else { return }
        t.send(.string(s)) { _ in }
    }

    private func withID(_ msg: JSON) -> (Int, JSON) {
        let id = nextID; nextID += 1
        var o = msg.object ?? [:]
        o["id"] = .number(Double(id))
        return (id, .object(o))
    }

    /// Absolute URL for a server-relative path (images), over the current route.
    func absolute(_ path: String) -> URL? {
        if path.hasPrefix("http") || path.hasPrefix("file:") { return URL(string: path) }
        #if DEBUG
        // Offline: server pictures (/local/…, camera proxy) can't load – show the catalog's placeholder.
        if mock != nil, path.hasPrefix("/") { return URL(string: MockBackend.placeholder(for: path)) }
        #endif
        guard let baseURL else { return nil }
        return URL(string: path, relativeTo: baseURL)?.absoluteURL
    }

    /// The session for a picture / file URL: the HA server's (client certificate) for its own host, the plain one elsewhere.
    func session(for url: URL) -> URLSession {
        url.host() != nil && url.host() == baseURL?.host() ? .haShared : .shared
    }

    /// Access token for the HA frontend in the settings web view (external auth): only the short-lived access token
    /// for the current route, the refresh token never leaves the app. `force`: the page's token was rejected.
    func frontendAccessToken(force: Bool) async throws -> (token: String, expiresIn: Int) {
        guard let base = baseURL else { throw HAError.notConnected }
        if force { auth.forgetAccessToken() }
        let token = try await auth.accessToken(base: base)
        return (token, Int(auth.validFor ?? 1800))
    }

    /// Sends a command and returns its `result`. With `timeout`: gives up after that many seconds (`HAError.timeout`)
    /// and checks the socket – no answer means it is probably dead. While data is still arriving (a resync on a slow
    /// link, the answer queued behind it) it waits longer, up to 15 s.
    @discardableResult
    func command(_ msg: JSON, timeout: TimeInterval? = nil) async throws -> JSON {
        #if DEBUG
        if let mock { return try await mock.command(msg) }
        #endif
        guard status == .connected, let t = task else { throw HAError.notConnected }
        let (id, full) = withID(msg)
        let timer = timeout.map { secs in
            Task { [weak self] in
                let sent = Date()
                try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
                while !Task.isCancelled, let self, self.task === t, self.pending[id] != nil,
                      Date().timeIntervalSince(self.lastReceived) < 2, Date().timeIntervalSince(sent) < 15 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                // Ids restart on every connect: only this socket's pending entry.
                guard !Task.isCancelled, let self, self.task === t, let c = self.pending.removeValue(forKey: id) else { return }
                self.note("\(msg["type"]?.string ?? "command") timed out after \(Self.ms(since: sent)) ms")
                c.resume(throwing: HAError.timeout)
                self.checkAlive(t)
            }
        }
        defer { timer?.cancel() }
        return try await withCheckedThrowingContinuation { c in
            pending[id] = c
            sendRaw(full)
        }
    }

    /// A command went unanswered: ping, and reconnect unless anything comes back within 2 s (local) / 4 s (remote)
    /// (a slow service, e.g. a long script, is no reason to drop a live socket).
    private func checkAlive(_ t: URLSessionWebSocketTask) {
        let sent = Date()
        let window: TimeInterval = route == .remote ? 4 : 2
        sendRaw(withID(["type": "ping"]).1)
        Task {
            while task === t, lastReceived < sent, Date().timeIntervalSince(sent) < window {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard task === t, lastReceived < sent else { return }
            note("silent for \(Int(window)) s after a timeout, reconnecting")
            reconnectNow()
        }
    }

    /// Subscribes; returns the subscription id (needed to unsubscribe).
    func subscribe(_ msg: JSON, handler: @escaping (JSON) -> Void) async throws -> Int {
        #if DEBUG
        if let mock { return try mock.subscribe(msg, handler: handler) }
        #endif
        guard status == .connected else { throw HAError.notConnected }
        let (id, full) = withID(msg)
        subscriptions[id] = handler
        do {
            _ = try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSON, Error>) in
                pending[id] = c
                sendRaw(full)
            }
        } catch {
            subscriptions[id] = nil
            throw error
        }
        return id
    }

    func unsubscribe(_ id: Int) {
        #if DEBUG
        if let mock { mock.unsubscribe(id); return }
        #endif
        guard subscriptions.removeValue(forKey: id) != nil, status == .connected else { return }
        Task { try? await command(["type": "unsubscribe_events", "subscription": .number(Double(id))]) }
    }

    func callService(_ domain: String, _ service: String, entityID: String? = nil, data: [String: JSON] = [:]) async {
        var msg: [String: JSON] = ["type": "call_service", "domain": .string(domain), "service": .string(service),
                                   "service_data": .object(data)]
        if let entityID { msg["target"] = ["entity_id": .string(entityID)] }
        do { try await command(.object(msg)) } catch { AppLog.actions.error("\(domain, privacy: .public).\(service, privacy: .public) on \(entityID ?? "-", privacy: .public) failed: \(error.localizedDescription, privacy: .public)") }
    }

    /// A user action's service call: waits up to 5 s (local) / 10 s (remote) for a connection (reconnect, local ↔ remote
    /// switch, or checking the socket after the app was in the background), then sends it **once**. Throws `.notConnected`,
    /// `.timeout` (6 s local / 10 s remote, longer while data is still arriving) or the server's error – never resends,
    /// since after a timeout it may already have run (a toggle would flip back, a script run twice).
    func performService(_ domain: String, _ service: String, entityID: String? = nil, data: [String: JSON] = [:]) async throws {
        var msg: [String: JSON] = ["type": "call_service", "domain": .string(domain), "service": .string(service),
                                   "service_data": .object(data)]
        if let entityID { msg["target"] = ["entity_id": .string(entityID)] }
        #if DEBUG
        if mock != nil { try await command(.object(msg)); return }
        #endif
        guard try await waitUntilConnected() else {
            note("\(domain).\(service): no connection in time")
            throw HAError.notConnected
        }
        try await command(.object(msg), timeout: route == .remote ? 10 : 6)
    }

    /// Waits up to 5 s (local) / 10 s (remote) for a usable socket – a reconnect, local ↔ remote switch, or checking the
    /// socket after the app was in the background; skips a running reconnect backoff. False when there is none by then.
    func waitUntilConnected() async throws -> Bool {
        #if DEBUG
        if mock != nil { return true }
        #endif
        guard status != .connected || busy == .verifying else { return true }
        guard !stopped else { return false }
        if status != .connected, status != .connecting { reconnectNow() }
        let deadline = Date().addingTimeInterval(route == .local ? 5 : 10)
        while status != .connected || busy == .verifying, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return status == .connected
    }

    /// Service call with `return_response` – returns the service's `response`.
    func callServiceResponse(_ domain: String, _ service: String, entityID: String? = nil, data: [String: JSON] = [:]) async throws -> JSON {
        var msg: [String: JSON] = ["type": "call_service", "domain": .string(domain), "service": .string(service),
                                   "service_data": .object(data), "return_response": true]
        if let entityID { msg["target"] = ["entity_id": .string(entityID)] }
        return try await command(.object(msg))["response"] ?? .null
    }

    /// `media_player/browse_media`; without an id it returns the player's root.
    func browseMedia(entityID: String, id: String? = nil, type: String? = nil) async throws -> JSON {
        var msg: [String: JSON] = ["type": "media_player/browse_media", "entity_id": .string(entityID)]
        if let id { msg["media_content_id"] = .string(id) }
        if let type { msg["media_content_type"] = .string(type) }
        return try await command(.object(msg))
    }
}
