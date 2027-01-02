import Foundation
import Security

/// The app's `mobile_app` registration in Home Assistant: the webhook it reports to (notification actions, push
/// token changes, location) and the push token HA has. In the shared Keychain group – the webhook id fires events without
/// any other credential, so it gets the same protection as the HA token.
struct PushRegistration: Codable, Equatable {
    var webhookID: String
    /// nil: registered for location only, notifications off.
    var pushToken: String?
    /// `notify.<service>` HA made from the device name.
    var service: String
    /// The HA user it was made for (nil: made before this was kept). HA lets only that user open its push channel.
    var userID: String? = nil
    /// The device name HA knows it by (nil: registered before it was kept). Sent with every update – HA requires it.
    var deviceName: String? = nil

    /// Still this user's (or can't tell: no user given, or made before the user was kept).
    func belongs(to user: String?) -> Bool { user == nil || userID == nil || userID == user }

    /// The relay HA posts notifications to (`auth-page/worker.js`).
    static let pushURL = "https://auth.homatic.app/push"

    /// Like the Companion app's "Istvan Makary’s iPhone", plus "Homatic" so the two `notify` services don't collide.
    /// iOS doesn't reveal the phone's own name without a special entitlement, so it's built from the HA user's name.
    static func deviceName(user: String, model: String) -> String {
        let user = user.trimmingCharacters(in: .whitespaces)
        return user.isEmpty ? "\(model) Homatic" : "\(user)’s \(model) Homatic"
    }

    /// The `notify.mobile_app_<slug>` service HA makes from the device name (its `slugify`: accents folded,
    /// apostrophes dropped, other non-alphanumerics → `_`).
    static func service(deviceName: String) -> String {
        let folded = deviceName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
        let slug = folded.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).joined(separator: "_")
        return "mobile_app_" + slug
    }

    /// The `device_tracker` HA makes from the same device name (location).
    var trackerEntity: String { "device_tracker." + service.dropFirst("mobile_app_".count) }

    static func load() -> PushRegistration? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(PushRegistration.self, from: d)
    }

    func save() {
        guard let d = try? JSONEncoder().encode(self) else { return }
        SecItemDelete(Self.query as CFDictionary)
        var q = Self.query
        q[kSecValueData as String] = d
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    static func clear() { SecItemDelete(query as CFDictionary) }

    private static var query: [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "com.istvanmakary.homatic",
                                kSecAttrAccount as String: "push"]
        if let group = AppGroup.keychainGroup { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    /// `sandbox:<hex>` / `prod:<hex>`: the relay picks the APNs host by it. Debug builds are signed for the
    /// development environment, TestFlight / App Store ones for production. `voip`: the PushKit token, appended as
    /// `;voip:<hex>` – the relay sends doorbell calls there (CallKit rings even with the app closed).
    static func token(_ deviceToken: Data, voip: Data? = nil) -> String {
        #if DEBUG
        let env = "sandbox"
        #else
        let env = "prod"
        #endif
        var t = env + ":" + hex(deviceToken)
        if let voip { t += ";voip:" + hex(voip) }
        return t
    }

    /// The token already has a PushKit part (this device can ring for doorbell calls).
    static func hasVoIP(_ token: String?) -> Bool { token?.contains(";voip:") == true }

    private static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
}
