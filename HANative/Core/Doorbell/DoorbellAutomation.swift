import Foundation

/// The automation in Home Assistant that rings phones with the app closed: on the doorbell's signal it sends a
/// `homatic_call` notification to every device that turned "Ring when the app is closed" on, which the relay turns
/// into a VoIP push (CallKit). Written by the app itself (no blueprint): each device adds or removes its own
/// `notify` action; the last one out deletes it. Needs an admin user (HA's automation config API).
enum DoorbellAutomation {
    /// One per doorbell signal, so two doorbells get two automations.
    static func id(for c: DoorbellConfig) -> String {
        let slug = c.signal.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
        return "homatic_doorbell_\(slug)"
    }

    private static func path(_ c: DoorbellConfig) -> String { "api/config/automation/config/\(id(for: c))" }

    /// The ring's id, the same the app computes from the signal's `last_changed` (`DoorbellWatcher.ringID`), so a
    /// ring that arrives both ways is one call.
    static let idTemplate = "{{ as_timestamp(trigger.to_state.last_changed) | int }}"

    /// The automation for `services` (`mobile_app_…`), in HA's automation config format.
    static func build(_ c: DoorbellConfig, services: [String], message: String = String(localized: "Someone is at the door")) -> JSON {
        var trigger: [String: JSON] = ["trigger": "state", "entity_id": .string(c.signal)]
        switch c.signalKind {
        case .state(let v): trigger["to"] = .string(v)
        case .binary: trigger["to"] = "on"
        case .event: trigger["not_from"] = ["unavailable", "unknown"]; trigger["not_to"] = ["unavailable", "unknown"]
        }
        var call = c.payload.object ?? [:]
        call["id"] = .string(idTemplate)
        let actions: [JSON] = services.sorted().map { s in
            ["action": .string("notify.\(s)"), "continue_on_error": true,
             // ttl 0: FCM (Android) drops a ring it can't deliver at once – a late one is worthless.
             "data": ["title": .string(c.name), "message": .string(message), "data": ["homatic_call": .object(call), "ttl": 0]]]
        }
        return ["id": .string(id(for: c)),
                "alias": .string("Homatic – \(c.name)"),
                "description": "Made by the Homatic app (Profile → Doorbell): rings these devices like a phone call. Change it in the app.",
                "mode": "single",
                "triggers": [.object(trigger)],
                "conditions": [],
                "actions": .array(actions)]
    }

    /// The `notify.mobile_app_…` services an existing automation rings.
    static func services(in automation: JSON) -> [String] {
        (automation["actions"]?.array ?? []).compactMap { a in
            guard let s = a["action"]?.string, s.hasPrefix("notify.") else { return nil }
            return String(s.dropFirst("notify.".count))
        }
    }

    /// The current automation (nil: none yet).
    @MainActor
    static func load(_ c: DoorbellConfig) async throws -> JSON? {
        do { return try await HAQuickClient.send(path(c), method: "GET") }
        catch HAQuickClient.Failure.http(404, _) { return nil }
    }

    /// Adds / removes this device's service; rewrites the rest with this device's setup (the latest one wins).
    @MainActor
    static func set(_ service: String, ringing on: Bool, config c: DoorbellConfig) async throws {
        var services = Set(try await load(c).map(services(in:)) ?? [])
        if on { services.insert(service) } else { services.remove(service) }
        if services.isEmpty {
            do { try await HAQuickClient.send(path(c), method: "DELETE") }
            catch HAQuickClient.Failure.http(404, _) {}
        } else {
            try await HAQuickClient.send(path(c), method: "POST", body: build(c, services: Array(services)))
        }
    }
}
