import Foundation
import Security

/// Server addresses + how we authenticate. The secret (long-lived token or OAuth refresh token) lives in the Keychain only;
/// OAuth access tokens are kept in memory (`HAAuth`).
/// `localURL`: on one of `homeSSIDs` when the Wi-Fi name is readable, otherwise when it answers like an HA server.
/// `remoteURL` (Nabu Casa) must be https.
/// `viaVPN`: the local address is reached over a VPN from anywhere – no remote address, no home Wi-Fi, always local.
struct Credentials: Equatable {
    var localURL: URL?
    var remoteURL: URL?
    var homeSSIDs: [String] = []
    var viaVPN = false
    var auth: Auth

    enum Auth: Codable, Equatable {
        /// Pasted long-lived access token (HA → Profile → Security).
        case longLived(String)
        /// HA login (OAuth): short-lived access tokens are fetched with this refresh token.
        case oauth(refresh: String)

        /// Stable view identity for the signed-in session (changes on re-login / new token).
        var id: String {
            switch self {
            case .longLived(let t): return "llat-" + t.suffix(6)
            case .oauth(let r): return "oauth-" + r.suffix(6)
            }
        }
    }

    /// OAuth client: the page lists `redirect` as an allowed redirect_uri (`auth-page/` – Cloudflare Worker).
    static let clientID = "https://auth.homatic.app/"
    static let redirect = "homatic://auth"

    static func websocketURL(_ base: URL) -> URL {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.scheme = (c.scheme == "https") ? "wss" : "ws"
        c.path = "/api/websocket"
        c.query = nil
        return c.url!
    }

    /// "homeassistant.local:8123" → "http://homeassistant.local:8123"; drops path / trailing slash. Nil if not a URL.
    static func normalize(_ raw: String, defaultScheme: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if !s.contains("://") { s = "\(defaultScheme)://\(s)" }
        guard var c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = c.host, !host.isEmpty else { return nil }
        c.scheme = scheme
        c.path = ""; c.query = nil; c.fragment = nil
        return c.url
    }

    private static let service = "com.istvanmakary.homatic"
    private static let legacyURLKey = "ha_base_url"
    private static let localKey = "ha_local_url"
    private static let ssidKey = "ha_home_ssids"
    private static let remoteKey = "ha_remote_url"
    private static let vpnKey = "ha_via_vpn"
    private static let keychainVersionKey = "keychain_v2"

    /// Shared with the widget extension (App Group).
    private static var defaults: UserDefaults { AppGroup.defaults }

    /// Debug builds can be pointed at a server via launch environment (HA_URL / HA_TOKEN); never persisted.
    static func load() -> Credentials? {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let u = env["HA_URL"], let url = URL(string: u), let t = env["HA_TOKEN"], !t.isEmpty {
            return Credentials(localURL: url, auth: .longLived(t))
        }
        #endif
        migrateDefaultsToGroup()
        let d = defaults
        guard let auth = keychainRead() else { return nil }
        migrateKeychainIfNeeded()
        var c = Credentials(localURL: d.string(forKey: localKey).flatMap(URL.init(string:)),
                            remoteURL: d.string(forKey: remoteKey).flatMap(URL.init(string:)),
                            homeSSIDs: d.stringArray(forKey: ssidKey) ?? [],
                            viaVPN: d.bool(forKey: vpnKey),
                            auth: auth)
        // Single-URL setups from before local/remote: https → remote, anything else → local.
        if c.localURL == nil, c.remoteURL == nil, let u = d.string(forKey: legacyURLKey).flatMap(URL.init(string:)) {
            if u.scheme == "https" { c.remoteURL = u } else { c.localURL = u }
            c.save()
            d.removeObject(forKey: legacyURLKey)
        }
        return (c.localURL != nil || c.remoteURL != nil) ? c : nil
    }

    func save() {
        let d = Self.defaults
        d.set(localURL?.absoluteString, forKey: Self.localKey)
        d.set(remoteURL?.absoluteString, forKey: Self.remoteKey)
        d.set(homeSSIDs, forKey: Self.ssidKey)
        d.set(viaVPN, forKey: Self.vpnKey)
        Self.keychainWrite(auth)
    }

    static func clear() {
        for d in [defaults, .standard] {
            for k in [legacyURLKey, localKey, remoteKey, ssidKey, vpnKey] { d.removeObject(forKey: k) }
        }
        SecItemDelete(baseQuery as CFDictionary)
        SecItemDelete(legacyQuery as CFDictionary)
    }

    /// Addresses saved by builds before the widgets were in the app's own defaults: moved to the group once.
    /// No flag – the extension (whose own defaults are empty) must not mark it done before the app has run.
    private static func migrateDefaultsToGroup() {
        let old = UserDefaults.standard, new = defaults
        guard old !== new, new.string(forKey: localKey) == nil, new.string(forKey: remoteKey) == nil,
              new.string(forKey: legacyURLKey) == nil else { return }
        let keys = [legacyURLKey, localKey, remoteKey, ssidKey]
        guard keys.contains(where: { old.object(forKey: $0) != nil }) else { return }
        for k in keys { if let v = old.object(forKey: k) { new.set(v, forKey: k) } }
        for k in keys { old.removeObject(forKey: k) }
    }

    /// The shared Keychain group (app + widgets), when the build has it.
    private static var baseQuery: [String: Any] {
        var q = legacyQuery
        if let group = AppGroup.keychainGroup { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    /// Any group: finds items written by builds before the shared group (the app's own group).
    private static var legacyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "token"]
    }

    /// JSON-encoded `Auth`; items written by older builds are the bare long-lived token.
    /// Moves an item from before the shared group into it first (only the app can see those).
    private static func keychainRead() -> Auth? {
        if let a = read(baseQuery) { return a }
        guard AppGroup.keychainGroup != nil, let (old, group) = legacyItem() else { return nil }
        if add(old, baseQuery) == errSecSuccess, let group {
            var q = legacyQuery
            q[kSecAttrAccessGroup as String] = group
            SecItemDelete(q as CFDictionary)
        }
        return decode(old)
    }

    /// The item outside the shared group, with the group it is in.
    private static func legacyItem() -> (Data, String?)? {
        var q = legacyQuery
        q[kSecReturnData as String] = true
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let item = out as? [String: Any],
              let data = item[kSecValueData as String] as? Data else { return nil }
        return (data, item[kSecAttrAccessGroup as String] as? String)
    }

    private static func read(_ query: [String: Any]) -> Auth? { readData(query).flatMap(decode) }

    private static func readData(_ query: [String: Any]) -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    private static func decode(_ d: Data) -> Auth? {
        if let a = try? JSONDecoder().decode(Auth.self, from: d) { return a }
        return String(data: d, encoding: .utf8).flatMap { $0.isEmpty ? nil : .longLived($0) }
    }

    /// Never leaves the device (not in backups / device transfer).
    private static let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    private static func keychainWrite(_ auth: Auth) {
        guard let data = try? JSONEncoder().encode(auth) else { return }
        SecItemDelete(legacyQuery as CFDictionary)
        if add(data, baseQuery) != errSecSuccess { add(data, legacyQuery) }
    }

    @discardableResult
    private static func add(_ data: Data, _ query: [String: Any]) -> OSStatus {
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = accessibility
        return SecItemAdd(q as CFDictionary, nil)
    }

    /// Tokens saved by older builds were AfterFirstUnlock (backed up / migratable) – tighten once.
    private static func migrateKeychainIfNeeded() {
        guard !defaults.bool(forKey: keychainVersionKey) else { return }
        let status = SecItemUpdate(baseQuery as CFDictionary, [kSecAttrAccessible as String: accessibility] as CFDictionary)
        if status == errSecSuccess { defaults.set(true, forKey: keychainVersionKey) }
    }
}
