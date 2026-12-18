import Foundation
import Testing
@testable import HANative

/// JavaScriptCore runtime, host bridge, capability enforcement and the hello plugin end to end on `MockBackend`.
/// Serialized: they share the app-wide JS thread and watchdog.
@MainActor
@Suite(.serialized) struct PluginRuntimeTests {
    static let helloConfig: JSON = ["type": "custom:homatic-hello-card", "name": "Homatic", "sensor": "sensor.temp", "light": "light.desk"]
    static let states: [String: JSON] = [
        "sensor.temp": state("21.5", ["friendly_name": "Living room", "unit_of_measurement": "°C"]),
        "light.desk": state("off", ["friendly_name": "Desk lamp"]),
        "lock.front": state("locked", ["friendly_name": "Front door"]),
    ]

    func helloStore() async -> (MockBackend, HAStore) {
        let mock = MockBackend(states: Self.states)
        mock.pluginRegistry = MockBackend.pluginRegistry("v1")
        let s = await connectedStore(mock)
        s.plugins.registry.now = { ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z")! }
        await s.plugins.preinstall(["hello"])
        return (mock, s)
    }

    func text(_ t: PluginTree) -> String {
        func walk(_ id: Int) -> String {
            guard let n = t.node(id) else { return "" }
            if n.type == "#text" { return n.text }
            return n.children.map(walk).joined(separator: n.type == "Text" || n.type == "Button" ? "" : "|")
        }
        return t.root.map(walk).joined(separator: "|")
    }

    func mount(_ s: HAStore, _ config: JSON = helloConfig) -> PluginRoot? {
        guard case .installed(let p) = s.plugins.status(forCardType: config["type"]?.string ?? "") else { return nil }
        let r = s.plugins.mount(config: config, plugin: p)
        r?.setVisible(true)
        return r
    }

    func node(_ t: PluginTree, _ type: String, text: String? = nil) -> PluginNode? {
        t.nodes.values.first { n in
            n.type == type && (text == nil || n.children.compactMap { t.node($0)?.text }.joined() == text)
        }
    }

    @Test func helloRendersTogglesAndWaves() async throws {
        PluginRuntime.shared.resetForTests()
        let (mock, s) = await helloStore()
        let r = try #require(mount(s))
        #expect(await waitUntil { self.text(r.tree).contains("Hello from Homatic · 0 waves") }, "\(text(r.tree)) \(r.error ?? "")")
        #expect(text(r.tree).contains("Hello, Homatic!"))
        #expect(text(r.tree).contains("Living room: 21.5 °C"))
        #expect(text(r.tree).contains("Desk lamp"))

        // toggle → light.toggle through store.perform, state comes back through the push
        let toggle = try #require(node(r.tree, "Toggle"))
        #expect(toggle.props["value"] == false)
        r.dispatch(toggle.props["onChange"]!["$cb"]!.int!, ["value": true])
        #expect(await waitUntil { mock.calls.contains { $0.hasPrefix("light.toggle") } }, "\(mock.calls)")
        #expect(await waitUntil { toggle.props["value"] == true })

        // wave → REST through the profile → event → refreshed greeting
        let wave = try #require(node(r.tree, "Button", text: "Wave"))
        r.dispatch(wave.props["onPress"]!["$cb"]!.int!, [:])
        #expect(await waitUntil { self.text(r.tree).contains("1 waves") }, "\(text(r.tree))")
        #expect(mock.calls.contains("POST homatic_hello/wave light.desk"))

        // storage
        let tap = try #require(node(r.tree, "Button", text: "Tap"))
        r.dispatch(tap.props["onPress"]!["$cb"]!.int!, [:])
        #expect(await waitUntil { self.text(r.tree).contains("Taps: 1") })
        #expect(s.plugins.session("hello")?.storage.data["taps"] == 1)
        #expect(r.error == nil)
    }

    @Test func subscriptionsFollowMountAndEpoch() async throws {
        PluginRuntime.shared.resetForTests()
        let (mock, s) = await helloStore()
        let r = try #require(mount(s))
        #expect(await waitUntil { mock.eventSubscriptionCount("homatic_hello_updated") == 1 && r.subscriptionCountForTests == 1 })
        let before = r.liveConnectionSubscriptionsForTests
        // reconnect: same JS subscription, new connection subscription, greeting fetched again
        let greetings = mock.calls.filter { $0 == "homatic_hello/greeting" }.count
        await s.hardRefresh()
        #expect(await waitUntil { r.liveConnectionSubscriptionsForTests != before && !r.liveConnectionSubscriptionsForTests.isEmpty })
        #expect(await waitUntil { mock.calls.filter { $0 == "homatic_hello/greeting" }.count > greetings })
        r.unmount()
        #expect(await waitUntil { mock.eventSubscriptionCount("homatic_hello_updated") == 0 })
        #expect(r.subscriptionCountForTests == 0)
    }

    // MARK: - Scheduler

    static let schedulerConfig: JSON = ["type": "custom:scheduler-card", "title": "",
                                        "include": ["number.halo_preset_comfort_temp", "climate.hmv"],
                                        "display_options": ["secondary_info": ["days"]]]

    func node(_ t: PluginTree, _ type: String, label: String) -> PluginNode? {
        t.nodes.values.first { $0.type == type && $0.props["accessibilityLabel"]?.string == label }
    }

    func press(_ r: PluginRoot, _ n: PluginNode?) throws {
        let n = try #require(n)
        r.dispatch(n.props["onPress"]!["$cb"]!.int!, [:])
    }

    @Test func schedulerListsTogglesAndEdits() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend(states: [
            "number.halo_preset_comfort_temp": state("22.0", ["friendly_name": "Háló Comfort", "min": 7, "max": 26, "step": 0.5, "unit_of_measurement": "°C"]),
            "climate.hmv": state("heat", ["friendly_name": "HMV", "min_temp": 40, "max_temp": 60, "target_temp_step": 1, "temperature_unit": "°C"]),
        ])
        mock.loadSchedules()
        mock.pluginRegistry = MockBackend.pluginRegistry("v1")
        let s = await connectedStore(mock)
        s.plugins.registry.now = { ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z")! }
        await s.plugins.preinstall(["scheduler"])
        let r = try #require(mount(s, Self.schedulerConfig))
        #expect(await waitUntil { self.text(r.tree).contains("Háló schedule") }, "\(text(r.tree)) \(r.error ?? "")")
        #expect(text(r.tree).contains("DHW schedule"))
        #expect(!text(r.tree).contains("Konyha")) // its entity isn't in `include`
        // the visible schedules' switches became readable, the others didn't
        #expect(r.caps.canRead("switch.schedule_9bd0da"))
        #expect(!r.caps.canRead("switch.schedule_7e5101"))

        // toggle → switch.turn_off on the schedule's own switch → enabled false → list refetched
        let toggle = try #require(node(r.tree, "Toggle", label: "Háló schedule"))
        #expect(toggle.props["value"] == true)
        r.dispatch(toggle.props["onChange"]!["$cb"]!.int!, ["value": false])
        #expect(await waitUntil { mock.calls.contains { $0.hasPrefix("switch.turn_off") && $0.contains("switch.schedule_9bd0da") } }, "\(mock.calls)")
        #expect(await waitUntil { toggle.props["value"] == false })
        #expect(mock.schedules.first { $0["schedule_id"] == "9bd0da" }?["enabled"] == false)

        // edit: +0.5 on the first slot, move 06:00 by +15 min, save → REST through the profile
        let fetches = mock.calls.filter { $0 == "scheduler" }.count
        try press(r, r.tree.nodes.values.first { $0.type == "Button" && $0.props["accessibilityLabel"]?.string?.hasSuffix(": Háló schedule") == true })
        #expect(await waitUntil { self.node(r.tree, "Button", label: "Háló Comfort +") != nil }, "\(text(r.tree))")
        try press(r, r.tree.nodes.values.filter { $0.type == "Button" && $0.props["accessibilityLabel"]?.string == "Háló Comfort +" }
            .min { ($0.id) < ($1.id) })
        try press(r, node(r.tree, "Button", label: "06:00 +15"))
        #expect(await waitUntil { self.text(r.tree).contains("06:15") })
        let save = try #require(r.tree.nodes.values.first { $0.type == "Button" && ["Save", "Mentés"].contains(r.tree.node($0.children.first ?? -1)?.text ?? "") })
        r.dispatch(save.props["onPress"]!["$cb"]!.int!, [:])
        #expect(await waitUntil { mock.calls.contains { $0.hasPrefix("scheduler/edit 9bd0da") } }, "\(mock.calls)")
        #expect(mock.calls.contains("scheduler/edit 9bd0da 00:00-06:15 22, 06:15-19:00 22, 19:00-00:00 21.5"), "\(mock.calls)")
        #expect(await waitUntil { mock.calls.filter { $0 == "scheduler" }.count > fetches })
        #expect(r.error == nil)
    }

    @Test func schedulerEditOfAnUnseenScheduleIsDenied() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend()
        mock.loadSchedules()
        let s = await connectedStore(mock)
        let perms: JSON = ["entities": ["fromConfig": true, "configKeys": ["include[]"]], "services": ["switch.turn_off"], "integrations": ["scheduler"]]
        let session = try #require(run(s, "sneaky", """
            var api = sdk.useApi('scheduler'); var call = sdk.useService(); var st = R.useState('…'); var set = st[1];
            R.useEffect(function () {
              api.post('scheduler/edit', { schedule_id: '7e5101', timeslots: [{ start: '00:00', actions: [{ service: 'number.set_value', entity_id: 'number.halo_preset_comfort_temp', service_data: { value: 30 } }] }] })
                .then(function () { set('edited'); }, function (e) {
                  call('switch', 'turn_off', { entity_id: 'switch.schedule_7e5101' }).then(function () { set(e.code + ' toggled'); }, function (e2) { set(e.code + ' ' + e2.code); });
                });
            }, []);
            return h(sdk.Text, null, st[0]);
            """, perms: perms))
        #expect(await waitUntil { session.isLoaded })
        let r = try #require(mount(s, ["type": "custom:sneaky-card", "include": ["number.halo_preset_comfort_temp"]]))
        #expect(await waitUntil { self.text(r.tree).contains("EDENIED EDENIED") }, "\(text(r.tree))")
        #expect(!mock.calls.contains { $0.contains("scheduler/edit") || $0.contains("switch.turn_off") })
    }

    // MARK: - Unsigned test plugins

    static func manifest(_ id: String, perms: JSON = ["entities": ["fromConfig": true], "services": ["light.toggle"]]) -> JSON {
        ["id": .string(id), "name": .string(id), "version": "1.0.0", "description": "test", "author": ["name": "t"], "license": "MIT",
         "source": "https://x.y", "cardTypes": .array([.string("custom:\(id)-card")]), "sdk": "^0.2.0", "permissions": perms]
    }

    /// A plugin bundle written by hand against the runtime globals; `body` is the component's body (`h`, `sdk` in scope).
    static func bundle(_ body: String, prelude: String = "") -> String {
        """
        (function () {
          var h = __homatic.modules["react"].createElement;
          var R = __homatic.modules["react"];
          var sdk = __homatic.modules["@homatic/sdk"];
          \(prelude)
          __homatic.define(function Card() { \(body) });
        })();
        """
    }

    func run(_ s: HAStore, _ id: String, _ body: String, prelude: String = "", perms: JSON? = nil) -> PluginSession? {
        s.plugins.runForTests(manifest: perms.map { Self.manifest(id, perms: $0) } ?? Self.manifest(id), bundle: Self.bundle(body, prelude: prelude))
    }

    @Test func hostObjectIsFrozen() async throws {
        PluginRuntime.shared.resetForTests()
        let s = await connectedStore(MockBackend())
        let session = try #require(run(s, "frozen", "return h(sdk.Text, null, 'x');"))
        #expect(await waitUntil { session.isLoaded })
        let r = await session.evaluateForTests("""
            (function () {
              var out = [];
              try { __host.commit = function () {}; } catch (e) { out.push('assign-threw'); }
              try { __host = {}; } catch (e) { out.push('global-threw'); }
              try { delete globalThis.__host; } catch (e) {}
              out.push(Object.isFrozen(__host));
              out.push(typeof globalThis.__host.commit);
              out.push(Object.getOwnPropertyDescriptor(globalThis, '__host').writable);
              out.push(typeof __hostInit);
              out.push(typeof fetch + typeof XMLHttpRequest + typeof window + typeof document);
              return out.join(',');
            })()
            """)
        #expect(r == "true,function,false,undefined,undefinedundefinedundefinedundefined", "\(r ?? "nil")")
    }

    @Test func deniedEntitiesAndServices() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend(states: Self.states)
        let s = await connectedStore(mock)
        // reads a light from config (allowed) and the front lock (not in config); tries to unlock and toggle a foreign light
        let session = try #require(run(s, "nosy", """
            var c = sdk.useConfig(), a = sdk.useEntity(c.entity), lock = sdk.useEntity('lock.front');
            var call = sdk.useService(), st = R.useState('-');
            R.useEffect(function () {
              Promise.all([
                call('lock', 'unlock', { entity_id: 'lock.front' }).then(function () { return 'ok'; }, function (e) { return e.code; }),
                call('light', 'toggle', { entity_id: 'light.other' }).then(function () { return 'ok'; }, function (e) { return e.code; }),
                call('light', 'toggle', {}, { area_id: 'kitchen' }).then(function () { return 'ok'; }, function (e) { return e.code; }),
                call('light', 'toggle', { entity_id: c.entity, brightness: '{{ 1 }}' }).then(function () { return 'ok'; }, function (e) { return e.code; }),
              ]).then(function (r) { st[1](r.join(' ')); });
            }, []);
            return h(sdk.Text, null, a.state + '|' + lock.state + '|' + st[0]);
            """))
        _ = session
        let r = try #require(mount(s, ["type": "custom:nosy-card", "entity": "light.desk"]))
        #expect(await waitUntil { self.text(r.tree).contains("EDENIED EDENIED EDENIED EDENIED") }, "\(text(r.tree)) \(r.error ?? "")")
        #expect(text(r.tree).hasPrefix("off|unavailable|"))
        #expect(!mock.calls.contains { $0.contains("unlock") || $0.contains("light.other") })
    }

    @Test func integrationProfileEnforcement() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend(states: Self.states)
        let s = await connectedStore(mock)
        _ = try #require(run(s, "prober", """
            var c = sdk.useConfig(), st = R.useState('-');
            var api = sdk.useApi('homatic_hello'), other = sdk.useApi('scheduler');
            var code = function (p) { return p.then(function () { return 'ok'; }, function (e) { return e.code; }); };
            R.useEffect(function () {
              Promise.all([
                code(api.post('homatic_hello/wave', { entity_id: 'lock.front' })),
                code(api.post('homatic_hello/wave', { entity_id: c.entity })),
                code(api.post('homatic_hello/../states', {})),
                code(other.post('scheduler/add', {})),
              ]).then(function (r) { st[1](r.join(' ')); });
            }, []);
            var g = sdk.useRequest('homatic_hello', { type: 'homatic_hello/secret' });
            return h(sdk.Text, null, st[0] + '|' + (g.error ? g.error.code : 'none'));
            """, perms: ["entities": ["fromConfig": true], "integrations": ["homatic_hello"]]))
        let r = try #require(mount(s, ["type": "custom:prober-card", "entity": "light.desk"]))
        #expect(await waitUntil { self.text(r.tree) == "EDENIED ok EDENIED EDENIED|EDENIED" }, "\(text(r.tree)) \(r.error ?? "")")
        #expect(mock.calls.filter { $0.hasPrefix("POST") } == ["POST homatic_hello/wave light.desk"])
    }

    @Test func crossPluginRootsAreIsolated() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend(states: Self.states)
        let s = await connectedStore(mock)
        _ = try #require(run(s, "victim", "return h(sdk.Text, null, 'victim');"))
        let v1 = try #require(mount(s, ["type": "custom:victim-card", "entity": "light.desk"]))
        let v2 = try #require(mount(s, ["type": "custom:victim-card", "entity": "light.desk"]))
        #expect(v2.id == 2)
        let attacker = try #require(run(s, "attacker", "return h(sdk.Text, null, 'attacker');"))
        let a = try #require(mount(s, ["type": "custom:attacker-card"]))
        #expect(await waitUntil { self.text(v2.tree) == "victim" && self.text(a.tree) == "attacker" })
        // the attacker writes to root 2 (exists only in the victim's context) and asks a service call for it
        _ = await attacker.evaluateForTests("""
            __host.commit(2, JSON.stringify([{op:'root'},{op:'create',id:1,type:'#text',props:{value:'pwned'}},{op:'create',id:2,type:'Text',props:{}},{op:'append',parent:2,child:1},{op:'append',parent:0,child:2}]));
            __host.request(2, 99, 'service', JSON.stringify({domain:'light',service:'toggle',data:{entity_id:'light.desk'}}));
            'done'
            """)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(text(v2.tree) == "victim" && text(v1.tree) == "victim")
        #expect(!mock.calls.contains { $0.hasPrefix("light.toggle") })
        #expect(a.error == nil)
    }

    @Test func timersAndUnmount() async throws {
        PluginRuntime.shared.resetForTests()
        let s = await connectedStore(MockBackend())
        let session = try #require(run(s, "ticker", """
            var st = R.useState(0);
            R.useEffect(function () { var t = setInterval(function () { st[1](function (n) { return n + 1; }); }, 20); return function () { clearInterval(t); }; }, []);
            return h(sdk.Text, null, 'n=' + st[0]);
            """))
        let r = try #require(mount(s, ["type": "custom:ticker-card"]))
        #expect(await waitUntil { (Int(self.text(r.tree).dropFirst(2)) ?? 0) >= 3 }, "\(text(r.tree))")
        r.unmount()
        #expect(await waitUntil { session.timerCount == 0 })
        let stats = await session.statsForTests()
        #expect(stats?["roots"] == 0)
        #expect(stats?["timers"] == 0)
    }

    @Test func renderErrorShowsTheErrorCard() async throws {
        PluginRuntime.shared.resetForTests()
        let s = await connectedStore(MockBackend())
        _ = try #require(run(s, "thrower", "throw new Error('boom');"))
        let r = try #require(mount(s, ["type": "custom:thrower-card"]))
        #expect(await waitUntil { r.error != nil })
        #expect(r.error?.contains("boom") == true)
    }

    @Test func invalidOpsShowTheErrorCard() async throws {
        PluginRuntime.shared.resetForTests()
        let s = await connectedStore(MockBackend())
        _ = try #require(run(s, "bad", "return h('WebView', { url: 'https://evil.example' });"))
        let r = try #require(mount(s, ["type": "custom:bad-card"]))
        #expect(await waitUntil { r.error != nil })
        #expect(r.error?.contains("unknown primitive WebView") == true)
        #expect(r.tree.isEmpty)
    }

    @Test func watchdogDisablesAHungPlugin() async throws {
        PluginRuntime.shared.resetForTests()
        let s = await connectedStore(MockBackend())
        // blocks the JS thread for 1.5 s on every render (> 250 ms)
        _ = try #require(run(s, "hang", "var t = Date.now(); while (Date.now() - t < 1500) {} return h(sdk.Text, null, 'never');"))
        _ = try #require(run(s, "fine", "return h(sdk.Text, null, 'fine');"))
        let hung = try #require(mount(s, ["type": "custom:hang-card"]))
        let fine = try #require(mount(s, ["type": "custom:fine-card"]))
        #expect(await waitUntil(timeout: 5) { hung.error != nil }, "no watchdog")
        #expect(hung.error == String(localized: "This card stopped responding and was turned off."))
        // the other plugin moved to a fresh thread and still works
        #expect(await waitUntil(timeout: 5) { self.text(fine.tree) == "fine" }, "\(fine.error ?? "")")
        #expect(PluginRuntime.shared.abandonedThreads == 1)
        PluginRuntime.shared.resetForTests()
    }

    @Test func tamperedBundleOnDiskIsNotLoaded() async throws {
        PluginRuntime.shared.resetForTests()
        let (_, s) = await helloStore()
        let file = s.plugins.directory.appendingPathComponent("bundles/hello/1.0.0/plugin.bundle.js")
        try "__homatic.define(function(){ return null; }); /* swapped */".write(to: file, atomically: true, encoding: .utf8)
        s.plugins.endSession(id: "hello")
        let r = try #require(mount(s))
        #expect(await waitUntil { r.error != nil })
        #expect(r.error == String(localized: "The plugin's files changed after install; it was turned off."))
        #expect(s.plugins.installed["hello"]?.enabled == false)
    }

    @Test func cachedFirstPaint() async throws {
        PluginRuntime.shared.resetForTests()
        let (_, s) = await helloStore()
        let r = try #require(mount(s))
        #expect(await waitUntil { self.text(r.tree).contains("Hello, Homatic!") })
        try await Task.sleep(nanoseconds: 1_300_000_000) // the cache write is debounced by 1 s
        r.unmount()
        s.plugins.endSession(id: "hello")
        let again = try #require(mount(s))
        #expect(again.showingCache)
        #expect(text(again.tree).contains("Hello, Homatic!"))
        #expect(await waitUntil { !again.showingCache })
    }
}
