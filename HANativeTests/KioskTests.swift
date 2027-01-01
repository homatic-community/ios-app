import Foundation
import LocalAuthentication
import Testing
@testable import HANative

@MainActor
private final class FakeAuth: KioskAuthenticating {
    var available = true
    var biometry: LABiometryType = .faceID
    var answer = true
    private(set) var asked = 0
    func unlock(reason _: String) async -> Bool { asked += 1; return answer }
}

@MainActor
private final class FakeDevice: KioskDevice {
    var brightness: CGFloat = 0.8
    var idleTimerDisabled = false
    var isCharging = false
    var batteryLevel: Float = 0.42
}

@MainActor
private final class FakeClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ s: TimeInterval) { now += s }
}

/// Kiosk mode: the idle state machine, the unlock, the start dashboard, HA's commands and sensors.
@MainActor @Suite struct KioskTests {
    private func make(_ config: KioskController.Config = .init(enabled: true, idleReturn: 120, dimAfter: 300)) ->
        (KioskController, FakeAuth, FakeDevice, FakeClock) {
        let auth = FakeAuth(), device = FakeDevice(), clock = FakeClock()
        let k = KioskController(auth: auth, device: device, clock: { clock.now })
        k.config = config
        return (k, auth, device, clock)
    }

    @Test func idleResetThenDim() {
        let (k, _, device, clock) = make()
        #expect(!k.chromeVisible) // launched in kiosk mode: locked
        k.activity()
        clock.advance(119); k.tick()
        #expect(k.resetEpoch == 0)
        clock.advance(1); k.tick()
        #expect(k.resetEpoch == 1)
        clock.advance(60); k.tick()
        #expect(k.resetEpoch == 1) // once per idle stretch
        #expect(!k.dimmed)
        clock.advance(120); k.tick()
        #expect(k.dimmed)
        #expect(device.brightness == 0.05)
        // The first touch only wakes, and puts the brightness back.
        k.activity()
        #expect(!k.dimmed)
        #expect(device.brightness == 0.8)
    }

    @Test func offTimersNeverFire() {
        let (k, _, _, clock) = make(.init(enabled: true, idleReturn: nil, dimAfter: nil))
        k.activity()
        clock.advance(86_400); k.tick()
        #expect(k.resetEpoch == 0)
        #expect(!k.dimmed)
    }

    @Test func disabledDoesNothing() {
        let (k, _, device, clock) = make(.init(enabled: false, idleReturn: 60, dimAfter: 60))
        k.activity()
        clock.advance(600); k.tick()
        #expect(!k.dimmed && k.resetEpoch == 0)
        #expect(!device.idleTimerDisabled)
    }

    @Test func unlockShowsTheTabBar() async {
        let (k, auth, _, clock) = make()
        await k.requestChrome()
        #expect(auth.asked == 1)
        #expect(k.chromeVisible)
        // The next idle reset locks it again.
        clock.advance(120); k.tick()
        #expect(!k.chromeVisible)
    }

    @Test func failedUnlockKeepsItHidden() async {
        let (k, auth, _, _) = make()
        auth.answer = false
        await k.requestChrome()
        #expect(!k.chromeVisible)
        #expect(!(await k.confirm()))
    }

    @Test func noAuthOrNoPasscodeOpensDirectly() async {
        let (k, auth, _, _) = make(.init(enabled: true, requireAuth: false))
        await k.requestChrome()
        #expect(k.chromeVisible && auth.asked == 0)
        let (k2, auth2, _, _) = make()
        auth2.available = false
        await k2.requestChrome()
        #expect(k2.chromeVisible && auth2.asked == 0)
        #expect(!k2.authAvailable)
    }

    @Test func leavingTheKioskDashboardAsksForTheUnlock() async {
        let (k, auth, _, _) = make()
        #expect(await k.allowLeave())
        #expect(auth.asked == 1 && k.chromeVisible)
        // Unlocked: free, no second prompt.
        #expect(await k.allowLeave())
        #expect(auth.asked == 1)
    }

    @Test func failedUnlockStaysOnTheKioskDashboard() async {
        let (k, auth, _, _) = make()
        auth.answer = false
        #expect(!(await k.allowLeave()))
        #expect(!k.chromeVisible)
    }

    @Test func withoutTheUnlockLeavingDoesNothing() async {
        let (k, auth, _, _) = make(.init(enabled: true, requireAuth: false))
        #expect(!(await k.allowLeave()))
        #expect(!k.chromeVisible && auth.asked == 0)
        let (k2, auth2, _, _) = make()
        auth2.available = false
        #expect(!(await k2.allowLeave()))
        #expect(!k2.chromeVisible && auth2.asked == 0)
        // Kiosk mode off: nothing to guard.
        let (k3, auth3, _, _) = make(.init(enabled: false))
        #expect(await k3.allowLeave())
        #expect(auth3.asked == 0)
    }

    @Test func turningOnLaterKeepsTheSettingsOpen() {
        let (k, _, _, _) = make(.init(enabled: false))
        k.config.enabled = true
        #expect(k.chromeVisible) // the user is in the kiosk settings
        k.hideChrome()
        #expect(!k.chromeVisible && k.resetEpoch == 1)
        k.config.enabled = false
        #expect(!k.hidesChrome)
    }

    @Test func keepAwake() {
        let (k, _, device, _) = make()
        #expect(device.idleTimerDisabled)
        k.config.keepAwake = .charging
        #expect(!device.idleTimerDisabled)
        device.isCharging = true
        k.updateIdleTimer()
        #expect(device.idleTimerDisabled)
        k.config.enabled = false
        #expect(!device.idleTimerDisabled)
    }

    /// The settings' Start button: works as a preview with kiosk mode off, a touch wakes it.
    @Test func previewWithKioskOff() {
        let (k, _, device, _) = make(.init(enabled: false))
        k.dim()
        #expect(!k.dimmed)
        k.dim(preview: true)
        #expect(k.dimmed && device.brightness == 0.05)
        k.activity()
        #expect(!k.dimmed && device.brightness == 0.8)
    }

    /// A wall tablet wakes to its own brightness (the settings' default 100 %), not to the one from before the screen
    /// saver; leaving the app still puts the old one back for the rest of the system.
    @Test func wakeBrightness() {
        let (k, _, device, _) = make(.init(enabled: true, idleReturn: 120, dimAfter: 300, wakeBrightness: 1))
        k.dim()
        #expect(device.brightness == 0.05)
        k.activity()
        #expect(device.brightness == 1)
        device.brightness = 0.6
        k.dim()
        k.backgrounded()
        #expect(device.brightness == 0.6)
    }

    @Test func backgroundRestoresBrightness() {
        let (k, _, device, _) = make()
        k.dim()
        #expect(device.brightness == 0.05)
        k.backgrounded()
        #expect(device.brightness == 0.8 && !k.dimmed)
    }

    @Test func commands() {
        let (k, _, _, _) = make()
        var screen: [Bool] = []
        k.onScreenChange = { screen.append($0) }
        k.handle(.sleep)
        #expect(k.dimmed)
        k.handle(.wake)
        #expect(!k.dimmed)
        k.handle(.open(.init(entityID: "camera.kapu")))
        #expect(k.pendingOpen?.entityID == "camera.kapu")
        #expect(screen == [false, true])
    }

    @Test func configFromSettings() {
        let c = KioskController.Config.make(enabled: true, idleReturn: 2, dimAfter: 0, dimBrightness: 0.9,
                                            keepAwake: "charging", requireAuth: false)
        #expect(c.idleReturn == 120 && c.dimAfter == nil)
        #expect(c.dimBrightness == 0.3)
        #expect(c.keepAwake == .charging && !c.requireAuth)
        #expect(c.wakeBrightness == 1) // default 100 %
        #expect(KioskController.Config.make(enabled: true, idleReturn: 2, dimAfter: 1, dimBrightness: 0, wakeBrightness: -1,
                                            keepAwake: "always", requireAuth: true).wakeBrightness == nil)
        #expect(KioskController.Config.make(enabled: true, idleReturn: 2, dimAfter: 1, dimBrightness: 0, wakeBrightness: 0.01,
                                            keepAwake: "always", requireAuth: true).wakeBrightness == 0.1)
        #expect(KioskController.Config.make(enabled: true, idleReturn: 5, dimAfter: 1, dimBrightness: 0, keepAwake: "?",
                                            requireAuth: true, unit: 1).idleReturn == 5)
    }

    @Test func startDashboard() {
        let a = DashboardInfo(urlPath: nil, title: "Otthon", icon: nil)
        let b = DashboardInfo(urlPath: "energia", title: "Energia", icon: nil)
        let c = DashboardInfo(urlPath: "fal", title: "Fal", icon: nil, showInSidebar: false)
        #expect(KioskSettings.dashboard(saved: "", tabs: [a, b], all: [a, b, c]) == a)
        #expect(KioskSettings.dashboard(saved: "fal", tabs: [a, b], all: [a, b, c]) == c)
        #expect(KioskSettings.dashboard(saved: "torolt", tabs: [a, b], all: [a, b, c]) == a)
        // Not a tab: it gets one, first.
        #expect(KioskSettings.tabs([a, b], kiosk: c) == [c, a, b])
        #expect(KioskSettings.tabs([a, b], kiosk: b) == [a, b])
        #expect(KioskSettings.tabs([a, b], kiosk: nil) == [a, b])
    }

    @Test func parseCommands() {
        #expect(KioskCommand(message: "command_kiosk_wake", data: nil) == .wake)
        #expect(KioskCommand(message: "command_kiosk_sleep", data: nil) == .sleep)
        #expect(KioskCommand(message: "command_kiosk_open", data: ["entity_id": "camera.kapu"])
                == .open(.init(entityID: "camera.kapu")))
        #expect(KioskCommand(message: "command_kiosk_open", data: ["dashboard": "energia"])
                == .open(.init(dashboard: "energia")))
        #expect(KioskCommand(message: "command_kiosk_open", data: nil) == nil)
        #expect(KioskCommand(message: "Valaki csenget", data: nil) == nil)
        #expect(KioskCommand(event: ["message": "command_kiosk_wake", "hass_confirm_id": "x"]) == .wake)
    }

    @Test func appDataAlwaysHasTheChannel() {
        #expect(PushManager.appData(token: nil) == ["push_websocket_channel": true])
        let d = PushManager.appData(token: "prod:00")
        #expect(d["push_websocket_channel"] == true)
        #expect(d["push_token"]?.string == "prod:00")
        #expect(d["push_url"]?.string == PushRegistration.pushURL)
    }

    @Test func sensors() {
        #expect(KioskSensors.screen(awake: false)["state"] == false)
        let b = KioskSensors.battery(level: 0.42, charging: true)
        #expect(b.map { $0["unique_id"]?.string } == ["battery_level", "battery_state"])
        #expect(b[0]["state"]?.int == 42)
        #expect(b[0]["icon"]?.string == "mdi:battery-charging-40")
        #expect(KioskSensors.battery(level: -1, charging: false).count == 1) // simulator: no level
        let u = KioskSensors.update(b)
        #expect(u["type"]?.string == "update_sensor_states")
        #expect(u["data"]?[0]?["device_class"] == nil) // only what update accepts
        #expect(u["data"]?[0]?["state"]?.int == 42)
        #expect(KioskSensors.register(b[0])["type"]?.string == "register_sensor")
    }

    @Test func statusLineFromTheHeader() {
        let md: JSON = ["type": "markdown", "text_only": true, "content": "{{ states('sensor.kint') }} °C kint"]
        #expect(KioskSettings.statusTemplate(["views": [["header": ["card": md]]]]) == "{{ states('sensor.kint') }} °C kint")
        // The first non-subview view counts; other header cards or none: no status line.
        #expect(KioskSettings.statusTemplate(["views": [["subview": true, "header": ["card": ["type": "markdown", "content": "x"]]],
                                                        ["header": ["card": md]]]]) == "{{ states('sensor.kint') }} °C kint")
        #expect(KioskSettings.statusTemplate(["views": [["header": ["card": ["type": "tile", "entity": "light.x"]]]]]) == nil)
        #expect(KioskSettings.statusTemplate(["views": [["header": ["card": ["type": "markdown", "content": "  "]]]]]) == nil)
        #expect(KioskSettings.statusTemplate(["views": [[:]]]) == nil)
        #expect(KioskSettings.statusTemplate(nil) == nil)
        #expect(KioskSettings.statusLine("## 5 °C kint · 1 lámpa ég") == "5 °C kint · 1 lámpa ég")
        #expect(KioskSettings.statusLine("Jó estét!\n\n**kapuk zárva** 🔒\n") == "Jó estét! · **kapuk zárva** 🔒")
    }

    @Test func dashboardEntitiesInLayoutOrder() {
        let config: JSON = ["views": [
            ["badges": [["type": "entity", "entity": "person.anna"]], "sections": [
                ["cards": [["type": "heading", "heading": "Bejárat"],
                           ["type": "tile", "entity": "lock.kapu"],
                           ["type": "entities", "entities": ["sensor.kint", ["entity": "light.terasz"], "lock.kapu"]],
                           ["type": "markdown", "content": "x", "entity": "{{ config.entity }}"]]],
            ]],
            ["cards": [["type": "tile", "entity": "camera.bejarat"]]],
        ]]
        #expect(KioskSettings.dashboardEntities(config) == ["person.anna", "lock.kapu", "sensor.kint", "light.terasz", "camera.bejarat"])
        #expect(KioskSettings.dashboardEntities(nil) == [])
    }

    @Test func entityNameWithoutDevice() {
        #expect(KioskSettings.entityName("Nappali Shelly Hőmérséklet", device: "Nappali Shelly") == "Hőmérséklet")
        #expect(KioskSettings.entityName("Kapu – Akkumulátor", device: "Kapu") == "Akkumulátor")
        #expect(KioskSettings.entityName("nappali shelly páratartalom", device: "Nappali Shelly") == "páratartalom")
        #expect(KioskSettings.entityName("Tolókapu", device: "Tolókapu") == "Tolókapu") // nothing left: the full name
        #expect(KioskSettings.entityName("Kinti hőmérséklet", device: "Időjárás") == "Kinti hőmérséklet")
        #expect(KioskSettings.entityName("Kinti hőmérséklet", device: nil) == "Kinti hőmérséklet")
    }

    @Test func screensaverEntities() {
        #expect(KioskSettings.entities("") == [])
        #expect(KioskSettings.entities("a.x\n\nb.y") == ["a.x", "b.y"])
        #expect(KioskSettings.entities((1...12).map { "s.e\($0)" }.joined(separator: "\n")).count == KioskSettings.maxEntities)
        let names = ["light.nappali": "Nappali lámpa", "sensor.kint": "Kinti hőmérséklet", "lock.kapu": "Kapu"]
        let all = Array(names.keys)
        #expect(KioskEntitiesView.matches("", ids: all, chosen: ["lock.kapu"], name: { names[$0]! })
                == ["sensor.kint", "light.nappali"]) // by name: Kinti, Nappali
        #expect(KioskEntitiesView.matches("homerseklet", ids: all, chosen: [], name: { names[$0]! }) == ["sensor.kint"])
        #expect(KioskEntitiesView.matches("light.", ids: all, chosen: [], name: { names[$0]! }) == ["light.nappali"])
        // The device's name still finds it, though only the entity's own name is shown.
        #expect(KioskEntitiesView.matches("shelly", ids: ["sensor.t"], chosen: [], name: { _ in "Hőmérséklet" },
                                          fullName: { _ in "Nappali Shelly Hőmérséklet" }) == ["sensor.t"])
    }

    /// HA's local push channel on the mock: subscribed on connect, a command wakes the screen and is confirmed.
    @Test func channelWakesAndConfirms() async throws {
        let mock = MockBackend()
        let store = HAStore(mock: mock)
        let link = KioskLink()
        let (k, _, _, _) = make()
        k.dim()
        store.start()
        for _ in 0..<100 where store.epoch == 0 { try await Task.sleep(for: .milliseconds(20)) }
        await link.connected(store, k)
        #expect(mock.pushChannelCount == 1)
        #expect(mock.sendPushNotification("command_kiosk_wake", confirmID: "c1"))
        #expect(!k.dimmed)
        for _ in 0..<50 where mock.pushConfirmations.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(mock.pushConfirmations == ["c1"])
        // A reconnect: subscribed again on the new socket, still one.
        store.connection.restart()
        await link.connected(store, k)
        #expect(mock.pushChannelCount == 1)
        // Kiosk off: the channel goes.
        link.stop(k)
        #expect(mock.pushChannelCount == 0)
        #expect(!mock.sendPushNotification("command_kiosk_wake"))
    }

    /// Right after an HA restart the channel is refused (`mobile_app` not loaded yet): tried again until it is up.
    @Test func channelRetriedWhileHAStarts() async throws {
        let saved = KioskLink.retryDelays
        KioskLink.retryDelays = Array(repeating: .milliseconds(10), count: 5)
        defer { KioskLink.retryDelays = saved }
        let mock = MockBackend()
        let store = HAStore(mock: mock)
        let link = KioskLink()
        let (k, _, _, _) = make()
        k.dim()
        store.start()
        for _ in 0..<100 where store.epoch == 0 { try await Task.sleep(for: .milliseconds(20)) }
        mock.rejectPushChannels = 2
        await link.connected(store, k)
        #expect(mock.rejectPushChannels == 0)
        #expect(mock.pushChannelCount == 1)
        #expect(mock.sendPushNotification("command_kiosk_wake"))
        #expect(!k.dimmed)
        link.stop(k)
    }

    /// Signed in as another HA user since the registration was made: HA refuses the channel, a new one is made.
    @Test func channelRefusedToAnotherUserRegistersAnew() async throws {
        let saved = KioskLink.retryDelays
        KioskLink.retryDelays = Array(repeating: .milliseconds(10), count: 5)
        defer { KioskLink.retryDelays = saved }
        let mock = MockBackend()
        let store = HAStore(mock: mock)
        let link = KioskLink()
        let (k, _, _, _) = make()
        k.dim()
        store.start()
        for _ in 0..<100 where store.epoch == 0 { try await Task.sleep(for: .milliseconds(20)) }
        mock.pushChannelRejection = .unauthorized("User not linked to this webhook ID")
        mock.rejectPushChannels = 1
        await link.connected(store, k)
        #expect(mock.pushChannelCount == 1)
        #expect(mock.sendPushNotification("command_kiosk_wake"))
        #expect(!k.dimmed)
        // Deleted in HA (its webhook still answers 200, only the channel says so): registered anew as well.
        k.dim()
        store.connection.restart()
        mock.pushChannelRejection = .notFound("Webhook ID not found")
        mock.rejectPushChannels = 1
        await link.connected(store, k)
        #expect(mock.rejectPushChannels == 0)
        #expect(mock.pushChannelCount == 1)
        #expect(mock.sendPushNotification("command_kiosk_wake"))
        #expect(!k.dimmed)
        link.stop(k)
    }

    @Test func registrationOwner() throws {
        let r = PushRegistration(webhookID: "w", pushToken: nil, service: "s", userID: "isti")
        #expect(r.belongs(to: "isti"))
        #expect(!r.belongs(to: "kiosk"))
        #expect(r.belongs(to: nil))
        // Made before the owner was kept: decodes without it, and can't be told apart.
        let old = try JSONDecoder().decode(PushRegistration.self, from: Data(#"{"webhookID":"w","service":"s"}"#.utf8))
        #expect(old.userID == nil)
        #expect(old.belongs(to: "kiosk"))
    }
}
