import Foundation

/// An installed plugin version on one HA server, with what the user consented to.
struct InstalledPlugin: Equatable, Identifiable {
    var id: String
    var version: SemVer
    var name: String
    var description: String
    var author: String
    var license: String
    var source: String
    var catalog: String?
    var cardTypes: [String]
    /// Exactly the permissions shown at consent (= signed index entry = manifest in the artifact).
    var granted: JSON
    /// Integration profile → its version at consent; a newer app profile version asks again.
    var profileVersions: [String: Int]
    /// sha256 of plugin.bundle.js, checked every time a context loads it.
    var bundleSHA256: String
    var enabled: Bool
    var channel: RegistryChannel
    var installedAt: Date
    /// Set when the registry revoked this version (the card shows it; the plugin never runs).
    var revokedReason: String?

    var key: String { "\(id)@\(version)" }

    init(entry: RegistryEntry, bundleSHA256: String, channel: RegistryChannel, now: Date = Date()) {
        id = entry.id
        version = entry.version
        name = entry.name
        description = entry.description
        author = entry.author
        license = entry.license
        source = entry.source
        catalog = entry.catalog
        cardTypes = entry.cardTypes
        granted = entry.permissions
        profileVersions = Dictionary(uniqueKeysWithValues: PluginPermissions.integrations(entry.permissions).compactMap { n in
            IntegrationProfiles.profile(n).map { (n, $0.version) }
        })
        self.bundleSHA256 = bundleSHA256
        enabled = true
        self.channel = channel
        installedAt = now
    }

    #if DEBUG
    /// Tests: an unsigned plugin straight from its manifest, with every integration profile granted.
    init(manifest m: PluginManifest, bundleSHA256: String, channel: RegistryChannel) {
        id = m.id
        version = SemVer(m.version)!
        name = m.name
        description = m.description
        author = m.author
        license = m.license
        source = m.source
        catalog = nil
        cardTypes = m.cardTypes
        granted = m.permissions
        profileVersions = Dictionary(uniqueKeysWithValues: m.integrations.compactMap { n in IntegrationProfiles.profile(n).map { (n, $0.version) } })
        self.bundleSHA256 = bundleSHA256
        enabled = true
        self.channel = channel
        installedAt = Date()
    }
    #endif

    var json: JSON {
        var o: [String: JSON] = [
            "id": .string(id), "version": .string(version.description), "name": .string(name), "description": .string(description),
            "author": .string(author), "license": .string(license), "source": .string(source),
            "cardTypes": .array(cardTypes.map { .string($0) }), "granted": granted,
            "profileVersions": .object(profileVersions.mapValues { .number(Double($0)) }),
            "bundleSHA256": .string(bundleSHA256), "enabled": .bool(enabled), "channel": .string(channel.rawValue),
            "installedAt": .number(installedAt.timeIntervalSince1970.rounded()),
        ]
        if let catalog { o["catalog"] = .string(catalog) }
        if let revokedReason { o["revokedReason"] = .string(revokedReason) }
        return .object(o)
    }

    init?(json j: JSON) {
        guard let id = j["id"]?.string, let v = j["version"]?.string.flatMap(SemVer.init), let sha = j["bundleSHA256"]?.string,
              let ch = j["channel"]?.string.flatMap(RegistryChannel.init) else { return nil }
        self.id = id
        version = v
        name = j["name"]?.string ?? id
        description = j["description"]?.string ?? ""
        author = j["author"]?.string ?? ""
        license = j["license"]?.string ?? ""
        source = j["source"]?.string ?? ""
        catalog = j["catalog"]?.string
        cardTypes = (j["cardTypes"]?.array ?? []).compactMap(\.string)
        granted = j["granted"] ?? [:]
        profileVersions = (j["profileVersions"]?.object ?? [:]).compactMapValues(\.int)
        bundleSHA256 = sha
        enabled = j["enabled"]?.bool ?? true
        channel = ch
        installedAt = Date(timeIntervalSince1970: j["installedAt"]?.double ?? 0)
        revokedReason = j["revokedReason"]?.string
    }
}

/// Permissions as comparable, plain-language items (consent, Settings, update decisions).
enum PluginPermissions {
    enum Item: Hashable {
        case entitiesFromConfig(keys: [String])
        case entity(String)
        case sensitiveDomain(String)
        case service(String)
        case servicesFromConfig(String)
        case storage(Int)
        case integration(String)
        case network(String)
    }

    static func integrations(_ p: JSON) -> [String] { (p["integrations"]?.array ?? []).compactMap(\.string) }

    static func items(_ p: JSON) -> [Item] {
        var out: [Item] = []
        let e = p["entities"]
        if e?["fromConfig"]?.bool == true {
            out.append(.entitiesFromConfig(keys: e?["configKeys"]?.array?.compactMap(\.string) ?? PluginCapabilities.defaultConfigKeys))
        }
        out += (e?["extra"]?.array ?? []).compactMap(\.string).map(Item.entity)
        out += (e?["sensitiveDomains"]?.array ?? []).compactMap(\.string).map(Item.sensitiveDomain)
        out += (p["services"]?.array ?? []).compactMap(\.string).map(Item.service)
        out += (p["servicesFromConfig"]?["keys"]?.array ?? []).compactMap(\.string).map(Item.servicesFromConfig)
        if let s = p["storage"]?.int, s > 0 { out.append(.storage(s)) }
        out += integrations(p).map(Item.integration)
        out += (p["network"]?["domains"]?.array ?? []).compactMap { $0["host"]?.string }.map(Item.network)
        return out
    }

    /// `new` asks for nothing beyond `granted` (storage may shrink; profile versions must not have grown).
    static func isSubset(_ new: JSON, of granted: JSON, grantedProfiles: [String: Int]) -> Bool {
        var g = Set(items(granted)), maxStorage = 0
        for case .storage(let s) in g { maxStorage = s }
        g = g.filter { if case .storage = $0 { return false }; return true }
        for i in items(new) {
            switch i {
            case .storage(let s): if s > maxStorage { return false }
            case .integration(let n):
                guard g.contains(i), let v = IntegrationProfiles.profile(n)?.version, v <= (grantedProfiles[n] ?? 0) else { return false }
            default: if !g.contains(i) { return false }
            }
        }
        return true
    }
}
