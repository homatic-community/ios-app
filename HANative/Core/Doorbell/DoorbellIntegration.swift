import Foundation

/// The Homatic integration in Home Assistant (homatic-community/ha-integration): the doorbells are set up there once
/// for every device, and HA itself rings the devices on its list. Without it (`unknown_command`) there's no doorbell
/// in the app: Profile → Doorbell points to the integration.
struct DoorbellRemote: Codable, Equatable, Sendable {
    var doorbells: [DoorbellConfig]

    init(doorbells: [DoorbellConfig]) {
        self.doorbells = doorbells
    }

    /// `homatic/doorbells`' result.
    init?(result j: JSON) {
        guard let list = j["doorbells"]?.array else { return nil }
        doorbells = list.compactMap { d in
            var c = DoorbellConfig(payload: d)
            c?.id = d["id"]?.string
            return c
        }
    }
}

/// Where this device's doorbells come from, per server: asked at every connect, kept for the next launch (the watcher
/// starts before the socket answers).
@MainActor @Observable
final class DoorbellIntegration {
    static let shared = DoorbellIntegration()

    /// The integration's answer per server; a server missing: no integration (or not asked yet, nothing kept).
    private(set) var remotes: [String: DoorbellRemote] = [:]

    func remote(server: String) -> DoorbellRemote? {
        if let r = remotes[server] { return r }
        guard let d = UserDefaults.standard.data(forKey: Self.key(server: server)),
              let r = try? JSONDecoder().decode(DoorbellRemote.self, from: d) else { return nil }
        return r
    }

    /// The doorbells this device reacts to (none without the integration).
    func configs(server: String) -> [DoorbellConfig] { remote(server: server)?.doorbells ?? [] }

    /// The servers that answered this launch (integration or not): until then Profile → Doorbell waits instead of
    /// pointing to the integration.
    private(set) var asked: Set<String> = []

    /// Asks HA. `unknown_command`: no integration. Any other failure keeps what was known (a reconnect mustn't switch
    /// a kiosk's doorbell off).
    func refresh(_ store: HAStore) async {
        let server = store.credentials.auth.id
        // The per-device setup of app versions before the integration (build 43 and older).
        UserDefaults.standard.removeObject(forKey: "doorbell_config.\(server)")
        switch await Self.fetch({ try await store.connection.command($0) }) {
        case .integration(let r): set(r, server: server); asked.insert(server)
        case .none: set(nil, server: server); asked.insert(server)
        case .failed: break
        }
    }

    func set(_ r: DoorbellRemote?, server: String) {
        remotes[server] = r
        if let r, let d = try? JSONEncoder().encode(r) { UserDefaults.standard.set(d, forKey: Self.key(server: server)) }
        else { UserDefaults.standard.removeObject(forKey: Self.key(server: server)) }
    }

    enum Fetched: Equatable { case integration(DoorbellRemote), none, failed }

    static func fetch(_ send: (JSON) async throws -> JSON) async -> Fetched {
        do {
            guard let r = DoorbellRemote(result: try await send(["type": "homatic/doorbells"])) else { return .failed }
            return .integration(r)
        } catch HAError.unknownCommand {
            return .none
        } catch {
            return .failed
        }
    }

    private static func key(server: String) -> String { "doorbell_remote.\(server)" }
}
