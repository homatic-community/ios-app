import Foundation
import Observation
import UIKit

/// Community plugins on one HA server: installed state and consent, the signed registry, running sessions, and
/// card-type lookup for `CardView`. Everything here is per server – consent on one server says nothing about
/// another. Owned by `HAStore`.
@Observable
@MainActor
final class PluginHost {
    /// The runtime prelude's version (homatic-sdk); manifests' `sdk` ranges are checked against it.
    static let runtimeVersion = SemVer("0.2.6")!

    /// What a card type resolves to on this server.
    enum CardStatus: Equatable {
        case native
        case installed(InstalledPlugin)
        /// Installed but switched off, revoked, or broken.
        case blocked(InstalledPlugin, reason: String)
        case available(RegistryEntry)
        /// The registry has it, but not for this app version.
        case incompatible
        case unsupported
    }

    /// A consent request: a new plugin found on a dashboard, or an update that asks for more.
    struct ConsentRequest: Identifiable, Equatable {
        enum Kind: Equatable { case install, update(from: SemVer) }
        let entry: RegistryEntry
        let kind: Kind
        /// Card configs of this plugin's types on the dashboard (entity names in consent come from them).
        let cards: [JSON]
        var id: String { entry.key }
    }

    unowned let store: HAStore
    let serverKey: String
    let directory: URL
    let cacheDirectory: URL
    private(set) var installed: [String: InstalledPlugin] = [:]
    /// Updates waiting for consent (the installed version keeps running).
    private(set) var pendingUpdates: [String: RegistryEntry] = [:]
    private(set) var installing: Set<String> = []
    private(set) var lastInstallError: [String: String] = [:]
    /// The consent sheet's current request (one at a time).
    var consent: ConsentRequest?
    @ObservationIgnored private var consentQueue: [ConsentRequest] = []
    @ObservationIgnored private(set) var sessions: [String: PluginSession] = [:]
    @ObservationIgnored private var skipped: Set<String> = []
    @ObservationIgnored private var registryStorage: RegistryClient?
    @ObservationIgnored private var hungObserver = false
    /// Debug menu: staging (default in DEBUG) or prod.
    static var debugChannelKey = "plugins.debugChannel"

    init(store: HAStore, serverKey: String, directory: URL, cacheDirectory: URL) {
        self.store = store
        self.serverKey = serverKey
        self.directory = directory
        self.cacheDirectory = cacheDirectory
        try? FileManager.default.createDirectory(at: bundlesDirectory, withIntermediateDirectories: true)
        loadState()
    }

    /// Application Support/Plugins/<server>/ and Caches/PluginTrees/<server>/; a mock store gets throwaway dirs.
    static func make(store: HAStore) -> PluginHost {
        let fm = FileManager.default
        #if DEBUG
        if store.connection.mock != nil {
            let tmp = fm.temporaryDirectory.appendingPathComponent("plugins-mock-\(UUID().uuidString)")
            return PluginHost(store: store, serverKey: "mock", directory: tmp.appendingPathComponent("data"),
                              cacheDirectory: tmp.appendingPathComponent("cache"))
        }
        #endif
        let key = serverKey(store.credentials)
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return PluginHost(store: store, serverKey: key, directory: support.appendingPathComponent("Plugins").appendingPathComponent(key),
                          cacheDirectory: caches.appendingPathComponent("PluginTrees").appendingPathComponent(key))
    }

    /// Stable per HA server (its addresses), independent of the signed-in token.
    static func serverKey(_ c: Credentials) -> String {
        let s = [c.localURL, c.remoteURL].compactMap { $0?.absoluteString.lowercased() }.joined(separator: "|")
        return String(PluginSignature.sha256Hex(Data(s.utf8)).prefix(16))
    }

    /// Sign-out: every server's installed bundles, consents (`installed.json`), plugin storage and cached trees go.
    /// Only the signed public indexes (`registry-*`) stay – they hold no user data.
    static func wipeAll(support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
                        caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]) {
        let fm = FileManager.default
        let plugins = support.appendingPathComponent("Plugins")
        for name in (try? fm.contentsOfDirectory(atPath: plugins.path)) ?? [] where !name.hasPrefix("registry-") {
            try? fm.removeItem(at: plugins.appendingPathComponent(name))
        }
        try? fm.removeItem(at: caches.appendingPathComponent("PluginTrees"))
    }

    private var bundlesDirectory: URL { directory.appendingPathComponent("bundles") }
    private var stateFile: URL { directory.appendingPathComponent("installed.json") }

    // MARK: - Registry

    var channel: RegistryChannel {
        #if DEBUG
        if store.connection.mock != nil { return .test }
        return UserDefaults.standard.string(forKey: Self.debugChannelKey).flatMap(RegistryChannel.init) ?? .staging
        #else
        return .prod
        #endif
    }

    var registry: RegistryClient {
        if let r = registryStorage, r.channel == channel { return r }
        let ch = channel
        let transport: any RegistryTransport
        #if DEBUG
        if let mock = store.connection.mock {
            transport = DirectoryRegistryTransport { [weak mock] in mock?.pluginRegistry }
        } else {
            transport = HTTPRegistryTransport(base: ch.baseURL!)
        }
        #else
        transport = HTTPRegistryTransport(base: ch.baseURL!)
        #endif
        var regDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Plugins").appendingPathComponent("registry-\(ch.rawValue)")
        #if DEBUG
        if store.connection.mock != nil { regDir = directory.appendingPathComponent("registry") }
        #endif
        let r = RegistryClient(channel: ch, transport: transport, directory: regDir)
        registryStorage = r
        return r
    }

    /// Launch / foreground (at most every 6 h): new index → revocations, silent updates, consent for the rest.
    func refresh(force: Bool = false) async {
        if force { await registry.refresh() } else { await registry.refreshIfNeeded() }
        applyRegistry()
        await checkForUpdates()
    }

    /// Revocations first: a revoked version stops at once.
    func applyRegistry() {
        for (id, p) in installed {
            if let reason = registry.revocation(id, p.version), p.revokedReason == nil {
                installed[id]?.revokedReason = reason
                endSession(id: id)
                PluginRuntime.log.error("plugin \(id, privacy: .public)@\(p.version, privacy: .public) revoked")
            }
        }
        saveState()
    }

    /// Updates: a subset of the granted permissions installs silently; more needs consent (the old one keeps running).
    func checkForUpdates() async {
        guard registry.canInstall else { return }
        for (id, p) in installed {
            guard let best = registry.best(id, installed: p.version), best.version != p.version else { continue }
            if p.revokedReason == nil, best.version < p.version { continue }
            if PluginPermissions.isSubset(best.permissions, of: p.granted, grantedProfiles: p.profileVersions) {
                try? await install(best, silent: true)
            } else if pendingUpdates[id]?.version != best.version {
                pendingUpdates[id] = best
            }
        }
    }

    // MARK: - Card types

    func status(forCardType type: String) -> CardStatus { status(forType: type, mount: .card) }

    /// Rows and features: only installed plugins (discovery and consent go through the plugin's card types).
    func status(forType type: String, mount: PluginMount) -> CardStatus {
        if mount == .card, CardSupport.nativeTypes.contains(type) { return .native }
        if let p = installed.values.first(where: { $0.renders(type, as: mount) }) {
            if let r = p.revokedReason { return .blocked(p, reason: String(localized: "Removed by Homatic: \(r)")) }
            if !p.enabled { return .blocked(p, reason: String(localized: "Turned off in Settings")) }
            if PluginRuntime.shared.allDisabled { return .blocked(p, reason: String(localized: "Plugins are off until the app restarts")) }
            return .installed(p)
        }
        guard mount == .card, type.hasPrefix("custom:") else { return .unsupported }
        // An expired or unreachable index offers nothing new (installed plugins above keep running).
        guard registry.canInstall else { return .unsupported }
        if let e = registry.offers(cardType: type).first { return .available(e) }
        return registry.isIncompatible(cardType: type) ? .incompatible : .unsupported
    }

    // MARK: - Consent / detection

    /// After a dashboard loads: unknown types offered by the registry → one consent request per plugin (skipped
    /// versions aren't asked again), plus updates waiting for consent.
    func detect(config: JSON) {
        guard registry.canInstall else { return }
        var cards: [String: [JSON]] = [:]
        DashboardCompatibility.forEachCard(config) { c in
            if let t = c["type"]?.string, t.hasPrefix("custom:"), !CardSupport.nativeTypes.contains(t) { cards[t, default: []].append(c) }
        }
        var requests: [ConsentRequest] = []
        var seen = Set<String>()
        for type in cards.keys.sorted() {
            if let p = installed.values.first(where: { $0.cardTypes.contains(type) }) {
                if let u = pendingUpdates[p.id], !seen.contains(u.key), !skipped.contains(u.key) {
                    seen.insert(u.key)
                    let all = u.cardTypes.flatMap { cards[$0] ?? [] }
                    requests.append(ConsentRequest(entry: u, kind: .update(from: p.version), cards: all))
                }
                continue
            }
            for e in registry.offers(cardType: type) where !seen.contains(e.key) && !skipped.contains(e.key) {
                seen.insert(e.key)
                requests.append(ConsentRequest(entry: e, kind: .install, cards: e.cardTypes.flatMap { cards[$0] ?? [] }))
            }
        }
        for r in requests where !consentQueue.contains(r) && consent != r { consentQueue.append(r) }
        showNextConsent()
    }

    /// The placeholder's Install button: the same sheet, on demand.
    func requestConsent(for entry: RegistryEntry, cards: [JSON]) {
        let kind: ConsentRequest.Kind = installed[entry.id].map { .update(from: $0.version) } ?? .install
        consent = ConsentRequest(entry: entry, kind: kind, cards: cards)
    }

    func skip(_ r: ConsentRequest) {
        skipped.insert(r.entry.key)
        saveState()
        consent = nil
        showNextConsent()
    }

    func accept(_ r: ConsentRequest) async {
        consent = nil
        do { try await install(r.entry, silent: false) } catch {}
        showNextConsent()
    }

    private func showNextConsent() {
        guard consent == nil, !consentQueue.isEmpty else { return }
        consent = consentQueue.removeFirst()
    }

    // MARK: - Install / remove

    func install(_ entry: RegistryEntry, silent: Bool) async throws {
        guard registry.canInstall else { throw PluginInstaller.Failure.download("registry not fresh") }
        if let cur = installed[entry.id], entry.version < cur.version, cur.revokedReason == nil {
            throw PluginInstaller.Failure.incompatible("downgrade")
        }
        guard registry.revocation(entry.id, entry.version) == nil else { throw PluginInstaller.Failure.incompatible("revoked") }
        installing.insert(entry.id)
        defer { installing.remove(entry.id) }
        do {
            let r = try await PluginInstaller.install(entry, channel: registry.channel, transport: registry.transport, into: bundlesDirectory)
            var p = InstalledPlugin(entry: entry, bundleSHA256: r.bundleSHA256, channel: registry.channel)
            p.bare = r.manifest.bare
            if silent, let old = installed[entry.id] {
                // silent update: consent stays what it was
                p.granted = old.granted
                p.profileVersions = old.profileVersions
                p.enabled = old.enabled
            }
            let old = installed[entry.id]
            installed[entry.id] = p
            pendingUpdates[entry.id] = nil
            lastInstallError[entry.id] = nil
            saveState()
            endSession(id: entry.id)
            if let old, old.version != p.version {
                try? FileManager.default.removeItem(at: bundlesDirectory.appendingPathComponent(old.id).appendingPathComponent(old.version.description))
            }
            Telemetry.signal("Plugin.installed", ["plugin": entry.id, "silent": silent ? "1" : "0"])
        } catch {
            lastInstallError[entry.id] = String(describing: error)
            PluginRuntime.log.error("install \(entry.key, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    func remove(_ id: String) {
        endSession(id: id)
        installed[id] = nil
        pendingUpdates[id] = nil
        let fm = FileManager.default
        try? fm.removeItem(at: bundlesDirectory.appendingPathComponent(id))
        try? fm.removeItem(at: storageDirectory(id))
        try? fm.removeItem(at: cacheDirectory.appendingPathComponent(id))
        saveState()
    }

    func setEnabled(_ id: String, _ on: Bool) {
        installed[id]?.enabled = on
        if !on { endSession(id: id) }
        saveState()
    }

    private func storageDirectory(_ id: String) -> URL { directory.appendingPathComponent("storage").appendingPathComponent(id) }

    // MARK: - Sessions

    /// A root for one card of an installed plugin; nil when the plugin can't run (caller shows why).
    func mount(config: JSON, plugin p: InstalledPlugin, as mount: PluginMount = .card, entity: String? = nil) -> PluginRoot? {
        installObserversOnce()
        guard case .installed(let cur) = status(forType: config["type"]?.string ?? "", mount: mount), cur.id == p.id else { return nil }
        let s = sessions[p.id] ?? startSession(cur)
        let cache = PluginTreeCache(directory: cacheDirectory, pluginID: p.id, version: p.version, config: config)
        return s?.makeRoot(config: config, cache: cache, mountEntity: mount == .feature ? entity : nil)
    }

    private func startSession(_ p: InstalledPlugin) -> PluginSession? {
        let dir = bundlesDirectory.appendingPathComponent(p.id).appendingPathComponent(p.version.description)
        guard let bundle = try? Data(contentsOf: dir.appendingPathComponent("plugin.bundle.js")),
              let mj = try? JSON.from(data: Data(contentsOf: dir.appendingPathComponent("manifest.json"))),
              let manifest = try? PluginManifest(mj) else {
            lastInstallError[p.id] = "bundle missing"
            return nil
        }
        let sdir = storageDirectory(p.id)
        try? FileManager.default.createDirectory(at: sdir, withIntermediateDirectories: true)
        let s = PluginSession(plugin: p, manifest: manifest, host: self, storageDirectory: sdir)
        sessions[p.id] = s
        // Load-time check: the bundle must still be what was verified at install.
        guard PluginSignature.sha256Hex(bundle) == p.bundleSHA256 else {
            s.fail(String(localized: "The plugin's files changed after install; it was turned off."))
            installed[p.id]?.enabled = false
            saveState()
            return s
        }
        guard let prelude = Self.prelude else { s.fail("runtime missing"); return s }
        s.start(prelude: prelude, bundle: String(decoding: bundle, as: UTF8.self))
        return s
    }

    func endSession(_ s: PluginSession) {
        guard sessions[s.plugin.id] === s else { return }
        endSession(id: s.plugin.id)
    }

    /// Sign-out: no plugin's JS context outlives it.
    func endAllSessions() {
        for id in Array(sessions.keys) { endSession(id: id) }
    }

    func endSession(id: String) {
        guard let s = sessions.removeValue(forKey: id) else { return }
        for r in s.roots.values { r.fail(String(localized: "This card was reloaded.")) }
        s.dropContext()
    }

    /// The bundled runtime prelude (pinned by runtime.lock.json).
    static let prelude: String? = Bundle.main.url(forResource: "homatic-runtime", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private func installObserversOnce() {
        guard !hungObserver else { return }
        hungObserver = true
        PluginRuntime.shared.onHung.append { [weak self] owner in
            MainActor.assumeIsolated {
                guard let self, let s = self.sessions.values.first(where: { $0.owner == owner }) else { return }
                s.fail(String(localized: "This card stopped responding and was turned off."))
                self.sessions[s.plugin.id] = nil
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // contexts without visible cards go first
                guard let self else { return }
                for s in Array(self.sessions.values) where !s.roots.values.contains(where: { $0.visible }) { self.endSession(s) }
            }
        }
    }

    // MARK: - Persistence

    private func loadState() {
        guard let j = try? JSON.from(data: Data(contentsOf: stateFile)) else { return }
        for p in (j["installed"]?.array ?? []).compactMap(InstalledPlugin.init(json:)) { installed[p.id] = p }
        skipped = Set((j["skipped"]?.array ?? []).compactMap(\.string))
    }

    private func saveState() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let j: JSON = ["installed": .array(installed.values.sorted { $0.id < $1.id }.map(\.json)),
                       "skipped": .array(skipped.sorted().map { .string($0) })]
        try? j.data().write(to: stateFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    #if DEBUG
    /// Stories / tests: install straight from the registry, waiting for it.
    func preinstall(_ ids: [String]) async {
        await registry.refresh()
        for id in ids { if let e = registry.best(id) { try? await install(e, silent: false) } }
    }

    /// Fixture runs: the mock's `pluginsPreinstall` (`["all"]`: every plugin of its registry).
    func preinstallFixturePlugins() async {
        guard let want = store.connection.mock?.pluginsPreinstall, !want.isEmpty else { return }
        if want == ["all"] {
            await registry.refresh()
            await preinstall(registry.index.map { $0.plugins.keys.sorted() } ?? [])
        } else {
            await preinstall(want)
        }
    }

    func setInstalledForTests(_ p: InstalledPlugin) { installed[p.id] = p; saveState() }

    /// Tests: runs an unsigned plugin from source (`manifest` JSON + bundle JS) as if it were installed.
    func runForTests(manifest mj: JSON, bundle: String) -> PluginSession? {
        guard let m = try? PluginManifest(mj) else { return nil }
        let sha = PluginSignature.sha256Hex(Data(bundle.utf8))
        let p = InstalledPlugin(manifest: m, bundleSHA256: sha, channel: .test)
        installed[p.id] = p
        let dir = bundlesDirectory.appendingPathComponent(p.id).appendingPathComponent(p.version.description)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data(bundle.utf8).write(to: dir.appendingPathComponent("plugin.bundle.js"))
        try? mj.data().write(to: dir.appendingPathComponent("manifest.json"))
        endSession(id: p.id)
        return startSession(p)
    }

    func session(_ id: String) -> PluginSession? { sessions[id] }
    #endif
}
