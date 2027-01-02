import Foundation
import Observation
import UIKit

/// One long-term statistics row.
struct StatPoint {
    let start: Date
    let end: Date
    /// mean / min / max / change / sum / state, whichever were requested.
    let values: [String: Double]

    init?(_ j: JSON) {
        guard let s = j["start"]?.double else { return nil }
        start = Date(timeIntervalSince1970: s / 1000)
        end = Date(timeIntervalSince1970: (j["end"]?.double ?? s) / 1000)
        var v: [String: Double] = [:]
        for k in ["mean", "min", "max", "change", "sum", "state"] { if let d = j[k]?.double { v[k] = d } }
        values = v
    }

    subscript(_ type: String) -> Double? { values[type] }
    var mean: Double? { values["mean"] }
    var min: Double? { values["min"] }
    var max: Double? { values["max"] }
    var change: Double? { values["change"] }
}

/// One `logbook/get_events` row: a state change (`state`) or an event (`message`), plus what caused it.
struct LogbookEntry: Identifiable {
    let id = UUID()
    let when: Date
    let entityID: String?
    let state: String?
    let message: String?
    let contextUserID: String?
    let contextEventType: String?
    let contextDomain: String?
    let contextService: String?
    let contextEntityID: String?
    /// Automation / scheduler / device name of the cause.
    let contextName: String?
    let contextState: String?

    init?(_ j: JSON) {
        guard let t = j["when"]?.double else { return nil }
        when = Date(timeIntervalSince1970: t)
        entityID = j["entity_id"]?.string
        state = j["state"]?.string
        message = j["message"]?.string
        contextUserID = j["context_user_id"]?.string
        contextEventType = j["context_event_type"]?.string
        contextDomain = j["context_domain"]?.string
        contextService = j["context_service"]?.string
        contextEntityID = j["context_entity_id"]?.string
        contextName = j["context_entity_id_name"]?.string ?? j["context_name"]?.string
        contextState = j["context_state"]?.string
    }
}

/// A user action that failed – shown as a snackbar.
struct ActionError: Identifiable, Equatable {
    let id = UUID()
    /// What was being done: usually the entity's name.
    let title: String
    let message: String
    /// Off for catalog stories, so a screenshot never misses it.
    var autoDismiss = true
}

struct DashboardInfo: Identifiable, Hashable {
    enum Kind: Hashable { case lovelace, music }
    var id: String { kind == .music ? "_music" : urlPath ?? "_default" }
    let urlPath: String?
    let title: String
    let icon: String?
    var showInSidebar = true
    var kind: Kind = .lovelace
}

@Observable
@MainActor
final class HAStore {
    let connection: HAConnection
    @ObservationIgnored private var entities: [String: EntityModel] = [:]

    /// Bumped on every successful (re)connect; views key their subscriptions on it.
    var epoch = 0
    /// Bumped per dashboard when HA reports a saved config (lovelace_updated) – the screen reloads itself.
    var configVersions: [String: Int] = [:]
    var dashboards: [DashboardInfo] = []
    var entityIDs: [String] = []
    /// Music Assistant: config entry, its `media_player`s, and each player's "favourite current song" button.
    var musicEntryID: String?
    var musicPlayers: [String] = []
    var musicFavouriteButton: [String: String] = [:]
    /// The native Music screen is offered: MA is loaded and has players.
    var hasMusic: Bool { musicEntryID != nil && !musicPlayers.isEmpty }
    /// The signed-in HA user is an admin: the HA settings (web) are offered.
    var isAdmin = false
    /// The signed-in HA user (`auth/current_user`); nil until connected.
    var userID: String?
    var userName = ""
    var isOwner = false
    /// Avatar, name and role for the Profile tab: cached on disk, so they show before connecting.
    let avatar: UserAvatar
    @ObservationIgnored private(set) var music: MusicModel!
    /// Live camera streams, shared by every view of the same camera.
    @ObservationIgnored private(set) var cameras: CameraStreams!
    /// Community plugins on this server (created on first use, so a mock store gets its offline registry).
    @ObservationIgnored private var pluginHost: PluginHost?
    var plugins: PluginHost {
        if let p = pluginHost { return p }
        let p = PluginHost.make(store: self)
        pluginHost = p
        return p
    }
    /// Action sources (see `Actions.sourceKey`) whose call has been running for over 300 ms: their card shows a spinner.
    var slow: Set<String> = []
    /// The last failed action (one snackbar at a time).
    var toast: ActionError?
    @ObservationIgnored private var inFlight: [String: Int] = [:]
    /// Hidden or diagnostic / config entities (registry): left out of the Siri catalog.
    @ObservationIgnored private var secondaryEntities: Set<String> = []
    /// Entity registry rows that plugins look entities up by (`entities.devices` grants, `useDevice`).
    struct RegistryEntry: Equatable, Sendable {
        let deviceID: String?
        let translationKey: String?
        let platform: String?
    }
    /// entity id → its registry device, translation key and integration (from `list_for_display`).
    @ObservationIgnored private(set) var registry: [String: RegistryEntry] = [:]
    /// Widgets / Live Activities fed from this socket (nil: offline mock store).
    @ObservationIgnored private var widgetSync: WidgetSync?

    init(credentials: Credentials) {
        connection = HAConnection(credentials: credentials)
        avatar = UserAvatar()
        Telemetry.setServer(credentials)
        music = MusicModel(store: self)
        cameras = CameraStreams(store: self)
        connection.onConnected = { [weak self] in await self?.didConnect() }
        widgetSync = WidgetSync()
    }

    #if DEBUG
    /// Offline store: answered by `mock` instead of a server (catalog, fixtures).
    convenience init(mock: MockBackend) {
        self.init(credentials: Credentials(localURL: URL(string: "http://mock.local"), auth: .longLived("mock")))
        connection.mock = mock
        widgetSync = nil
        avatar.detach() // offline run: neither shows nor overwrites the real user's cached avatar
    }
    #endif

    var credentials: Credentials { connection.credentials }

    func start() { connection.start() }

    /// Hard refresh: new connection, fresh states, dashboard list, configs, templates and graphs.
    func hardRefresh() async {
        let old = epoch
        connection.restart()
        for _ in 0..<100 where epoch == old {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Always returns a model (placeholder until data arrives) so views can observe it.
    func entity(_ id: String) -> EntityModel {
        if let e = entities[id] { return e }
        let e = EntityModel(id: id)
        entities[id] = e
        return e
    }

    /// Hidden or diagnostic / config entity (registry).
    func isSecondary(_ id: String) -> Bool { secondaryEntities.contains(id) }

    func existingEntity(_ id: String) -> EntityModel? {
        guard let e = entities[id], e.exists else { return nil }
        return e
    }

    private func didConnect() async {
        do {
            _ = try await connection.subscribe(["type": "subscribe_entities"]) { [weak self] ev in
                self?.applyEntityEvent(ev)
            }
        } catch { AppLog.connection.error("subscribe_entities failed: \(error.localizedDescription, privacy: .public)") }
        _ = try? await connection.subscribe(["type": "subscribe_events", "event_type": "lovelace_updated"]) { [weak self] ev in
            let key = ev["data"]?["url_path"]?.string ?? "lovelace"
            self?.configVersions[key, default: 0] += 1
        }
        await loadCurrentUser()
        await loadDisplayPrecision()
        await loadDashboards()
        epoch += 1
        saveCatalog()
        widgetSync?.connected(self)
    }

    /// Siri / Shortcuts list entities without the app running: keep their copy current.
    private func saveCatalog() {
        #if DEBUG
        if connection.mock != nil { return } // offline run: keep the real server's catalog
        #endif
        let items = entityIDs.filter { !secondaryEntities.contains($0) }.compactMap { EntityCatalog.Item(entity($0)) }
        guard !items.isEmpty else { return }
        EntityCatalog.save(items)
    }

    /// Compressed state format: a = full adds, c = diffs (+ / -), r = removals.
    func applyEntityEvent(_ ev: JSON) {
        var added = false
        defer {
            let changed = Array((ev["a"]?.object ?? [:]).keys) + Array((ev["c"]?.object ?? [:]).keys)
            if !changed.isEmpty { widgetSync?.changed(changed, self) }
        }
        if let adds = ev["a"]?.object {
            for (id, s) in adds {
                let e = entity(id)
                if !e.exists { added = true }
                e.exists = true
                e.state = s["s"]?.string ?? "unknown"
                e.attributes = s["a"]?.object ?? [:]
                if let lc = s["lc"]?.double { e.lastChanged = Date(timeIntervalSince1970: lc) }
                if let lu = s["lu"]?.double { e.lastUpdated = Date(timeIntervalSince1970: lu) } else { e.lastUpdated = e.lastChanged }
            }
        }
        if let changes = ev["c"]?.object {
            for (id, diff) in changes {
                let e = entity(id)
                if let plus = diff["+"] {
                    if let s = plus["s"]?.string, s != e.state { e.state = s }
                    if let a = plus["a"]?.object {
                        var attrs = e.attributes
                        for (k, v) in a { attrs[k] = v }
                        e.attributes = attrs
                    }
                    if let lc = plus["lc"]?.double { e.lastChanged = Date(timeIntervalSince1970: lc); e.lastUpdated = e.lastChanged }
                    if let lu = plus["lu"]?.double { e.lastUpdated = Date(timeIntervalSince1970: lu) }
                }
                if let minus = diff["-"]?["a"]?.array {
                    var attrs = e.attributes
                    for k in minus.compactMap(\.string) { attrs[k] = nil }
                    e.attributes = attrs
                }
            }
        }
        if let removed = ev["r"]?.array {
            for id in removed.compactMap(\.string) {
                entities[id]?.exists = false
                entities[id]?.state = "unavailable"
            }
            added = true
        }
        if added { entityIDs = entities.values.filter(\.exists).map(\.id).sorted() }
    }

    private func loadCurrentUser() async {
        guard let u = try? await connection.command(["type": "auth/current_user"]) else { return }
        isAdmin = u["is_admin"]?.bool ?? false
        isOwner = u["is_owner"]?.bool ?? false
        userName = u["name"]?.string ?? ""
        PushManager.shared.userName = userName
        userID = u["id"]?.string
    }

    /// The user's picture: `entity_picture` of the person linked to them.
    var userPicture: URL? {
        guard let userID else { return nil }
        let person = entityIDs.lazy.filter { $0.hasPrefix("person.") }.map { self.entity($0) }
            .first { $0.attributes["user_id"]?.string == userID }
        return person?.attributes["entity_picture"]?.string.flatMap { connection.absolute($0) }
    }

    var userRole: String {
        isOwner ? String(localized: "Owner") : isAdmin ? String(localized: "Administrator") : String(localized: "User")
    }

    /// Changes when the avatar's name, role or picture does (nil until the user is known).
    var avatarKey: String? {
        userID.map { [$0, userName, userRole, userPicture?.absoluteString ?? ""].joined(separator: "|") }
    }

    func refreshAvatar() async {
        guard userID != nil else { return }
        await avatar.update(name: userName, role: userRole, picture: userPicture,
                            session: userPicture.map { connection.session(for: $0) } ?? .shared)
    }

    private func loadDisplayPrecision() async {
        guard let r = try? await connection.command(["type": "config/entity_registry/list_for_display"]) else { return }
        var players: [String] = []
        var playerByDevice: [String: String] = [:]
        var buttonByDevice: [String: String] = [:]
        var secondary: Set<String> = []
        var reg: [String: RegistryEntry] = [:]
        defer { secondaryEntities = secondary; registry = reg }
        for e in r["entities"]?.array ?? [] {
            guard let id = e["ei"]?.string else { continue }
            reg[id] = RegistryEntry(deviceID: e["di"]?.string, translationKey: e["tk"]?.string, platform: e["pl"]?.string)
            if let dp = e["dp"]?.int { entity(id).displayPrecision = dp }
            if e["hb"] != nil || e["ec"] != nil { secondary.insert(id) }
            guard e["pl"]?.string == "music_assistant" else { continue }
            if id.hasPrefix("media_player.") {
                players.append(id)
                if let di = e["di"]?.string { playerByDevice[di] = id }
            } else if id.hasPrefix("button."), id.hasSuffix("_favourite_current_song") || e["tk"]?.string == "favorite_now_playing",
                      let di = e["di"]?.string {
                buttonByDevice[di] = id
            }
        }
        musicPlayers = players
        musicFavouriteButton = Dictionary(uniqueKeysWithValues: buttonByDevice.compactMap { di, b in playerByDevice[di].map { ($0, b) } })
    }

    /// Dashboards in the user's HA sidebar order (frontend user data "sidebar"); hidden ones last.
    private func loadDashboards() async {
        var list: [DashboardInfo] = []
        if let r = try? await connection.command(["type": "lovelace/dashboards/list"]), let arr = r.array {
            for d in arr {
                guard let path = d["url_path"]?.string else { continue }
                list.append(DashboardInfo(urlPath: path, title: d["title"]?.string ?? path, icon: d["icon"]?.string,
                                          showInSidebar: d["show_in_sidebar"]?.bool ?? true))
            }
        }
        if !list.contains(where: { $0.urlPath == "lovelace" }) {
            list.insert(DashboardInfo(urlPath: nil, title: String(localized: "Overview"), icon: "mdi:view-dashboard"), at: 0)
        }
        // Music Assistant → native "Music" screen, under the MA panel's slug so the sidebar order places it.
        let entries = try? await connection.command(["type": "config_entries/get", "domain": "music_assistant"])
        musicEntryID = entries?.array?.first(where: { $0["state"]?.string == "loaded" })?["entry_id"]?.string
        if hasMusic {
            let panels = try? await connection.command(["type": "get_panels"])
            let addon = panels?.object?.keys.sorted().first { $0.hasSuffix("music_assistant") }
            list.append(DashboardInfo(urlPath: addon ?? "music-assistant", title: String(localized: "Music"), icon: "mdi:music", kind: .music))
            // An ingress panel's path is the add-on slug. No panel: MA runs outside HA (no ingress) → HA services only.
            music.reset(addonSlug: addon)
        }
        let sidebar = try? await connection.command(["type": "frontend/get_user_data", "key": "sidebar"])
        let order = (sidebar?["value"]?["panelOrder"]?.array ?? []).compactMap(\.string)
        let hidden = Set((sidebar?["value"]?["hiddenPanels"]?.array ?? []).compactMap(\.string))
        list = list.map { d in
            var d = d
            if hidden.contains(d.urlPath ?? "lovelace") { d.showInSidebar = false }
            return d
        }
        func rank(_ d: DashboardInfo) -> Int {
            if !d.showInSidebar { return 10_000 }
            return order.firstIndex(of: d.urlPath ?? "lovelace") ?? 1_000
        }
        dashboards = list.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// A dashboard with no stored config (the default one nobody took control of) is what the frontend generates with
    /// the `original-states` strategy, so it comes back as that.
    func dashboardConfig(_ urlPath: String?) async throws -> JSON {
        var msg: [String: JSON] = ["type": "lovelace/config", "force": false]
        msg["url_path"] = urlPath.map { .string($0) } ?? .null
        do { return try await connection.command(.object(msg)) }
        catch HAError.configNotFound { return ["strategy": ["type": "original-states"]] }
    }

    /// What `DefaultDashboard.generate` builds the `original-states` dashboard from: states, registries, integration
    /// titles in the app's language, energy prefs. A failed part is left empty – the dashboard is then just plainer.
    func defaultDashboardInput() async -> JSON {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        async let reg = try? connection.command(["type": "config/entity_registry/list_for_display"])
        async let areas = try? connection.command(["type": "config/area_registry/list"])
        async let devices = try? connection.command(["type": "config/device_registry/list"])
        async let titles = try? connection.command(["type": "frontend/get_translations", "language": .string(language),
                                                    "category": "title"])
        async let energy = try? connection.command(["type": "energy/get_prefs"])
        var states: [String: JSON] = [:]
        for id in entityIDs {
            let e = entity(id)
            states[id] = ["s": .string(e.state), "a": .object(e.attributes)]
        }
        var byDomain: [String: JSON] = [:]
        for (k, v) in await titles?["resources"]?.object ?? [:] {
            let parts = k.split(separator: ".")
            if parts.count == 3, parts[0] == "component", parts[2] == "title" { byDomain[String(parts[1])] = v }
        }
        return ["states": .object(states), "entities": await reg?["entities"] ?? [], "areas": await areas ?? [],
                "devices": await devices ?? [], "titles": .object(byDomain), "energy": await energy ?? .null,
                "strings": ["helpers": .string(String(localized: "Helpers")),
                            "energy": .string(String(localized: "Energy distribution today")),
                            "device": .string(String(localized: "Unnamed device"))]]
    }

    /// What `AreaStrategies` builds the `areas` / `home` dashboards from: the default dashboard's input plus floors,
    /// the usage predictions (home only; null when the integration isn't loaded), the strategy config and headings.
    func areaStrategyInput(_ strategy: JSON, predictions: Bool) async -> JSON {
        async let floors = try? connection.command(["type": "config/floor_registry/list"])
        async let predicted = predictions ? try? connection.command(["type": "usage_prediction/common_control"]) : nil
        var input = await defaultDashboardInput().object ?? [:]
        input["floors"] = await floors ?? []
        input["predicted"] = await predicted?["entities"] ?? .null
        input["config"] = strategy
        let name = userName.split(separator: " ").first.map(String.init) ?? ""
        let strings: [String: String] = [
            "areas": String(localized: "Areas"), "other_areas": String(localized: "Other areas"),
            "lights": String(localized: "Lights"), "covers": String(localized: "Covers"),
            "climate": String(localized: "Climate"), "media_players": String(localized: "Media players"),
            "security": String(localized: "Security"), "actions": String(localized: "Actions"),
            "others": String(localized: "Others"), "devices": String(localized: "Devices"),
            "favorites": String(localized: "Favorites"), "summaries": String(localized: "Summaries"),
            "weather": String(localized: "Weather"),
            "welcome": name.isEmpty ? String(localized: "Welcome") : String(localized: "Welcome \(name)"),
            "welcome_title": String(localized: "No devices here yet"),
            "welcome_content": String(localized: "Add lights, switches, sensors, or other smart home devices to get started."),
            "scenes": String(localized: "Scenes"), "automations": String(localized: "Automations"),
            "unnamed_device": String(localized: "Unnamed device"),
            "on": String(localized: "On"), "off": String(localized: "Off"),
            "other_media_players": String(localized: "Other media players"),
            "no_devices_title": String(localized: "This is a blank canvas"),
            "no_devices_content": String(localized: "Add your smart lights, switches, or sensors to this area to get started."),
            "all_organized_title": String(localized: "All devices are organized"),
            "all_organized_content": String(localized: "There are no unassigned devices left. All devices are organized into areas."),
        ]
        input["strings"] = .object(strings.mapValues(JSON.string))
        return .object(input)
    }

    func history(entityIDs: [String], hours: Double) async throws -> [String: [(Date, String)]] {
        let end = Date.current
        return try await history(entityIDs: entityIDs, start: end.addingTimeInterval(-hours * 3600), end: end)
    }

    func history(entityIDs: [String], start: Date, end: Date) async throws -> [String: [(Date, String)]] {
        let f = ISO8601DateFormatter()
        let r = try await connection.command([
            "type": "history/history_during_period",
            "start_time": .string(f.string(from: start)), "end_time": .string(f.string(from: end)),
            "entity_ids": .array(entityIDs.map { .string($0) }),
            "minimal_response": true, "no_attributes": true, "significant_changes_only": false,
        ])
        var out: [String: [(Date, String)]] = [:]
        for (id, arr) in r.object ?? [:] {
            out[id] = (arr.array ?? []).compactMap { p in
                guard let s = p["s"]?.string, let t = p["lu"]?.double ?? p["lc"]?.double else { return nil }
                return (Date(timeIntervalSince1970: t), s)
            }
        }
        return out
    }

    /// One entity's history with attributes (state, attributes) – heavier than `history`, so only for a single entity.
    func historyWithAttributes(entityID: String, start: Date, end: Date) async throws -> [(Date, String, [String: JSON])] {
        let f = ISO8601DateFormatter()
        let r = try await connection.command([
            "type": "history/history_during_period",
            "start_time": .string(f.string(from: start)), "end_time": .string(f.string(from: end)),
            "entity_ids": [.string(entityID)],
            "minimal_response": true, "no_attributes": false, "significant_changes_only": false,
        ])
        return (r[entityID]?.array ?? []).compactMap { p in
            guard let s = p["s"]?.string, let t = p["lu"]?.double ?? p["lc"]?.double else { return nil }
            return (Date(timeIntervalSince1970: t), s, p["a"]?.object ?? [:])
        }
    }

    /// Long-term statistics (`recorder/statistics_during_period`). `period`: 5minute, hour, day, week, month;
    /// `types`: mean, min, max, change, sum, state.
    func statistics(ids: [String], start: Date, end: Date? = nil, period: String, types: [String]) async throws
        -> [String: [StatPoint]] {
        let f = ISO8601DateFormatter()
        var msg: [String: JSON] = [
            "type": "recorder/statistics_during_period",
            "start_time": .string(f.string(from: start)),
            "statistic_ids": .array(ids.map { .string($0) }),
            "period": .string(period), "types": .array(types.map { .string($0) }),
        ]
        if let end { msg["end_time"] = .string(f.string(from: end)) }
        let r = try await connection.command(.object(msg))
        var out: [String: [StatPoint]] = [:]
        for (id, arr) in r.object ?? [:] {
            out[id] = (arr.array ?? []).compactMap(StatPoint.init)
        }
        return out
    }

    /// Logbook entries for one entity, newest first (WS `logbook/get_events`).
    func logbook(entityID: String, hours: Double) async throws -> [LogbookEntry] {
        let end = Date.current, start = end.addingTimeInterval(-hours * 3600)
        let f = ISO8601DateFormatter()
        let r = try await connection.command([
            "type": "logbook/get_events",
            "start_time": .string(f.string(from: start)), "end_time": .string(f.string(from: end)),
            "entity_ids": [.string(entityID)],
        ])
        return (r.array ?? []).compactMap(LogbookEntry.init).sorted { $0.when > $1.when }
    }

    /// Logbook entries of several entities in a window, oldest first (plugins' `useLogbook`).
    func logbook(entityIDs: [String], start: Date, end: Date) async throws -> [LogbookEntry] {
        let f = ISO8601DateFormatter()
        let r = try await connection.command([
            "type": "logbook/get_events",
            "start_time": .string(f.string(from: start)), "end_time": .string(f.string(from: end)),
            "entity_ids": .array(entityIDs.map { .string($0) }),
        ])
        return (r.array ?? []).compactMap(LogbookEntry.init).sorted { $0.when < $1.when }
    }

    /// Display name of a HA user via the `person` that links it (no admin rights needed, unlike `config/auth/list`).
    func personName(userID: String) -> String? {
        entityIDs.lazy.filter { $0.hasPrefix("person.") }
            .map { self.entity($0) }
            .first { $0.attributes["user_id"]?.string == userID }?.name
    }

    /// Fire-and-forget (sliders, music): no spinner, no error snackbar.
    func callService(_ domain: String, _ service: String, entityID: String? = nil, data: [String: JSON] = [:]) {
        Task { await connection.callService(domain, service, entityID: entityID, data: data) }
    }

    /// A user action: `source` shows a spinner once it runs over 300 ms (waiting for a connection included),
    /// a failure becomes a snackbar titled `label`.
    func run(source: String, label: String, _ op: @escaping @MainActor () async throws -> Void) {
        inFlight[source, default: 0] += 1
        Task {
            let timer = Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                if !Task.isCancelled, inFlight[source, default: 0] > 0 { slow.insert(source) }
            }
            do {
                try await op()
            } catch {
                toast = ActionError(title: label, message: error.localizedDescription)
                Telemetry.signal("Action.failed", ["kind": Telemetry.kind(error)])
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            timer.cancel()
            inFlight[source, default: 1] -= 1
            if inFlight[source] == 0 {
                inFlight[source] = nil
                slow.remove(source)
            }
        }
    }

    /// A service call run as a user action (`run`); `source` defaults to the entity, `label` to its name.
    func perform(_ domain: String, _ service: String, entityID: String? = nil, data: [String: JSON] = [:],
                 source: String? = nil, label: String? = nil) {
        let what = "\(domain).\(service)"
        run(source: source ?? entityID ?? what, label: label ?? entityID.map { entity($0).name } ?? what) { [connection] in
            try await connection.performService(domain, service, entityID: entityID, data: data)
        }
    }

    func toggle(_ e: EntityModel, source: String? = nil) {
        let s = EntityService.toggle(domain: e.domain, state: e.state)
        perform(s.domain, s.service, entityID: e.id, source: source)
    }
}
