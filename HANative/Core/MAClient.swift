import Foundation

/// Music Assistant's own WebSocket API, reached through HA ingress with the HA token (no extra secret):
/// `supervisor/ingress/info` → add-on ingress URL, `supervisor/ingress/session` → a fresh session, then `<ingress>/ws` with that cookie.
/// MA trusts ingress and logs the HA user in. Works for non-admin users too while the MA panel isn't admin-only
/// (`supervisor/api` would need an admin); when it fails the app sticks to HA services.
@MainActor
final class MAClient {
    private unowned let connection: HAConnection
    private var task: URLSessionWebSocketTask?
    private var connecting: Task<Void, Error>?
    private var nextID = 1
    private var pending: [String: CheckedContinuation<JSON, Error>] = [:]
    private var partials: [String: [JSON]] = [:]
    private var ready: CheckedContinuation<Void, Error>?
    /// The add-on slug (from the HA panel), e.g. `d5369777_music_assistant`.
    var addonSlug: String?

    init(connection: HAConnection) { self.connection = connection }

    /// Reachable at all: only through an add-on's ingress (MA running outside HA has none).
    var available: Bool {
        #if DEBUG
        if connection.mock != nil { return true }
        #endif
        return addonSlug != nil
    }

    /// Drops the socket (HA reconnected / route changed); the next command connects again.
    func reset() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connecting?.cancel(); connecting = nil
        fail(HAError.notConnected)
    }

    func command(_ command: String, _ args: [String: JSON] = [:]) async throws -> JSON {
        #if DEBUG
        if let mock = connection.mock { return try mock.maCommand(command, args) }
        #endif
        try await ensureConnected()
        guard let task else { throw HAError.notConnected }
        let id = String(nextID); nextID += 1
        let msg: JSON = ["message_id": .string(id), "command": .string(command), "args": .object(args)]
        let text = String(data: try msg.data(), encoding: .utf8) ?? ""
        return try await withCheckedThrowingContinuation { c in
            pending[id] = c
            task.send(.string(text)) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in self?.pending.removeValue(forKey: id)?.resume(throwing: error) }
            }
        }
    }

    private func ensureConnected() async throws {
        if task != nil, connecting == nil { return }
        if let connecting { return try await connecting.value }
        let t = Task { try await connect() }
        connecting = t
        defer { connecting = nil }
        do { try await t.value } catch { task?.cancel(); task = nil; fail(error); throw error }
    }

    private func connect() async throws {
        guard let slug = addonSlug, let base = connection.baseURL else { throw HAError.server(String(localized: "Music Assistant is unavailable")) }
        let info = try await connection.command(["type": "supervisor/ingress/info", "slug": .string(slug)])
        let session = try await connection.command(["type": "supervisor/ingress/session", "slug": .string(slug)])
        guard let ingress = info["ingress_url"]?.string, let cookie = session["session"]?.string,
              var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw HAError.server(String(localized: "No MA ingress")) }
        comps.scheme = comps.scheme == "https" ? "wss" : "ws"
        comps.path = (ingress.hasSuffix("/") ? ingress : ingress + "/") + "ws"
        guard let url = comps.url else { throw HAError.server(String(localized: "Invalid MA address")) }
        var req = URLRequest(url: url)
        req.setValue("ingress_session=\(cookie)", forHTTPHeaderField: "Cookie")
        req.timeoutInterval = 10
        let t = URLSession.haShared.webSocketTask(with: req)
        t.maximumMessageSize = 64 * 1024 * 1024
        task = t
        nextID = 1
        t.resume()
        receive(t)
        // The server greets with its info (server_version) once the socket is up.
        try await withThrowingTaskGroup(of: Void.self) { g in
            g.addTask { @MainActor in try await withCheckedThrowingContinuation { self.ready = $0 } }
            g.addTask { try await Task.sleep(nanoseconds: 10_000_000_000); throw HAError.timeout }
            defer { g.cancelAll() }
            try await g.next()
        }
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.task === t else { return }
                switch result {
                case .success(let msg):
                    let data: Data? = switch msg {
                    case .string(let s): s.data(using: .utf8)
                    case .data(let d): d
                    @unknown default: nil
                    }
                    if let data, let json = try? JSON.from(data: data) { self.handle(json) }
                    self.receive(t)
                case .failure(let error):
                    self.task = nil
                    self.fail(error)
                }
            }
        }
    }

    private func handle(_ m: JSON) {
        if m["server_version"] != nil { ready?.resume(); ready = nil; return }
        guard let id = m["message_id"]?.string else { return }
        // Big lists arrive in chunks (`partial`), the last message completes them.
        if m["partial"]?.bool == true {
            partials[id, default: []] += m["result"]?.array ?? []
            return
        }
        guard let c = pending.removeValue(forKey: id) else { return }
        if let code = m["error_code"], !code.isNull {
            partials[id] = nil
            c.resume(throwing: HAError.server(m["details"]?.string ?? "MA hiba \(code.displayString)"))
        } else if let parts = partials.removeValue(forKey: id) {
            c.resume(returning: .array(parts + (m["result"]?.array ?? [])))
        } else {
            c.resume(returning: m["result"] ?? .null)
        }
    }

    private func fail(_ error: Error) {
        pending.values.forEach { $0.resume(throwing: error) }
        pending.removeAll()
        partials.removeAll()
        ready?.resume(throwing: error); ready = nil
    }
}
