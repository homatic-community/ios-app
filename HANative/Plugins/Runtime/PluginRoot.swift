import Foundation
import Observation
import OSLog
import SwiftUI

/// One card instance of a plugin: its tree, its capabilities (from this card's config), state pushes and
/// integration subscriptions. Requests are always checked against *this* root's allowed set.
@Observable
@MainActor
final class PluginRoot: Identifiable {
    let id: Int
    let tree = PluginTree()
    private(set) var config: JSON
    private(set) var caps: PluginCapabilities
    /// Set → the card shows its error state instead of the tree.
    private(set) var error: String?
    /// The tree is the cached first paint (callbacks off) until the first live commit.
    private(set) var showingCache = false
    /// Last measured height (cache), reserved while nothing is drawn yet.
    var reservedHeight: CGFloat
    @ObservationIgnored private weak var session: PluginSession?
    @ObservationIgnored private var mounted = false
    @ObservationIgnored private(set) var visible = false
    @ObservationIgnored private var dirty = true
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var lastPushed: [String: JSON] = [:]
    @ObservationIgnored private var lastEpoch = -1
    @ObservationIgnored private var theme: ColorScheme = .light
    @ObservationIgnored private let cache: PluginTreeCache?
    @ObservationIgnored private var cacheWrite: DispatchWorkItem?
    @ObservationIgnored private var bucket = (tokens: 20.0, at: Date())
    /// JS subscription id → what it listens to (integration events, forecasts). Shared with `PluginRoot+Data`.
    @ObservationIgnored var subscriptions: [Int: Subscription] = [:]
    @ObservationIgnored var nextSub = 1
    /// The dashboard the card sits on (more-info, navigation, confirmations of `useAction`).
    @ObservationIgnored weak var dashboard: DashboardContext?
    @ObservationIgnored private var mountSignpost: OSSignpostIntervalStateBox?
    /// `useLayout`: the card's measured content width and the window size, and what JS last got.
    @ObservationIgnored private var measuredWidth: CGFloat?
    @ObservationIgnored private var viewport: CGSize?
    @ObservationIgnored private var lastLayout: JSON?
    @ObservationIgnored private var layoutPush: DispatchWorkItem?

    struct Subscription {
        let profile: String
        let eventType: String
        var connectionID: Int?
        /// `useForecast`: a `weather/subscribe_forecast` instead of an integration event.
        var forecast: (entity: String, type: String)?
        /// `useTemplate`: a `render_template` of a template from this card's config.
        var template: (text: String, variables: JSON)?
    }

    /// A tile feature's entity, readable for this root whatever the manifest's config keys say.
    let mountEntity: String?

    init(id: Int, session: PluginSession, config: JSON, cache: PluginTreeCache?, mountEntity: String? = nil) {
        self.id = id
        self.session = session
        self.config = config
        self.cache = cache
        self.mountEntity = mountEntity
        caps = Self.capabilities(session: session, config: config, mountEntity: mountEntity)
        reservedHeight = cache?.height ?? 72
        if let snap = cache?.tree, (try? tree.restore(snap)) != nil, !tree.isEmpty { showingCache = true }
        if session.state == .ready { didLoad() }
        if case .failed(let r) = session.state { error = r }
    }

    var store: HAStore? { session?.host?.store }

    private static func capabilities(session: PluginSession, config: JSON, mountEntity: String?) -> PluginCapabilities {
        let store = session.host?.store
        var caps = PluginCapabilities(manifest: session.manifest, config: config, deviceClass: { store?.entity($0).deviceClass },
                                      allEntities: store?.entityIDs ?? [], deviceOf: { store?.registry[$0]?.deviceID })
        if let mountEntity { caps.grantMountEntity(mountEntity, deviceClass: store?.entity(mountEntity).deviceClass) }
        return caps
    }
    var isMounted: Bool { mounted }
    var sessionRef: PluginSession? { session }
    var pluginID: String { caps.pluginID }

    // MARK: - Lifecycle

    func didLoad() {
        guard !mounted, error == nil, let session else { return }
        mounted = true
        mountSignpost = OSSignpostIntervalStateBox(PluginRuntime.signposter.beginInterval("mount → first commit", id: PluginRuntime.signposter.makeSignpostID()))
        lastPushed = [:]
        var init_: [String: JSON] = ["config": config, "entities": .object(entitySnapshot(all: true)),
                                     "theme": ["colorScheme": .string(theme == .dark ? "dark" : "light")],
                                     "locale": Self.locale]
        if let store { init_["epoch"] = .number(Double(store.epoch)); lastEpoch = store.epoch }
        let layout = layoutJSON
        init_["layout"] = layout
        lastLayout = layout
        init_["storage"] = .object(session.storage.data)
        session.call("mount", [id, Self.string(.object(init_))], root: id)
        observe()
    }

    func unmount() {
        mounted = false
        for (_, s) in subscriptions { if let c = s.connectionID { store?.connection.unsubscribe(c) } }
        subscriptions = [:]
        session?.remove(self)
    }

    func setVisible(_ v: Bool) {
        visible = v
        if v, dirty { scheduleFlush() }
    }

    func setTheme(_ scheme: ColorScheme) {
        guard scheme != theme else { return }
        theme = scheme
        guard mounted else { return }
        push(["theme": ["colorScheme": .string(scheme == .dark ? "dark" : "light")]])
    }

    /// The user edited the card: new capabilities from the new config, then the config itself.
    func update(config new: JSON) {
        guard new != config, let session else { return }
        config = new
        caps = Self.capabilities(session: session, config: new, mountEntity: mountEntity)
        push(["config": new, "entities": .object(entitySnapshot(all: true))])
        observe()
        refreshTemplates()
    }

    func fail(_ reason: String) {
        error = reason
        PluginRuntime.log.error("plugin \(self.pluginID, privacy: .public) card \(self.id): \(reason, privacy: .public)")
    }

    func sessionFailed() {
        if case .failed(let r) = session?.state { error = r }
    }

    // MARK: - Commits

    func commit(_ opsText: String) {
        guard error == nil else { return }
        guard let j = try? JSON.from(data: Data(opsText.utf8)), let ops = j.array else { fail("malformed batch"); return }
        do {
            try tree.apply(ops)
            if showingCache { showingCache = false }
            if let s = mountSignpost { PluginRuntime.signposter.endInterval("mount → first commit", s.state); mountSignpost = nil }
            scheduleCacheWrite()
        } catch {
            fail("invalid ops: \(error)")
        }
    }

    private func scheduleCacheWrite() {
        guard let cache else { return }
        cacheWrite?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if let self { cache.save(tree: self.tree.snapshot(), height: self.reservedHeight) } }
        }
        cacheWrite = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    /// When the user last triggered a callback in this card (a `Modal` may open only right after one).
    @ObservationIgnored private(set) var lastInteraction = Date.distantPast

    var hadRecentInteraction: Bool { Date().timeIntervalSince(lastInteraction) < 2 }

    func dispatch(_ cb: Int, _ payload: JSON) {
        guard mounted, !showingCache, error == nil else { return }
        lastInteraction = Date()
        session?.call("dispatch", [id, cb, Self.string(payload)], root: id)
    }

    // MARK: - State push

    /// Watches the allowed entities and the epoch; changes are pushed coalesced, once per main-loop turn, and only
    /// while the card is visible (it catches up when it reappears).
    private func observe() {
        guard let store, mounted else { return }
        let ids = caps.readable
        withObservationTracking {
            for id in ids {
                let e = store.entity(id)
                _ = e.state; _ = e.attributes; _ = e.lastChanged; _ = e.lastUpdated; _ = e.exists
            }
            _ = store.epoch
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.changed() } }
        }
    }

    private func changed() {
        dirty = true
        if visible { scheduleFlush() } else { observe() }
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { MainActor.assumeIsolated { self.flush() } }
    }

    private func flush() {
        flushScheduled = false
        guard mounted, let store else { return }
        dirty = false
        var patch: [String: JSON] = [:]
        let ents = entitySnapshot(all: false)
        if !ents.isEmpty { patch["entities"] = .object(ents) }
        if store.epoch != lastEpoch {
            lastEpoch = store.epoch
            // (Re)connected: the server's entities and registry may have changed, so store-based grants
            // (`entities.domains` / `prefixes` / `devices`) are recomputed; what integrations granted stays.
            if let session {
                var fresh = Self.capabilities(session: session, config: config, mountEntity: mountEntity)
                fresh.keepDerived(from: caps)
                if fresh.readable != caps.readable { caps = fresh; patch["entities"] = .object(entitySnapshot(all: false)) } else { caps = fresh }
            }
            patch["epoch"] = .number(Double(store.epoch))
            resubscribe()
        }
        if !patch.isEmpty { push(patch) }
        observe()
    }

    // MARK: - Layout (useLayout)

    /// The view reports the card's content width and the window size; JS gets `{width, viewportWidth, viewportHeight}`
    /// in whole points, coalesced (0.1 s) and only when it changed (rotation, split view, a wider column).
    func setLayout(width: CGFloat? = nil, viewport: CGSize? = nil) {
        if let width, width.isFinite, width > 0 { measuredWidth = width }
        if let viewport, viewport.width > 0, viewport.height > 0 { self.viewport = viewport }
        guard mounted else { return }
        layoutPush?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.pushLayout() } }
        layoutPush = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: w)
    }

    private func pushLayout() {
        guard mounted else { return }
        let l = layoutJSON
        guard l != lastLayout else { return }
        lastLayout = l
        push(["layout": l])
    }

    /// Before the first measurement: the window, and a card as wide as an iPhone dashboard column in it.
    var layoutJSON: JSON {
        let vp = viewport ?? Self.windowSize ?? CGSize(width: 390, height: 844)
        let w = measuredWidth ?? max(1, vp.width - 32)
        return ["width": .number(w.rounded()), "viewportWidth": .number(vp.width.rounded()), "viewportHeight": .number(vp.height.rounded())]
    }

    private static var windowSize: CGSize? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.bounds.size
    }

    func push(_ patch: [String: JSON]) {
        session?.call("pushState", [id, Self.string(.object(patch))], root: id)
    }

    /// Allowed entities whose state differs from what JS has (all of them with `all`); gone → null.
    func entitySnapshot(all: Bool) -> [String: JSON] {
        guard let store else { return [:] }
        var out: [String: JSON] = [:]
        for id in caps.readable.sorted() {
            let v = store.existingEntity(id).map(Self.entityJSON) ?? .null
            if all || lastPushed[id] != v { out[id] = v; lastPushed[id] = v }
        }
        // entities no longer allowed (config edited) disappear from JS
        for id in lastPushed.keys where !caps.canRead(id) { out[id] = .null; lastPushed[id] = nil }
        return out
    }

    static func entityJSON(_ e: EntityModel) -> JSON {
        let f = ISO8601DateFormatter()
        return ["entity_id": .string(e.id), "state": .string(e.state), "attributes": .object(e.attributes),
                "last_changed": .string(f.string(from: e.lastChanged)), "last_updated": .string(f.string(from: e.lastUpdated))]
    }

    /// `useLocale()`: the app's UI language and the user's clock format.
    static var locale: JSON {
        let language = Bundle.main.preferredLocalizations.first.map { String($0.prefix { $0 != "-" && $0 != "_" }) } ?? "en"
        let hourFormat = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "HH"
        return ["language": .string(language), "uses24h": .bool(!hourFormat.contains("a"))]
    }

    static func string(_ j: JSON) -> String { (try? String(data: j.data(), encoding: .utf8)) ?? "null" }

    // MARK: - Requests

    /// 10 requests / s per card, bursts of 20.
    func allowRequest() -> Bool {
        let now = Date()
        let rate = Double(PrimitiveSchema.bundled.limits.maxRequestsPerSecond)
        bucket.tokens = min(20, bucket.tokens + now.timeIntervalSince(bucket.at) * rate)
        bucket.at = now
        guard bucket.tokens >= 1 else { return false }
        bucket.tokens -= 1
        return true
    }

    func handle(kind: String, payload p: JSON) async -> Result<JSON, PluginError> {
        guard let session, let store else { return .failure(.unavailable("gone")) }
        switch kind {
        case "service":
            switch caps.checkService(p) {
            case .failure(let e): return .failure(e)
            case .success(let call):
                if let e = IntegrationProfiles.checkService("\(call.domain).\(call.service)", data: call.data, allowed: caps.readable) { return .failure(e) }
                if p["returnResponse"]?.bool == true { return await performWithResponse(call.domain, call.service, call.data, store: store) }
                return await perform(call.domain, call.service, call.data, store: store, session: session)
            }
        case "storage.set":
            guard let key = p["key"]?.string, let value = p["value"] else { return .failure(.invalid("storage")) }
            do { try session.storage.set(key, value); return .success(.null) } catch let e as PluginError { return .failure(e) } catch { return .failure(.failed("io")) }
        case "ws":
            guard let (profile, name) = grantedProfile(p["profile"]?.string) else { return .failure(.denied("profile")) }
            guard let msg = p["message"]?.object, let type = msg["type"]?.string, let rule = profile.ws[type] else { return .failure(.denied("ws type")) }
            var body = msg
            body["type"] = nil
            if let e = rule.request.validate(.object(body), allowed: caps.entities, ids: caps.grantedIDs[name] ?? []) { return .failure(e) }
            let r: JSON
            do {
                if let virtual = rule.virtual {
                    r = try await virtual(.object(body), .init(store: store, config: config, allowed: caps.readable))
                } else {
                    r = try await store.connection.command(.object(msg), timeout: 10)
                }
            } catch let e as PluginError { return .failure(e) } catch { return .failure(.failed("ws")) }
            let out = rule.filter(r, caps.entities)
            if let grants = rule.grants, caps.add(grants(out), profile: name) {
                // newly readable entities reach JS before the response that names them
                let ents = entitySnapshot(all: false)
                if !ents.isEmpty { push(["entities": .object(ents)]) }
                observe()
            }
            return .success(out)
        case "subscribe":
            guard let (profile, name) = grantedProfile(p["profile"]?.string) else { return .failure(.denied("profile")) }
            guard let et = p["eventType"]?.string, profile.events[et] != nil else { return .failure(.denied("event type")) }
            guard subscriptions.count < PrimitiveSchema.bundled.limits.maxSubscriptions else { return .failure(.limit("subscriptions")) }
            let sid = nextSub
            nextSub += 1
            subscriptions[sid] = Subscription(profile: name, eventType: et)
            await connect(sid)
            return .success(["subscription": .number(Double(sid))])
        case "unsubscribe":
            guard let sid = p["subscription"]?.int, let s = subscriptions.removeValue(forKey: sid) else { return .success(.null) }
            if let c = s.connectionID { store.connection.unsubscribe(c) }
            return .success(.null)
        case "rest":
            guard let (profile, name) = grantedProfile(p["profile"]?.string) else { return .failure(.denied("profile")) }
            guard let method = p["method"]?.string, let path = p["path"]?.string, HARest.isValidPath(path),
                  let rule = profile.restRule(method: method, path: path) else { return .failure(.denied("rest path")) }
            let body = p["body"] ?? [:]
            if let e = rule.body.validate(body, allowed: caps.entities, ids: caps.grantedIDs[name] ?? []) { return .failure(e) }
            do {
                let r = try await HARest.post(store.connection, path: path, body: body)
                return .success(rule.filter(r, caps.entities))
            } catch { return .failure(.failed("rest")) }
        case "history", "statistics", "logbook", "forecast", "calendar", "action", "areas", "template", "user.match", "device":
            return await handleData(kind: kind, payload: p, store: store, session: session)
        default:
            return .failure(.invalid("kind \(kind)"))
        }
    }

    /// A profile the plugin declared, the user consented to (at this profile version), and this build has.
    private func grantedProfile(_ name: String?) -> (IntegrationProfile, String)? {
        guard let name, let session, caps.integrations.contains(name), let profile = IntegrationProfiles.profile(name),
              let granted = session.plugin.profileVersions[name], granted >= profile.version else { return nil }
        return (profile, name)
    }

    private func perform(_ domain: String, _ service: String, _ data: [String: JSON], store: HAStore, session: PluginSession) async -> Result<JSON, PluginError> {
        let targets = PluginCapabilities.entityList(data["entity_id"]) ?? []
        let label = targets.count == 1 ? store.entity(targets[0]).name : session.manifest.name
        var rest = data
        rest["entity_id"] = nil
        let entityID = targets.count == 1 ? targets[0] : nil
        if entityID == nil { rest["entity_id"] = data["entity_id"] }
        let connection = store.connection
        return await withCheckedContinuation { c in
            store.run(source: "plugin:\(session.plugin.id)", label: label) {
                do {
                    try await connection.performService(domain, service, entityID: entityID, data: rest)
                    c.resume(returning: .success(.null))
                } catch {
                    c.resume(returning: .failure(.failed("service")))
                    throw error
                }
            }
        }
    }

    func connect(_ sid: Int) async {
        if subscriptions[sid]?.forecast != nil { await connectForecast(sid); return }
        if subscriptions[sid]?.template != nil { await connectTemplate(sid); return }
        guard let s = subscriptions[sid], let store, let profile = IntegrationProfiles.profile(s.profile),
              let filter = profile.events[s.eventType] else { return }
        let allowed = { [weak self] in self?.caps.entities ?? [] }
        let cid = try? await store.connection.subscribe(["type": "subscribe_events", "event_type": .string(s.eventType)]) { [weak self] ev in
            guard let self, self.subscriptions[sid] != nil, self.mounted else { return }
            let data = filter(ev["data"] ?? .null, allowed())
            self.session?.call("event", [self.id, sid, Self.string(data)], root: self.id)
        }
        if subscriptions[sid] == nil { if let cid { store.connection.unsubscribe(cid) }; return }
        subscriptions[sid]?.connectionID = cid
    }

    /// After a reconnect the old WS subscriptions are gone: same JS ids, new connection subscriptions.
    private func resubscribe() {
        for sid in subscriptions.keys {
            subscriptions[sid]?.connectionID = nil
            Task { await connect(sid) }
        }
    }

    #if DEBUG
    var subscriptionCountForTests: Int { subscriptions.count }
    var liveConnectionSubscriptionsForTests: [Int] { subscriptions.values.compactMap(\.connectionID) }
    #endif
}

/// Holds a signpost interval across calls.
final class OSSignpostIntervalStateBox {
    let state: OSSignpostIntervalState
    init(_ s: OSSignpostIntervalState) { state = s }
}

