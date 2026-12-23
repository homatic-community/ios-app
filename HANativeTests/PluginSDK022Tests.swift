import Foundation
import Testing
@testable import HANative

/// SDK 0.2.2 host additions: the `frigate` profile (cameras behind readable camera entities only, granted event ids),
/// `permissions.weatherRadar` and the new primitive props.
extension PluginRuntimeTests {
    static let frigateStates: [String: JSON] = [
        "camera.door": state("streaming", ["friendly_name": "Front door", "camera_name": "door", "client_id": "frigate", "entity_picture": "/api/camera_proxy/camera.door?token=x"]),
        "camera.yard": state("streaming", ["friendly_name": "Yard", "camera_name": "yard", "client_id": "frigate"]),
    ]

    static let frigateBody = """
        var mine = sdk.useRequest('frigate', { type: 'frigate/events/get', instance_id: 'frigate', cameras: ['door'], limit: 10 });
        var other = sdk.useRequest('frigate', { type: 'frigate/events/get', instance_id: 'frigate', cameras: ['yard'] });
        var wrongInstance = sdk.useRequest('frigate', { type: 'frigate/events/get', instance_id: 'nvr2', cameras: ['door'] });
        var retain = sdk.useRequest('frigate', mine.data ? { type: 'frigate/event/retain', instance_id: 'frigate', event_id: mine.data[0].id, retain: true } : null);
        var forged = sdk.useRequest('frigate', { type: 'frigate/event/retain', instance_id: 'frigate', event_id: '1.0-forged', retain: true });
        var ptz = sdk.useRequest('frigate', { type: 'frigate/ptz/info', instance_id: 'frigate', camera: 'door' });
        var c = function (r) { return r.error ? r.error.code : r.loading ? '…' : 'ok'; };
        var ids = mine.data ? mine.data.map(function (e) { return e.id + ':' + (e.thumbnail === undefined) + ':' + e.camera; }).join(',') : '-';
        return h(sdk.Text, null, [ids, c(other), c(wrongInstance), c(retain), c(forged), ptz.data ? ptz.data.presets.join('+') : c(ptz)].join('|'));
        """

    @Test func frigateProfileReachesOnlyTheCardsCameras() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend(states: Self.frigateStates)
        let s = await connectedStore(mock)
        _ = try #require(run(s, "frig", Self.frigateBody, perms: ["entities": ["fromConfig": true, "sensitiveDomains": ["camera"]], "integrations": ["frigate"]]))
        let r = try #require(mount(s, ["type": "custom:frig-card", "entity": "camera.door"]))
        let want = "1766400000.1-doora:true:door,1766396400.2-doorb:true:door|EDENIED|EDENIED|ok|EDENIED|gate+porch"
        #expect(await waitUntil { self.text(r.tree) == want }, "\(text(r.tree)) \(r.error ?? "")")
        #expect(r.caps.grantedIDs["frigate"] == ["1766400000.1-doora", "1766396400.2-doorb"])
        #expect(mock.calls.contains("frigate/event/retain 1766400000.1-doora true"))
        #expect(IntegrationProfiles.frigateCameras(s, readable: r.caps.readable) == ["frigate/door"])
    }

    @Test func frigateNeedsTheCameraGranted() async throws {
        PluginRuntime.shared.resetForTests()
        let s = await connectedStore(MockBackend(states: Self.frigateStates))
        // No sensitiveDomains: the camera isn't readable, so it isn't a Frigate camera of this card either.
        _ = try #require(run(s, "nocam", Self.frigateBody, perms: ["entities": ["fromConfig": true], "integrations": ["frigate"]]))
        let r = try #require(mount(s, ["type": "custom:nocam-card", "entity": "camera.door"]))
        #expect(await waitUntil { self.text(r.tree).hasPrefix("-|EDENIED|EDENIED|…|EDENIED|EDENIED") || self.text(r.tree).hasPrefix("-|EDENIED|EDENIED|ok|EDENIED|EDENIED") },
                "\(text(r.tree)) \(r.error ?? "")")
        #expect(r.caps.grantedIDs["frigate"] == nil)
    }

    @Test func frigateEventsAreFilteredAndStripped() {
        let e = IntegrationProfiles.frigateEvent(["id": "1.0-a", "camera": "door", "start_time": 5, "label": "person\u{202E}", "thumbnail": "AAAA",
                                                  "sub_label": ["Anna", 0.9], "zones": ["porch"], "has_clip": true], cameras: ["door"])
        #expect(e?["thumbnail"] == nil && e?["label"]?.string == "person" && e?["has_snapshot"]?.bool == false)
        #expect(e?["sub_label"] == ["Anna", 0.9])
        #expect(IntegrationProfiles.frigateEvent(["id": "1.0-a", "camera": "yard", "start_time": 5], cameras: ["door"]) == nil)
        #expect(IntegrationProfiles.frigateEvent(["id": "../x", "camera": "door", "start_time": 5], cameras: ["door"]) == nil)
    }
}

extension PluginCapabilityTests {
    @Test func weatherRadarPermission() {
        let p: JSON = ["entities": ["fromConfig": true], "weatherRadar": true]
        #expect(PluginCapabilities(manifest: manifest(p), config: [:]).weatherRadar)
        #expect(!PluginCapabilities(manifest: manifest(["entities": ["fromConfig": true]]), config: [:]).weatherRadar)
        #expect(PluginPermissions.items(p).contains(.weatherRadar))
        // Turning it on in an update is new: re-consent.
        #expect(!PluginPermissions.isSubset(p, of: ["entities": ["fromConfig": true]], grantedProfiles: [:]))
    }
}
