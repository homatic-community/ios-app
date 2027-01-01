import Foundation
import PushKit
import os

/// PushKit: the VoIP token (sent to HA inside the push token, `PushManager.didRegisterVoIP`) and the doorbell calls
/// the relay sends to it. iOS wakes or launches the app for each one; it must be reported to CallKit right away, or
/// iOS stops delivering them – so even a broken payload rings (and ends) a call.
final class DoorbellVoIP: NSObject, PKPushRegistryDelegate {
    static let shared = DoorbellVoIP()
    private var registry: PKPushRegistry?
    private let log = Logger(subsystem: "com.istvanmakary.homatic", category: "doorbell")

    /// At launch, also a background one (the push that launched the app is delivered right after).
    @MainActor
    func start() {
        guard registry == nil, PushManager.available else { return }
        let r = PKPushRegistry(queue: .main)
        r.delegate = self
        r.desiredPushTypes = [.voIP]
        registry = r
    }

    func pushRegistry(_: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        guard type == .voIP else { return }
        let token = credentials.token
        MainActor.assumeIsolated { PushManager.shared.didRegisterVoIP(token) }
    }

    func pushRegistry(_: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        MainActor.assumeIsolated { PushManager.shared.didRegisterVoIP(nil) }
    }

    func pushRegistry(_: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType,
                      completion: @escaping () -> Void) {
        let call = Self.call(from: payload.dictionaryPayload)
        MainActor.assumeIsolated {
            let (config, id) = call ?? (DoorbellConfig(name: String(localized: "Doorbell"), signal: ""), UUID().uuidString)
            if call == nil { log.error("doorbell push without a usable homatic_call") }
            DoorbellCenter.shared.ring(config, id: id, push: true, completion: completion)
        }
    }

    /// `homatic_call` → the setup and the ring's id (`id` from the automation: the trigger's timestamp).
    static func call(from payload: [AnyHashable: Any]) -> (DoorbellConfig, String)? {
        guard let raw = payload["homatic_call"], JSONSerialization.isValidJSONObject(raw),
              let d = try? JSONSerialization.data(withJSONObject: raw), let j = try? JSON.from(data: d),
              let config = DoorbellConfig(payload: j) else { return nil }
        return (config, j["id"]?.string ?? UUID().uuidString)
    }
}
