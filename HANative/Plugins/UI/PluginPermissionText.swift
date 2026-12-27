import Foundation

/// Plain-language permission lines for consent and Settings. All plugin-provided text is sanitized; entity names
/// come from the user's own HA.
struct PermissionLine: Identifiable, Hashable {
    enum Kind { case entities, sensitive, service, storage, integration, templates, weatherRadar, other }
    let kind: Kind
    let title: String
    let detail: String?
    /// New compared with the installed version (re-consent).
    var isNew = false
    var id: String { "\(kind)|\(title)|\(detail ?? "")" }

    var symbol: String {
        switch kind {
        case .entities: return "eye"
        case .sensitive: return "exclamationmark.shield"
        case .service: return "hand.tap"
        case .storage: return "internaldrive"
        case .integration: return "point.3.connected.trianglepath.dotted"
        case .templates: return "curlybraces"
        case .weatherRadar: return "cloud.rain"
        case .other: return "questionmark.circle"
        }
    }
}

@MainActor
enum PluginPermissionText {
    /// `cards`: this plugin's card configs (entity names are resolved from them, as the card would see them).
    static func lines(_ permissions: JSON, cards: [JSON], store: HAStore, previous: JSON? = nil) -> [PermissionLine] {
        var out: [PermissionLine] = []
        var readable = Set<String>(), sensitive = Set<String>()
        for c in cards {
            let caps = PluginCapabilities(pluginID: "", permissions: permissions, config: c, deviceClass: { store.entity($0).deviceClass })
            readable.formUnion(caps.entities.subtracting(caps.sensitive))
            sensitive.formUnion(caps.sensitive)
        }
        let items = PluginPermissions.items(permissions)
        let old = Set(previous.map(PluginPermissions.items) ?? [])
        func isNew(_ i: PluginPermissions.Item) -> Bool { previous != nil && !old.contains(i) }
        func names(_ ids: Set<String>) -> String {
            ids.sorted().map { store.existingEntity($0)?.name ?? $0 }.joined(separator: ", ")
        }
        if items.contains(where: { if case .entitiesFromConfig = $0 { return true }; return false }) || !readable.isEmpty {
            out.append(PermissionLine(kind: .entities, title: String(localized: "See the entities named in the card"),
                                      detail: readable.isEmpty ? nil : names(readable)))
        }
        if !sensitive.isEmpty {
            out.append(PermissionLine(kind: .sensitive, title: String(localized: "See sensitive entities"), detail: names(sensitive)))
        }
        for i in items {
            switch i {
            case .service(let s):
                out.append(PermissionLine(kind: .service, title: String(localized: "Control: \(serviceTitle(s))"), detail: s, isNew: isNew(i)))
            case .servicesFromConfig(let k):
                out.append(PermissionLine(kind: .service, title: String(localized: "Run the actions set in the card's “\(k)” option"),
                                          detail: nil, isNew: isNew(i)))
            case .storage(let n):
                out.append(PermissionLine(kind: .storage, title: String(localized: "Keep up to \(max(1, n / 1024)) KB of its own data on this phone"),
                                          detail: nil, isNew: isNew(i)))
            case .integration(let name):
                let text = IntegrationProfiles.profile(name)?.consent ?? String(localized: "Not available in this version of the app")
                out.append(PermissionLine(kind: .integration, title: String(localized: "Integration: \(name)"), detail: text, isNew: isNew(i)))
            case .entity(let id) where !readable.contains(id) && !sensitive.contains(id):
                out.append(PermissionLine(kind: .entities, title: String(localized: "Always see \(store.existingEntity(id)?.name ?? id)"),
                                          detail: id, isNew: isNew(i)))
            case .history:
                out.append(PermissionLine(kind: .entities, title: String(localized: "See past values of these entities"),
                                          detail: String(localized: "History, statistics and logbook"), isNew: isNew(i)))
            case .templates:
                // HA renders them with the user's access: a template may show any entity named in it.
                out.append(PermissionLine(kind: .templates, title: String(localized: "Render Home Assistant templates written in this card's configuration"),
                                          detail: String(localized: "A template can show any entity you name in it"), isNew: isNew(i)))
            case .weatherRadar:
                // The app loads the tiles; RainViewer sees the map area, the plugin sees nothing.
                out.append(PermissionLine(kind: .weatherRadar, title: String(localized: "Show a weather radar map"),
                                          detail: String(localized: "The app loads radar images from RainViewer for the area shown"), isNew: isNew(i)))
            case .domain(let d, let dc):
                let what = dc.map { "\(d) (\($0))" } ?? d
                out.append(PermissionLine(kind: .entities, title: String(localized: "See every \(what) entity"),
                                          detail: domainExamples(d, dc, store: store), isNew: isNew(i)))
            case .prefixes(_, let domains):
                // What the prefixes in this plugin's cards cover right now.
                let stems = Set(cards.flatMap { PluginCapabilities(pluginID: "", permissions: permissions, config: $0).prefixGrants })
                    .map { String($0.drop { $0 != "." }.dropFirst()) }
                let detail = stems.isEmpty ? domains.joined(separator: ", ") : "\(Set(stems).sorted().joined(separator: ", ")) (\(domains.joined(separator: ", ")))"
                out.append(PermissionLine(kind: .entities, title: String(localized: "See the entities whose id starts with the prefix set in the card"),
                                          detail: detail, isNew: isNew(i)))
            case .devices(_, let domains):
                let ids = Set(cards.flatMap { c -> [String] in
                    let caps = PluginCapabilities(pluginID: "", permissions: permissions, config: c, deviceClass: { store.entity($0).deviceClass },
                                                  allEntities: store.entityIDs, deviceOf: { store.registry[$0]?.deviceID })
                    return store.registry.filter { $0.value.deviceID.map(caps.grantedDevices.contains) == true && caps.canRead($0.key) }.map(\.key)
                })
                out.append(PermissionLine(kind: .entities, title: String(localized: "See the entities of the device set in the card"),
                                          detail: deviceExamples(ids, domains: domains, store: store), isNew: isNew(i)))
            case .sensitiveDomain("calendar") where sensitive.isEmpty:
                out.append(PermissionLine(kind: .sensitive, title: String(localized: "See the events of calendars named in the card"),
                                          detail: nil, isNew: isNew(i)))
            case .network(let host):
                out.append(PermissionLine(kind: .other, title: String(localized: "Connect to \(host)"), detail: nil, isNew: isNew(i)))
            default: break
            }
        }
        return out
    }

    /// A few names of the entities a domain grant covers right now (consent shows what "every battery sensor" means).
    static func domainExamples(_ domain: String, _ deviceClass: String?, store: HAStore) -> String? {
        let grant = PluginCapabilities.DomainGrant(domain: domain, deviceClass: deviceClass)
        let ids = store.entityIDs.filter { grant.matches($0, deviceClass: store.entity($0).deviceClass) }.sorted()
        guard !ids.isEmpty else { return nil }
        let names = ids.prefix(5).map { store.existingEntity($0)?.name ?? $0 }.joined(separator: ", ")
        return ids.count > 5 ? String(localized: "\(names) and \(ids.count - 5) more") : names
    }

    /// A few entity names of a device grant, or its domains when no card names a device yet.
    static func deviceExamples(_ ids: Set<String>, domains: [String], store: HAStore) -> String {
        guard !ids.isEmpty else { return domains.joined(separator: ", ") }
        let sorted = ids.sorted()
        let names = sorted.prefix(5).map { store.existingEntity($0)?.name ?? $0 }.joined(separator: ", ")
        return sorted.count > 5 ? String(localized: "\(names) and \(sorted.count - 5) more") : names
    }

    /// "light.turn_off" → "Turn off (light)".
    static func serviceTitle(_ s: String) -> String {
        let parts = s.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return s }
        let verb = parts[1].replacingOccurrences(of: "_", with: " ")
        return "\(verb.prefix(1).uppercased())\(verb.dropFirst()) (\(parts[0]))"
    }
}
