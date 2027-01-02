import Foundation

/// The Homatic integration in Home Assistant (homatic-community/ha-integration): the doorbells are set up there once
/// for every device, and HA itself rings the devices on its list. Without it (`unknown_command`) there's no doorbell
/// in the app: Profile → Doorbell points to the integration.
struct DoorbellRemote: Codable, Equatable, Sendable {
    var doorbells: [DoorbellConfig]
    /// This device in HA (found by its webhook id); nil: not registered (notifications and location off).
    var device: Device?

    struct Device: Codable, Equatable, Sendable {
        var id: String
        var name: String
        var service: String
        /// Rings with the app closed.
        var ring: Bool
    }

    init(doorbells: [DoorbellConfig], device: Device? = nil) {
        self.doorbells = doorbells
        self.device = device
    }

    /// `homatic/doorbells`' result.
    init?(result j: JSON) {
        guard let list = j["doorbells"]?.array else { return nil }
        doorbells = list.compactMap { d in
            var c = DoorbellConfig(payload: d)
            c?.id = d["id"]?.string
            return c
        }
        if let d = j["device"], let id = d["id"]?.string {
            device = Device(id: id, name: d["name"]?.string ?? "", service: d["service"]?.string ?? "", ring: d["ring"]?.bool ?? false)
        }
    }
}

/// One Homatic device in HA (`homatic/devices`, admins only).
struct HomaticDevice: Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var service: String
    var user: String?
    var ring: Bool
    /// `no_push`, `no_voip`, `old_app`: why it can't ring with the app closed.
    var problems: [String] = []

    init(id: String, name: String, service: String, user: String? = nil, ring: Bool, problems: [String] = []) {
        self.id = id
        self.name = name
        self.service = service
        self.user = user
        self.ring = ring
        self.problems = problems
    }

    init?(_ j: JSON) {
        guard let id = j["id"]?.string else { return nil }
        self.init(id: id, name: (j["name"]?.string ?? "").replacingOccurrences(of: " Homatic", with: ""),
                  service: j["service"]?.string ?? "", user: j["user"]?.string, ring: j["ring"]?.bool ?? false,
                  problems: j["problems"]?.array?.compactMap(\.string) ?? [])
    }

    static func list(_ result: JSON) -> [HomaticDevice] { result["devices"]?.array?.compactMap(HomaticDevice.init) ?? [] }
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
        switch await Self.fetch({ try await store.connection.command($0) }, webhookID: PushManager.shared.registration?.webhookID) {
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

    static func fetch(_ send: (JSON) async throws -> JSON, webhookID: String?) async -> Fetched {
        var msg: [String: JSON] = ["type": "homatic/doorbells"]
        if let webhookID { msg["webhook_id"] = .string(webhookID) }
        do {
            guard let r = DoorbellRemote(result: try await send(.object(msg))) else { return .failed }
            return .integration(r)
        } catch HAError.unknownCommand {
            return .none
        } catch {
            return .failed
        }
    }

    /// Rings `device` (a `mobile_app` entry id) with the app closed, or stops: one's own device for anyone, any for admins.
    func setRing(_ device: String, _ on: Bool, store: HAStore) async throws {
        _ = try await store.connection.command(["type": "homatic/doorbell/ring", "device": .string(device), "enabled": .bool(on)])
        let server = store.credentials.auth.id
        if var r = remote(server: server), r.device?.id == device {
            r.device?.ring = on
            set(r, server: server)
        }
    }

    /// Every Homatic device (admins).
    func devices(store: HAStore) async throws -> [HomaticDevice] {
        HomaticDevice.list(try await store.connection.command(["type": "homatic/devices"]))
    }

    private static func key(server: String) -> String { "doorbell_remote.\(server)" }
}
