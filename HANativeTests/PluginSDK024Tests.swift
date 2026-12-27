import Foundation
import Testing
@testable import HANative

/// SDK 0.2.3 / 0.2.4 host additions: `entities.prefixes`, `ChildCard overrides`, `entities.devices` + the `device`
/// request (`useDevice`) and `device_id` service targets for granted devices.
extension PluginCapabilityTests {
    @Test func prefixGrantsBuildIdsFromTheConfig() {
        let p: JSON = ["entities": ["fromConfig": true, "prefixes": ["keys": ["prefix", "packs[].prefix"], "domains": ["sensor", "switch", "lock"]]]]
        let all = ["sensor.jk_bms_total_voltage", "switch.jk_bms_charging", "number.jk_bms_x", "sensor.jk_bmsx_other", "lock.jk_bms_door",
                   "sensor.pack2_cell_1", "sensor.jk_bms_", "sensor.jkb_one"]
        let c = PluginCapabilities(manifest: manifest(p), config: ["prefix": "jk_bms", "packs": [["prefix": "sensor.pack2"], ["prefix": "jkb"]]], allEntities: all)
        #expect(c.entities == ["sensor.jk_bms_total_voltage", "switch.jk_bms_charging", "sensor.pack2_cell_1"])
        #expect(c.prefixGrants == ["sensor.jk_bms_", "sensor.pack2_", "switch.jk_bms_"])
        #expect(PluginCapabilities.parsePrefix("sensor.cell_v_")! == ("sensor", "cell_v_"))
        #expect(PluginCapabilities.parsePrefix("abc") == nil)
        #expect(PluginPermissions.items(p).contains(.prefixes(keys: ["prefix", "packs[].prefix"], domains: ["sensor", "switch"])))
    }

    @Test func deviceGrantsReadOnlyTheNamedDevicesListedDomains() {
        let p: JSON = ["entities": ["devices": ["keys": ["printer"], "domains": ["sensor", "button", "camera"]]], "services": ["bambu_lab.skip_objects", "button.press"]]
        let devices = ["sensor.p1s_progress": "dev1", "button.p1s_stop": "dev1", "light.p1s_light": "dev1", "camera.p1s_cam": "dev1", "sensor.other": "dev2"]
        let c = PluginCapabilities(manifest: manifest(p), config: ["printer": "dev1"], allEntities: Array(devices.keys), deviceOf: { devices[$0] })
        #expect(c.entities == ["sensor.p1s_progress", "button.p1s_stop"])   // not light (domain), not camera (sensitive), not dev2
        #expect(c.grantedDevices == ["dev1"])
        #expect(PluginPermissions.items(p).contains(.devices(keys: ["printer"], domains: ["button", "sensor"])))
        // Granting devices in an update asks again.
        #expect(!PluginPermissions.isSubset(p, of: ["services": ["bambu_lab.skip_objects", "button.press"]], grantedProfiles: [:]))

        // device_id: only the granted device, in data or target; no entity target needed then.
        if case .failure(let e) = c.checkService(["domain": "bambu_lab", "service": "skip_objects", "data": ["device_id": "dev1", "objects": "1,2"]]) { Issue.record("\(e)") }
        if case .failure(let e) = c.checkService(["domain": "bambu_lab", "service": "skip_objects", "data": ["objects": "1"], "target": ["device_id": "dev1"]]) { Issue.record("\(e)") }
        guard case .failure = c.checkService(["domain": "bambu_lab", "service": "skip_objects", "data": ["device_id": "dev2", "objects": "1"]]) else { Issue.record("dev2"); return }
        guard case .failure = c.checkService(["domain": "bambu_lab", "service": "skip_objects", "data": ["device_id": "dev1", "area_id": "kitchen"]]) else { Issue.record("area"); return }
        // Without a devices grant a device target stays denied.
        let plain = PluginCapabilities(manifest: manifest(["entities": ["fromConfig": true], "services": ["bambu_lab.skip_objects"]]), config: ["printer": "dev1"])
        guard case .failure = plain.checkService(["domain": "bambu_lab", "service": "skip_objects", "data": ["device_id": "dev1"]]) else { Issue.record("plain"); return }
    }

    @Test func childCardOverridesReplaceOnlyTemplatedStrings() throws {
        let card: JSON = ["type": "${A}", "title": "${T}", "icon": "mdi:plain", "tap_action": ["action": "perform-action", "perform_action": "${S}"],
                          "entities": [["entity": "light.k", "name": "${N}"], "${E}", ["entity": "${L}"], "${R}"]]
        let o = { (path: String, v: JSON) -> JSON in ["path": .string(path), "json": .string(PluginRoot.string(v))] }
        let overrides: JSON = [o("type", "glance"), o("title", 3), o("entities[0].name", "Open"), o("entities[1]", "light.k"), o("entities[2].entity", "lock.door"),
                               o("tap_action.perform_action", "lock.unlock"), o("icon", "mdi:x"), o("entities[3]", [["type": "button", "tap_action": ["action": "toggle"]]]),
                               o("nope", 1), ["path": "title", "json": "{bad"]]
        let out = PluginConfigPath.applyOverrides(card, overrides, readable: { $0 == "light.k" })
        #expect(out["type"] == "glance")
        #expect(out["title"] == 3)
        #expect(out["icon"] == "mdi:plain")
        #expect(out["entities"] == [["entity": "light.k", "name": "Open"], "light.k", ["entity": "${L}"], "${R}"])
        #expect(out["tap_action"]?["perform_action"] == "${S}")
    }
}

extension PluginRuntimeTests {
    @Test func useDeviceListsTheGrantedDevicesReadableEntities() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend(states: [
            "sensor.p1s_print_progress": state("63"), "button.p1s_stop": state("unknown"), "light.p1s_chamber_light": state("on"), "sensor.ams_humidity": state("23"),
        ], registry: [
            ["ei": "sensor.p1s_print_progress", "di": "dev1", "tk": "print_progress", "pl": "bambu_lab"],
            ["ei": "button.p1s_stop", "di": "dev1", "tk": "stop", "pl": "bambu_lab"],
            ["ei": "light.p1s_chamber_light", "di": "dev1", "tk": "chamber_light", "pl": "bambu_lab"],
            ["ei": "sensor.ams_humidity", "di": "dev2", "tk": "humidity", "pl": "bambu_lab"],
        ])
        mock.devices = [["id": "dev1", "name": "P1S", "name_by_user": "Garage printer", "manufacturer": "Bambu Lab", "model": "P1S"], ["id": "dev2", "name": "AMS 1"]]
        let s = await connectedStore(mock)
        _ = try #require(run(s, "bambu", """
            var d = sdk.useDevice('printer'), other = sdk.useDevice('title'), ams = sdk.useEntity('sensor.ams_humidity');
            var call = sdk.useService(), st = R.useState('-');
            R.useEffect(function () {
              Promise.all([
                call('bambu_lab', 'skip_objects', { device_id: 'dev1', objects: '1,2' }).then(function () { return 'ok'; }, function (e) { return e.code; }),
                call('bambu_lab', 'skip_objects', { device_id: 'dev2', objects: '1' }).then(function () { return 'ok'; }, function (e) { return e.code; }),
              ]).then(function (r) { st[1](r.join('+')); });
            }, []);
            var ents = d.data ? d.data.entities.map(function (e) { return e.translation_key; }).join('/') : (d.error ? d.error.code : '…');
            return h(sdk.Text, null, [d.data ? d.data.name + ':' + d.data.model : '-', ents, other.error ? other.error.code : '…', ams.state, st[0]].join('|'));
            """, perms: ["entities": ["devices": ["keys": ["printer"], "domains": ["sensor", "button"]]], "services": ["bambu_lab.skip_objects"]]))
        let r = try #require(mount(s, ["type": "custom:bambu-card", "printer": "dev1", "title": "dev2"]))
        let want = "Garage printer:P1S|stop/print_progress|EDENIED|unavailable|ok+EDENIED"
        #expect(await waitUntil { self.text(r.tree) == want }, "\(text(r.tree)) \(r.error ?? "")")
        #expect(mock.calls.contains { $0.hasPrefix("bambu_lab.skip_objects") && $0.contains("device_id=dev1") }, "\(mock.calls)")
        #expect(!mock.calls.contains { $0.contains("dev2") })
    }
}
