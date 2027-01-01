import LocalAuthentication
import SwiftUI
import UIKit
import UserNotifications
import os

/// Kiosk mode (a wall-mounted iPad): one dashboard, no tab bar, kept awake, back to the start after a while, dimmed
/// later. A device setting (UserDefaults only), like `DashboardOrder` – nothing changes in HA.
enum KioskSettings {
    static let enabledKey = "kiosk_enabled"
    /// Dashboard id; empty: the first tab.
    static let dashboardKey = "kiosk_dashboard"
    /// Minutes without a touch until it goes back to the start dashboard; 0 = never.
    static let idleReturnKey = "kiosk_idle_return"
    /// Minutes without a touch until the screen saver; 0 = never.
    static let dimAfterKey = "kiosk_dim_after"
    /// Screen brightness under the screen saver (0…0.3).
    static let dimBrightnessKey = "kiosk_dim_brightness"
    /// Screen brightness when the screen saver ends (0.1…1); negative: the brightness from before it.
    static let wakeBrightnessKey = "kiosk_wake_brightness"
    static let clockKey = "kiosk_clock"
    /// The start dashboard's header text (its first view's `header` markdown, templates live) under the clock.
    static let statusLineKey = "kiosk_status_line"
    /// Entities on the screen saver, newline-separated ids in their order.
    static let entitiesKey = "kiosk_entities"
    static let maxEntities = 8
    static let hideStatusBarKey = "kiosk_hide_status_bar"
    static let keepAwakeKey = "kiosk_keep_awake"
    /// Face ID / Touch ID / the device passcode before the tab bar comes back.
    static let requireAuthKey = "kiosk_require_auth"

    static let defaultIdleReturn = 2
    static let defaultDimAfter = 5
    static let defaultDimBrightness = 0.05
    static let defaultWakeBrightness = 1.0
    /// −1: as before the screen saver.
    static let wakeBrightnessChoices = [-1.0, 0.25, 0.5, 0.75, 1.0]
    static let idleReturnChoices = [0, 1, 2, 5, 10]
    static let dimChoices = [0, 1, 5, 15, 30]

    enum KeepAwake: String, CaseIterable, Identifiable {
        case always, charging
        var id: String { rawValue }
        var title: String {
            switch self {
            case .always: return String(localized: "Always")
            case .charging: return String(localized: "Only while charging")
            }
        }
    }

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    static func entities(_ raw: String) -> [String] {
        Array(raw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }.prefix(maxEntities))
    }

    /// The dashboard's status line: its first (non-subview) view's header card, if that is a markdown card – the
    /// template source, rendered live like the card does.
    static func statusTemplate(_ config: JSON?) -> String? {
        guard let view = config?["views"]?.array?.first(where: { $0["subview"]?.bool != true }),
              let card = view["header"]?["card"], card["type"]?.string == "markdown",
              let content = card["content"]?.string, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return content
    }

    /// The entities a dashboard's cards name (`entity`, `entities` – plain ids or `{entity: …}`), first seen first:
    /// what the user already picked for that wall, so the screen saver's picker starts with them.
    static func dashboardEntities(_ config: JSON?) -> [String] {
        var out: [String] = [], seen: Set<String> = []
        func add(_ id: String?) {
            guard let id, id.split(separator: ".").count == 2, !id.contains("{"), seen.insert(id).inserted else { return }
            out.append(id)
        }
        func walk(_ j: JSON) {
            if let o = j.object {
                add(o["entity"]?.string)
                for e in o["entities"]?.array ?? [] { add(e.string ?? e["entity"]?.string) }
                // Sorted keys: the same order on every run (cards / sections / views are arrays, so the layout order stays).
                for k in o.keys.sorted() where k != "entity" && k != "entities" { walk(o[k]!) }
            } else if let a = j.array {
                a.forEach(walk)
            }
        }
        if let config { walk(config) }
        return out
    }

    /// The entity's own name: its friendly name without the device's name in front ("Nappali Shelly Hőmérséklet" →
    /// "Hőmérséklet"); the full name when nothing would be left or it doesn't start with the device's.
    static func entityName(_ full: String, device: String?) -> String {
        guard let dev = device?.trimmingCharacters(in: .whitespaces), !dev.isEmpty, full.count > dev.count,
              full.lowercased().hasPrefix(dev.lowercased()) else { return full }
        let short = full.dropFirst(dev.count).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "-–:·")))
        return short.isEmpty ? full : short
    }

    /// Device id → its name (the user's, else the integration's), for `entityName`.
    @MainActor static func deviceNames(_ store: HAStore) async -> [String: String] {
        let rows = (try? await store.connection.command(["type": "config/device_registry/list"]))?.array ?? []
        return Dictionary(rows.compactMap { d -> (String, String)? in
            guard let id = d["id"]?.string, let n = d["name_by_user"]?.string ?? d["name"]?.string, !n.isEmpty else { return nil }
            return (id, n)
        }, uniquingKeysWith: { a, _ in a })
    }

    /// A rendered header as one line: heading marks dropped, lines joined; inline markdown (bold…) stays.
    static func statusLine(_ rendered: String) -> String {
        rendered.split(whereSeparator: \.isNewline)
            .map { $0.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// The kiosk's start dashboard: the chosen one while it exists, else the first tab.
    static func dashboard(saved: String, tabs: [DashboardInfo], all: [DashboardInfo]) -> DashboardInfo? {
        all.first { $0.id == saved && !saved.isEmpty } ?? tabs.first
    }

    /// The tab bar in kiosk mode: the start dashboard always gets a tab (first, if it isn't one already), so the
    /// kiosk never shows it pushed under Profile.
    static func tabs(_ tabs: [DashboardInfo], kiosk: DashboardInfo?) -> [DashboardInfo] {
        guard let kiosk, !tabs.contains(kiosk) else { return tabs }
        return Array(([kiosk] + tabs).prefix(RootView.maxDashboardTabs))
    }
}

extension EnvironmentValues {
    /// `KioskController.resetEpoch`: dashboards close their sheets and go back to their first view when it changes.
    @Entry var kioskResetEpoch = 0
    /// Device id → name (`KioskSettings.deviceNames`): the screen saver's tiles cut it from entity names.
    @Entry var kioskDeviceNames: [String: String] = [:]
}

// MARK: - Unlock

/// The system's own unlock UI (Face ID / Touch ID, else the device passcode) – the app keeps no PIN of its own.
@MainActor
protocol KioskAuthenticating {
    /// A passcode is set on the device (without one there is nothing to lock with).
    var available: Bool { get }
    /// Face ID / Touch ID / none (passcode only), for the settings' wording.
    var biometry: LABiometryType { get }
    func unlock(reason: String) async -> Bool
}

struct KioskAuth: KioskAuthenticating {
    var available: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    var biometry: LABiometryType {
        let c = LAContext()
        _ = c.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        return c.biometryType
    }

    /// Biometrics, falling back to the passcode; wrong attempts are rate-limited by iOS itself.
    func unlock(reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }
}

// MARK: - Device

/// What kiosk mode changes on the device: brightness, the idle timer, and the battery it watches.
@MainActor
protocol KioskDevice: AnyObject {
    var brightness: CGFloat { get set }
    var idleTimerDisabled: Bool { get set }
    var isCharging: Bool { get }
    /// 0…1; negative: unknown (simulator).
    var batteryLevel: Float { get }
}

@MainActor
final class SystemKioskDevice: KioskDevice {
    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
    }

    var brightness: CGFloat {
        get { screen?.brightness ?? 1 }
        set { screen?.brightness = newValue }
    }

    var idleTimerDisabled: Bool {
        get { UIApplication.shared.isIdleTimerDisabled }
        set { UIApplication.shared.isIdleTimerDisabled = newValue }
    }

    var isCharging: Bool { [.charging, .full].contains(UIDevice.current.batteryState) }
    var batteryLevel: Float { UIDevice.current.batteryLevel }
}

#if DEBUG
/// Stories: a fixed unlock and a device whose brightness / idle timer are left alone.
struct StoryKioskAuth: KioskAuthenticating {
    var available = true
    var biometry: LABiometryType = .faceID
    func unlock(reason _: String) async -> Bool { true }
}

@MainActor
final class StoryKioskDevice: KioskDevice {
    var brightness: CGFloat = 1
    var idleTimerDisabled = false
    var isCharging = true
    var batteryLevel: Float = 0.8
}
#endif

// MARK: - Controller

/// The kiosk's state: the hidden tab bar, idle → back to the start → dimmed, and the commands HA sends.
/// One instance, owned by `RootView`.
@MainActor @Observable
final class KioskController {
    struct Config: Equatable {
        var enabled = false
        var idleReturn: TimeInterval?
        var dimAfter: TimeInterval?
        var dimBrightness: CGFloat = 0.05
        /// nil: back to the brightness from before the screen saver.
        var wakeBrightness: CGFloat?
        var keepAwake: KioskSettings.KeepAwake = .always
        var requireAuth = true

        /// From the stored settings; `unit`: seconds per "minute" (a Debug run can shorten it, `HA_KIOSK_SECONDS`).
        static func make(enabled: Bool, idleReturn: Int, dimAfter: Int, dimBrightness: Double,
                         wakeBrightness: Double = KioskSettings.defaultWakeBrightness, keepAwake: String,
                         requireAuth: Bool, unit: TimeInterval = 60) -> Config {
            Config(enabled: enabled,
                   idleReturn: idleReturn > 0 ? TimeInterval(idleReturn) * unit : nil,
                   dimAfter: dimAfter > 0 ? TimeInterval(dimAfter) * unit : nil,
                   dimBrightness: CGFloat(min(0.3, max(0, dimBrightness))),
                   wakeBrightness: wakeBrightness < 0 ? nil : CGFloat(min(1, max(0.1, wakeBrightness))),
                   keepAwake: KioskSettings.KeepAwake(rawValue: keepAwake) ?? .always,
                   requireAuth: requireAuth)
        }
    }

    var config = Config() { didSet { configChanged(from: oldValue) } }
    /// The tab bar is up (unlocked); hidden again by the next idle reset or Profile → Back to kiosk mode.
    private(set) var chromeVisible = false
    private(set) var dimmed = false
    private(set) var lastActivity: Date
    /// Bumped on every idle reset: `RootView` and the dashboards go back to the start.
    private(set) var resetEpoch = 0
    /// HA asked to open an entity / dashboard (`command_kiosk_open`); `RootView` takes it and clears it.
    var pendingOpen: KioskCommand.Open?
    private(set) var authenticating = false

    /// Gets the screen sensor's state when it changes (`KioskSensors`).
    @ObservationIgnored var onScreenChange: ((Bool) -> Void)?
    /// The charging state changed.
    @ObservationIgnored var onBatteryChange: (() -> Void)?

    @ObservationIgnored private let auth: KioskAuthenticating
    @ObservationIgnored private let device: KioskDevice
    @ObservationIgnored private let clock: () -> Date
    /// Brightness before dimming, put back on waking.
    @ObservationIgnored private var savedBrightness: CGFloat?
    /// The idle reset already ran since the last touch.
    @ObservationIgnored private var returned = true
    @ObservationIgnored private var batteryObserver: NSObjectProtocol?
    @ObservationIgnored private var configured = false

    init(auth: KioskAuthenticating? = nil, device: KioskDevice? = nil, clock: @escaping () -> Date = Date.init) {
        self.auth = auth ?? KioskAuth()
        self.device = device ?? SystemKioskDevice()
        self.clock = clock
        lastActivity = clock()
    }

    var authAvailable: Bool { auth.available }
    var biometry: LABiometryType { auth.biometry }
    var isCharging: Bool { device.isCharging }
    var batteryLevel: Float { device.batteryLevel }
    /// Kiosk on and the tab bar hidden.
    var hidesChrome: Bool { config.enabled && !chromeVisible }

    /// Any touch anywhere (`KioskTouchLayer`): restarts the idle timers, and wakes a dimmed screen.
    func activity() {
        lastActivity = clock()
        returned = false
        if dimmed { wake() }
    }

    /// Every few seconds while kiosk mode is on (`run`): back to the start, then the screen saver.
    func tick() {
        guard config.enabled else { return }
        let idle = clock().timeIntervalSince(lastActivity)
        if let r = config.idleReturn, idle >= r, !returned {
            returned = true
            chromeVisible = false
            resetEpoch += 1
        }
        if let d = config.dimAfter, idle >= d, !dimmed { dim() }
    }

    /// The idle ticker: a 5 s in-app timer while kiosk mode is on (cancelled with the view's task).
    func run() async {
        while !Task.isCancelled {
            tick()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Two-finger tap: the tab bar, after Face ID / passcode if that's on. A device without a passcode can't
    /// authenticate – then it opens (whoever could remove the passcode has the whole device anyway).
    func requestChrome() async {
        guard config.enabled, !chromeVisible, !authenticating else { return }
        if config.requireAuth, auth.available {
            authenticating = true
            let ok = await auth.unlock(reason: String(localized: "Show the tab bar"))
            authenticating = false
            guard ok else {
                Telemetry.signal("Kiosk.authFailed")
                return
            }
        }
        Telemetry.signal("Kiosk.chromeUnlocked", ["auth": String(config.requireAuth && auth.available)])
        lastActivity = clock()
        returned = false
        chromeVisible = true
    }

    /// A card wants to leave the kiosk dashboard (another dashboard, an outside link): free while the tab bar is up;
    /// locked, only after Face ID / passcode – which also brings up the tab bar. Without the unlock set up (off, or no
    /// passcode) nothing happens: the kiosk stays where it is.
    func allowLeave() async -> Bool {
        guard hidesChrome else { return true }
        guard config.requireAuth, auth.available, !authenticating else { return false }
        authenticating = true
        let ok = await auth.unlock(reason: String(localized: "Leave the kiosk dashboard"))
        authenticating = false
        guard ok else {
            Telemetry.signal("Kiosk.authFailed")
            return false
        }
        Telemetry.signal("Kiosk.chromeUnlocked", ["auth": "true", "via": "leave"])
        lastActivity = clock()
        returned = false
        chromeVisible = true
        return true
    }

    /// Turning kiosk mode off (or the unlock off) in the settings asks for the same unlock.
    func confirm() async -> Bool {
        guard config.requireAuth, auth.available else { return true }
        return await auth.unlock(reason: String(localized: "Change kiosk mode"))
    }

    /// Profile → Back to kiosk mode.
    func hideChrome() {
        chromeVisible = false
        resetEpoch += 1
    }

    func wake() {
        lastActivity = clock()
        guard dimmed else { return }
        dimmed = false
        if let b = config.wakeBrightness ?? savedBrightness { device.brightness = b }
        savedBrightness = nil
        onScreenChange?(true)
    }

    /// The screen saver now (also `command_kiosk_sleep`, whatever the timer says). `preview`: the settings' Start
    /// button, also with kiosk mode off; a tap wakes it the same way.
    func dim(preview: Bool = false) {
        guard config.enabled || preview, !dimmed else { return }
        savedBrightness = device.brightness
        device.brightness = min(config.dimBrightness, savedBrightness ?? 1)
        dimmed = true
        onScreenChange?(false)
    }

    func handle(_ command: KioskCommand) {
        guard config.enabled else { return }
        switch command {
        case .wake: wake()
        case .sleep: dim()
        case .open(let o):
            wake()
            returned = false
            pendingOpen = o
        }
    }

    /// The app left the foreground: the brightness goes back (iOS keeps an app's brightness system-wide).
    func backgrounded() {
        if let b = savedBrightness { device.brightness = b }
        savedBrightness = nil
        if dimmed { dimmed = false; onScreenChange?(true) }
    }

    func foregrounded() {
        lastActivity = clock()
        updateIdleTimer()
    }

    /// The first `config` (at launch) starts locked; turning kiosk mode on later keeps the tab bar up (the user is
    /// in its settings) until the next idle reset or Back to kiosk mode.
    private func configChanged(from old: Config) {
        let first = !configured
        configured = true
        if !config.enabled {
            if old.enabled { backgrounded() }
            chromeVisible = false
        } else if !old.enabled {
            lastActivity = clock()
            returned = first
            chromeVisible = !first
        }
        if config.enabled != old.enabled { watchBattery(config.enabled) }
        updateIdleTimer()
    }

    /// The screen stays on in kiosk mode: always, or only while charging.
    func updateIdleTimer() {
        device.idleTimerDisabled = config.enabled && (config.keepAwake == .always || device.isCharging)
    }

    private func watchBattery(_ on: Bool) {
        if let batteryObserver { NotificationCenter.default.removeObserver(batteryObserver) }
        batteryObserver = nil
        guard on, device is SystemKioskDevice else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryObserver = NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateIdleTimer()
                self?.onBatteryChange?()
            }
        }
    }
}

// MARK: - Commands from HA

/// A `notify.mobile_app_<device>` message HA sends over the local push channel: `command_kiosk_wake`,
/// `command_kiosk_sleep`, `command_kiosk_open` (data: `entity_id` → its more-info, `dashboard` → that tab).
enum KioskCommand: Equatable {
    struct Open: Equatable {
        var entityID: String?
        var dashboard: String?
    }

    case wake, sleep, open(Open)

    init?(message: String?, data: JSON?) {
        switch message?.trimmingCharacters(in: .whitespaces) {
        case "command_kiosk_wake": self = .wake
        case "command_kiosk_sleep": self = .sleep
        case "command_kiosk_open":
            let o = Open(entityID: data?["entity_id"]?.string, dashboard: data?["dashboard"]?.string)
            guard o.entityID != nil || o.dashboard != nil else { return nil }
            self = .open(o)
        default: return nil
        }
    }

    /// The channel's event: the notification itself ({message, title, data, hass_confirm_id}).
    init?(event: JSON) {
        self.init(message: event["message"]?.string, data: event["data"])
    }
}

/// HA's local push channel for this device (`mobile_app/push_notification_channel`): HA sends `notify` messages
/// down the open socket instead of APNs while it is up – instant, local, no relay. Subscribed again after every
/// reconnect (`KioskLink`, per `store.epoch`). Kiosk commands go to `onCommand`; anything else becomes a local notification.
@MainActor
final class KioskChannel {
    let webhookID: String
    private let onCommand: (KioskCommand) -> Void
    private var subscription: Int?
    private weak var connection: HAConnection?
    private let log = Logger(subsystem: "com.istvanmakary.homatic", category: "kiosk")

    init(webhookID: String, onCommand: @escaping (KioskCommand) -> Void) {
        self.webhookID = webhookID
        self.onCommand = onCommand
    }

    static func subscribeMessage(webhookID: String) -> JSON {
        ["type": "mobile_app/push_notification_channel", "webhook_id": .string(webhookID), "support_confirm": true]
    }

    static func confirmMessage(webhookID: String, confirmID: String) -> JSON {
        ["type": "mobile_app/push_notification_confirm", "webhook_id": .string(webhookID), "confirm_id": .string(confirmID)]
    }

    var isSubscribed: Bool { subscription != nil }
    /// HA refused the channel: the registration was made for another user (signed in as someone else since), or it
    /// was deleted in HA – which nothing else tells, as a deleted webhook still answers 200.
    private(set) var refused = false

    /// A (re)connect: the new socket has no subscriptions (the old id means nothing on it).
    func connected(_ c: HAConnection) async {
        connection = c
        subscription = nil
        await subscribe()
    }

    /// Fails while HA is still starting (the socket is up before `mobile_app` is): `KioskLink` tries again.
    func subscribe() async {
        guard subscription == nil, let c = connection else { return }
        do {
            subscription = try await c.subscribe(Self.subscribeMessage(webhookID: webhookID)) { [weak self] ev in
                self?.received(ev)
            }
        } catch {
            switch error {
            case HAError.unauthorized, HAError.notFound: refused = true
            default: break
            }
            log.error("push channel failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stop() {
        if let subscription { connection?.unsubscribe(subscription) }
        subscription = nil
    }

    func received(_ event: JSON) {
        if let id = event["hass_confirm_id"]?.string, let c = connection {
            let msg = Self.confirmMessage(webhookID: webhookID, confirmID: id)
            Task { _ = try? await c.command(msg) }
        }
        if let cmd = KioskCommand(event: event) {
            onCommand(cmd)
        } else if event["data"]?["homatic_call"] == nil {
            // A doorbell call (an admin added this device to the doorbell automation): the open app rings by itself.
            Self.notify(event)
        }
    }

    /// Not a kiosk command: shown like a pushed one (in kiosk mode only in Notification Center, no banner).
    private static func notify(_ event: JSON) {
        guard let message = event["message"]?.string else { return }
        let content = UNMutableNotificationContent()
        if let t = event["title"]?.string { content.title = t }
        content.body = message
        if let data = event["data"], let raw = try? data.data(),
           let any = try? JSONSerialization.jsonObject(with: raw) {
            content.userInfo = ["homatic": any]
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

// MARK: - Sensors in HA

/// The tablet's state as `mobile_app` sensors: screen awake / asleep, battery level and charging state.
enum KioskSensors {
    static func screen(awake: Bool) -> JSON {
        ["type": "binary_sensor", "unique_id": "kiosk_screen", "name": "Kiosk screen", "state": .bool(awake),
         "icon": .string(awake ? "mdi:tablet-dashboard" : "mdi:tablet")]
    }

    /// nil: the level is unknown (simulator).
    static func battery(level: Float, charging: Bool) -> [JSON] {
        var out: [JSON] = []
        if level >= 0 {
            let pct = Int((level * 100).rounded())
            out.append(["type": "sensor", "unique_id": "battery_level", "name": "Battery level", "state": .number(Double(pct)),
                        "device_class": "battery", "unit_of_measurement": "%", "state_class": "measurement",
                        "entity_category": "diagnostic", "icon": .string(batteryIcon(pct, charging: charging))])
        }
        out.append(["type": "sensor", "unique_id": "battery_state", "name": "Battery state",
                    "state": .string(charging ? "Charging" : "Not Charging"), "entity_category": "diagnostic",
                    "icon": .string(charging ? "mdi:battery-charging" : "mdi:battery")])
        return out
    }

    static func batteryIcon(_ pct: Int, charging: Bool) -> String {
        let step = min(100, max(10, (pct + 5) / 10 * 10))
        if charging { return step == 100 ? "mdi:battery-charging-100" : "mdi:battery-charging-\(step)" }
        return step == 100 ? "mdi:battery" : "mdi:battery-\(step)"
    }

    /// One sensor's registration (on connect: also sets its state).
    static func register(_ sensor: JSON) -> JSON { ["type": "register_sensor", "data": sensor] }

    /// State updates only: the keys `update_sensor_states` accepts.
    static func update(_ sensors: [JSON]) -> JSON {
        let keys: Set<String> = ["type", "unique_id", "state", "icon", "attributes"]
        return ["type": "update_sensor_states",
                "data": .array(sensors.map { .object(($0.object ?? [:]).filter { keys.contains($0.key) }) })]
    }
}

// MARK: - Link to HA

/// Kiosk mode's side in HA: the `mobile_app` registration (made without APNs if needed), the local push channel
/// for commands, and the screen / battery sensors – registered on every connect, updated when they change.
@MainActor
final class KioskLink {
    private let log = Logger(subsystem: "com.istvanmakary.homatic", category: "kiosk")
    private var webhookID: String?
    private(set) var channel: KioskChannel?
    private var mock = false

    /// Kiosk on: once per (re)connect (`store.epoch` – bumped after the connect has settled, so exactly once per socket).
    /// Right after an HA restart the socket is up before `mobile_app` is: the registration, the channel and the webhook
    /// fail, and nothing else would try again until the next reconnect (commands lost, sensors stale) – so it retries,
    /// until done or the epoch changes (the caller's task is cancelled).
    func connected(_ store: HAStore, _ kiosk: KioskController) async {
        guard store.epoch > 0 else { return }
        var subscribedOn: KioskChannel? // the channel already (re)connected on this socket
        var registered = false
        for delay in [Duration.zero] + Self.retryDelays {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            guard let channel = await channel(store, kiosk) else { continue }
            if subscribedOn !== channel {
                await channel.connected(store.connection) // the new socket has no subscriptions
                subscribedOn = channel
            } else {
                await channel.subscribe()
            }
            if channel.refused {
                dropRegistration(kiosk) // registered anew for this user on the next try
                registered = false
                continue
            }
            if !registered { registered = await registerSensors(kiosk) }
            if channel.isSubscribed, registered { return }
        }
    }

    /// Between the tries after a failed connect (≈ 5 min in all, longer than a slow HA start); tests shorten it.
    static var retryDelays: [Duration] = [.seconds(5), .seconds(10), .seconds(20)] + Array(repeating: .seconds(30), count: 9)

    /// The channel for the current registration; a new registration after the old one was deleted in HA (`post` got 410).
    private func channel(_ store: HAStore, _ kiosk: KioskController) async -> KioskChannel? {
        if let channel, webhookID != nil { return channel }
        guard let id = await registration(store) else { return nil }
        webhookID = id
        channel?.stop()
        let channel = KioskChannel(webhookID: id) { [weak kiosk] cmd in kiosk?.handle(cmd) }
        self.channel = channel
        kiosk.onScreenChange = { [weak self, weak kiosk] awake in
            guard let self, let kiosk else { return }
            Task { await self.post(KioskSensors.update([KioskSensors.screen(awake: awake)]
                                                       + KioskSensors.battery(level: kiosk.batteryLevel, charging: kiosk.isCharging))) }
        }
        kiosk.onBatteryChange = { [weak self, weak kiosk] in
            guard let self, let kiosk else { return }
            Task { await self.post(KioskSensors.update(KioskSensors.battery(level: kiosk.batteryLevel, charging: kiosk.isCharging))) }
        }
        return channel
    }

    private func registerSensors(_ kiosk: KioskController) async -> Bool {
        var ok = true
        for sensor in [KioskSensors.screen(awake: !kiosk.dimmed)] + KioskSensors.battery(level: kiosk.batteryLevel, charging: kiosk.isCharging) {
            if !(await post(KioskSensors.register(sensor))) { ok = false }
        }
        return ok
    }

    /// A registration of another HA user, or deleted in HA: HA refuses its channel, so a new one is made.
    private func dropRegistration(_ kiosk: KioskController) {
        channel?.stop()
        channel = nil
        webhookID = nil
        kiosk.onScreenChange = nil
        kiosk.onBatteryChange = nil
        if !mock { PushManager.shared.registrationGone() }
    }

    /// Kiosk off: no channel, no reports; the registration goes unless notifications / location use it.
    func stop(_ kiosk: KioskController) {
        guard let channel else { return }
        channel.stop()
        self.channel = nil
        kiosk.onScreenChange = nil
        kiosk.onBatteryChange = nil
        webhookID = nil
        if !mock { PushManager.shared.kioskStopped() }
    }

    private func registration(_ store: HAStore) async -> String? {
        #if DEBUG
        if store.connection.mock != nil { mock = true; return "mock" } // offline run: never registers in the real HA
        #endif
        let user = try? await store.connection.command(["type": "auth/current_user"])
        do {
            return try await PushManager.shared.kioskStarted(userName: user?["name"]?.string ?? "", userID: user?["id"]?.string).webhookID
        } catch {
            log.error("kiosk registration failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// false: worth trying again (HA unreachable or still starting).
    @discardableResult
    private func post(_ body: JSON) async -> Bool {
        guard let webhookID, !mock else { return true }
        do {
            try await HAQuickClient.post("api/webhook/\(webhookID)", body)
        } catch HAQuickClient.Failure.http(410, _) {
            self.webhookID = nil // registered anew on the next connect
            PushManager.shared.registrationGone()
        } catch {
            log.error("kiosk sensor update failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        return true
    }
}
