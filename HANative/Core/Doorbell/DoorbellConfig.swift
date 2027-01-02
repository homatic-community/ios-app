import Foundation

/// One doorbell (video intercom) in Home Assistant, from any vendor: what signals a ring, the camera to show, what
/// opens the door and, optionally, the intercom's own answer / hang-up buttons. Set up in the Homatic integration in
/// Home Assistant (`DoorbellIntegration`). Also what a call carries (`homatic_call` in the VoIP push), so a phone that
/// rings with the app closed needs nothing else.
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

    /// The `homatic_call` object of a doorbell push (sent by the Homatic integration).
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

    // MARK: - On this device

    /// Off: this device doesn't react to the doorbell at all, not even with the app open.
    static let enabledKey = "doorbell_enabled"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
}
