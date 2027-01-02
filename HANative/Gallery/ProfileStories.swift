#if DEBUG
import SwiftUI
import UserNotifications

/// The Profile tab or one of its pages as a catalog case. Appearance / language read the app's own settings.
struct ProfileStory {
    enum Screen {
        case main, appearance, language, server, serverVPN, notifications, diagnostics, haSettings, tabBar
        /// An imported client certificate (mTLS); `expired`: past its date.
        case serverCertificate(expired: Bool)
        /// Kept in the Keychain from before a reinstall, iOS not asked yet: not "on".
        case notificationsWithoutPermission
        case location, locationOn
        /// Tracking on, but iOS only allows it while the app is open.
        case locationWhenInUse
        case feedback(Feedback)
        /// Profile → Kiosk mode; `passcode`: one is set on the device (else the unlock toggle is off and greyed).
        case kiosk(passcode: Bool)
        /// The kiosk's screen saver at a fixed time; `full`: with the status line and entities.
        case screensaver(clock: Bool, full: Bool = false)
        /// Profile → Kiosk mode → Entities, with a few chosen.
        case kioskEntities
        /// A dashboard in kiosk mode: the tab bar hidden.
        case kioskDashboard
        /// The doorbell's call screen.
        case doorbellCall(DoorbellStory)
        /// Profile → Doorbell; nil preset config: nothing detected.
        case doorbellSettings(found: Bool, admin: Bool)
        /// Profile → Doorbell set up in the Homatic integration (HA): read-only, ringing through HA.
        case doorbellIntegration(admin: Bool)
        /// Profile → Doorbell → a searchable entity list (the door opener).
        case doorbellEntities
    }

    /// One moment of a doorbell call.
    struct DoorbellStory {
        var phase: DoorbellCall.Phase = .ringing
        /// nil: no media object (the camera's still); else the far end can / can't take the microphone.
        var canTalk: Bool? = true
        var muted = false
        var micConnecting = false
        var unlock: DoorbellCall.Unlock = .idle
        var camera = true
    }

    static let doorbell = DoorbellConfig(name: "Bejárat", signal: "sensor.main_door_call_state", ringValue: "ringing",
                                         camera: "camera.kapu", unlock: "switch.main_door_door_relay_0",
                                         answer: "button.main_door_answer_call_2", hangup: "button.main_door_hangup_call_2",
                                         go2rtcStream: "kapu")

    static let ringDevices: [DoorbellSettingsView.RingDevice] = [
        .init(name: "Isti’s iPhone", service: "mobile_app_isti_s_iphone_homatic"),
        .init(name: "Kiosk’s iPad", service: "mobile_app_kiosk_s_ipad_homatic"),
        .init(name: "Lilla’s iPhone", service: "mobile_app_lilla_s_iphone_homatic"),
        .init(name: "Lilla’s Pixel", service: "mobile_app_lilla_s_pixel_homatic"),
    ]

    /// The doorbell as the Homatic integration hands it over, and its device list.
    static let remoteDoorbell: DoorbellRemote = {
        var c = doorbell
        c.id = "01SUB"
        return DoorbellRemote(doorbells: [c], device: .init(id: "dev-isti", name: "Isti’s iPhone Homatic",
                                                             service: "mobile_app_isti_s_iphone_homatic", ring: true))
    }()

    static let homaticDevices: [HomaticDevice] = [
        .init(id: "dev-isti", name: "Isti’s iPhone", service: "mobile_app_isti_s_iphone_homatic", user: "Isti", ring: true),
        .init(id: "dev-kiosk", name: "Kiosk’s iPad", service: "mobile_app_kiosk_s_ipad_homatic", user: "Kiosk", ring: true),
        .init(id: "dev-lilla", name: "Lilla’s iPhone", service: "mobile_app_lilla_s_iphone_homatic", user: "Lilla", ring: true,
              problems: ["no_voip"]),
        .init(id: "dev-pixel", name: "Lilla’s Pixel", service: "mobile_app_lilla_s_pixel_homatic", user: "Lilla", ring: false),
    ]

    static let doorbellStates: [String: JSON] = [
        "camera.kapu": ["s": "idle", "a": ["friendly_name": "Kapu kamera", "entity_picture": "/api/camera_proxy/camera.kapu?token=x"]],
        "sensor.main_door_call_state": ["s": "ringing", "a": ["friendly_name": "main_door Call state"]],
        "switch.main_door_door_relay_0": ["s": "off", "a": ["friendly_name": "Bejárati ajtó"]],
        "button.main_door_answer_call_2": ["s": "unknown", "a": ["friendly_name": "main_door Answer call"]],
        "button.main_door_hangup_call_2": ["s": "unknown", "a": ["friendly_name": "main_door Hangup call"]],
    ]

    private static func doorbellCall(_ title: String, _ s: DoorbellStory) -> Story {
        Story(group: "Kaputelefon", title: title, config: [:], variants: [Story.Variant(name: "alap", states: doorbellStates)],
              kind: .profile(ProfileStory(screen: .doorbellCall(s), height: 760)))
    }

    enum Feedback {
        case empty, filled, sending, failed, sent, banner

        var preset: FeedbackView.Preset {
            let filled = FeedbackView.Preset(rating: 4, liked: "Gyors, és a kamerák végre azonnal betöltenek.",
                                             disliked: "Hiányzik a naptár kártya.", nps: 8, email: "teszt@example.com",
                                             attachLog: true)
            switch self {
            case .empty, .banner: return .init()
            case .filled: return filled
            case .sending: var p = filled; p.phase = .sending; return p
            case .failed: var p = filled; p.phase = .failed("The Internet connection appears to be offline."); return p
            case .sent: var p = filled; p.phase = .sent; return p
            }
        }
    }

    let screen: Screen
    var height: CGFloat = 844

    static let stories: [Story] = [
        Story(group: "Profil", title: "Főoldal", config: [:], variants: [Story.Variant(name: "alap", states: me)],
              kind: .profile(ProfileStory(screen: .main, height: 1420))),
        Story(group: "Profil", title: "Főoldal – kép nélkül", config: [:],
              variants: [Story.Variant(name: "alap", states: ["person.demo": ["s": "home", "a": ["user_id": "mock"]]])],
              kind: .profile(ProfileStory(screen: .main, height: 1420))),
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
        Story(group: "Profil", title: "Szerver – kliens-tanúsítvány", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .serverCertificate(expired: false), height: 1300))),
        Story(group: "Profil", title: "Szerver – lejárt kliens-tanúsítvány", config: [:],
              variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .serverCertificate(expired: true), height: 1300))),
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
        Story(group: "Profil", title: "Visszajelzés – üres", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .feedback(.empty), height: 1000))),
        Story(group: "Profil", title: "Visszajelzés – kitöltve", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .feedback(.filled), height: 1000))),
        Story(group: "Profil", title: "Visszajelzés – küldés", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .feedback(.sending), height: 1000))),
        Story(group: "Profil", title: "Visszajelzés – hiba", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .feedback(.failed), height: 1080))),
        Story(group: "Profil", title: "Visszajelzés – elküldve", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .feedback(.sent), height: 300))),
        Story(group: "Profil", title: "Visszajelzés – banner", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .feedback(.banner), height: 160))),
        Story(group: "Profil", title: "HA beállítások – betöltés", config: [:],
              variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .haSettings, height: 400))),
        Story(group: "Kiosk", title: "Beállítások", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .kiosk(passcode: true), height: 1300))),
        Story(group: "Kiosk", title: "Beállítások – nincs kód", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .kiosk(passcode: false), height: 1360))),
        Story(group: "Kiosk", title: "Képernyővédő – órával", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .screensaver(clock: true), height: 600))),
        Story(group: "Kiosk", title: "Képernyővédő – óra nélkül", config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .screensaver(clock: false), height: 300))),
        Story(group: "Kiosk", title: "Képernyővédő – statussor és entitások", config: [:],
              variants: [Story.Variant(name: "alap", states: kioskStates)], templates: [kioskStatusTemplate: kioskStatusResult],
              kind: .profile(ProfileStory(screen: .screensaver(clock: true, full: true), height: 844))),
        Story(group: "Kiosk", title: "Entitások", config: [:], variants: [Story.Variant(name: "alap", states: kioskStates)],
              kind: .profile(ProfileStory(screen: .kioskEntities, height: 900))),
        Story(group: "Kiosk", title: "Dashboard tabbár nélkül", config: [:],
              variants: [Story.Variant(name: "alap", states: kioskStates)],
              kind: .profile(ProfileStory(screen: .kioskDashboard, height: 700))),
        doorbellCall("Hívás – csenget", .init()),
        doorbellCall("Hívás – beszélgetés", .init(phase: .active)),
        doorbellCall("Hívás – némítva", .init(phase: .active, muted: true)),
        doorbellCall("Hívás – mikrofon kapcsolódik", .init(phase: .active, micConnecting: true)),
        doorbellCall("Hívás – csak hallgatás", .init(phase: .active, canTalk: false)),
        doorbellCall("Hívás – nyitás folyamatban", .init(unlock: .busy)),
        doorbellCall("Hívás – nyitás hiba", .init(phase: .active, unlock: .failed("Entity not found"))),
        doorbellCall("Hívás – kinyitva", .init(phase: .ended, unlock: .done)),
        doorbellCall("Hívás – kamera nélkül", .init(canTalk: nil, camera: false)),
        Story(group: "Kaputelefon", title: "Beállítások", config: [:], variants: [Story.Variant(name: "alap", states: doorbellStates)],
              kind: .profile(ProfileStory(screen: .doorbellSettings(found: true, admin: true), height: 1600))),
        Story(group: "Kaputelefon", title: "Beállítások – nem admin", config: [:],
              variants: [Story.Variant(name: "alap", states: doorbellStates)],
              kind: .profile(ProfileStory(screen: .doorbellSettings(found: true, admin: false), height: 1300))),
        Story(group: "Kaputelefon", title: "Beállítások – HA-ból (admin)", config: [:],
              variants: [Story.Variant(name: "alap", states: doorbellStates)],
              kind: .profile(ProfileStory(screen: .doorbellIntegration(admin: true), height: 1300))),
        Story(group: "Kaputelefon", title: "Beállítások – HA-ból (nem admin)", config: [:],
              variants: [Story.Variant(name: "alap", states: doorbellStates)],
              kind: .profile(ProfileStory(screen: .doorbellIntegration(admin: false), height: 1000))),
        Story(group: "Kaputelefon", title: "Entitás választó", config: [:], variants: [Story.Variant(name: "alap", states: doorbellStates)],
              kind: .profile(ProfileStory(screen: .doorbellEntities, height: 500))),
        Story(group: "Kaputelefon", title: "Beállítások – nincs kaputelefon", config: [:],
              variants: [Story.Variant(name: "alap", states: [:])],
              kind: .profile(ProfileStory(screen: .doorbellSettings(found: false, admin: true), height: 400))),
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

    static let kioskStates: [String: JSON] = [
        "light.nappali": ["s": "on", "a": ["friendly_name": "Nappali", "brightness": 180, "supported_color_modes": ["brightness"],
                                           "color_mode": "brightness"]],
        "light.konyha": ["s": "off", "a": ["friendly_name": "Konyha"]],
        "cover.terasz": ["s": "open", "a": ["friendly_name": "Terasz redőny", "current_position": 100]],
        "lock.bejarat": ["s": "locked", "a": ["friendly_name": "Bejárat"]],
        "sensor.nappali_homerseklet": ["s": "22.4", "a": ["friendly_name": "Nappali hőmérséklet", "unit_of_measurement": "°C",
                                                          "device_class": "temperature"]],
        "sensor.kinti_homerseklet": ["s": "3.1", "a": ["friendly_name": "Kint", "unit_of_measurement": "°C",
                                                       "device_class": "temperature"]],
    ]

    static let kioskEntities = ["sensor.kinti_homerseklet", "sensor.nappali_homerseklet", "lock.bejarat", "light.nappali",
                                "cover.terasz", "light.konyha"]
    static let kioskStatusTemplate = "{{ states('sensor.kinti_homerseklet') | round(0) | int }} °C kint · 1 lámpa ég · kapuk zárva 🔒"
    static let kioskStatusResult: JSON = "3 °C kint · 1 lámpa ég · kapuk zárva 🔒"

    static let kioskView: JSON = ["type": "sections", "sections": [
        ["type": "grid", "cards": [
            ["type": "heading", "heading": "Otthon"],
            ["type": "tile", "entity": "light.nappali"],
            ["type": "tile", "entity": "light.konyha"],
            ["type": "tile", "entity": "cover.terasz"],
            ["type": "tile", "entity": "lock.bejarat"],
            ["type": "tile", "entity": "sensor.nappali_homerseklet"],
            ["type": "tile", "entity": "sensor.kinti_homerseklet"],
        ]],
    ]]

    /// Kiosk mode on, the tab bar locked; brightness and the idle timer left alone.
    @MainActor static func kioskController(passcode: Bool = true) -> KioskController {
        let k = KioskController(auth: StoryKioskAuth(available: passcode), device: StoryKioskDevice())
        k.config = .init(enabled: true)
        return k
    }

    static let registration = PushRegistration(webhookID: "x", pushToken: nil, service: "mobile_app_istis_iphone_homatic")

    static let others = [
        DashboardInfo(urlPath: "energia", title: "Energia", icon: "mdi:lightning-bolt"),
        DashboardInfo(urlPath: "kert", title: "Kert", icon: "mdi:flower"),
    ]
}

struct ProfileStoryScreen: View {
    let story: ProfileStory
    @State private var kiosk = ProfileStory.kioskController()

    var body: some View {
        content.environment(kiosk)
    }

    @ViewBuilder private var content: some View {
        switch story.screen {
        case .screensaver(let clock, let full):
            // Tue 30 Dec 2025, 21:47 (local).
            KioskScreensaver(showsClock: clock, statusTemplate: full ? ProfileStory.kioskStatusTemplate : nil,
                             entities: full ? ProfileStory.kioskEntities : [],
                             date: Calendar.current.date(from: DateComponents(year: 2025, month: 12, day: 30, hour: 21, minute: 47))) {}
        case .kioskDashboard:
            TabView {
                Tab("Otthon", systemImage: "house") {
                    NavigationStack {
                        ScrollView { ViewRenderer(view: ProfileStory.kioskView, width: 390).padding(.horizontal, 12) }
                            .background(AppBackground())
                            .toolbar(.hidden, for: .navigationBar)
                            .kioskTabBar(kiosk)
                    }
                }
                Tab("Profile", systemImage: "person.crop.circle") { Color.clear.kioskTabBar(kiosk) }
            }
            .overlay(alignment: .top) { ConnectionIndicator().padding(.top, 52) }
        case .doorbellCall(let s):
            DoorbellScreen(call: Self.call(s), now: Date(timeIntervalSince1970: 1_767_261_421))
        default:
            screens
        }
    }

    /// A call 1:15 into the fixed clock.
    private static func call(_ s: ProfileStory.DoorbellStory) -> DoorbellCall {
        var config = ProfileStory.doorbell
        if !s.camera { config.camera = nil; config.go2rtcStream = nil }
        let c = DoorbellCall(id: "story", config: config, viaCallKit: false, started: Date(timeIntervalSince1970: 1_767_261_346))
        c.phase = s.phase
        c.muted = s.muted
        c.micConnecting = s.micConnecting
        c.unlock = s.unlock
        c.speaker = true
        c.media = s.canTalk.map { DoorbellMedia.preview(canTalk: $0) }
        return c
    }

    private var screens: some View {
        NavigationStack {
            switch story.screen {
            case .kiosk(let passcode):
                KioskSettingsView(preset: .init(enabled: true, authAvailable: passcode))
            case .kioskEntities: KioskEntitiesView(preset: Array(ProfileStory.kioskEntities.prefix(4)))
            case .screensaver, .kioskDashboard, .doorbellCall: EmptyView()
            case .doorbellEntities:
                EntityChoiceList(title: "Opens the door", ids: ["button.main_door_answer_call_2", "button.main_door_hangup_call_2",
                                                                "switch.main_door_door_relay_0"],
                                 selection: .constant("switch.main_door_door_relay_0"))
            case .doorbellIntegration(let admin):
                DoorbellSettingsView(preset: .init(admin: admin, remote: ProfileStory.remoteDoorbell,
                                                   homaticDevices: admin ? ProfileStory.homaticDevices : []))
            case .doorbellSettings(let found, let admin):
                DoorbellSettingsView(preset: .init(config: found ? ProfileStory.doorbell : nil, admin: admin,
                                                   devices: admin ? ProfileStory.ringDevices : [],
                                                   ringing: ["mobile_app_isti_s_iphone_homatic", "mobile_app_lilla_s_iphone_homatic"]))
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
            case .serverCertificate(let expired):
                ServerSettingsView(certificatePreset: ClientCertificate.Info(
                    name: "homatic-iphone", expires: Date(timeIntervalSince1970: expired ? 1_764_547_200 : 1_830_297_600)))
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
            case .feedback(.banner):
                FeedbackBanner(onOpen: {}, onDismiss: { _ in }, autoHide: false)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(AppBackground())
            case .feedback(let f): FeedbackView(trigger: .profile, preset: f.preset)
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
