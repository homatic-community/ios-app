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
        /// Access the *filtered* response gives the card (see `Grants`).
        var grants: ((JSON) -> Grants)? = nil
        /// A host-side command (no such WS type exists in HA): the app runs it with its own, fixed calls.
        var virtual: (@MainActor (JSON, VirtualContext) async throws -> JSON)? = nil
    }

    /// What a virtual command may use: the store, the card's config and the card's readable entities.
    struct VirtualContext {
        let store: HAStore
        let config: JSON
        let allowed: Set<String>
    }

    /// Derived access: entities the card may now read and target (e.g. a schedule's own switch), and opaque ids
    /// later requests may name (`PayloadShape.grantedID`). Kept per card root until its config changes.
    struct Grants: Equatable {
        var entities: Set<String> = []
        var ids: Set<String> = []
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
    /// Service calls this profile constrains (still subject to `permissions.services`): `data` (with `entity_id`) must fit.
    var services: [String: PayloadShape] = [:]

    func restRule(method: String, path: String) -> RESTRule? {
        rest.first { $0.method == method && $0.path == path }
    }
}

/// Allow-list JSON shape.
indirect enum PayloadShape {
    case object([String: PayloadShape], required: Set<String> = [])
    case array(PayloadShape, max: Int)
    case string(max: Int)
    /// A string matching the whole regular expression.
    case pattern(String, max: Int)
    case enumeration(Set<String>)
    case int(ClosedRange<Int>)
    case bool
    /// A string, a finite number or a bool.
    case scalar(max: Int)
    /// An object of scalars (service data).
    case scalarMap(maxKeys: Int)
    /// `null` or the wrapped shape.
    case nullable(PayloadShape)
    /// An entity id the card may read.
    case entity
    /// One entity id or a list of them, all readable.
    case entities(max: Int)
    /// An id an earlier response granted to this card (`IntegrationProfile.Grants.ids`).
    case grantedID
    /// The wrapped shape, then an extra check across its fields.
    case custom(PayloadShape, (JSON, Set<String>) -> PluginError?)

    func validate(_ j: JSON, allowed: Set<String>, ids: Set<String> = []) -> PluginError? {
        switch (self, j) {
        case (.object(let fields, let required), .object(let o)):
            if let k = required.first(where: { o[$0] == nil }) { return .invalid("missing \(k)") }
            for (k, v) in o {
                guard let f = fields[k] else { return .denied("unknown field \(k)") }
                if let e = f.validate(v, allowed: allowed, ids: ids) { return e }
            }
            return nil
        case (.array(let item, let max), .array(let a)):
            if a.count > max { return .limit("array over \(max)") }
            return a.lazy.compactMap { item.validate($0, allowed: allowed, ids: ids) }.first
        case (.string(let max), .string(let s)):
            if s.count > max { return .limit("string over \(max)") }
            return PluginCapabilities.containsTemplate(j) ? .denied("template") : nil
        case (.pattern(let re, let max), .string(let s)):
            guard s.count <= max, s.range(of: "^(?:\(re))$", options: .regularExpression) != nil else { return .invalid("format") }
            return nil
        case (.enumeration(let values), .string(let s)):
            return values.contains(s) ? nil : .invalid("value \(s)")
        case (.scalar(let max), .string): return PayloadShape.string(max: max).validate(j, allowed: allowed)
        case (.scalar, .number(let n)): return n.isFinite ? nil : .invalid("number")
        case (.scalar, .bool): return nil
        case (.scalarMap(let maxKeys), .object(let o)):
            if o.count > maxKeys { return .limit("over \(maxKeys) keys") }
            for (k, v) in o {
                guard k.range(of: "^[a-z_][a-z0-9_]{0,63}$", options: .regularExpression) != nil else { return .invalid("key \(k)") }
                if let e = PayloadShape.scalar(max: 255).validate(v, allowed: allowed) { return e }
            }
            return nil
        case (.nullable, .null): return nil
        case (.nullable(let inner), _): return inner.validate(j, allowed: allowed, ids: ids)
        case (.grantedID, .string(let s)):
            return ids.contains(s) ? nil : .denied("id \(s) not granted")
        case (.custom(let inner, let check), _):
            return inner.validate(j, allowed: allowed, ids: ids) ?? check(j, allowed)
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
        out[scheduler.name] = scheduler
        for p in [alarmo, z2mNetworkmap, xiaomiMap, dreameMap, frigate] { out[p.name] = p }
        return out
    }

    /// A service call against every profile that constrains it (whether or not the plugin uses that profile): nil
    /// when it fits (or nothing constrains it).
    static func checkService(_ name: String, data: [String: JSON], allowed: Set<String>) -> PluginError? {
        let shapes = all.values.compactMap { $0.services[name] }
        guard !shapes.isEmpty else { return nil }
        for s in shapes { if s.validate(.object(data), allowed: allowed) == nil { return nil } }
        return shapes[0].validate(.object(data), allowed: allowed)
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

    // MARK: - Scheduler (nielsfaber/scheduler-component v3)

    /// The Scheduler integration's list/item commands, its bus event and the edit endpoint. A card sees a schedule
    /// only when every action and condition entity is readable for it; it can then read and toggle the schedule's
    /// switch and edit it. No add/remove in version 1.
    static let scheduler = IntegrationProfile(
        name: "scheduler",
        version: 1,
        debugOnly: false,
        consent: String(localized: "Read and edit schedules whose actions only target this card's entities, and turn them on or off. Schedules then run these actions later on their own."),
        ws: [
            "scheduler": .init(request: .object([:]), filter: { j, allowed in
                .array((j.array ?? []).compactMap { Scheduler.schedule($0, allowed: allowed) })
            }, grants: Scheduler.grants),
            "scheduler/item": .init(request: .object(["schedule_id": .grantedID], required: ["schedule_id"]), filter: { j, allowed in
                Scheduler.schedule(j, allowed: allowed) ?? .null
            }, grants: Scheduler.grants),
        ],
        events: ["scheduler_updated": { _, _ in [:] }],
        rest: [.init(method: "POST", path: "scheduler/edit", body: Scheduler.edit, filter: { _, _ in [:] })]
    )

    enum Scheduler {
        static let weekdays: Set<String> = ["mon", "tue", "wed", "thu", "fri", "sat", "sun", "daily", "workday", "weekend"]
        /// "07:30", "07:30:00", "sunrise+00:30", "sunset-01:00:00".
        static let time = PayloadShape.pattern("(?:[01][0-9]|2[0-3]):[0-5][0-9](?::[0-5][0-9])?|(?:sunrise|sunset)[+-][0-9]{1,2}:[0-5][0-9](?::[0-5][0-9])?", max: 20)
        static let date = PayloadShape.pattern("[0-9]{4}-[0-9]{2}-[0-9]{2}", max: 10)

        static let action = PayloadShape.custom(
            .object(["service": .pattern("[a-z_][a-z0-9_]{0,63}\\.[a-z_][a-z0-9_]{0,63}", max: 129), "entity_id": .entity,
                     "service_data": .scalarMap(maxKeys: 10)], required: ["service", "entity_id"]),
            { j, _ in
                guard let service = j["service"]?.string, let entity = j["entity_id"]?.string else { return .invalid("action") }
                return actionAllowed(service: service, entity: entity) ? nil : .denied("service \(service) on \(entity)")
            })

        static let condition = PayloadShape.object(
            ["entity_id": .entity, "attribute": .string(max: 64), "value": .scalar(max: 100),
             "match_type": .enumeration(["is", "not", "below", "above"])],
            required: ["entity_id", "value", "match_type"])

        static let timeslot = PayloadShape.object(
            ["start": time, "stop": .nullable(time), "actions": .array(action, max: 10), "conditions": .array(condition, max: 10),
             "condition_type": .nullable(.enumeration(["and", "or"])), "track_conditions": .bool],
            required: ["start", "actions"])

        static let edit = PayloadShape.object(
            ["schedule_id": .grantedID, "name": .nullable(.string(max: 100)), "weekdays": .array(.enumeration(weekdays), max: 10),
             "timeslots": .array(timeslot, max: 24), "repeat_type": .enumeration(["repeat", "single", "pause"]),
             "start_date": .nullable(date), "end_date": .nullable(date), "tags": .array(.string(max: 50), max: 20)],
            required: ["schedule_id"])

        /// An action may only call a service of its own entity's domain, never one of the never-granted ones.
        static func actionAllowed(service: String, entity: String) -> Bool {
            PluginCapabilities.isServiceName(service) && PluginCapabilities.domain(service) == PluginCapabilities.domain(entity)
                && !PluginCapabilities.neverGranted.contains { service.hasPrefix($0) }
        }

        /// One schedule as the card may see it, or nil when it touches anything outside `allowed` (or has a shape
        /// the edit endpoint couldn't take back).
        static func schedule(_ j: JSON, allowed: Set<String>) -> JSON? {
            guard let id = j["schedule_id"]?.string, id.range(of: "^[a-z0-9_]{1,64}$", options: .regularExpression) != nil,
                  let switchID = j["entity_id"]?.string, PluginCapabilities.domain(switchID) == "switch",
                  PluginCapabilities.isEntityID(switchID), let slots = j["timeslots"]?.array, !slots.isEmpty, slots.count <= 24 else { return nil }
            var outSlots: [JSON] = []
            for slot in slots {
                guard let s = timeslotOut(slot, allowed: allowed) else { return nil }
                outSlots.append(s)
            }
            var o: [String: JSON] = ["schedule_id": .string(id), "entity_id": .string(switchID), "timeslots": .array(outSlots)]
            o["name"] = j["name"]?.string.map { .string(PluginText.sanitize($0, max: 100, keepNewlines: false)) } ?? .null
            o["enabled"] = .bool(j["enabled"]?.bool ?? true)
            o["weekdays"] = .array((j["weekdays"]?.array ?? []).compactMap { $0.string }.filter(weekdays.contains).map { .string($0) })
            if let r = j["repeat_type"]?.string, ["repeat", "single", "pause"].contains(r) { o["repeat_type"] = .string(r) }
            for k in ["start_date", "end_date"] {
                let v = j[k]?.string
                o[k] = v.flatMap { date.validate(.string($0), allowed: []) == nil ? .string($0) : nil } ?? .null
            }
            o["tags"] = .array((j["tags"]?.array ?? []).compactMap { $0.string }.prefix(20).map { .string(PluginText.sanitize($0, max: 50, keepNewlines: false)) })
            o["next_entries"] = .array((j["next_entries"]?.array ?? []).compactMap { $0.int }.prefix(24).map { .number(Double($0)) })
            o["timestamps"] = .array((j["timestamps"]?.array ?? []).compactMap { $0.string }.prefix(24).map { .string(PluginText.sanitize($0, max: 40, keepNewlines: false)) })
            return .object(o)
        }

        private static func timeslotOut(_ j: JSON, allowed: Set<String>) -> JSON? {
            guard let start = j["start"]?.string, time.validate(.string(start), allowed: []) == nil,
                  let actions = j["actions"]?.array, !actions.isEmpty, actions.count <= 10 else { return nil }
            var o: [String: JSON] = ["start": .string(start)]
            if let stop = j["stop"]?.string {
                guard time.validate(.string(stop), allowed: []) == nil else { return nil }
                o["stop"] = .string(stop)
            } else { o["stop"] = .null }
            var outActions: [JSON] = []
            for a in actions {
                guard let service = a["service"]?.string, let entity = a["entity_id"]?.string, allowed.contains(entity),
                      actionAllowed(service: service, entity: entity) else { return nil }
                var ao: [String: JSON] = ["service": .string(service), "entity_id": .string(entity)]
                if let d = a["service_data"], !d.isNull {
                    guard PayloadShape.scalarMap(maxKeys: 10).validate(d, allowed: []) == nil else { return nil }
                    ao["service_data"] = d
                } else { ao["service_data"] = [:] }
                outActions.append(.object(ao))
            }
            o["actions"] = .array(outActions)
            var outConditions: [JSON] = []
            for c in j["conditions"]?.array ?? [] {
                guard condition.validate(pick(c, ["entity_id": { $0 }, "attribute": { $0 }, "value": { $0 }, "match_type": { $0 }]), allowed: allowed) == nil
                else { return nil }
                outConditions.append(pick(c, ["entity_id": { $0 }, "attribute": { $0 }, "value": { $0 }, "match_type": { $0 }]))
            }
            if outConditions.count > 10 { return nil }
            o["conditions"] = .array(outConditions)
            o["condition_type"] = j["condition_type"]?.string.flatMap { ["and", "or"].contains($0) ? .string($0) : nil } ?? .null
            o["track_conditions"] = .bool(j["track_conditions"]?.bool ?? false)
            return .object(o)
        }

        /// Filtered schedules → their switches and ids.
        static func grants(_ filtered: JSON) -> IntegrationProfile.Grants {
            let items = filtered.array ?? (filtered.isNull ? [] : [filtered])
            var g = IntegrationProfile.Grants()
            for s in items {
                if let e = s["entity_id"]?.string, PluginCapabilities.domain(e) == "switch" { g.entities.insert(e) }
                if let id = s["schedule_id"]?.string { g.ids.insert(id) }
            }
            return g
        }
    }
}
