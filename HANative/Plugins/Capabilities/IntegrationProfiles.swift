import Foundation

/// Typed access to one Home Assistant integration beyond entities and services: WS requests, event subscriptions
/// and REST calls. Profiles are defined here, in the app, never by a plugin – a download can't widen them, and a
/// change to one is reviewed like any other app code. Widening a profile means bumping its `version`, which asks
/// every plugin using it for consent again.
///
/// Validators are allow-list schemas (`PayloadShape`): unknown keys are rejected, entity ids may only appear in `.entity`
/// fields and must be readable by the card, and strings can't carry templates. Responses and events go through
/// `filter` so data about other entities never reaches JS.
struct IntegrationProfile {
    struct WSRule {
        /// The message without `type`.
        let request: PayloadShape
        let filter: (JSON, Set<String>) -> JSON
    }

    struct RESTRule {
        let method: String
        let path: String
        let body: PayloadShape
        let filter: (JSON, Set<String>) -> JSON
    }

    let name: String
    let version: Int
    let debugOnly: Bool
    /// Plain language for the consent sheet, including indirect effects.
    let consent: String
    let ws: [String: WSRule]
    /// event type → filter of the event's `data`.
    let events: [String: (JSON, Set<String>) -> JSON]
    let rest: [RESTRule]

    func restRule(method: String, path: String) -> RESTRule? {
        rest.first { $0.method == method && $0.path == path }
    }
}

/// Allow-list JSON shape.
indirect enum PayloadShape {
    case object([String: PayloadShape], required: Set<String> = [])
    case array(PayloadShape, max: Int)
    case string(max: Int)
    case int(ClosedRange<Int>)
    case bool
    /// An entity id the card may read.
    case entity
    /// One entity id or a list of them, all readable.
    case entities(max: Int)

    func validate(_ j: JSON, allowed: Set<String>) -> PluginError? {
        switch (self, j) {
        case (.object(let fields, let required), .object(let o)):
            if let k = required.first(where: { o[$0] == nil }) { return .invalid("missing \(k)") }
            for (k, v) in o {
                guard let f = fields[k] else { return .denied("unknown field \(k)") }
                if let e = f.validate(v, allowed: allowed) { return e }
            }
            return nil
        case (.array(let item, let max), .array(let a)):
            if a.count > max { return .limit("array over \(max)") }
            return a.lazy.compactMap { item.validate($0, allowed: allowed) }.first
        case (.string(let max), .string(let s)):
            if s.count > max { return .limit("string over \(max)") }
            return PluginCapabilities.containsTemplate(j) ? .denied("template") : nil
        case (.int(let r), .number(let n)):
            return n.rounded() == n && r.contains(Int(n)) ? nil : .invalid("int out of range")
        case (.bool, .bool): return nil
        case (.entity, .string(let s)):
            return allowed.contains(s) ? nil : .denied("entity \(s) not allowed")
        case (.entities(let max), _):
            guard let l = PluginCapabilities.entityList(j), l.count <= max else { return .invalid("entities") }
            return l.first(where: { !allowed.contains($0) }).map { .denied("entity \($0) not allowed") }
        default:
            return .invalid("wrong type")
        }
    }
}

enum IntegrationProfiles {
    /// Profiles this build offers. DEBUG-only ones never exist in a Release build.
    static var all: [String: IntegrationProfile] {
        var out: [String: IntegrationProfile] = [:]
        out[hello.name] = hello
        return out
    }

    static func profile(_ name: String) -> IntegrationProfile? { all[name] }

    /// Keeps only `keys` of an object, each through its own filter.
    static func pick(_ j: JSON, _ keys: [String: (JSON) -> JSON?]) -> JSON {
        var o: [String: JSON] = [:]
        for (k, f) in keys { if let v = j[k], let fv = f(v) { o[k] = fv } }
        return .object(o)
    }

    static func shortString(_ max: Int) -> (JSON) -> JSON? {
        { $0.string.map { .string(PluginText.sanitize($0, max: max)) } }
    }

    static let int: (JSON) -> JSON? = { j in j.double.map { .number($0.rounded()) } }

    /// Test integration of the hello-world plugin (`MockBackend`, demo server): same shape as scheduler – a custom WS
    /// command, an event, and a REST POST whose body names entities. In Release builds too (SDK 0.1.1), so the sample
    /// plugin works from the prod registry; on a real Home Assistant its calls simply fail.
    static let hello = IntegrationProfile(
        name: "homatic_hello",
        version: 1,
        debugOnly: false,
        consent: String(localized: "Read a greeting from the Homatic Hello test integration and send it waves for this card's entities."),
        ws: ["homatic_hello/greeting": .init(request: .object([:]), filter: { j, _ in
            pick(j, ["text": shortString(200), "count": int])
        })],
        events: ["homatic_hello_updated": { j, _ in pick(j, ["count": int]) }],
        rest: [.init(method: "POST", path: "homatic_hello/wave",
                     body: .object(["entity_id": .entity], required: ["entity_id"]),
                     filter: { j, _ in pick(j, ["count": int]) })]
    )
}
