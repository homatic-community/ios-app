import Foundation

/// Where a plugin root is mounted: a dashboard card, an `entities` card row, or a tile feature.
enum PluginMount: Sendable { case card, row, feature }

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
    var rowTypes: [String] = []
    var featureTypes: [String] = []
    /// The manifest's `cardChrome: "none"`: the app draws no card around it (from the verified artifact).
    var bare = false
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

    /// Card, row and feature types this plugin renders (all mount through the same root).
    func renders(_ type: String, as mount: PluginMount) -> Bool {
        switch mount {
        case .card: return cardTypes.contains(type)
        case .row: return rowTypes.contains(type)
        case .feature: return featureTypes.contains(type)
        }
    }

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
        rowTypes = entry.rowTypes
        featureTypes = entry.featureTypes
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
        rowTypes = m.rowTypes
        featureTypes = m.featureTypes
        bare = m.bare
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
            "rowTypes": .array(rowTypes.map { .string($0) }), "featureTypes": .array(featureTypes.map { .string($0) }),
            "profileVersions": .object(profileVersions.mapValues { .number(Double($0)) }),
            "bundleSHA256": .string(bundleSHA256), "enabled": .bool(enabled), "channel": .string(channel.rawValue),
            "installedAt": .number(installedAt.timeIntervalSince1970.rounded()),
        ]
        if let catalog { o["catalog"] = .string(catalog) }
        if bare { o["cardChrome"] = "none" }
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
        rowTypes = (j["rowTypes"]?.array ?? []).compactMap(\.string)
        featureTypes = (j["featureTypes"]?.array ?? []).compactMap(\.string)
        bare = j["cardChrome"]?.string == "none"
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
        /// `permissions.history`.
        case history
        /// `permissions.templates`.
        case templates
        /// `permissions.weatherRadar`.
        case weatherRadar
        /// `entities.domains`: domain, optional device class.
        case domain(String, String?)
        /// `entities.prefixes` (SDK 0.2.3): config keys and the domains they grant.
        case prefixes(keys: [String], domains: [String])
        /// `entities.devices` (SDK 0.2.4): config keys and the domains they grant.
        case devices(keys: [String], domains: [String])
    }

    static func integrations(_ p: JSON) -> [String] { (p["integrations"]?.array ?? []).compactMap(\.string) }

    static func items(_ p: JSON) -> [Item] {
        var out: [Item] = []
        let e = p["entities"]
        if e?["fromConfig"]?.bool == true {
            out.append(.entitiesFromConfig(keys: PluginCapabilities.configKeys(p)))
        }
        out += (e?["extra"]?.array ?? []).compactMap(\.string).map(Item.entity)
        out += (e?["sensitiveDomains"]?.array ?? []).compactMap(\.string).map(Item.sensitiveDomain)
        out += PluginCapabilities.DomainGrant.parse(p).map { Item.domain($0.domain, $0.deviceClass) }
        let ps = PluginCapabilities.prefixSpec(p)
        if !ps.keys.isEmpty, !ps.domains.isEmpty { out.append(.prefixes(keys: ps.keys, domains: ps.domains.sorted())) }
        let ds = PluginCapabilities.deviceSpec(p)
        if !ds.keys.isEmpty, !ds.domains.isEmpty { out.append(.devices(keys: ds.keys, domains: ds.domains.sorted())) }
        if p["history"]?.bool == true { out.append(.history) }
        if p["templates"]?.bool == true { out.append(.templates) }
        if p["weatherRadar"]?.bool == true { out.append(.weatherRadar) }
        out += (p["services"]?.array ?? []).compactMap(\.string).map(Item.service)
        out += PluginCapabilities.serviceConfigKeys(p).map(Item.servicesFromConfig)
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
