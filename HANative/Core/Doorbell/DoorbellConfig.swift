import Foundation

/// One doorbell (video intercom) in Home Assistant, from any vendor: what signals a ring, the camera to show, what
/// opens the door and, optionally, the intercom's own answer / hang-up buttons. Set up in Profile → Doorbell, guessed
/// from the entities (`detect`). Also what a call carries (`homatic_call` in the VoIP push), so a phone that rings
/// with the app closed needs nothing else.
struct DoorbellConfig: Codable, Equatable, Sendable {
    /// Shown on the call screen and by CallKit ("Bejárat").
    var name: String
    /// The ring: a sensor reaching `ringValue` (Hikvision `call_state` → `ringing`), a doorbell `event` entity's new
    /// timestamp, or a `binary_sensor` turning on.
    var signal: String
    /// For a plain sensor: the state that means "ringing".
    var ringValue: String?
    var camera: String?
    /// A switch / lock / button / script that opens the door.
    var unlock: String?
    var answer: String?
    var hangup: String?
    /// Press `hangup` right after `answer` instead of at the end: the intercom answers (silencing the indoor stations)
    /// and then lets go of the door station, whose audio channel is free for talking from here (Hikvision: while the
    /// indoor station holds the call, the door station takes no one else's voice). Optional: older saved setups lack it.
    var hangUpOnAnswer: Bool?
    /// Talk through a go2rtc add-on stream (HA's own camera chain carries no backchannel for e.g. Hikvision ISAPI).
    /// nil: HA's two-way audio, where the camera supports it (`camera/capabilities` → `two_way_audio`).
    var go2rtcStream: String?
    /// Seconds an unanswered call rings (nil: `DoorbellCenter.ringTimeout`). Set in the Homatic integration.
    var timeout: Int?
    /// The Homatic integration's id of this doorbell (nil: set up on this device).
    var id: String?

    enum SignalKind: Equatable { case state(String), event, binary }

    var signalKind: SignalKind {
        switch Self.domain(signal) {
        case "event": return .event
        case "binary_sensor", "input_boolean": return .binary
        default: return .state(ringValue ?? "ringing")
        }
    }

    /// The signal's state (and its previous one) means a new ring.
    func isRing(_ state: String, previous: String?) -> Bool {
        guard !Self.unknown(state), state != previous else { return false }
        switch signalKind {
        case .state(let v): return state == v
        case .event: return previous.map { !Self.unknown($0) } ?? false // the first value after a reconnect isn't a ring
        case .binary: return state == "on"
        }
    }

    /// The ring is over on the intercom's side (answered elsewhere, dismissed, hung up). Event entities have no end:
    /// only the call's timeout ends them.
    func isOver(_ state: String) -> Bool {
        switch signalKind {
        case .state(let v): return state != v && !Self.unknown(state)
        case .event: return false
        case .binary: return state == "off"
        }
    }

    var hasEndSignal: Bool { !signal.isEmpty && signalKind != .event }

    /// The service that opens the door with `unlock`.
    var unlockService: (domain: String, service: String)? {
        guard let unlock else { return nil }
        switch Self.domain(unlock) {
        case "lock": return ("lock", "unlock")
        case "button", "input_button": return (Self.domain(unlock), "press")
        case "script": return ("script", "turn_on")
        default: return ("homeassistant", "turn_on")
        }
    }

    static func domain(_ id: String) -> String { String(id.prefix(while: { $0 != "." })) }
    private static func unknown(_ s: String) -> Bool { s == "unknown" || s == "unavailable" || s.isEmpty }

    // MARK: - Call payload

    /// The `homatic_call` object of a doorbell push (sent by the Homatic integration, or written by `DoorbellAutomation`).
    var payload: JSON {
        var o: [String: JSON] = ["name": .string(name), "signal": .string(signal)]
        if let ringValue { o["ring_value"] = .string(ringValue) }
        if let camera { o["camera"] = .string(camera) }
        if let unlock { o["unlock"] = .string(unlock) }
        if let answer { o["answer"] = .string(answer) }
        if let hangup { o["hangup"] = .string(hangup) }
        if hangUpOnAnswer == true { o["hangup_on_answer"] = true }
        if let go2rtcStream { o["go2rtc_stream"] = .string(go2rtcStream) }
        if let timeout { o["timeout"] = .number(Double(timeout)) }
        return .object(o)
    }

    init(name: String, signal: String, ringValue: String? = nil, camera: String? = nil, unlock: String? = nil,
         answer: String? = nil, hangup: String? = nil, hangUpOnAnswer: Bool? = nil, go2rtcStream: String? = nil,
         timeout: Int? = nil, id: String? = nil) {
        self.name = name
        self.signal = signal
        self.ringValue = ringValue
        self.camera = camera
        self.unlock = unlock
        self.answer = answer
        self.hangup = hangup
        self.hangUpOnAnswer = hangUpOnAnswer
        self.go2rtcStream = go2rtcStream
        self.timeout = timeout
        self.id = id
    }

    init?(payload j: JSON) {
        guard let signal = j["signal"]?.string else { return nil }
        self.init(name: j["name"]?.string ?? String(localized: "Doorbell"), signal: signal, ringValue: j["ring_value"]?.string,
                  camera: j["camera"]?.string, unlock: j["unlock"]?.string, answer: j["answer"]?.string,
                  hangup: j["hangup"]?.string, hangUpOnAnswer: j["hangup_on_answer"]?.bool, go2rtcStream: j["go2rtc_stream"]?.string,
                  timeout: j["timeout"]?.int)
    }

    // MARK: - Detection

    /// A guess from the entities: the Hikvision Doorbell add-on's (`sensor.<door>_call_state` with `button.<door>_answer_call`
    /// next to it), else any doorbell `event` entity, with a camera / lock on the same device. nil: nothing looks like one.
    @MainActor
    static func detect(_ store: HAStore) -> DoorbellConfig? {
        detect(ids: store.entityIDs, attributes: { store.entity($0).attributes }, device: { store.registry[$0]?.deviceID })
    }

    static func detect(ids: [String], attributes: (String) -> [String: JSON], device: (String) -> String?) -> DoorbellConfig? {
        let all = Set(ids)
        func name(_ id: String, fallback: String) -> String {
            attributes(id)["friendly_name"]?.string ?? fallback
        }
        func sameDevice(_ id: String, domain: String) -> String? {
            guard let d = device(id) else { return nil }
            return ids.first { $0.hasPrefix(domain + ".") && device($0) == d }
        }
        // Hikvision Doorbell add-on (MQTT): sensor.<door>_call_state, button.<door>_answer_call[_2], switch.<door>_door_relay_0.
        for id in ids where id.hasPrefix("sensor.") && id.hasSuffix("_call_state") {
            let door = String(id.dropFirst("sensor.".count).dropLast("_call_state".count))
            // An indoor station has a call state too (and sorts first, "indoor_…" < "main_door_…"): not the door.
            if all.contains("button.\(door)_broadcast_on") { continue }
            func find(_ domain: String, _ suffix: String) -> String? {
                let base = "\(domain).\(door)_\(suffix)"
                return [base, base + "_2"].first(where: all.contains)
            }
            guard let answer = find("button", "answer_call") else { continue }
            let unlock = find("switch", "door_relay_0")
            // An indoor station in the add-on too (it has indoor-only buttons): the door station's own "answer" often
            // does nothing (firmware, no Hik-Connect binding). The indoor station answers (every indoor station goes
            // quiet), then hangs up at once, which frees the door station for talking – without the reject tone.
            let indoor = ids.lazy.compactMap { id -> String? in
                guard id.hasPrefix("button."), id.hasSuffix("_answer_call") else { return nil }
                let unit = String(id.dropFirst("button.".count).dropLast("_answer_call".count))
                return unit != door && all.contains("button.\(unit)_broadcast_on") && all.contains("button.\(unit)_hangup_call") ? unit : nil
            }.first
            let name = unlock.map { name($0, fallback: door) } ?? door
            if let indoor {
                return DoorbellConfig(name: name, signal: id, ringValue: "ringing", camera: sameDevice(id, domain: "camera"),
                                      unlock: unlock, answer: "button.\(indoor)_answer_call", hangup: "button.\(indoor)_hangup_call",
                                      hangUpOnAnswer: true)
            }
            return DoorbellConfig(name: name, signal: id, ringValue: "ringing", camera: sameDevice(id, domain: "camera"),
                                  unlock: unlock, answer: answer, hangup: find("button", "hangup_call"))
        }
        // Any doorbell event entity (Reolink, UniFi Protect, Ring, Matter…).
        if let id = ids.first(where: { $0.hasPrefix("event.") && attributes($0)["device_class"]?.string == "doorbell" }) {
            return DoorbellConfig(name: name(id, fallback: String(localized: "Doorbell")), signal: id,
                                  camera: sameDevice(id, domain: "camera"), unlock: sameDevice(id, domain: "lock"))
        }
        return nil
    }

    /// Detected again over a saved setup: what the user picked themselves (camera, talk stream, name) stays.
    func redetected(_ d: DoorbellConfig) -> DoorbellConfig {
        var n = d
        n.name = name
        n.camera = camera ?? d.camera
        n.go2rtcStream = go2rtcStream ?? d.go2rtcStream
        return n
    }

    // MARK: - Storage

    /// Per device and server: each device picks its own (the automation that rings phones carries the setup itself).
    static func key(server: String) -> String { "doorbell_config.\(server)" }
    /// Off: this device doesn't react to the doorbell at all, not even with the app open.
    static let enabledKey = "doorbell_enabled"

    static func load(server: String, defaults: UserDefaults = .standard) -> DoorbellConfig? {
        defaults.data(forKey: key(server: server)).flatMap { try? JSONDecoder().decode(DoorbellConfig.self, from: $0) }
    }

    static func save(_ c: DoorbellConfig?, server: String, defaults: UserDefaults = .standard) {
        if let c, let d = try? JSONEncoder().encode(c) { defaults.set(d, forKey: key(server: server)) }
        else { defaults.removeObject(forKey: key(server: server)) }
    }

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
}
