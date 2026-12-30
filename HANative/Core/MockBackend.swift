#if DEBUG
import Foundation
import Observation
import UIKit

/// Offline stand-in for the HA WebSocket API: the catalog, fixture runs and screenshot tests use it instead of a server.
/// `HAConnection` routes `command` / `subscribe` / `unsubscribe` here when `mock` is set; everything above it
/// (store, cards, screens) runs unchanged. Data is deterministic for a given `Date.current` (pin it with `HA_NOW`).
@Observable
@MainActor
final class MockBackend {
    /// entity_id → compressed state as `subscribe_entities` sends it: {s, a, lc, lu} (lc / lu: epoch seconds).
    private(set) var states: [String: JSON]
    /// url_path → Lovelace config ("lovelace" = the default dashboard).
    var dashboards: [String: JSON]
    var dashboardList: [JSON]
    /// `frontend/get_user_data` sidebar value (panel order / hidden panels).
    var sidebar: JSON?
    /// `config/entity_registry/list_for_display` rows ({ei, dp, …}).
    var registry: [JSON]
    /// Template source (or "entity_id|source" for card templates using `entity`) → rendered result. Unlisted templates get a tiny built-in evaluator, else their raw text.
    var templates: [String: JSON]
    /// Recorded history (fixtures), already shifted to `Date.current`: entity_id → [{s, lu, a?}].
    var history: [String: [JSON]]
    /// `config/area_registry/list` rows ({area_id, name, picture?}).
    var areas: [JSON]
    var floors: [JSON] = []
    /// `config/device_registry/list` rows ({id, name, name_by_user?, manufacturer?, model?, area_id?}).
    var devices: [JSON] = []
    /// To-do lists: entity_id → items ({uid, summary, status, due?}). Unlisted lists get a few generated items.
    var todoItems: [String: [JSON]] = [:]
    /// Service calls received, oldest first.
    private(set) var calls: [String] = []
    /// How `call_service` answers: at once, late, never (timeout) or with a HA error.
    enum ServiceBehavior { case instant, delay(ms: Int), timeout, serverError(String) }
    @ObservationIgnored var serviceBehavior: ServiceBehavior = .instant
    /// Music Assistant's own API (catalog music screens); nil → MA isn't reachable, the app falls back to HA services.
    @ObservationIgnored var musicAssistant: MusicAssistantMock?
    /// Cameras whose live stream "plays" (one fixed frame); others show only their still.
    @ObservationIgnored var liveCameras: Set<String> = []

    /// A signed plugin registry directory (`fixtures/plugins/registry/<scenario>`) served instead of the network.
    @ObservationIgnored var pluginRegistry: URL?
    /// Plugins a fixture run installs from `pluginRegistry` before showing its dashboards (`["all"]`: every one).
    @ObservationIgnored var pluginsPreinstall: [String]?
    /// The fake `homatic_hello` integration: waves so far.
    private(set) var helloCount = 0
    /// The fake Scheduler integration (scheduler-component v3), as its `scheduler` command returns it. Set it with
    /// `loadSchedules`, which also adds the schedules' switches.
    private(set) var schedules: [JSON] = []

    @ObservationIgnored private var entityHandlers: [Int: (JSON) -> Void] = [:]
    @ObservationIgnored private var eventHandlers: [Int: (type: String, handler: (JSON) -> Void)] = [:]
    @ObservationIgnored private var templateSubs: [Int: (template: String, entity: String?, handler: (JSON) -> Void)] = [:]
    @ObservationIgnored private var nextID = 1
    /// `mobile_app/push_notification_channel` subscriptions (kiosk mode).
    @ObservationIgnored private var pushChannels: [Int: (JSON) -> Void] = [:]
    /// The next n channel subscriptions fail, like HA's socket right after a restart, before `mobile_app` is loaded.
    @ObservationIgnored var rejectPushChannels = 0
    /// How they fail: HA still starting, or `.unauthorized` (a registration of another HA user).
    @ObservationIgnored var pushChannelRejection: HAError = .server("Unknown command.")
    /// `confirm_id`s the app confirmed (`mobile_app/push_notification_confirm`).
    private(set) var pushConfirmations: [String] = []
    @ObservationIgnored private var lastBrightness: [String: JSON] = [:]

    init(states: [String: JSON] = [:], dashboards: [String: JSON] = [:], dashboardList: [JSON]? = nil,
         sidebar: JSON? = nil, registry: [JSON] = [], templates: [String: JSON] = [:], history: [String: [JSON]] = [:],
         areas: [JSON] = []) {
        self.states = Self.normalize(states)
        self.dashboards = dashboards
        self.dashboardList = dashboardList ?? dashboards.keys.sorted().filter { $0 != "lovelace" }.map {
            ["url_path": .string($0), "title": .string(Format.humanize($0)), "mode": "storage", "show_in_sidebar": true]
        }
        self.sidebar = sidebar
        self.registry = registry
        self.templates = templates
        self.history = history
        self.areas = areas
    }

    /// Missing lc / lu → an hour ago, so "last changed" texts are stable.
    private static func normalize(_ states: [String: JSON]) -> [String: JSON] {
        let hourAgo = JSON.number((Date.current.timeIntervalSince1970 - 3600).rounded())
        return states.mapValues { s in
            var o = s.object ?? [:]
            if o["s"] == nil { o["s"] = "unknown" }
            if o["a"] == nil { o["a"] = [:] }
            if o["lc"] == nil { o["lc"] = hourAgo }
            if o["lu"] == nil { o["lu"] = o["lc"] }
            return .object(o)
        }
    }

    // MARK: - Fixtures

    /// Real-data snapshots (`scripts/fixture.mjs`) live next to the project, not in the bundle: they hold home state
    /// and must never ship. Read straight from the source tree – works in the simulator and in Xcode previews.
    /// On a phone the source tree isn't there: fixtures copied into the app's Documents/fixtures
    /// (`xcrun devicectl device copy to --domain-type appDataContainer …`) are used instead.
    nonisolated static var fixturesDirectory: URL {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures")
        if FileManager.default.fileExists(atPath: source.path) { return source }
        return URL.documentsDirectory.appendingPathComponent("fixtures")
    }

    static func fixtureNames() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: fixturesDirectory.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    static func loadFixture(_ name: String) throws -> JSON {
        try JSON.from(data: Data(contentsOf: fixturesDirectory.appendingPathComponent("\(name).json")))
    }

    /// Timestamps move by (now − captured_at), so the snapshot looks as fresh as when it was taken.
    convenience init(fixture: JSON) {
        // A fixture on its own clock (plugin gallery: the stories' `now`) pins it, like HA_NOW.
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let now = fixture["now"]?.string.flatMap({ iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }) { Date.pinnedNow = now }
        let shift = Date.current.timeIntervalSince1970 - (fixture["captured_at"]?.double ?? Date.current.timeIntervalSince1970)
        func moved(_ j: JSON?) -> JSON? { j?.double.map { .number(($0 + shift).rounded()) } }
        var states: [String: JSON] = [:]
        for (id, s) in fixture["states"]?.object ?? [:] {
            var o = s.object ?? [:]
            o["lc"] = moved(o["lc"]); o["lu"] = moved(o["lu"])
            // Server-relative pictures (camera proxy, person photos) can't load offline.
            if var a = o["a"]?.object, a["entity_picture"]?.string?.hasPrefix("/") == true {
                a["entity_picture"] = .string(Self.placeholderImage)
                o["a"] = .object(a)
            }
            states[id] = .object(o)
        }
        var history: [String: [JSON]] = [:]
        for (id, pts) in fixture["history"]?.object ?? [:] {
            history[id] = (pts.array ?? []).map { p in
                var o = p.object ?? [:]
                o["lu"] = moved(o["lu"])
                return .object(o)
            }
        }
        self.init(states: states, dashboards: fixture["dashboards"]?.object ?? [:],
                  dashboardList: fixture["dashboard_list"]?.array, sidebar: fixture["sidebar"],
                  registry: fixture["registry"]?.array ?? [], templates: fixture["templates"]?.object ?? [:],
                  history: history, areas: fixture["areas"]?.array ?? [])
        floors = fixture["floors"]?.array ?? []
        // Plugin gallery (homatic-plugins registry/app-gallery.mjs): a registry next to the fixture, preinstalled.
        if let dir = fixture["plugin_registry"]?.string { pluginRegistry = Self.fixturesDirectory.appendingPathComponent(dir) }
        pluginsPreinstall = fixture["plugins_preinstall"]?.string.map { [$0] } ?? fixture["plugins_preinstall"]?.array?.compactMap(\.string)
    }

    /// A gradient picture written once to tmp – stands in for camera stills and entity pictures.
    /// Offline stand-in for a server picture: a floor plan for plan-like paths, a landscape for other `/local` images,
    /// else the gradient.
    static func placeholder(for path: String) -> String {
        let p = path.lowercased()
        if ["alaprajz", "floor", "plan"].contains(where: p.contains) { return floorPlanImage }
        if p.hasPrefix("/local/") || p.hasPrefix("/media/") { return landscapeImage }
        return placeholderImage
    }

    private static func renderOnce(_ name: String, _ size: CGSize, _ draw: (CGContext, CGSize) -> Void) -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: url.path) {
            let img = UIGraphicsImageRenderer(size: size).image { draw($0.cgContext, size) }
            try? img.pngData()?.write(to: url)
        }
        return url.absoluteString
    }

    /// A simple flat: living room, kitchen, bedroom, bathroom, hall – walls, doors and room names.
    static let floorPlanImage: String = renderOnce("mock-floorplan-v1.png", CGSize(width: 800, height: 450)) { ctx, size in
        UIColor(red: 0.93, green: 0.92, blue: 0.89, alpha: 1).setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
        let rooms: [(String, CGRect, UIColor)] = [
            ("Nappali", CGRect(x: 30, y: 30, width: 380, height: 250), UIColor(red: 0.98, green: 0.95, blue: 0.86, alpha: 1)),
            ("Konyha", CGRect(x: 410, y: 30, width: 200, height: 170), UIColor(red: 0.90, green: 0.95, blue: 0.90, alpha: 1)),
            ("Fürdő", CGRect(x: 610, y: 30, width: 160, height: 170), UIColor(red: 0.88, green: 0.93, blue: 0.98, alpha: 1)),
            ("Előszoba", CGRect(x: 30, y: 280, width: 380, height: 140), UIColor(red: 0.95, green: 0.93, blue: 0.90, alpha: 1)),
            ("Hálószoba", CGRect(x: 410, y: 200, width: 360, height: 220), UIColor(red: 0.95, green: 0.90, blue: 0.95, alpha: 1)),
        ]
        for (name, r, color) in rooms {
            color.setFill(); ctx.fill(r)
            let label = NSAttributedString(string: name, attributes: [.font: UIFont.systemFont(ofSize: 20, weight: .semibold),
                                                                       .foregroundColor: UIColor(white: 0.45, alpha: 1)])
            label.draw(at: CGPoint(x: r.minX + 14, y: r.maxY - 34))
        }
        UIColor(white: 0.25, alpha: 1).setStroke()
        ctx.setLineWidth(8)
        ctx.stroke(CGRect(x: 30, y: 30, width: 740, height: 390))
        ctx.setLineWidth(5)
        for (name, r, _) in rooms where name != "Nappali" { ctx.stroke(r) }
        // Doors: gaps in the walls.
        UIColor(red: 0.93, green: 0.92, blue: 0.89, alpha: 1).setStroke()
        ctx.setLineWidth(7)
        for (a, b) in [((150, 280), (210, 280)), ((410, 90), (410, 140)), ((520, 200), (580, 200)), ((410, 300), (410, 350)), ((60, 420), (130, 420))] {
            ctx.move(to: CGPoint(x: a.0, y: a.1)); ctx.addLine(to: CGPoint(x: b.0, y: b.1)); ctx.strokePath()
        }
    }

    /// Sky, sun, two hills – reads as "a photo" without being one.
    static let landscapeImage: String = renderOnce("mock-landscape-v1.png", CGSize(width: 800, height: 450)) { ctx, size in
        let sky = CGGradient(colorsSpace: nil, colors: [UIColor(red: 0.42, green: 0.65, blue: 0.95, alpha: 1).cgColor,
                                                       UIColor(red: 0.85, green: 0.92, blue: 1, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        UIColor(red: 1, green: 0.85, blue: 0.35, alpha: 1).setFill()
        ctx.fillEllipse(in: CGRect(x: 580, y: 60, width: 110, height: 110))
        for (color, top, phase) in [(UIColor(red: 0.45, green: 0.70, blue: 0.40, alpha: 1), 260.0, 0.0),
                                    (UIColor(red: 0.30, green: 0.55, blue: 0.30, alpha: 1), 320.0, 2.0)] {
            color.setFill()
            ctx.move(to: CGPoint(x: 0, y: size.height))
            for x in stride(from: 0.0, through: Double(size.width), by: 10) {
                ctx.addLine(to: CGPoint(x: x, y: top + 35 * sin(x / 140 + phase)))
            }
            ctx.addLine(to: CGPoint(x: size.width, y: size.height))
            ctx.fillPath()
        }
    }

    static let placeholderImage: String = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mock-picture.png")
        if !FileManager.default.fileExists(atPath: url.path) {
            let size = CGSize(width: 640, height: 360)
            let img = UIGraphicsImageRenderer(size: size).image { ctx in
                let colors = [UIColor(red: 0.20, green: 0.32, blue: 0.55, alpha: 1).cgColor,
                              UIColor(red: 0.55, green: 0.40, blue: 0.75, alpha: 1).cgColor]
                let g = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1])!
                ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
                UIColor(white: 1, alpha: 0.25).setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 250, y: 110, width: 140, height: 140))
            }
            try? img.pngData()?.write(to: url)
        }
        return url.absoluteString
    }()

    /// The frame a live camera streams: a night scene with a "LIVE" tag, unlike its still.
    func liveCameraFrame(_ entityID: String) -> UIImage? {
        guard liveCameras.contains(entityID) else { return nil }
        return Self.liveFrame
    }

    private static let liveFrame = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 360)).image { ctx in
        let colors = [UIColor(red: 0.05, green: 0.08, blue: 0.16, alpha: 1).cgColor,
                      UIColor(red: 0.16, green: 0.22, blue: 0.30, alpha: 1).cgColor]
        let g = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1])!
        ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: 360), options: [])
        UIColor(red: 0.95, green: 0.85, blue: 0.45, alpha: 0.9).setFill()
        ctx.cgContext.fill(CGRect(x: 280, y: 150, width: 80, height: 110))  // a lit door
        UIColor.systemRed.setFill()
        ctx.cgContext.fillEllipse(in: CGRect(x: 24, y: 24, width: 16, height: 16))
        NSAttributedString(string: "LIVE", attributes: [.font: UIFont.systemFont(ofSize: 20, weight: .bold),
                                                         .foregroundColor: UIColor.white]).draw(at: CGPoint(x: 48, y: 19))
    }

    static func jsonString(_ j: JSON) -> JSON {
        .string((try? j.data()).flatMap { String(data: $0, encoding: .utf8) } ?? "null")
    }

    // MARK: - API surface used by HAConnection

    func command(_ msg: JSON) async throws -> JSON {
        switch msg["type"]?.string ?? "" {
        case "lovelace/config":
            let key = msg["url_path"]?.string ?? "lovelace"
            guard let c = dashboards[key] else { throw HAError.configNotFound }
            return c
        case "lovelace/dashboards/list": return .array(dashboardList)
        case "frontend/get_user_data": return ["value": sidebar ?? .null]
        case "config/entity_registry/list_for_display": return ["entities": .array(registry)]
        case "config_entries/get":
            // A loaded MA entry when the MA mock is on (the Music screen / onboarding step need it).
            return musicAssistant == nil ? [] : [["entry_id": "mock_music_assistant", "domain": "music_assistant", "state": "loaded"]]
        case "history/history_during_period": return historyResponse(msg)
        case "recorder/statistics_during_period": return statisticsResponse(msg)
        case "logbook/get_events": return logbookResponse(msg)
        case "energy/get_prefs":
            return ["energy_sources": [["type": "grid", "stat_energy_from": .string(Self.gridImport),
                                        "stat_energy_to": .string(Self.gridExport), "stat_rate": .string(Self.gridPower)],
                                       ["type": "solar", "stat_energy_from": .string(Self.solar), "stat_rate": .string(Self.solarPower)],
                                       ["type": "gas", "stat_energy_from": .string(Self.gas)],
                                       ["type": "water", "stat_energy_from": .string(Self.water)]],
                    "device_consumption": .array(Self.devices.map {
                        ["stat_consumption": .string($0.0), "name": .string($0.1), "stat_rate": .string($0.0 + "_power")]
                    })]
        case "frontend/get_translations":
            // Integration titles (`category: title`) of the common domains, English like a fresh server.
            let titles = ["light": "Light", "switch": "Switch", "sensor": "Sensor", "binary_sensor": "Binary sensor",
                          "cover": "Cover", "fan": "Fan", "lock": "Lock", "scene": "Scene", "person": "Person",
                          "climate": "Climate", "media_player": "Media player", "weather": "Weather", "camera": "Camera"]
            return ["resources": .object(Dictionary(uniqueKeysWithValues: titles.map { ("component.\($0).title", JSON.string($1)) }))]
        case "todo/item/list":
            return ["items": .array(todoList(msg["entity_id"]?.string ?? ""))]
        case "config/area_registry/list": return .array(areas)
        case "auth/current_user":
            // The user behind the first person with a picture (Profile avatar), else a bare "mock".
            let me = states.keys.sorted().filter { $0.hasPrefix("person.") }.compactMap { states[$0]?["a"] }
                .first { $0["entity_picture"] != nil }?["user_id"]?.string ?? "mock"
            return ["id": .string(me), "name": "Demo", "is_admin": true, "is_owner": true]
        case "config/device_registry/list": return .array(devices)
        case "config/floor_registry/list": return .array(floors)
        case "mobile_app/push_notification_confirm":
            if let id = msg["confirm_id"]?.string { pushConfirmations.append(id) }
            return .null
        case "homatic_hello/greeting":
            calls.append("homatic_hello/greeting")
            return ["text": "Hello from Homatic", "count": .number(Double(helloCount))]
        case "frigate/events/get":
            // Two events per Frigate camera named in the request (the profile already checked the cameras).
            calls.append("frigate/events/get")
            // Like the integration: Frigate's JSON as a string (decode_json=False).
            let cams = (msg["cameras"]?.array ?? []).compactMap(\.string)
            return Self.jsonString(.array(cams.flatMap { c in [
                ["id": .string("1766400000.1-\(c)a"), "camera": .string(c), "label": "person", "start_time": 1_766_400_000, "end_time": 1_766_400_030,
                 "has_clip": true, "has_snapshot": true, "retain_indefinitely": false, "thumbnail": "AAAA", "data": ["top_score": 0.91]],
                ["id": .string("1766396400.2-\(c)b"), "camera": .string(c), "label": "car", "start_time": 1_766_396_400, "end_time": .null,
                 "has_clip": false, "has_snapshot": true, "retain_indefinitely": true],
                ["id": "1766390000.3-other", "camera": "someone_elses", "label": "person", "start_time": 1_766_390_000],
            ] as [JSON] }))
        case "frigate/event/retain":
            calls.append("frigate/event/retain \(msg["event_id"]?.string ?? "") \(msg["retain"]?.bool ?? false)")
            return Self.jsonString(["success": true])
        case "frigate/ptz/info":
            return Self.jsonString(["name": msg["camera"] ?? .null, "features": ["pt", "zoom"], "presets": ["gate", "porch"]])
        case "scheduler":
            calls.append("scheduler")
            return .array(schedules)
        case "scheduler/item":
            return schedules.first { $0["schedule_id"] == msg["schedule_id"] } ?? .null
        case "call_service":
            switch serviceBehavior {
            case .instant: return callService(msg)
            case .delay(let ms):
                try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                return callService(msg)
            case .timeout:
                // Logged but never applied: like a request that went out and got no answer.
                calls.append(Self.callLine(msg) + " (timeout)")
                try await Task.sleep(nanoseconds: 6_000_000_000)
                throw HAError.timeout
            case .serverError(let m):
                calls.append(Self.callLine(msg) + " (error)")
                throw HAError.server(m)
            }
        case "supervisor/api", "supervisor/ingress/info", "supervisor/ingress/session": throw HAError.server("Nincs supervisor (mock)")
        case "config/entity_registry/get_entries":
            return .object((musicAssistant?.entityPlayerIDs ?? [:]).mapValues { ["unique_id": .string($0)] })
        default: return .null
        }
    }

    func subscribe(_ msg: JSON, handler: @escaping (JSON) -> Void) throws -> Int {
        let id = nextID; nextID += 1
        switch msg["type"]?.string {
        case "subscribe_entities":
            entityHandlers[id] = handler
            handler(["a": .object(states)])
        case "render_template":
            let t = msg["template"]?.string ?? ""
            let entity = msg["variables"]?["entity"]?.string
            templateSubs[id] = (t, entity, handler)
            handler(["result": render(t, entity: entity)])
        case "subscribe_events":
            eventHandlers[id] = (msg["event_type"]?.string ?? "*", handler)
        case "mobile_app/push_notification_channel":
            if rejectPushChannels > 0 { rejectPushChannels -= 1; throw pushChannelRejection }
            pushChannels[id] = handler
        case "weather/subscribe_forecast":
            // Like HA: the current forecast right after subscribing.
            let type = msg["forecast_type"]?.string ?? "daily"
            handler(["type": .string(type), "forecast": .array(Self.forecast(msg["entity_id"]?.string ?? "", type: type))])
        default: break
        }
        return id
    }

    func unsubscribe(_ id: Int) {
        pushChannels[id] = nil
        entityHandlers[id] = nil
        templateSubs[id] = nil
        eventHandlers[id] = nil
    }

    /// A reconnect: the server forgets every subscription of the old socket.
    func dropSubscriptions() {
        pushChannels = [:]
        entityHandlers = [:]
        eventHandlers = [:]
        templateSubs = [:]
    }

    /// `notify.mobile_app_…` as HA sends it down an open local push channel: the message with a confirm id.
    /// false: no channel is subscribed (HA would fall back to the push relay).
    @discardableResult
    func sendPushNotification(_ message: String, data: JSON? = nil, confirmID: String = UUID().uuidString) -> Bool {
        guard !pushChannels.isEmpty else { return false }
        var ev: [String: JSON] = ["message": .string(message), "hass_confirm_id": .string(confirmID)]
        if let data { ev["data"] = data }
        pushChannels.values.forEach { $0(.object(ev)) }
        return true
    }

    var pushChannelCount: Int { pushChannels.count }

    /// Live `subscribe_events` subscriptions for `type` (tests: released on unmount, re-made after a reconnect).
    func eventSubscriptionCount(_ type: String) -> Int { eventHandlers.values.filter { $0.type == type }.count }

    /// Sends an HA event to its subscribers, shaped like the real one.
    func fire(event type: String, data: JSON) {
        let ev: JSON = ["event_type": .string(type), "data": data, "origin": "LOCAL",
                        "time_fired": .string(ISO8601DateFormatter().string(from: Date.current))]
        for (_, h) in eventHandlers where h.type == type || h.type == "*" { h.handler(ev) }
    }

    /// `HARest` in mock mode: `POST /api/<path>`.
    func rest(method: String, path: String, body: JSON) throws -> JSON {
        calls.append("\(method) \(path) \(body["entity_id"]?.string ?? "")")
        switch (method, path) {
        case ("POST", "homatic_hello/wave"):
            helloCount += 1
            fire(event: "homatic_hello_updated", data: ["count": .number(Double(helloCount))])
            return ["count": .number(Double(helloCount))]
        case ("POST", "scheduler/edit"):
            guard let i = schedules.firstIndex(where: { $0["schedule_id"] == body["schedule_id"] }) else { throw HAError.server("400: Bad Request") }
            var o = schedules[i].object ?? [:]
            for (k, v) in body.object ?? [:] where k != "schedule_id" { o[k] = v }
            // like the real schema: dates left out are cleared
            for k in ["start_date", "end_date"] where body[k] == nil { o[k] = .null }
            schedules[i] = .object(o)
            calls.append("scheduler/edit \(body["schedule_id"]?.string ?? "") \(Self.slotSummary(o["timeslots"]))")
            fire(event: "scheduler_updated", data: [:])
            return ["success": true]
        default:
            throw HAError.server("404: Not Found")
        }
    }

    /// Replaces the fake schedules (`fixtures/scheduler/schedules.json` by default) and adds or updates their switches.
    func loadSchedules(_ list: [JSON]? = nil) {
        schedules = list ?? ((try? Self.loadFixture("scheduler/schedules"))?.array ?? [])
        var add: [String: JSON] = [:]
        for sch in schedules {
            guard let id = sch["entity_id"]?.string else { continue }
            var cur = states[id]?.object ?? ["a": ["icon": "mdi:calendar-clock",
                                                    "friendly_name": .string("Scheduler \(sch["name"]?.string ?? id)")]]
            cur["s"] = .string(sch["enabled"]?.bool == false ? "off" : "on")
            add[id] = .object(cur)
        }
        var all = states
        for (k, v) in add { all[k] = v }
        replaceStates(all)
    }

    /// "00:00-06:00 21.5, …" (test log of an edit).
    private static func slotSummary(_ slots: JSON?) -> String {
        (slots?.array ?? []).map { t in
            let v = t["actions"]?[0]?["service_data"]?.object?.values.first?.string ?? "-"
            return "\(t["start"]?.string?.prefix(5) ?? "")-\(t["stop"]?.string?.prefix(5) ?? "") \(v)"
        }.joined(separator: ", ")
    }

    /// The scheduler's switches: turning one on/off flips its schedule's `enabled`, like the integration does.
    private func syncSchedules(domain: String, service: String, ids: [String]) {
        guard domain == "switch" || domain == "homeassistant", ["turn_on", "turn_off", "toggle"].contains(service) else { return }
        var changed = false
        for (i, sch) in schedules.enumerated() {
            guard let e = sch["entity_id"]?.string, ids.contains(e), var o = sch.object else { continue }
            let on = service == "toggle" ? !(o["enabled"]?.bool ?? true) : service == "turn_on"
            o["enabled"] = .bool(on)
            schedules[i] = .object(o)
            changed = true
        }
        if changed { fire(event: "scheduler_updated", data: [:]) }
    }

    /// `fixtures/plugins/registry/<scenario>` (the signed test vectors from homatic-plugins).
    nonisolated static func pluginRegistry(_ scenario: String) -> URL {
        fixturesDirectory.appendingPathComponent("plugins/registry").appendingPathComponent(scenario)
    }

    /// Swaps the whole state set (catalog variant picker): full adds for the new ones, removals for the rest.
    func replaceStates(_ new: [String: JSON]) {
        let n = Self.normalize(new)
        let removed = Set(states.keys).subtracting(n.keys)
        states = n
        var ev: [String: JSON] = ["a": .object(n)]
        if !removed.isEmpty { ev["r"] = .array(removed.sorted().map { .string($0) }) }
        entityHandlers.values.forEach { $0(.object(ev)) }
        rerenderTemplates()
    }

    // MARK: - Services

    private func callService(_ msg: JSON) -> JSON {
        var (domain, service, ids, data) = Self.parseCall(msg)
        calls.append(Self.callLine(msg))
        defer { syncSchedules(domain: domain, service: service, ids: ids) }
        if domain == "calendar", service == "get_events" {
            return ["context": ["id": "mock"], "response": .object(Dictionary(uniqueKeysWithValues: ids.map { ($0, ["events": .array(Self.events($0))]) }))]
        }
        if domain == "music_assistant", service == "get_queue", let queue = musicAssistant?.queue, !queue.isEmpty {
            let offset = data["offset"]?.int ?? 0, limit = data["limit"]?.int ?? 50
            let q: JSON = ["current_index": 0, "items": .number(Double(queue.count)),
                           "queue_items": .array(Array(queue.dropFirst(offset).prefix(limit)))]
            return ["context": ["id": "mock"], "response": .object(Dictionary(uniqueKeysWithValues: ids.map { ($0, q) }))]
        }
        if domain == "todo", service == "get_items", msg["return_response"]?.bool == true {
            return ["context": ["id": "mock"], "response": .object(Dictionary(uniqueKeysWithValues: ids.map { ($0, ["items": .array(todoList($0))]) }))]
        }
        if domain == "todo", let id = ids.first {
            var list = todoList(id)
            if service == "add_item", let text = data["item"]?.string {
                list.append(["uid": .string("mock-\(list.count + 1)"), "summary": .string(text), "status": "needs_action"])
            } else if service == "update_item", let uid = data["item"]?.string, let i = list.firstIndex(where: { $0["uid"]?.string == uid }) {
                var o = list[i].object ?? [:]
                if let st = data["status"] { o["status"] = st }
                list[i] = .object(o)
            }
            todoItems[id] = list
            data = ["open": .number(Double(list.filter { $0["status"]?.string != "completed" }.count))]
        }
        // Grouping touches every member, not just the target.
        var groups: [String: JSON] = [:]
        if domain == "media_player", service == "join" || service == "unjoin" {
            groups = groupChange(service, ids, data)
            ids = groups.keys.sorted()
        }

        var diffs: [String: JSON] = [:]
        for id in ids {
            guard let cur = states[id] else { continue }
            let oldState = cur["s"]?.string ?? "unknown"
            let oldAttrs = cur["a"]?.object ?? [:]
            var (s, a) = Self.apply(service: service, domain: domain, id: id, state: oldState, attrs: oldAttrs, data: data)
            // Like HA: a light turned back on without a brightness comes back at its last one, not full.
            if id.hasPrefix("light.") {
                if let b = oldAttrs["brightness"], !b.isNull { lastBrightness[id] = b }
                if oldState != "on", s == "on", data["brightness"] == nil, data["brightness_pct"] == nil, let b = lastBrightness[id] {
                    a["brightness"] = b
                }
            }
            if let g = groups[id] { s = oldState; a = oldAttrs; a["group_members"] = g }
            guard s != oldState || a != oldAttrs else { continue }
            let now = JSON.number(Date.current.timeIntervalSince1970.rounded())
            var plus: [String: JSON] = ["lu": now]
            if s != oldState { plus["s"] = .string(s); plus["lc"] = now }
            let changed = a.filter { oldAttrs[$0.key] != $0.value }
            if !changed.isEmpty { plus["a"] = .object(changed) }
            var diff: [String: JSON] = ["+": .object(plus)]
            let gone = oldAttrs.keys.filter { a[$0] == nil }.sorted()
            if !gone.isEmpty { diff["-"] = ["a": .array(gone.map { .string($0) })] }
            diffs[id] = .object(diff)
            var o = cur.object ?? [:]
            o["s"] = .string(s); o["a"] = .object(a); o["lu"] = now
            if s != oldState { o["lc"] = now }
            states[id] = .object(o)
        }
        if !diffs.isEmpty {
            entityHandlers.values.forEach { $0(["c": .object(diffs)]) }
            rerenderTemplates()
        }
        return ["context": ["id": "mock"], "response": .null]
    }

    /// `media_player.join` / `unjoin` → the new `group_members` (leader first) of every player involved.
    private func groupChange(_ service: String, _ ids: [String], _ data: [String: JSON]) -> [String: JSON] {
        func members(_ id: String) -> [String] { states[id]?["a"]?["group_members"]?.array?.compactMap(\.string) ?? [] }
        var out: [String: [String]] = [:]
        func leave(_ x: String) {
            let g = out[x] ?? members(x)
            guard g.count > 1, g.contains(x) else { return }
            let rest = g.filter { $0 != x }
            for m in rest { out[m] = rest.count > 1 ? rest : [] }
            out[x] = []
        }
        if service == "unjoin" {
            ids.forEach(leave)
        } else if let leader = ids.first {
            let add = (data["group_members"]?.array ?? []).compactMap(\.string).filter { $0 != leader }
            add.forEach(leave)
            var g = out[leader] ?? members(leader)
            if g.count < 2 { g = [leader] }
            g += add.filter { !g.contains($0) }
            for m in g { out[m] = g }
        }
        return out.mapValues { .array($0.map { .string($0) }) }
    }

    // MARK: - Music Assistant API

    /// What `MAClient` answers with in the catalog instead of the ingress socket.
    struct MusicAssistantMock {
        var providers: [JSON] = []
        var players: [JSON] = []
        /// HA entity → MA player id (registry `unique_id`).
        var entityPlayerIDs: [String: String] = [:]
        /// `music/<plural>/library_items` by plural ("albums").
        var library: [String: [JSON]] = [:]
        var recommendations: [JSON] = []
        /// Album / playlist tracks by item id.
        var tracks: [String: [JSON]] = [:]
        /// `providers/icon` data URIs by provider domain.
        var icons: [String: String] = [:]
        /// `music/browse` by path.
        var browse: [String: [JSON]] = [:]
        var search: JSON = [:]
        /// `music_assistant.get_queue` items (current first); empty: no queue answer, like a player without one.
        var queue: [JSON] = []
    }

    func maCommand(_ command: String, _ args: [String: JSON]) throws -> JSON {
        guard let ma = musicAssistant else { throw HAError.server("Nincs Music Assistant (mock)") }
        switch command {
        case "providers": return .array(ma.providers)
        case "players/all": return .array(ma.players)
        case "music/recommendations": return .array(ma.recommendations)
        case "music/browse": return .array(ma.browse[args["path"]?.string ?? ""] ?? [])
        case "music/recommendations/items":
            let list = ma.browse["recommendations://\(args["item_id"]?.string ?? "")"] ?? []
            return .array(Self.inProviders(list, args["providers"]))
        case "music/search": return ma.search
        case "providers/icon": return ma.icons[args["provider"]?.string ?? ""].map { .string($0) } ?? .null
        case "music/albums/album_tracks", "music/playlists/playlist_tracks": return .array(ma.tracks[args["item_id"]?.string ?? ""] ?? [])
        default:
            guard command.hasPrefix("music/"), command.hasSuffix("/library_items") else { return .array([]) }
            var list = ma.library[String(command.split(separator: "/")[1])] ?? []
            if args["favorite"]?.bool == true { list = list.filter { $0["favorite"]?.bool == true } }
            list = Self.inProviders(list, args["provider"])
            let limit = args["limit"]?.int ?? 50, offset = args["offset"]?.int ?? 0
            return .array(Array(list.dropFirst(offset).prefix(limit)))
        }
    }

    /// MA's source filter: a provider instance id or a list of them; nil keeps everything.
    private static func inProviders(_ list: [JSON], _ filter: JSON?) -> [JSON] {
        guard let filter else { return list }
        let ids = Set(filter.array?.compactMap(\.string) ?? filter.string.map { [$0] } ?? [])
        return list.filter { ($0["provider_mappings"]?.array ?? []).contains { ids.contains($0["provider_instance"]?.string ?? "") } }
    }

    private static func parseCall(_ msg: JSON) -> (domain: String, service: String, ids: [String], data: [String: JSON]) {
        var data = msg["service_data"]?.object ?? [:]
        let target = msg["target"]?["entity_id"] ?? data.removeValue(forKey: "entity_id")
        let ids = target?.array?.compactMap(\.string) ?? target?.string.map { [$0] } ?? []
        return (msg["domain"]?.string ?? "", msg["service"]?.string ?? "", ids, data)
    }

    /// "light.toggle light.nappali brightness=80" – one row of the catalog's call log.
    private static func callLine(_ msg: JSON) -> String {
        let (domain, service, ids, data) = parseCall(msg)
        let args = data.isEmpty ? "" : " " + data.keys.sorted().map { "\($0)=\(data[$0]!.displayString)" }.joined(separator: " ")
        return "\(domain).\(service) \(ids.joined(separator: ","))\(args)"
    }

        private static let onStates: Set<String> = ["on", "open", "opening", "unlocked", "playing", "home", "heat", "cool", "auto"]

    /// Roughly what HA would do to the state – enough for controls to visibly react.
    static func apply(service: String, domain: String, id: String, state: String, attrs: [String: JSON],
                      data: [String: JSON]) -> (String, [String: JSON]) {
        let dom = String(id.split(separator: ".").first ?? "")
        var s = state, a = attrs
        func turnOn() {
            switch dom {
            case "cover": s = "open"; a["current_position"] = 100
            case "lock": s = "unlocked"
            case "media_player": s = "playing"
            case "climate": s = "heat"
            default: s = "on"
            }
            if dom == "light" {
                if let p = data["brightness_pct"]?.double { a["brightness"] = .number((p * 2.55).rounded()) }
                else if let b = data["brightness"] { a["brightness"] = b }
                else if a["brightness"] == nil || a["brightness"]?.isNull == true { a["brightness"] = 255 }
                if let k = data["color_temp_kelvin"] {
                    let (r, g, b) = LightColorControls.kelvinRGB(k.double ?? 4000)
                    a["color_mode"] = "color_temp"; a["color_temp_kelvin"] = k; a["rgb_color"] = [.number(r), .number(g), .number(b)]
                }
                if let hs = data["hs_color"], let v = hs.array?.compactMap(\.double), v.count == 2 {
                    let rgb = UIColor(hue: v[0] / 360, saturation: v[1] / 100, brightness: 1, alpha: 1).cgColor.components ?? [1, 1, 1]
                    a["color_mode"] = "hs"; a["hs_color"] = hs; a["color_temp_kelvin"] = nil
                    a["rgb_color"] = .array(rgb.prefix(3).map { .number((Double($0) * 255).rounded()) })
                }
            }
        }
        func turnOff() {
            switch dom {
            case "cover": s = "closed"; a["current_position"] = 0
            case "lock": s = "locked"
            case "media_player": s = "paused"
            default: s = "off"
            }
            if dom == "light" { a["brightness"] = nil }
        }
        switch service {
        case "turn_on", "open_cover", "unlock", "open", "media_play": turnOn()
        case "turn_off", "close_cover", "lock", "media_pause": turnOff()
        case "toggle", "media_play_pause": onStates.contains(state) ? turnOff() : turnOn()
        case "set_cover_position":
            let p = data["position"]?.double ?? 0
            a["current_position"] = .number(p); s = p > 0 ? "open" : "closed"
        case "volume_set": a["volume_level"] = data["volume_level"] ?? 0
        case "volume_mute": a["is_volume_muted"] = data["is_volume_muted"] ?? false
        case "set_temperature": if let t = data["temperature"] { a["temperature"] = t }
        case "set_hvac_mode": if let m = data["hvac_mode"]?.string { s = m }
        case "set_preset_mode": if let m = data["preset_mode"] { a["preset_mode"] = m }
        case "select_option": if let o = data["option"]?.string { s = o }
        case "set_value": if let v = data["value"]?.string { s = v }
        case "press": s = ISO8601DateFormatter().string(from: Date.current)
        case "alarm_arm_home", "alarm_arm_away", "alarm_arm_night", "alarm_arm_vacation", "alarm_arm_custom_bypass":
            s = "armed_" + service.dropFirst("alarm_arm_".count)
        case "alarm_disarm": s = "disarmed"
        case "set_humidity": if let h = data["humidity"] { a["humidity"] = h }
        case "add_item", "update_item": if let n = data["open"]?.double { s = String(Int(n)) }
        default: break
        }
        return (s, a)
    }

    // MARK: - Templates

    private func rerenderTemplates() {
        for (t, e, h) in templateSubs.values { h(["result": render(t, entity: e)]) }
    }

    /// Listed result, else `{{ states('x') }}` / `{{ state_attr('x', 'a') }}` / `{{ is_state('x', 'v') }}` substituted,
    /// else the raw template text (visibly "not rendered", never blank).
    func render(_ template: String, entity: String? = nil) -> JSON {
        if let entity, let r = templates["\(entity)|\(template)"] { return r }
        if let r = templates[template] { return r }
        guard !template.contains("{%") else { return .string(template) }
        let expr = try! Regex<(Substring, Substring)>(#"\{\{\s*(.*?)\s*\}\}"#)
        var out = template, failed = false
        for m in template.matches(of: expr).reversed() {
            guard let v = evaluate(String(m.output.1)) else { failed = true; break }
            out.replaceSubrange(m.range, with: v)
        }
        return .string(failed ? template : out)
    }

    private func evaluate(_ e: String) -> String? {
        let call = try! Regex<(Substring, Substring, Substring)>(#"^(states|state_attr|is_state)\((.*)\)$"#)
        guard let m = e.wholeMatch(of: call) else { return nil }
        let args = m.output.2.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
        guard let id = args.first else { return nil }
        let st = states[id]
        switch m.output.1 {
        case "states": return st?["s"]?.string ?? "unknown"
        case "state_attr": return args.count > 1 ? (st?["a"]?[args[1]]?.displayString ?? "None") : nil
        default: return args.count > 1 ? ((st?["s"]?.string == args[1]) ? "True" : "False") : nil
        }
    }

    // MARK: - History / statistics / logbook (recorded or generated)

    static let gridImport = "sensor.mock_grid_import"
    static let gridExport = "sensor.mock_grid_export"
    static let solar = "sensor.mock_solar"
    /// Power sensors (`stat_rate`) of the grid / solar sources; devices' are their energy id + `_power`.
    static let gridPower = "sensor.mock_grid_power"
    static let solarPower = "sensor.mock_solar_power"
    static let gas = "sensor.mock_gas"
    static let water = "sensor.mock_water"
    static let devices = [("sensor.mock_device_washer", "Mosógép"), ("sensor.mock_device_fridge", "Hűtő"), ("sensor.mock_device_tv", "TV")]

    /// The energy mocks' hourly rate at `ts` (solar follows the sun, the rest a gentle daily rhythm).
    /// Internal for the parity test against homatic-sdk `test/fixtures/mock-parity.json` (UTC calendar there).
    static func energyRate(_ id: String, at ts: TimeInterval, calendar: Calendar = .current) -> Double? {
        let hour = Double(calendar.component(.hour, from: Date(timeIntervalSince1970: ts)))
        switch id {
        case solar: return max(0, sin(.pi * (hour - 6.5) / 11)) * 1.6
        // Export only while the sun shines: part of the solar production.
        case gridExport: return max(0, sin(.pi * (hour - 6.5) / 11)) * 0.6
        case gas: return 0.08 + (hour < 7 || hour > 20 ? 0.12 : 0.04)
        case water: return (7...9).contains(hour) || (18...21).contains(hour) ? 22 : 3
        case devices[0].0: return (10...12).contains(hour) ? 0.7 : 0
        case devices[1].0: return 0.06
        case devices[2].0: return (19...23).contains(hour) ? 0.12 : 0.005
        default: return nil
        }
    }

    /// A deterministic forecast: daily (7), hourly (24) or twice-daily (14) entries from now, around the entity's temperature.
    static func forecast(_ id: String, type: String) -> [JSON] {
        let now = Date.current
        let step: TimeInterval = type == "hourly" ? 3600 : type == "twice_daily" ? 43200 : 86400
        let count = type == "hourly" ? 24 : type == "twice_daily" ? 14 : 7
        let start = type == "hourly" ? (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600
            : Calendar.current.startOfDay(for: now).timeIntervalSince1970
        let conditions = ["sunny", "partlycloudy", "cloudy", "rainy", "partlycloudy", "sunny", "snowy"]
        let f = ISO8601DateFormatter()
        return (0..<count).map { i in
            let t = start + Double(i) * step
            let k = seed(id + String(i))
            var o: [String: JSON] = ["datetime": .string(f.string(from: Date(timeIntervalSince1970: t))),
                                     "condition": .string(conditions[Int(k * 7) % 7]),
                                     "temperature": .number(wave(id, base: 8, at: t)),
                                     "precipitation_probability": .number((k * 80).rounded()),
                                     "precipitation": .number((k * 40).rounded() / 10),
                                     "wind_speed": .number((5 + k * 20).rounded()), "humidity": .number((50 + k * 40).rounded())]
            if type != "hourly" { o["templow"] = .number(wave(id, base: 2, at: t + 3600 * 5)) }
            if type == "twice_daily" { o["is_daytime"] = .bool(i % 2 == 0) }
            return .object(o)
        }
    }

    /// A few to-do items for lists the fixture doesn't define.
    private func todoList(_ id: String) -> [JSON] {
        if let l = todoItems[id] { return l }
        return [["uid": "1", "summary": "Tej", "status": "needs_action"],
                ["uid": "2", "summary": "Kenyér", "status": "needs_action", "due": .string(Self.dayString(1))],
                ["uid": "3", "summary": "Mosogatószer", "status": "needs_action"],
                ["uid": "4", "summary": "Tojás", "status": "completed"]]
    }

    private static func dayString(_ offset: Int) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Calendar.current.date(byAdding: .day, value: offset, to: Date.current) ?? Date.current)
    }

    /// Calendar events relative to today: this evening, tomorrow morning, an all-day one, later in the week.
    private static func events(_ calendar: String) -> [JSON] {
        let day = Calendar.current.startOfDay(for: Date.current)
        let f = ISO8601DateFormatter()
        func at(_ d: Int, _ h: Double) -> JSON { .string(f.string(from: day.addingTimeInterval(Double(d) * 86400 + h * 3600))) }
        return [["summary": "Edzés", "start": at(0, 18), "end": at(0, 19.5), "location": "Sportcsarnok"],
                ["summary": "Szemétszállítás", "start": at(1, 7), "end": at(1, 7.5)],
                ["summary": "Anna születésnapja", "start": .string(dayString(2)), "end": .string(dayString(3))],
                ["summary": "Fogorvos", "start": at(4, 10), "end": at(4, 11)]]
    }

    private static func date(_ j: JSON?) -> Date? {
        guard let s = j?.string else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// Stable per-entity number in 0…1 (phase, amplitude, rhythm).
    static func seed(_ id: String) -> Double {
        var h: UInt64 = 1469598103934665603
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return Double(h % 10_000) / 10_000
    }

    /// Smooth daily wave around the current value.
    static func wave(_ id: String, base: Double, at t: TimeInterval) -> Double {
        let k = seed(id)
        let amp = max(abs(base) * 0.12, 0.8)
        let v = base + amp * sin(2 * .pi * (t / 86400 + k)) + amp * 0.35 * sin(2 * .pi * (t / 9000 + k * 3))
        return (v * 10).rounded() / 10
    }

    private static func opposite(_ s: String) -> String? {
        let pairs = [("on", "off"), ("open", "closed"), ("locked", "unlocked"), ("playing", "paused"), ("home", "not_home"),
                     ("heat", "off"), ("detected", "clear")]
        for (a, b) in pairs { if s == a { return b }; if s == b { return a } }
        return nil
    }

    private func historyResponse(_ msg: JSON) -> JSON {
        let end = Self.date(msg["end_time"]) ?? Date.current
        let start = Self.date(msg["start_time"]) ?? end.addingTimeInterval(-86400)
        let withAttrs = msg["no_attributes"]?.bool == false
        var out: [String: JSON] = [:]
        for id in (msg["entity_ids"]?.array ?? []).compactMap(\.string) {
            if let rec = history[id], !rec.isEmpty, !withAttrs || rec.first?["a"] != nil {
                let s = start.timeIntervalSince1970, e = end.timeIntervalSince1970
                let before = rec.last { ($0["lu"]?.double ?? 0) <= s }
                var pts = rec.filter { let t = $0["lu"]?.double ?? 0; return t > s && t <= e }
                if var b = before?.object { b["lu"] = .number(s); pts.insert(.object(b), at: 0) }
                out[id] = .array(pts)
            } else if let pts = generatedHistory(id, start: start, end: end, attributes: withAttrs) {
                out[id] = .array(pts)
            }
        }
        return .object(out)
    }

    /// Grid-aligned (absolute time) so the same window always yields the same points.
    private func generatedHistory(_ id: String, start: Date, end: Date, attributes: Bool) -> [JSON]? {
        guard let cur = states[id] else { return nil }
        let state = cur["s"]?.string ?? "unknown"
        let s = start.timeIntervalSince1970, e = end.timeIntervalSince1970
        let span = e - s
        if id.hasPrefix("climate.") || id.hasPrefix("water_heater.") {
            let step = max(600, (span / 144 / 600).rounded(.down) * 600)
            let baseT = cur["a"]?["current_temperature"]?.double ?? 21
            var t = (s / step).rounded(.down) * step, pts: [JSON] = []
            while t <= e {
                let measured = Self.wave(id, base: baseT, at: t)
                let hour = Calendar.current.component(.hour, from: Date(timeIntervalSince1970: t))
                let target: Double = (6..<22).contains(hour) ? 21.5 : 19
                let action = measured < target - 0.2 ? "heating" : "idle"
                var p: [String: JSON] = ["s": "heat", "lu": .number(max(t, s))]
                if attributes {
                    p["a"] = ["current_temperature": .number(measured), "temperature": .number(target), "hvac_action": .string(action)]
                }
                pts.append(.object(p))
                t += step
            }
            return pts
        }
        // Weather: the condition stays, the temperature attribute follows a daily wave around the current one.
        if id.hasPrefix("weather."), attributes, let baseT = cur["a"]?["temperature"]?.double {
            let step = max(600, (span / 144 / 600).rounded(.down) * 600)
            var t = (s / step).rounded(.down) * step, pts: [JSON] = []
            while t <= e {
                pts.append(["s": .string(state), "lu": .number(max(t, s)), "a": ["temperature": .number(Self.wave(id, base: baseT, at: t))]])
                t += step
            }
            return pts
        }
        if id.hasPrefix("humidifier."), state != "unavailable" {
            let step = max(600, (span / 144 / 600).rounded(.down) * 600)
            let baseH = cur["a"]?["current_humidity"]?.double ?? 45
            let target = cur["a"]?["humidity"]?.double ?? 50
            var t = (s / step).rounded(.down) * step, pts: [JSON] = []
            while t <= e {
                let measured = Self.wave(id, base: baseH, at: t)
                var p: [String: JSON] = ["s": .string(state), "lu": .number(max(t, s))]
                if attributes {
                    p["a"] = ["current_humidity": .number(measured), "humidity": .number(target),
                              "action": .string(state == "on" && measured < target - 1 ? "humidifying" : "idle")]
                }
                pts.append(.object(p))
                t += step
            }
            return pts
        }
        if let base = Double(state) {
            let step = max(300, (span / 200 / 300).rounded(.down) * 300)
            var t = (s / step).rounded(.down) * step, pts: [JSON] = []
            while t <= e {
                pts.append(["s": .string(String(Self.wave(id, base: base, at: t))), "lu": .number(max(t, s))])
                t += step
            }
            return pts
        }
        // Discrete: flips between the state and its opposite on an entity-specific rhythm.
        let other = Self.opposite(state) ?? state
        let period = 3600 * (2 + 5 * Self.seed(id))
        var t = (s / period).rounded(.down) * period, pts: [JSON] = []
        while t <= e {
            let k = Int((t / period).rounded())
            let v = (k % 3 == 0) ? other : state
            if pts.last?["s"]?.string != v { pts.append(["s": .string(v), "lu": .number(max(t, s))]) }
            t += period
        }
        if pts.last?["s"]?.string != state { pts.append(["s": .string(state), "lu": .number(e - 1800)]) }
        return pts
    }

    private func statisticsResponse(_ msg: JSON) -> JSON {
        let end = Self.date(msg["end_time"]) ?? Date.current
        guard let start = Self.date(msg["start_time"]) else { return [:] }
        let period = msg["period"]?.string ?? "hour"
        let cal = Calendar.current
        let unit: Calendar.Component
        switch period {
        case "5minute", "hour": unit = .hour
        case "day": unit = .day
        case "week": unit = .weekOfYear
        default: unit = .month
        }
        var out: [String: JSON] = [:]
        for id in (msg["statistic_ids"]?.array ?? []).compactMap(\.string) {
            let st = states[id]
            let a = st?["a"]
            let counter = ["total", "total_increasing"].contains(a?["state_class"]?.string ?? "")
                || ["kWh", "Wh", "m³", "L"].contains(a?["unit_of_measurement"]?.string ?? "")
                || id == Self.gridImport || id == Self.gridExport || Self.energyRate(id, at: 0) != nil
            let base = st?["s"]?.double ?? 20
            var t = cal.dateInterval(of: unit, for: start)?.start ?? start
            var rows: [JSON] = [], sum = 0.0
            while t < end {
                let next = period == "5minute" ? t.addingTimeInterval(300) : cal.date(byAdding: unit, value: 1, to: t)!
                let ts = t.timeIntervalSince1970
                var row: [String: JSON] = ["start": .number(ts * 1000), "end": .number(next.timeIntervalSince1970 * 1000)]
                if Self.energyRate(id, at: ts) != nil {
                    // Sum of the hourly rates across the bar (day / month bars add up their hours).
                    var change = 0.0, h = ts
                    while h < next.timeIntervalSince1970 { change += Self.energyRate(id, at: h) ?? 0; h += 3600 }
                    change = (change * 100).rounded() / 100
                    sum += change
                    row["change"] = .number(change); row["sum"] = .number(sum); row["state"] = .number(sum)
                } else if counter {
                    let hours = next.timeIntervalSince(t) / 3600
                    let rate = id == Self.gridExport ? 0.25 : 0.4 + 0.3 * Self.seed(id)
                    let change = ((rate * hours * (1 + 0.5 * sin(ts / 30000 + Self.seed(id) * 6))) * 100).rounded() / 100
                    sum += change
                    row["change"] = .number(change); row["sum"] = .number(sum); row["state"] = .number(sum)
                } else {
                    let mean = Self.wave(id, base: base, at: ts)
                    let spread = max(abs(base) * 0.05, 0.3)
                    row["mean"] = .number(mean)
                    row["min"] = .number(((mean - spread) * 10).rounded() / 10)
                    row["max"] = .number(((mean + spread) * 10).rounded() / 10)
                }
                rows.append(.object(row))
                t = next
            }
            out[id] = .array(rows)
        }
        return .object(out)
    }

    /// The generated history's changes, newest last; some caused by a person, some by an automation.
    private func logbookResponse(_ msg: JSON) -> JSON {
        let end = Self.date(msg["end_time"]) ?? Date.current
        let start = Self.date(msg["start_time"]) ?? end.addingTimeInterval(-48 * 3600)
        let person = states.keys.sorted().first { $0.hasPrefix("person.") }.flatMap { states[$0]?["a"]?["user_id"]?.string }
        var out: [JSON] = []
        for id in (msg["entity_ids"]?.array ?? []).compactMap(\.string) {
            let pts = generatedHistory(id, start: start, end: end, attributes: false) ?? []
            for (i, p) in pts.enumerated() where i > 0 {
                var row: [String: JSON] = ["when": p["lu"] ?? .null, "state": p["s"] ?? .null, "entity_id": .string(id)]
                if i % 2 == 0 {
                    row["context_event_type"] = "automation_triggered"
                    row["context_domain"] = "automation"
                    row["context_entity_id"] = "automation.esti_vilagitas"
                    row["context_entity_id_name"] = "Esti világítás"
                } else if let person {
                    row["context_user_id"] = .string(person)
                }
                out.append(.object(row))
            }
        }
        return .array(out)
    }
}
#endif
