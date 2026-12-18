import Foundation
import Testing
@testable import HANative

/// SDK 0.2 request kinds (history, statistics, logbook, forecast, calendar, action, areas) against `MockBackend`:
/// allowed reads work, unreadable entities and missing manifest flags are `EDENIED`, like in @homatic/testing.
extension PluginRuntimeTests {
    static let dataStates: [String: JSON] = [
        "sensor.temp": state("21.5", ["friendly_name": "Living room", "unit_of_measurement": "°C"]),
        "light.desk": state("off", ["friendly_name": "Desk lamp"]),
        "lock.front": state("locked", ["friendly_name": "Front door"]),
        "weather.home": state("sunny", ["friendly_name": "Home", "temperature": 8]),
        "calendar.family": state("off", ["friendly_name": "Family"]),
    ]

    static let dataBody = """
        var c = sdk.useConfig(), st = R.useState('-'), run = sdk.useAction();
        var hi = sdk.useHistory(c.entity, { start: Date.UTC(2026, 11, 1, 3, 0), end: Date.UTC(2026, 11, 1, 9, 0), maxPoints: 10 });
        var no = sdk.useHistory('lock.front', { hours: 1 });
        var sts = sdk.useStatistics(c.entity, { period: 'hour', hours: 3 });
        var lb = sdk.useLogbook(c.entity, { hours: 24 });
        var cal = sdk.useCalendarEvents('calendar.family', { days: 7 });
        var fc = sdk.useForecast('weather.home', 'daily');
        var ar = sdk.useAreas();
        var code = function (p) { return p.then(function () { return 'ok'; }, function (e) { return e.code; }); };
        R.useEffect(function () {
          Promise.all([
            code(run({ action: 'url', url_path: 'https://x.y' })),
            code(run({ action: 'toggle' }, 'light.desk')),
            code(run({ action: 'toggle' }, 'lock.front')),
            code(run({ action: 'navigate', navigation_path: 'https://evil' })),
            code(run({ action: 'perform-action', perform_action: 'light.toggle', target: { entity_id: 'light.desk' } })),
          ]).then(function (r) { st[1](r.join(',')); });
        }, []);
        var n = function (s) { return s.error ? s.error.code : s.data ? (Array.isArray(s.data) ? s.data.length : Object.keys(s.data).map(function (k) { return s.data[k].length; }).join('+')) : '-'; };
        return h(sdk.Text, null, ['h=' + n(hi), 'no=' + n(no), 's=' + n(sts), 'l=' + n(lb), 'c=' + n(cal),
          'f=' + (fc.error ? fc.error.code : fc.forecast ? fc.forecast.length : '-'), 'a=' + (ar.data ? ar.data.areas.length : ar.error ? ar.error.code : '-'), st[0]].join(' '));
        """

    @Test func dataRequestsFollowPermissions() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend(states: Self.dataStates)
        let s = await connectedStore(mock)
        _ = try #require(run(s, "datahooks", Self.dataBody, perms: [
            "entities": ["fromConfig": true, "configKeys": ["entity", "calendar", "weather", "light"], "sensitiveDomains": ["calendar"]],
            "services": ["light.toggle"], "history": true,
        ]))
        let r = try #require(mount(s, ["type": "custom:datahooks-card", "entity": "sensor.temp", "calendar": "calendar.family",
                                       "weather": "weather.home", "light": "light.desk"]))
        let dashboard = DashboardContext()
        r.dashboard = dashboard
        #expect(await waitUntil(timeout: 8) {
            let t = self.text(r.tree)
            return t.contains("h=") && !t.contains("=-") && !t.hasSuffix(" -")
        }, "\(text(r.tree)) \(r.error ?? "")")
        let t = text(r.tree)
        #expect(t.contains("h=10 "), "\(t)")            // downsampled to maxPoints
        #expect(t.contains("no=EDENIED"), "\(t)")       // lock not readable
        #expect(t.contains("c=4 "), "\(t)")             // the mock week
        #expect(t.contains("f=7 "), "\(t)")             // first forecast right after subscribing
        #expect(t.hasSuffix("EDENIED,ok,EDENIED,EINVALID,ok"), "\(t)")
        #expect(await waitUntil { mock.calls.filter { $0.hasPrefix("light.toggle") }.count == 2 }, "\(mock.calls)")
        #expect(r.subscriptionCountForTests == 1)
        withExtendedLifetime(dashboard) {}
    }

    @Test func dataRequestsNeedTheirFlags() async throws {
        PluginRuntime.shared.resetForTests()
        let mock = MockBackend(states: Self.dataStates)
        let s = await connectedStore(mock)
        // No `history`, calendar not a granted sensitive domain (the config scan drops it), no services.
        _ = try #require(run(s, "noflags", Self.dataBody, perms: ["entities": ["fromConfig": true, "configKeys": ["entity", "calendar", "weather", "light"]]]))
        let r = try #require(mount(s, ["type": "custom:noflags-card", "entity": "sensor.temp", "calendar": "calendar.family", "weather": "weather.home",
                                       "light": "light.desk"]))
        let dashboard = DashboardContext()
        r.dashboard = dashboard
        #expect(await waitUntil(timeout: 8) { self.text(r.tree).contains("c=EDENIED") && !self.text(r.tree).hasSuffix(" -") },
                "\(text(r.tree)) \(r.error ?? "")")
        let t = text(r.tree)
        #expect(t.contains("h=EDENIED") && t.contains("s=EDENIED") && t.contains("l=EDENIED"), "\(t)")
        #expect(t.hasSuffix("EDENIED,EDENIED,EDENIED,EINVALID,EDENIED"), "\(t)")
        #expect(!mock.calls.contains { $0.hasPrefix("light.toggle") })
        withExtendedLifetime(dashboard) {}
    }

    @Test func profileServiceConstraints() {
        let allowed: Set<String> = ["alarm_control_panel.home", "vacuum.robi", "light.a"]
        #expect(IntegrationProfiles.checkService("alarmo.arm", data: ["entity_id": ["alarm_control_panel.home"], "mode": "away", "code": "1234"], allowed: allowed) == nil)
        #expect(IntegrationProfiles.checkService("alarmo.arm", data: ["entity_id": ["alarm_control_panel.home"], "mode": "party"], allowed: allowed) != nil)
        #expect(IntegrationProfiles.checkService("alarmo.arm", data: ["entity_id": ["light.a"]], allowed: allowed) != nil)
        #expect(IntegrationProfiles.checkService("xiaomi_miio.vacuum_clean_zone", data: ["entity_id": "vacuum.robi", "zone": [[1, 2, 3, 4]], "repeats": 1], allowed: allowed) == nil)
        #expect(IntegrationProfiles.checkService("xiaomi_miio.vacuum_clean_zone", data: ["entity_id": "vacuum.robi", "zone": [[1, 2, 3, 4]], "repeats": 9], allowed: allowed) != nil)
        #expect(IntegrationProfiles.checkService("dreame_vacuum.vacuum_goto", data: ["entity_id": "vacuum.robi", "x": 1.5, "y": 2], allowed: allowed) != nil)
        #expect(IntegrationProfiles.checkService("light.toggle", data: ["entity_id": "light.a"], allowed: allowed) == nil) // unconstrained
    }
}

extension PluginCapabilityTests {
    @Test func domainGrantsAndCalendarSensitivity() {
        let p: JSON = ["entities": ["fromConfig": true, "domains": [["domain": "sensor", "deviceClass": "battery"], ["domain": "lock"]],
                                    "configKeys": ["entity"]], "history": true]
        let classes = ["sensor.phone": "battery", "sensor.temp": "temperature"]
        let c = PluginCapabilities(manifest: manifest(p), config: ["entity": "calendar.family"], deviceClass: { classes[$0] },
                                   allEntities: ["sensor.phone", "sensor.temp", "lock.front"])
        #expect(c.canRead("sensor.phone") && !c.canRead("sensor.temp"))
        #expect(!c.canRead("lock.front"))           // sensitive domains can't be granted by domain
        #expect(!c.canRead("calendar.family"))      // calendar is sensitive now: dropped from the config scan
        #expect(c.history)
        #expect(PluginPermissions.items(p).contains(.history) && PluginPermissions.items(p).contains(.domain("sensor", "battery")))
        #expect(!PluginPermissions.items(p).contains(.domain("lock", nil)))
        let withCal = PluginCapabilities(manifest: manifest(["entities": ["fromConfig": true, "sensitiveDomains": ["calendar"]]]),
                                         config: ["entity": "calendar.family"])
        #expect(withCal.canRead("calendar.family") && withCal.sensitive.contains("calendar.family"))
        // History is a new permission: an update asking for it needs consent.
        #expect(!PluginPermissions.isSubset(p, of: ["entities": p["entities"]!], grantedProfiles: [:]))
    }
}
