import CoreLocation
import UIKit
import os

/// The phone's location for Home Assistant's `device_tracker` (zones, `person`), like the Companion app: iOS watches
/// HA's zones (`CLMonitor`) and significant location changes (~500 m) and wakes – or relaunches – the app for them,
/// which reports to the `mobile_app` webhook (`update_location`). Needs "Always" permission; no continuous GPS, so no
/// background location mode and little battery. Turning it on is the user's choice (Profile → Location).
@MainActor @Observable
final class LocationTracker: NSObject, CLLocationManagerDelegate {
    static let shared = LocationTracker()

    /// A HA zone as watched here (`zone.*` state attributes).
    struct Zone: Codable, Equatable {
        var id: String
        var latitude: Double
        var longitude: Double
        var radius: Double

        var center: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
    }

    private(set) var isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
    private(set) var authorization: CLAuthorizationStatus
    private(set) var zones: [Zone] = Defaults.load([Zone].self, Keys.zones) ?? []
    private(set) var lastReport = UserDefaults.standard.object(forKey: Keys.lastReport) as? Date
    private(set) var busy = false
    var error: String?

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var monitor: CLMonitor?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    /// Keeps "Always" in effect for monitor events delivered in the background.
    @ObservationIgnored private var session: CLServiceSession?
    @ObservationIgnored private var fixWaiters: [CheckedContinuation<CLLocation?, Never>] = []
    @ObservationIgnored private var authWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let log = Logger(subsystem: AppLog.subsystem, category: "location")

    /// iOS watches at most 20 regions per app.
    static let maxZones = 20
    private static let monitorName = "homatic.zones"
    private enum Keys {
        static let enabled = "location.enabled"
        static let zones = "location.zones"
        static let lastReport = "location.lastReport"
    }

    private override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        // Back in the foreground: HA's zones may have changed, and a fresh position is cheap now.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await LocationTracker.shared.foregroundSync() }
        }
    }

    var hasAlways: Bool { authorization == .authorizedAlways }
    var denied: Bool { [.denied, .restricted].contains(authorization) }

    /// App launch – also the background relaunch iOS does for a zone event or a significant change: the monitor and
    /// the change updates have to be set up again before iOS hands the event over.
    func resume() {
        guard isEnabled else { return }
        startServices()
    }

    func enable(userName: String) async {
        error = nil
        busy = true; defer { busy = false }
        await requestAlways()
        guard !denied else {
            error = String(localized: "Location is turned off for Homatic in iOS Settings.")
            Telemetry.signal("Location.enable", ["result": "denied"])
            return
        }
        do {
            _ = try await PushManager.shared.ensureRegistration(userName: userName)
        } catch {
            self.error = error.localizedDescription
            Telemetry.signal("Location.enable", ["result": "failed", "kind": Telemetry.kind(error)])
            return
        }
        setEnabled(true)
        startServices()
        Telemetry.signal("Location.enable", ["result": hasAlways ? "always" : "whenInUse"])
        await refreshZones()
        await reportCurrent()
    }

    func disable() {
        Telemetry.signal("Location.disable")
        setEnabled(false)
        stopServices()
        PushManager.shared.locationStopped()
    }

    /// The registration was deleted in HA: nothing to report to.
    func registrationGone() {
        guard isEnabled else { return }
        disable()
        error = String(localized: "This phone was removed from Home Assistant. Turn location on again to add it back.")
    }

    func sendNow() async {
        error = nil
        busy = true; defer { busy = false }
        if !(await reportCurrent()) { error = error ?? String(localized: "Couldn't get the phone's location.") }
    }

    private func setEnabled(_ on: Bool) {
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Keys.enabled)
    }

    // MARK: - Permission

    /// While-in-use → Always (from not-asked iOS shows the while-in-use prompt first and offers Always later).
    /// iOS shows no prompt if the user already answered, so the wait ends when the app is active again.
    private func requestAlways() async {
        guard authorization == .notDetermined || authorization == .authorizedWhenInUse else { return }
        let asked = authorization
        manager.requestAlwaysAuthorization()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in await withCheckedContinuation { self.authWaiters.append($0) } }
            group.addTask { @MainActor in
                // A prompt makes the app inactive; none within a second: iOS isn't asking.
                try? await Task.sleep(for: .seconds(1))
                while !Task.isCancelled, UIApplication.shared.applicationState != .active, self.authorization == asked {
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            await group.next()
            // The group waits for both: the other one ends here.
            authWaiters.forEach { $0.resume() }
            authWaiters.removeAll()
            group.cancelAll()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let status = m.authorizationStatus
        Task { @MainActor in
            authorization = status
            guard status != .notDetermined else { return }
            authWaiters.forEach { $0.resume() }
            authWaiters.removeAll()
        }
    }

    // MARK: - Services

    private func startServices() {
        if session == nil { session = CLServiceSession(authorization: .always) }
        manager.startMonitoringSignificantLocationChanges()
        guard monitorTask == nil else { return }
        monitorTask = Task { @MainActor in
            let m = await CLMonitor(Self.monitorName)
            monitor = m
            await apply(zones, to: m)
            do {
                for try await event in await m.events { await handle(event) }
            } catch {
                log.error("zone monitor ended: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func stopServices() {
        manager.stopMonitoringSignificantLocationChanges()
        monitorTask?.cancel()
        monitorTask = nil
        if let m = monitor { Task { for id in await m.identifiers { await m.remove(id) } } }
        monitor = nil
        session?.invalidate()
        session = nil
        zones = []
        Defaults.save([Zone](), Keys.zones)
    }

    /// The monitor keeps its conditions across launches: only what changed is touched. A new condition's first event
    /// is its current state, so being inside a zone already is reported too.
    private func apply(_ zones: [Zone], to m: CLMonitor) async {
        let wanted = Dictionary(uniqueKeysWithValues: zones.map { ($0.id, $0) })
        for id in await m.identifiers {
            let current = await m.record(for: id)?.condition as? CLMonitor.CircularGeographicCondition
            if let z = wanted[id], let c = current, c.center.latitude == z.latitude, c.center.longitude == z.longitude,
               c.radius == z.radius { continue }
            await m.remove(id)
        }
        let existing = Set(await m.identifiers)
        for z in zones where !existing.contains(z.id) {
            await m.add(CLMonitor.CircularGeographicCondition(center: z.center.coordinate, radius: z.radius), identifier: z.id)
        }
    }

    private func foregroundSync() async {
        guard isEnabled else { return }
        await refreshZones()
        if lastReport.map({ Date().timeIntervalSince($0) > 600 }) ?? true { await reportCurrent() }
    }

    /// HA's zones – home first, then the nearest – up to what iOS can watch.
    func refreshZones() async {
        guard isEnabled, let states = try? await HAQuickClient.allStates() else { return }
        let found = Self.zones(from: states, near: manager.location)
        guard found != zones else { return }
        zones = found
        Defaults.save(found, Keys.zones)
        if let monitor { await apply(found, to: monitor) }
    }

    nonisolated static func zones(from states: [EntityModel], near location: CLLocation?) -> [Zone] {
        let all = states.filter { $0.domain == "zone" }.compactMap { e -> Zone? in
            guard let lat = e.attributes["latitude"]?.double, let lon = e.attributes["longitude"]?.double else { return nil }
            return Zone(id: e.id, latitude: lat, longitude: lon, radius: max(e.attributes["radius"]?.double ?? 100, 100))
        }
        return all.sorted { a, b in
            if (a.id == "zone.home") != (b.id == "zone.home") { return a.id == "zone.home" }
            guard let location else { return a.id < b.id }
            return a.center.distance(from: location) < b.center.distance(from: location)
        }
        .prefix(maxZones).map { $0 }
    }

    // MARK: - Events

    private func handle(_ event: CLMonitor.Event) async {
        guard isEnabled, let zone = zones.first(where: { $0.id == event.identifier }) else { return }
        switch event.state {
        case .satisfied:
            // Inside by iOS's word: a fix that agrees is sent as is, otherwise the zone's centre, so HA sees it inside too.
            let fix = await currentFix()
            if let fix, fix.distance(from: zone.center) <= zone.radius {
                await report(fix)
            } else {
                await report(CLLocation(coordinate: zone.center.coordinate, altitude: 0, horizontalAccuracy: 10,
                                        verticalAccuracy: -1, timestamp: Date()))
            }
        case .unsatisfied:
            if let fix = await currentFix() ?? manager.location { await report(fix) }
        default:
            break
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in
            if !fixWaiters.isEmpty {
                fixWaiters.forEach { $0.resume(returning: last) }
                fixWaiters.removeAll()
            } else if isEnabled {
                await report(last) // a significant change
            }
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            fixWaiters.forEach { $0.resume(returning: nil) }
            fixWaiters.removeAll()
        }
    }

    /// One fresh position, within the few seconds the background allows (nil: none came).
    private func currentFix() async -> CLLocation? {
        let timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            fixWaiters.forEach { $0.resume(returning: nil) }
            fixWaiters.removeAll()
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { c in
            fixWaiters.append(c)
            manager.requestLocation()
        }
    }

    @discardableResult
    private func reportCurrent() async -> Bool {
        guard let fix = await currentFix() ?? manager.location else { return false }
        return await report(fix)
    }

    /// `update_location` to the registration's webhook; HA works out the zone from it. Under a background task: a
    /// background launch has only seconds.
    @discardableResult
    private func report(_ location: CLLocation) async -> Bool {
        guard let registration = PushManager.shared.registration else { return false }
        let task = UIApplication.shared.beginBackgroundTask(withName: "location")
        defer { UIApplication.shared.endBackgroundTask(task) }
        do {
            try await HAQuickClient.post("api/webhook/\(registration.webhookID)",
                                         .object(["type": .string("update_location"),
                                                  "data": .object(Self.payload(location, battery: Self.batteryLevel()))]))
            lastReport = Date()
            UserDefaults.standard.set(lastReport, forKey: Keys.lastReport)
            return true
        } catch HAQuickClient.Failure.http(410, _) {
            PushManager.shared.registrationGone()
        } catch {
            log.error("update_location failed: \(error.localizedDescription, privacy: .public)")
        }
        return false
    }

    /// The Companion app's `update_location` data; values iOS marks invalid (negative) are left out.
    nonisolated static func payload(_ l: CLLocation, battery: Float) -> [String: JSON] {
        var d: [String: JSON] = ["gps": .array([.number(l.coordinate.latitude), .number(l.coordinate.longitude)]),
                                 "gps_accuracy": .number(max(l.horizontalAccuracy, 0).rounded())]
        if battery >= 0 { d["battery"] = .number((Double(battery) * 100).rounded()) }
        if l.speed >= 0 { d["speed"] = .number(l.speed.rounded()) }
        if l.course >= 0 { d["course"] = .number(l.course.rounded()) }
        if l.verticalAccuracy > 0 {
            d["altitude"] = .number(l.altitude.rounded())
            d["vertical_accuracy"] = .number(l.verticalAccuracy.rounded())
        }
        return d
    }

    static func batteryLevel() -> Float {
        UIDevice.current.isBatteryMonitoringEnabled = true
        return UIDevice.current.batteryLevel
    }
}

/// Small Codable values in `UserDefaults`.
private enum Defaults {
    static func load<T: Decodable>(_: T.Type, _ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    static func save<T: Encodable>(_ value: T, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
