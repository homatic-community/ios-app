import Foundation

/// What one card root may touch. Default deny: an entity is readable only when the card's config names it at a
/// manifest-declared key (or the manifest lists it in `extra`); a service only when the manifest lists it (or,
/// with `servicesFromConfig`, the config names it and it isn't on the never-granted list), and only with targets
/// that are readable entities.
///
/// Config drift: when the user edits a card's config, access follows the new config (the user wrote it).
struct PluginCapabilities: Equatable {
    let pluginID: String
    private(set) var entities: Set<String>
    private(set) var services: Set<String>
    /// Readable entities in sensitive domains (consent calls them out separately).
    private(set) var sensitive: Set<String>
    let integrations: [String]
    /// Granted by integration responses (`IntegrationProfile.Grants`), not by the config: readable and targetable
    /// like `entities`, but not part of consent. Reset with the config.
    private(set) var derivedEntities: Set<String> = []
    /// profile → ids its responses granted.
    private(set) var grantedIDs: [String: Set<String>] = [:]

    /// Everything the card may read: config entities plus derived ones.
    var readable: Set<String> { entities.union(derivedEntities) }

    static let defaultConfigKeys = ["entity", "entities[]", "entities[].entity", "*.entity"]
    static let sensitiveDomains: Set<String> = ["lock", "alarm_control_panel", "camera", "person", "device_tracker", "siren"]
    static let sensitiveCoverClasses: Set<String> = ["garage", "gate", "door"]
    /// Never granted through `servicesFromConfig` (the manifest may still list a few explicitly where sane).
    static let neverFromConfig: [String] = ["homeassistant.", "hassio.", "shell_command.", "rest_command.", "pyscript.",
                                            "notify.", "persistent_notification.", "recorder.", "system_log."]
    static let neverFromConfigExact: Set<String> = ["script.turn_on", "automation.trigger", "automation.turn_on"]
    /// Never granted at all, even when listed in a manifest.
    static let neverGranted: [String] = ["homeassistant.", "hassio.", "shell_command.", "rest_command.", "pyscript.",
                                         "recorder.", "system_log."]
    static let targetKeysDenied: Set<String> = ["area_id", "device_id", "label_id", "floor_id"]

    /// `deviceClass` reads an entity's device class (covers count as sensitive for garage/gate/door).
    init(manifest: PluginManifest, config: JSON, deviceClass: (String) -> String? = { _ in nil }) {
        self.init(pluginID: manifest.id, permissions: manifest.permissions, config: config, deviceClass: deviceClass)
    }

    init(pluginID: String, permissions p: JSON, config: JSON, deviceClass: (String) -> String? = { _ in nil }) {
        self.pluginID = pluginID
        let manifestServices = (p["services"]?.array ?? []).compactMap(\.string)
        let e = p["entities"]
        var ids = Set<String>()
        if e?["fromConfig"]?.bool == true {
            let keys = e?["configKeys"]?.array?.compactMap(\.string) ?? Self.defaultConfigKeys
            for k in keys { ids.formUnion(Self.scan(config, path: k)) }
        }
        let extra = Set((e?["extra"]?.array ?? []).compactMap(\.string).filter(Self.isEntityID))
        let allowedSensitive = Set((e?["sensitiveDomains"]?.array ?? []).compactMap(\.string))
        var sensitive = Set<String>()
        for id in ids {
            if Self.isSensitive(id, deviceClass: deviceClass(id)) {
                // From the config, sensitive domains need the manifest to ask for them.
                if allowedSensitive.contains(Self.domain(id)) { sensitive.insert(id) } else { ids.remove(id) }
            }
        }
        for id in extra where Self.isSensitive(id, deviceClass: deviceClass(id)) { sensitive.insert(id) }
        entities = ids.union(extra)
        self.sensitive = sensitive

        var svc = Set(manifestServices.filter { s in !Self.neverGranted.contains { s.hasPrefix($0) } })
        if let keys = p["servicesFromConfig"]?["keys"]?.array?.compactMap(\.string) {
            for k in keys {
                for s in Self.scanStrings(config, path: k) where Self.isServiceName(s) && Self.grantableFromConfig(s, manifest: manifestServices) {
                    svc.insert(s)
                }
            }
        }
        services = svc
        integrations = (p["integrations"]?.array ?? []).compactMap(\.string)
    }

    static func domain(_ id: String) -> String { String(id.prefix { $0 != "." }) }

    static func isEntityID(_ s: String) -> Bool {
        s.range(of: "^[a-z_][a-z0-9_]{0,63}\\.[a-z0-9_]{1,128}$", options: .regularExpression) != nil
    }

    static func isServiceName(_ s: String) -> Bool {
        s.range(of: "^[a-z_][a-z0-9_]{0,63}\\.[a-z_][a-z0-9_]{0,63}$", options: .regularExpression) != nil
    }

    static func isSensitive(_ id: String, deviceClass: String?) -> Bool {
        let d = domain(id)
        if sensitiveDomains.contains(d) { return true }
        return d == "cover" && deviceClass.map(sensitiveCoverClasses.contains) == true
    }

    private static func grantableFromConfig(_ s: String, manifest: [String]) -> Bool {
        if neverFromConfig.contains(where: { s.hasPrefix($0) }) || neverFromConfigExact.contains(s) { return false }
        // sensitive-domain services only when the manifest lists them itself
        if sensitiveDomains.contains(domain(s)) || domain(s) == "cover" { return manifest.contains(s) }
        return true
    }

    /// Entity ids at `path` ("entity", "entities[]", "entities[].entity", "*.entity", "tap_action.target.entity_id").
    static func scan(_ j: JSON, path: String) -> Set<String> {
        Set(scanStrings(j, path: path).filter(isEntityID))
    }

    static func scanStrings(_ j: JSON, path: String) -> [String] {
        var current: [JSON] = [j]
        for seg in path.split(separator: ".") {
            var next: [JSON] = []
            let isList = seg.hasSuffix("[]")
            let key = isList ? String(seg.dropLast(2)) : String(seg)
            for c in current {
                let values: [JSON] = key == "*" ? Array((c.object ?? [:]).values) : [c[key]].compactMap { $0 }
                for v in values {
                    if isList { next.append(contentsOf: v.array ?? []) } else { next.append(v) }
                }
            }
            current = next
        }
        // a string or a list of strings at the end of the path
        return current.flatMap { v -> [String] in
            if let s = v.string, case .string = v { return [s] }
            return (v.array ?? []).compactMap { if case .string(let s) = $0 { return s }; return nil }
        }
    }

    // MARK: - Checks

    /// A service request from JS: `{domain, service, data?, target?}`. Returns what to call, or why not.
    func checkService(_ req: JSON) -> Result<(domain: String, service: String, data: [String: JSON]), PluginError> {
        guard let domain = req["domain"]?.string, let service = req["service"]?.string,
              Self.isServiceName("\(domain).\(service)") else { return .failure(.invalid("service name")) }
        let name = "\(domain).\(service)"
        guard services.contains(name) else { return .failure(.denied("service \(name) not granted")) }
        guard case .object(var data) = req["data"] ?? [:] else { return .failure(.invalid("data")) }
        if let t = req["target"], !t.isNull {
            guard let to = t.object else { return .failure(.invalid("target")) }
            for (k, v) in to {
                guard k == "entity_id" else { return .failure(.denied("target \(k)")) }
                data["entity_id"] = Self.merge(data["entity_id"], v)
            }
        }
        if Self.containsTemplate(.object(data)) { return .failure(.denied("template in service data")) }
        if let k = data.keys.first(where: Self.targetKeysDenied.contains) { return .failure(.denied("target \(k)")) }
        let targets = Self.entityList(data["entity_id"])
        guard let targets, !targets.isEmpty else { return .failure(.denied("service without an entity target")) }
        if let bad = targets.first(where: { !entities.contains($0) && !derivedEntities.contains($0) }) { return .failure(.denied("target \(bad) not allowed")) }
        return .success((domain, service, data))
    }

    func canRead(_ id: String) -> Bool { entities.contains(id) || derivedEntities.contains(id) }

    /// Adds what a response of `profile` granted. Returns true when new entities became readable.
    mutating func add(_ g: IntegrationProfile.Grants, profile: String) -> Bool {
        grantedIDs[profile, default: []].formUnion(g.ids)
        let new = g.entities.filter { Self.isEntityID($0) && !Self.isSensitive($0, deviceClass: nil) }.subtracting(readable)
        derivedEntities.formUnion(new)
        return !new.isEmpty
    }

    /// "x" or ["x", "y"] → list; anything else → nil.
    static func entityList(_ j: JSON?) -> [String]? {
        switch j {
        case .string(let s): return [s]
        case .array(let a):
            let l = a.compactMap { v -> String? in if case .string(let s) = v { return s }; return nil }
            return l.count == a.count ? l : nil
        default: return nil
        }
    }

    private static func merge(_ a: JSON?, _ b: JSON) -> JSON {
        let l = (entityList(a) ?? []) + (entityList(b) ?? [])
        return .array(l.map { .string($0) })
    }

    /// Jinja in any string (`{{`, `{%`, `{#`): HA would render it server-side with full state access.
    static func containsTemplate(_ j: JSON) -> Bool {
        switch j {
        case .string(let s): return s.contains("{{") || s.contains("{%") || s.contains("{#")
        case .array(let a): return a.contains(where: containsTemplate)
        case .object(let o): return o.keys.contains { $0.contains("{{") || $0.contains("{%") } || o.values.contains(where: containsTemplate)
        default: return false
        }
    }
}
