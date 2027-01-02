import SwiftUI
import UIKit
import UserNotifications
import os

/// Push notifications: permission, the APNs token, and the app's `mobile_app` registration in Home Assistant
/// (`notify.mobile_app_homatic`). HA posts to the relay (`PushRegistration.pushURL`), which forwards to APNs.
/// Registering is the user's choice (Profile → Notifications / Location) – it adds a device to Home Assistant. The
/// same registration carries location (`LocationTracker`) and kiosk mode (`KioskChannel`), so any one of them keeps it.
@MainActor @Observable
final class PushManager {
    static let shared = PushManager()

    private(set) var permission: UNAuthorizationStatus = .notDetermined
    private(set) var registration = PushRegistration.load()
    private(set) var busy = false
    var error: String?
    /// A tapped notification's link; `RootView` opens it and clears it.
    var pendingLink: URL?

    private var tokenWaiter: CheckedContinuation<Data, Error>?
    /// The latest APNs token of this launch.
    private var lastToken: Data?
    /// The PushKit (VoIP) token (`DoorbellVoIP`): sent along with the APNs one, for doorbell calls.
    private var voipToken: Data?
    /// A token update to HA in flight (launch and activation both hand over the token).
    private var updatingToken = false
    /// `kioskStarted` updated the registration's `app_data` this launch.
    private var channelAnnounced = false
    private let log = Logger(subsystem: "com.istvanmakary.homatic", category: "push")

    private init() {
        // Back from iOS Settings: the switch there may have changed. Also the token again, in case telling HA failed.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await PushManager.shared.syncToken() }
        }
    }

    /// Registered in HA *and* allowed by iOS. The registration lives in the Keychain, which survives deleting the
    /// app – after a reinstall it is there while iOS hasn't been asked yet, and nothing would be shown.
    var isOn: Bool { Self.isOn(registered: registration?.pushToken != nil, permission: permission) }

    /// Debug builds leave push alone: their sandbox token would replace the TestFlight build's one in HA, and the
    /// registration would flip between the two with every install.
    #if DEBUG
    static let available = false
    #else
    static let available = true
    #endif

    nonisolated static func isOn(registered: Bool, permission: UNAuthorizationStatus) -> Bool {
        registered && [.authorized, .provisional, .ephemeral].contains(permission)
    }

    func refreshPermission() async {
        permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Launch and every return to the foreground: a fresh APNs token (it can change) – only when notifications are
    /// actually on. iOS hands the token back at once; `didRegister` tells HA only if HA has a different one.
    func syncToken() async {
        await refreshPermission()
        if isOn, Self.available { UIApplication.shared.registerForRemoteNotifications() }
    }

    /// Permission → APNs token → registration in HA, named after the HA user (`userName`). A registration kept from
    /// before a reinstall is reused (new token only), so the `notify` service automations call stays the same.
    func enable(userName: String) async {
        guard Self.available else {
            error = String(localized: "Notifications don't work in Debug builds – install the TestFlight build.")
            return
        }
        if !userName.isEmpty { self.userName = userName }
        error = nil
        busy = true; defer { busy = false }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshPermission()
            guard granted else {
                error = String(localized: "Notifications are turned off for Homatic in iOS Settings.")
                Telemetry.signal("Push.enable", ["result": "denied"])
                return
            }
            let token = PushRegistration.token(try await deviceToken(), voip: voipToken)
            if var r = registration {
                do {
                    try await updateRegistration(&r, token: token)
                    r.pushToken = token
                    r.save()
                    registration = r
                    Telemetry.signal("Push.enable", ["result": "updated"])
                    return
                } catch HAQuickClient.Failure.http(410, _) {
                    PushRegistration.clear() // deleted in HA meanwhile: register anew (keeping the new token)
                    registration = nil
                }
            }
            let r = try await register(token, name: PushRegistration.deviceName(user: userName, model: UIDevice.current.model))
            r.save()
            registration = r
            Telemetry.signal("Push.enable", ["result": "registered"])
        } catch {
            self.error = error.localizedDescription
            Telemetry.signal("Push.enable", ["result": "failed", "kind": Telemetry.kind(error)])
        }
    }

    /// Forgets the registration here; the device stays in HA until it is deleted there. While location tracking
    /// uses it, only the push token goes (HA is told, so it stops sending).
    func disable() {
        guard Self.available else { return }
        Telemetry.signal("Push.disable")
        UIApplication.shared.unregisterForRemoteNotifications()
        guard LocationTracker.shared.isEnabled || KioskSettings.isEnabled, var r = registration else { return forget() }
        r.pushToken = nil
        r.save()
        registration = r
        Task {
            var r = r
            do { try await updateRegistration(&r, token: nil); r.save() } catch {
                log.error("dropping the push token failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The registration is gone (turned off, or deleted in HA): nothing reports to it any more.
    func forget() {
        PushRegistration.clear()
        registration = nil
    }

    /// The registration location tracking and kiosk mode report to: the existing one, or a new one without a push token.
    /// `userID` (kiosk): one made for another HA user is dropped – HA refuses its push channel to anyone else.
    func ensureRegistration(userName: String, userID: String? = nil) async throws -> PushRegistration {
        if let registration {
            guard !registration.belongs(to: userID) else { return registration }
            log.notice("registration belongs to another HA user: registering anew")
            registrationGone()
        }
        let r = try await register(nil, name: PushRegistration.deviceName(user: userName, model: UIDevice.current.model),
                                   userID: userID)
        r.save()
        registration = r
        return r
    }

    /// Location tracking turned off: the registration stays only if notifications or kiosk mode still use it.
    func locationStopped() {
        if registration?.pushToken == nil, !KioskSettings.isEnabled { forget() }
    }

    /// Kiosk mode on: the registration (made without APNs if there is none), told once per launch that this device
    /// listens on the local push channel – a registration from before kiosk mode doesn't say so yet.
    func kioskStarted(userName: String, userID: String?) async throws -> PushRegistration {
        if !userName.isEmpty { self.userName = userName }
        let r = try await ensureRegistration(userName: userName, userID: userID)
        if !channelAnnounced {
            do {
                var r = r
                try await updateRegistration(&r, token: r.pushToken)
                r.save()
                registration = r
                channelAnnounced = true
            } catch HAQuickClient.Failure.http(410, _) {
                registrationGone()
                return try await ensureRegistration(userName: userName, userID: userID)
            }
        }
        return r
    }

    /// Kiosk mode off: like `locationStopped`.
    func kioskStopped() {
        if registration?.pushToken == nil, !LocationTracker.shared.isEnabled { forget() }
    }

    func sendTest() async {
        guard let registration else { return }
        error = nil
        busy = true; defer { busy = false }
        do {
            try await HAQuickClient.post("api/services/notify/\(registration.service)",
                                         .object(["title": .string("Homatic"),
                                                  "message": .string(String(localized: "Test notification"))]))
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: - APNs token (AppDelegate)

    /// Coming back from the permission alert, `syncToken` asks for the token too, and iOS may answer both requests with
    /// one callback – possibly before this one waits. So: the token that already came in counts, and the wait is capped.
    private func deviceToken() async throws -> Data {
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, let w = self.tokenWaiter else { return }
            self.tokenWaiter = nil
            if let t = self.lastToken { w.resume(returning: t) } else { w.resume(throwing: NoToken()) }
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { c in
            tokenWaiter?.resume(throwing: CancellationError())
            tokenWaiter = c
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    private struct NoToken: LocalizedError {
        var errorDescription: String? { String(localized: "Couldn't get a notification token from Apple. Please try again later.") }
    }

    func didRegister(_ token: Data) {
        lastToken = token
        if let w = tokenWaiter {
            tokenWaiter = nil
            w.resume(returning: token)
            return
        }
        // Launches with an existing registration: tell HA if APNs handed out a new token (reinstall, restore, debug →
        // TestFlight: sandbox → prod). Right after launch HA may not be reachable yet, so a few retries here, and
        // `syncToken` tries again on every return to the foreground.
        let t = PushRegistration.token(token, voip: voipToken)
        guard Self.available, let current = registration?.pushToken, current != t || !versionAnnounced, !updatingToken else { return }
        updatingToken = true
        Task {
            defer { updatingToken = false }
            for delay in [0, 5, 15, 45] {
                try? await Task.sleep(for: .seconds(delay))
                guard var r = registration, r.pushToken != nil, r.pushToken != t || !versionAnnounced else { return }
                do {
                    try await updateRegistration(&r, token: t)
                    r.pushToken = t
                    r.save()
                    registration = r
                    return
                } catch HAQuickClient.Failure.http(410, _) {
                    registrationGone()
                    return
                } catch {
                    log.error("push token update failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// PushKit handed out (or dropped) its token: HA gets the combined token, like a new APNs one.
    func didRegisterVoIP(_ token: Data?) {
        log.notice("PushKit token \(token == nil ? "dropped" : "received", privacy: .public)")
        guard voipToken != token else { return }
        voipToken = token
        if let lastToken, tokenWaiter == nil { didRegister(lastToken) }
    }

    func didFail(_ error: Error) {
        tokenWaiter?.resume(throwing: error)
        tokenWaiter = nil
    }

    // MARK: - Home Assistant

    /// Deleted in HA (the webhook answers 410): notifications and location both stop.
    func registrationGone() {
        UIApplication.shared.unregisterForRemoteNotifications()
        forget()
        LocationTracker.shared.registrationGone()
    }

    private func register(_ token: String?, name: String, userID: String? = nil) async throws -> PushRegistration {
        var body = deviceInfo(token)
        body["device_id"] = .string(UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString)
        body["app_id"] = .string(Bundle.main.bundleIdentifier ?? "com.istvanmakary.homatic")
        body["app_name"] = .string("Homatic")
        body["device_name"] = .string(name)
        body["os_name"] = .string("iOS")
        body["supports_encryption"] = .bool(false)
        let reply = try await HAQuickClient.post("api/mobile_app/registrations", .object(body))
        guard let id = reply["webhook_id"]?.string else { throw HAError.server("mobile_app: no webhook_id") }
        return PushRegistration(webhookID: id, pushToken: token, service: PushRegistration.service(deviceName: name), userID: userID,
                                deviceName: name)
    }

    /// HA answers with the updated registration. A webhook it doesn't know (the device was deleted in HA) still gets
    /// 200, but with an empty body – treated like a 410, or the app would keep "updating" a registration that's gone.
    /// `{}` is something else: HA refused the payload (its schema) – an error, never a reason to forget the device.
    /// HA requires the device name with every update (the same one, or it renames the device and its `notify`
    /// service): the registration keeps it; one from before that is named again like at registration.
    private func updateRegistration(_ r: inout PushRegistration, token: String?) async throws {
        guard let name = r.deviceName ?? userName.map({ PushRegistration.deviceName(user: $0, model: UIDevice.current.model) }) else {
            throw HAError.server("update_registration: the device name isn't known yet")
        }
        let reply = try await HAQuickClient.post("api/webhook/\(r.webhookID)",
                                                 .object(["type": "update_registration",
                                                          "data": .object(Self.updateData(deviceInfo(token), deviceName: name))]))
        switch Self.updateReply(reply) {
        case .gone:
            log.notice("update_registration: empty answer – the registration is gone in HA")
            throw HAQuickClient.Failure.http(410, nil)
        case .refused:
            log.error("update_registration: HA refused the payload")
            throw HAError.server("update_registration refused")
        case .updated(let confirmed):
            r.deviceName = confirmed ?? name
        }
        UserDefaults.standard.set(Self.appVersion, forKey: Self.announcedVersionKey)
        log.notice("update_registration: HA has the token (voip: \(PushRegistration.hasVoIP(token)))")
    }

    enum UpdateReply: Equatable { case updated(deviceName: String?), gone, refused }

    /// What HA's answer to `update_registration` means (`.null`: empty body – the webhook is unknown).
    nonisolated static func updateReply(_ reply: JSON) -> UpdateReply {
        if reply["app_id"] != nil || reply["device_name"] != nil { return .updated(deviceName: reply["device_name"]?.string) }
        if reply == .null { return .gone }
        return .refused
    }

    nonisolated static func updateData(_ info: [String: JSON], deviceName: String) -> [String: JSON] {
        var d = info
        d["device_name"] = .string(deviceName)
        return d
    }

    /// The HA user's name (`HAStore` sets it once signed in): names a registration from before the name was kept.
    var userName: String?

    /// The app version HA was last told (update_registration carries it): a new version tells HA again even with the
    /// same token, so HA's device info – and the PushKit part of the token – can't stay behind.
    private static let announcedVersionKey = "push_announced_version"
    private static var appVersion: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
    private var versionAnnounced: Bool { UserDefaults.standard.string(forKey: Self.announcedVersionKey) == Self.appVersion }

    private func deviceInfo(_ token: String?) -> [String: JSON] {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return ["app_version": .string(version),
                "manufacturer": .string("Apple"),
                "model": .string(UIDevice.current.model),
                "os_version": .string(UIDevice.current.systemVersion),
                "app_data": Self.appData(token: token)]
    }

    /// Always the local push channel (kiosk mode: `notify` reaches the open app without APNs); with a token also the
    /// relay, which HA uses whenever the channel isn't up.
    nonisolated static func appData(token: String?) -> JSON {
        var d: [String: JSON] = ["push_websocket_channel": true]
        if let token {
            d["push_url"] = .string(PushRegistration.pushURL)
            d["push_token"] = .string(token)
        }
        return .object(d)
    }

    /// A notification button: the same event the Companion app fires, so existing automations react to it.
    func handleAction(_ action: String, reply: String?, content: PushContent) async {
        guard let registration else { return }
        do {
            try await HAQuickClient.post("api/webhook/\(registration.webhookID)", content.actionEvent(action, reply: reply))
        } catch {
            log.error("notification action failed: \(error.localizedDescription, privacy: .public)")
        }
        if let uri = content.uri(for: action) { pendingLink = uri }
    }
}

/// Receives the APNs token and notification taps / button presses.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Task { @MainActor in await PushManager.shared.syncToken() }
        // A zone event or significant change may have relaunched the app in the background: hand it over at once.
        MainActor.assumeIsolated { LocationTracker.shared.resume() }
        MetricReports.shared.apply()
        Telemetry.start()
        // Doorbell calls: the VoIP push that launched the app (in the background) comes right after.
        MainActor.assumeIsolated {
            DoorbellMedia.configureAudio()
            DoorbellVoIP.shared.start()
        }
        return true
    }

    func application(_: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        MainActor.assumeIsolated { PushManager.shared.didRegister(token) }
    }

    func application(_: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        MainActor.assumeIsolated { PushManager.shared.didFail(error) }
    }

    /// Kiosk mode: no banner or sound on the wall, only Notification Center.
    func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification)
        async -> UNNotificationPresentationOptions {
        KioskSettings.isEnabled ? [.list] : [.banner, .list, .sound]
    }

    @MainActor
    func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let content = PushContent(response.notification.request.content.userInfo) else { return }
        switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier:
            PushManager.shared.pendingLink = content.link
        case UNNotificationDismissActionIdentifier:
            break
        default:
            // The system keeps a background launch alive only briefly: finish the webhook call under a task.
            let task = UIApplication.shared.beginBackgroundTask()
            await PushManager.shared.handleAction(response.actionIdentifier,
                                                  reply: (response as? UNTextInputNotificationResponse)?.userText,
                                                  content: content)
            UIApplication.shared.endBackgroundTask(task)
        }
    }
}
