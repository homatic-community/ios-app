#if DEBUG
import SwiftUI
import UserNotifications

/// The Profile tab or one of its pages as a catalog case. Appearance / language read the app's own settings.
struct ProfileStory {
    enum Screen {
        case main, appearance, language, server, serverVPN, notifications, diagnostics, haSettings, tabBar
        /// Kept in the Keychain from before a reinstall, iOS not asked yet: not "on".
        case notificationsWithoutPermission
        case location, locationOn
        /// Tracking on, but iOS only allows it while the app is open.
        case locationWhenInUse
    }

    let screen: Screen
    var height: CGFloat = 844

    static let stories: [Story] = [
        Story(group: "Profil", title: "Főoldal", config: [:], variants: [Story.Variant(name: "alap", states: me)],
              kind: .profile(ProfileStory(screen: .main, height: 1240))),
        Story(group: "Profil", title: "Főoldal – kép nélkül", config: [:],
              variants: [Story.Variant(name: "alap", states: ["person.demo": ["s": "home", "a": ["user_id": "mock"]]])],
              kind: .profile(ProfileStory(screen: .main, height: 1240))),
        Story(group: "Profil", title: "Megjelenés", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .appearance, height: 400))),
        Story(group: "Profil", title: "Alsó sáv", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .tabBar, height: 600))),
        Story(group: "Profil", title: "Nyelv", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .language, height: 400))),
        Story(group: "Profil", title: "Szerver", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .server))),
        Story(group: "Profil", title: "Szerver – VPN", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .serverVPN))),
        Story(group: "Profil", title: "Értesítések", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .notifications, height: 400))),
        Story(group: "Profil", title: "Értesítések – újratelepítés után", config: [:],
              variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .notificationsWithoutPermission, height: 400))),
        Story(group: "Profil", title: "Helyzet – kikapcsolva", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .location, height: 400))),
        Story(group: "Profil", title: "Helyzet – bekapcsolva", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .locationOn, height: 500))),
        Story(group: "Profil", title: "Helyzet – csak használat közben", config: [:],
              variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .locationWhenInUse, height: 560))),
        Story(group: "Profil", title: "Diagnosztika", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .diagnostics))),
        Story(group: "Profil", title: "HA beállítások – betöltés", config: [:],
              variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .haSettings, height: 400))),
        Story(group: "Betöltés", title: "Betöltés", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .loading(height: 500)),
        Story(group: "Kapcsolat", title: "Kapcsolódás", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .connection(.connecting)),
        Story(group: "Kapcsolat", title: "Nincs kapcsolat", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .connection(.offline)),
    ]

    static let logLines: [AppLog.Line] = {
        let start = Date(timeIntervalSince1970: 1_765_700_000)
        let lines: [(TimeInterval, String, String, String)] = [
            (0, "connection", "notice", "connecting local 192.168.1.243 (route picked in 412 ms)"),
            (0.3, "connection", "notice", "token ready in 180 ms"),
            (0.5, "connection", "notice", "connected via local in 486 ms"),
            (1.4, "dashboard", "notice", "otthon-uj: 3 view(s) in 220 ms"),
            (1.6, "connection", "notice", "synced in 1590 ms"),
            (40, "dashboard", "notice", "map: 4 of 4 entities placed"),
            (40.1, "dashboard", "notice", "map: 4 view(s), strategy map in 35 ms"),
            (95, "actions", "error", "light.turn_on on light.nappali failed: Entity not found"),
            (180, "connection", "notice", "network: cellular"),
            (184, "connection", "notice", "dropped (local): The server is not responding"),
            (184.2, "connection", "notice", "connecting remote ….ui.nabu.casa (route picked in 3 ms)"),
        ]
        return lines.enumerated().map { i, l in
            AppLog.Line(id: i, date: start.addingTimeInterval(l.0), category: l.1, level: l.2, text: l.3)
        }
    }()

    static let reports: [MetricReports.Report] = {
        let day: TimeInterval = 86_400, end = Date(timeIntervalSince1970: 1_765_700_000)
        return [
            MetricReports.Report(url: URL(fileURLWithPath: "/tmp/diagnostics-1.json"), kind: .diagnostics,
                                 begin: end - day, end: end, summary: "1 crash, 2 hang"),
            MetricReports.Report(url: URL(fileURLWithPath: "/tmp/metrics-1.json"), kind: .metrics, begin: end - day, end: end,
                                 summary: "0.1.1 · foreground exits: 1 abnormal, 0 memory, 0 watchdog"),
        ]
    }()

    /// The signed-in user's person, with a picture (the mock's `auth/current_user` picks it).
    static let me: [String: JSON] = [
        "person.demo": ["s": "home", "a": ["friendly_name": "Demo", "user_id": "mock",
                                           "entity_picture": "/api/image/serve/demo/512x512"]],
    ]

    static let registration = PushRegistration(webhookID: "x", pushToken: nil, service: "mobile_app_istis_iphone_homatic")

    static let others = [
        DashboardInfo(urlPath: "energia", title: "Energia", icon: "mdi:lightning-bolt"),
        DashboardInfo(urlPath: "kert", title: "Kert", icon: "mdi:flower"),
    ]
}

struct ProfileStoryScreen: View {
    let story: ProfileStory

    var body: some View {
        NavigationStack {
            switch story.screen {
            case .main:
                ProfileView(others: ProfileStory.others, onSignOut: {})
                    .scrollContentBackground(.hidden)
                    .background(AppBackground())
            case .appearance: AppearanceSettingsView()
            case .language: LanguageSettingsView()
            case .tabBar: DashboardOrderView()
            case .server: ServerSettingsView()
            case .serverVPN:
                ServerSettingsView(preset: Credentials(localURL: URL(string: "http://192.168.1.10:8123"), viaVPN: true,
                                                       auth: .longLived("mock")))
            case .notifications: NotificationSettingsView()
            case .haSettings: HASettingsView(preview: true)
            case .diagnostics: DiagnosticsView(preset: ProfileStory.logLines, presetReports: ProfileStory.reports)
            case .location:
                LocationSettingsView(preset: .init(enabled: false, authorization: .notDetermined))
            case .locationOn:
                LocationSettingsView(preset: .init(enabled: true, authorization: .authorizedAlways,
                                                   registration: ProfileStory.registration, zones: 4,
                                                   lastReport: Date(timeIntervalSinceNow: -125)))
            case .locationWhenInUse:
                LocationSettingsView(preset: .init(enabled: true, authorization: .authorizedWhenInUse,
                                                   registration: ProfileStory.registration, zones: 4))
            case .notificationsWithoutPermission:
                NotificationSettingsView(preset: .init(
                    registration: PushRegistration(webhookID: "x", pushToken: "sandbox:00",
                                                   service: "mobile_app_istis_iphone_homatic"),
                    permission: .notDetermined))
            }
        }
    }
}
#endif
