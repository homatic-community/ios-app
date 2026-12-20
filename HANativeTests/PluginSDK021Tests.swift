import Foundation
import Testing
import UIKit
@testable import HANative

/// SDK 0.2.1 host additions against `MockBackend`: useTemplate (config-only templates), useUserMatch,
/// useServiceResponse, useLayout; config path quoting, the wider configKeys grammar and entityIcon's icons.
extension PluginRuntimeTests {
    static let templateConfig: JSON = [
        "type": "custom:tpl-card", "entity": "sensor.temp", "name": "{{ states('sensor.temp') }} fok", "plain": "Szia",
        "over": .string("{{ 1 }}" + String(repeating: "x", count: 4090)), "num": 5, "states": ["Not home": "Távol"],
    ]

    static let templateBody = """
        var t = [sdk.useTemplate('name'), sdk.useTemplate('plain'), sdk.useTemplate('states["Not home"]'), sdk.useTemplate('over'),
                 sdk.useTemplate('num'), sdk.useTemplate('missing')];
        return h(sdk.Text, null, t.map(function (x) { return x.error ? x.error.code : x.result === undefined ? '-' : x.result; }).join('|'));
        """

    @Test func templatesComeFromTheConfigOnly() async throws {
        PluginRuntime.shared.resetForTests()
        let s = await connectedStore(MockBackend(states: Self.states))
        _ = try #require(run(s, "tpl", Self.templateBody, perms: ["entities": ["fromConfig": true], "templates": true]))
        let r = try #require(mount(s, Self.templateConfig))
        let want = "21.5 fok|Szia|Távol|EINVALID|EINVALID|EINVALID"
        #expect(await waitUntil { self.text(r.tree) == want }, "\(text(r.tree)) \(r.error ?? "")")
        // three live subscriptions; only the Jinja one goes to HA
        #expect(r.subscriptionCountForTests == 3)
        #expect(r.liveConnectionSubscriptionsForTests.count == 1)
        // the user edits the card: the template follows the new text at the same path
        var edited = Self.templateConfig
        if case .object(var o) = edited { o["name"] = "{{ states('light.desk') }}!"; edited = .object(o) }
        r.update(config: edited)
        #expect(await waitUntil { self.text(r.tree).hasPrefix("off!|") }, "\(text(r.tree))")
        r.unmount()
        #expect(r.subscriptionCountForTests == 0)
    }

    @Test func templatesNeedTheirFlag() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend(states: Self.states)
        let s = await connectedStore(mock)
        _ = try #require(run(s, "notpl", Self.templateBody, perms: ["entities": ["fromConfig": true]]))
        var c = Self.templateConfig
        if case .object(var o) = c { o["type"] = "custom:notpl-card"; c = .object(o) }
        let r = try #require(mount(s, c))
        #expect(await waitUntil { self.text(r.tree) == "EDENIED|EDENIED|EDENIED|EDENIED|EDENIED|EDENIED" }, "\(text(r.tree)) \(r.error ?? "")")
        #expect(r.subscriptionCountForTests == 0)
    }

    @Test func userMatchNamesOnlyTheConfigEntry() async throws {
        PluginRuntime.shared.resetForTests()
        // MockBackend's user: name "Demo", id "mock", admin
        let s = await connectedStore(MockBackend(states: Self.states))
        _ = try #require(run(s, "who", """
            var u = [sdk.useUserMatch('users'), sdk.useUserMatch('byUser'), sdk.useUserMatch('one'), sdk.useUserMatch('bad'), sdk.useUserMatch('nope')];
            return h(sdk.Text, null, u.map(function (x) {
              return x.error ? x.error.code : x.data ? (x.data.match === null ? 'null' : x.data.match) + ':' + x.data.isAdmin : '-';
            }).join('|'));
            """, perms: ["entities": ["fromConfig": true]]))
        let r = try #require(mount(s, ["type": "custom:who-card", "users": ["Anna", "Demo"], "byUser": ["mock": ["card": 1], "Béla": ["card": 2]],
                                       "one": "Béla", "bad": 5]))
        #expect(await waitUntil { self.text(r.tree) == "Demo:true|mock:true|null:true|EINVALID|EINVALID" }, "\(text(r.tree)) \(r.error ?? "")")
    }

    @Test func serviceResponsesFollowTheServiceRules() async throws {
        PluginRuntime.shared.resetForTests()
        var states = Self.states
        states["todo.shopping"] = state("2", ["friendly_name": "Shopping"])
        let mock = MockBackend(states: states)
        let s = await connectedStore(mock)
        _ = try #require(run(s, "resp", """
            var call = sdk.useServiceResponse(), st = R.useState('-');
            var code = function (p) { return p.then(function (r) { return 'ok' + (r['todo.shopping'] ? r['todo.shopping'].items.length : ''); }, function (e) { return e.code; }); };
            R.useEffect(function () {
              Promise.all([
                code(call('todo', 'get_items', {}, { entity_id: 'todo.shopping' })),
                code(call('todo', 'get_items', {}, { entity_id: 'lock.front' })),
                code(call('todo', 'get_items', { entity_id: 'lock.front' })),
                code(call('light', 'toggle', {}, { entity_id: 'light.desk' })),
                code(call('todo', 'remove_completed_items', {}, { entity_id: 'todo.shopping' })),
                code(call('todo', 'get_items', {}, { area_id: 'kitchen' })),
              ]).then(function (r) { st[1](r.join(',')); });
            }, []);
            return h(sdk.Text, null, st[0]);
            """, perms: ["entities": ["fromConfig": true, "configKeys": ["entity", "light"]], "services": ["todo.get_items", "light.toggle"]]))
        let r = try #require(mount(s, ["type": "custom:resp-card", "entity": "todo.shopping", "light": "light.desk"]))
        #expect(await waitUntil { self.text(r.tree).contains(",") }, "\(text(r.tree)) \(r.error ?? "")")
        // the list; unreadable targets; a service without response data; an ungranted service; an area target
        #expect(text(r.tree) == "ok4,EDENIED,EDENIED,EINVALID,EDENIED,EDENIED", "\(text(r.tree))")
        #expect(mock.calls.filter { $0.hasPrefix("todo.get_items") } == ["todo.get_items todo.shopping"], "\(mock.calls)")
    }

    @Test func layoutReachesJSAndFollowsChanges() async throws {
        PluginRuntime.shared.resetForTests()
        let s = await connectedStore(MockBackend(states: Self.states))
        _ = try #require(run(s, "lay", """
            var l = sdk.useLayout();
            return h(sdk.Text, null, l.width + 'x' + l.viewportWidth + 'x' + l.viewportHeight);
            """, perms: ["entities": ["fromConfig": true]]))
        let r = try #require(mount(s, ["type": "custom:lay-card"]))
        #expect(await waitUntil { self.text(r.tree).contains("x") }, "\(text(r.tree)) \(r.error ?? "")")
        r.setLayout(width: 300.4, viewport: CGSize(width: 800, height: 600))
        #expect(await waitUntil { self.text(r.tree) == "300x800x600" }, "\(text(r.tree))")
        // rotation: only the window changes
        r.setLayout(viewport: CGSize(width: 600, height: 800))
        #expect(await waitUntil { self.text(r.tree) == "300x600x800" }, "\(text(r.tree))")
    }
}

extension PluginCapabilityTests {
    @Test func configKeyGrammar() {
        for ok in ["entity", "groupEntity", "weather-entity", "*.entity", "*[]", "layout.*.modules[].entity", "a.b.c.d.e.f.g.h", "tap_action.target.entity_id"] {
            #expect(PluginCapabilities.isConfigKeyPath(ok), "\(ok)")
        }
        for bad in ["a.b.c.d.e.f.g.h.i", "-a", "a..b", "a[0]", "entity\n", "a.b[]x", "", "a.", "\(String(repeating: "k", count: 41))", "a b"] {
            #expect(!PluginCapabilities.isConfigKeyPath(bad), "\(bad)")
        }
        let p: JSON = ["entities": ["fromConfig": true, "configKeys": ["layout.*.modules[].entity", "weather-entity", "groupEntity", "a.b.c.d.e.f.g.h.i"]]]
        let deep: JSON = ["b": ["c": ["d": ["e": ["f": ["g": ["h": ["i": "light.deep"]]]]]]]]
        let config: JSON = ["layout": ["row1": ["modules": [["entity": "light.a"], ["entity": "sensor.b"]]]], "weather-entity": "weather.home",
                            "groupEntity": "light.g", "a": deep, "entity": "light.default"]
        let c = PluginCapabilities(manifest: manifest(p), config: config)
        #expect(c.canRead("light.a") && c.canRead("sensor.b") && c.canRead("weather.home") && c.canRead("light.g"))
        #expect(!c.canRead("light.deep"))      // 9 levels: not a valid path
        #expect(!c.canRead("light.default"))   // the manifest's list replaces the default paths
        // at most 32 entity paths and 24 service paths
        let many = (0..<33).map { JSON.string("k\($0)") }
        var cfg: [String: JSON] = [:]
        for i in 0..<33 { cfg["k\(i)"] = .string("light.l\(i)") }
        let capped = PluginCapabilities(manifest: manifest(["entities": ["fromConfig": true, "configKeys": .array(many)]]), config: .object(cfg))
        #expect(capped.canRead("light.l31") && !capped.canRead("light.l32"))
        let svcKeys = (0..<25).map { JSON.string("s\($0)-x.service") }
        var svcCfg: [String: JSON] = ["entity": "light.a"]
        for i in 0..<25 { svcCfg["s\(i)-x"] = ["service": .string("light.svc_\(i)")] }
        svcCfg["s0-x"] = ["service": "homeassistant.restart"]
        let svc = PluginCapabilities(manifest: manifest(["entities": ["fromConfig": true], "servicesFromConfig": ["keys": .array(svcKeys)]]),
                                     config: .object(svcCfg))
        #expect(svc.services.contains("light.svc_23") && !svc.services.contains("light.svc_24"))
        #expect(!svc.services.contains("homeassistant.restart"))   // still never granted from config
        #expect(PluginPermissions.items(["entities": ["fromConfig": true, "configKeys": ["ok", "bad..key"]]]) == [.entitiesFromConfig(keys: ["ok"])])
    }

    @Test func templatesPermission() {
        let p: JSON = ["entities": ["fromConfig": true], "templates": true]
        #expect(PluginCapabilities(manifest: manifest(p), config: [:]).templates)
        #expect(!PluginCapabilities(manifest: manifest(["entities": ["fromConfig": true]]), config: [:]).templates)
        #expect(PluginPermissions.items(p).contains(.templates))
        // a new permission: an update asking for it needs consent
        #expect(!PluginPermissions.isSubset(p, of: ["entities": ["fromConfig": true]], grantedProfiles: [:]))
    }
}

@Suite struct PluginConfigPathTests {
    let cfg: JSON = ["states": ["Not home": "Távol", "home": ["type": "tile", "entity": "person.a"]], "title-card": ["cards": [["type": "markdown"]]],
                     "entities": ["light.a", ["entity": "sensor.b", "name": "B"], ["type": "custom:x-row"], ["name": "nothing"], "Not an id"]]

    @Test func quotedKeys() {
        #expect(PluginConfigPath.resolve(cfg, path: "states[\"Not home\"]") == "Távol")
        #expect(PluginConfigPath.card(cfg, path: "[\"title-card\"].cards[0]")?["type"] == "markdown")
        #expect(PluginConfigPath.card(cfg, path: "states[\"home\"]")?["entity"] == "person.a")
        #expect(PluginConfigPath.resolve(cfg, path: "states[\"Not home\"].x") == nil)
        #expect(PluginConfigPath.resolve(cfg, path: "states[\"\"]") == nil)
        #expect(PluginConfigPath.resolve(cfg, path: "states[\"a\\\"b\"]") == nil)
        #expect(PluginConfigPath.resolve(cfg, path: "states['home']") == nil)
        #expect(PluginConfigPath.resolve(cfg, path: "[\"__proto__\"]") == nil)
        #expect(PluginConfigPath.resolve(cfg, path: "states[\"home\"]\n") == nil)
        #expect(PluginConfigPath.resolve(["a": 1], path: "a" + String(repeating: ".b", count: 128)) == nil) // over 256
    }

    @Test func rows() {
        #expect(PluginConfigPath.row(cfg, path: "entities[0]") == "light.a")
        #expect(PluginConfigPath.row(cfg, path: "entities[1]")?["name"] == "B")
        #expect(PluginConfigPath.row(cfg, path: "entities[2]")?["type"] == "custom:x-row")
        #expect(PluginConfigPath.row(cfg, path: "entities[3]") == nil)
        #expect(PluginConfigPath.row(cfg, path: "entities[4]") == nil)
        #expect(PluginConfigPath.row(cfg, path: "entities") == nil)
    }
}

extension IconsTests {
    /// Every name homatic-sdk's `entityIcon()` can return (packages/sdk/src/entity.ts) has its own SF Symbol.
    static let entityIconNames = [
        "account", "account-arrow-right", "air-filter", "air-humidifier", "air-humidifier-off", "alert", "alert-circle",
        "alert-circle-outline", "angle-acute", "arrow-left-right", "arrow-right", "audio-video", "awning", "awning-outline",
        "battery", "battery-10", "battery-20", "battery-30", "battery-40", "battery-50", "battery-60", "battery-70",
        "battery-80", "battery-90", "battery-alert-variant-outline", "battery-charging", "battery-charging-10",
        "battery-charging-100", "battery-charging-20", "battery-charging-30", "battery-charging-40", "battery-charging-50",
        "battery-charging-60", "battery-charging-70", "battery-charging-80", "battery-charging-90", "battery-charging-outline",
        "battery-outline", "battery-unknown", "bell-ring", "blinds", "blinds-open", "bookmark", "brightness-5", "brightness-7",
        "bullhorn", "bullhorn-outline", "button-pointer", "calendar", "calendar-clock", "car-battery", "car-coolant-level",
        "cash", "cast", "cast-connected", "chat-sleep", "check-circle", "check-circle-outline", "check-network-outline",
        "checkbox-marked-circle", "circle", "circle-slice-8", "clipboard-list", "clock", "close-circle-outline",
        "close-network-outline", "comment-alert", "counter", "crop-portrait", "current-ac", "curtains", "curtains-closed",
        "database", "door-closed", "door-open", "ear-hearing", "eye", "eye-check", "fan", "fan-off", "fire", "flash", "flower",
        "form-textbox", "format-list-bulleted", "forum-outline", "garage", "garage-open", "gate", "gate-open", "gauge",
        "google-circles-communities", "home", "home-assistant", "home-outline", "image", "lightbulb", "lightbulb-off",
        "lightning-bolt", "lock", "lock-alert", "lock-open", "lock-open-variant", "mailbox", "map-marker-radius", "meter-gas",
        "microphone-message", "molecule", "molecule-co", "molecule-co2", "motion-sensor", "motion-sensor-off", "music-note",
        "music-note-off", "package", "package-up", "palette", "ph", "play", "power", "power-off", "power-plug",
        "power-plug-off", "progress-clock", "radiobox-blank", "ray-vertex", "remote", "remote-off", "robot", "robot-mower",
        "robot-off", "robot-vacuum", "roller-shade", "roller-shade-closed", "script-text", "security", "shield",
        "shield-airplane", "shield-home", "shield-lock", "shield-moon", "shield-off", "shield-outline", "sine-wave",
        "smoke-detector", "smoke-detector-alert", "smoke-detector-variant", "smoke-detector-variant-alert", "snowflake",
        "speaker", "speaker-message", "speaker-off", "speedometer", "square", "square-outline", "stop", "storage-tank",
        "sun-wireless", "television", "television-off", "thermometer", "thermometer-lines", "thermostat", "thermostat-off",
        "timer-outline", "toggle-switch-variant", "toggle-switch-variant-off", "transmission-tower", "valve-closed",
        "valve-open", "vibrate", "video", "water", "water-boiler", "water-boiler-off", "water-off", "water-percent",
        "weather-cloudy", "weather-fog", "weather-hail", "weather-lightning", "weather-lightning-rainy", "weather-night",
        "weather-partly-cloudy", "weather-pouring", "weather-rainy", "weather-snowy", "weather-snowy-rainy", "weather-sunny",
        "weather-windy", "weather-windy-variant", "weight", "white-balance-sunny", "wifi", "window-closed", "window-open",
        "window-shutter", "window-shutter-open",
    ]

    @Test func everyEntityIconHasASymbol() {
        for n in Self.entityIconNames {
            let s = Icons.exact(n)
            #expect(s != nil, "mdi:\(n) unmapped")
            if let s { #expect(UIImage(systemName: s) != nil, "mdi:\(n) → \(s) is not an SF Symbol") }
        }
        #expect(Icons.symbol(mdi: "mdi:battery-40", entity: nil) == "battery.50")
        #expect(Icons.symbol(mdi: "mdi:battery-charging-60", entity: nil) == "battery.100.bolt")
        #expect(Icons.symbol(mdi: "mdi:lightbulb-off", entity: nil) == "lightbulb.slash")
    }
}
