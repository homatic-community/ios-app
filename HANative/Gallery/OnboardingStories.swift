#if DEBUG
import SwiftUI

/// One onboarding page as a catalog case. Permission states, players and compatibility come from here, not from iOS.
struct OnboardingStory {
    enum Screen {
        case welcome
        case server(OnboardingServerStep.Status?, error: String? = nil)
        /// VPN on, with the given local address.
        case serverVPN(local: String)
        /// The client certificate (mTLS) part open, with one imported.
        case serverCertificate
        case wifi(granted: Bool, current: String?, denied: Bool = false)
        case push(OnboardingPushStep.Permission)
        case music
        case dashboards
    }

    let screen: Screen
    var height: CGFloat = 760

    private static func story(_ title: String, _ screen: Screen) -> Story {
        Story(group: "Onboarding", title: title, config: [:], variants: [Story.Variant(name: "alap", states: [:])],
              kind: .onboarding(OnboardingStory(screen: screen)))
    }

    static let stories: [Story] = [
        story("Üdvözlés", .welcome),
        story("Szerver – üres", .server(nil)),
        story("Szerver – hibával", .server(nil, error: String(localized: "The local address doesn't answer as Home Assistant"))),
        story("Szerver – VPN", .serverVPN(local: "http://192.168.1.10:8123")),
        story("Szerver – VPN .local címmel", .serverVPN(local: "http://homeassistant.local:8123")),
        Story(group: "Onboarding", title: "Szerver – kliens-tanúsítvány", config: [:],
              variants: [Story.Variant(name: "alap", states: [:])],
              kind: .onboarding(OnboardingStory(screen: .serverCertificate, height: 1200))),
        story("Szerver – tanúsítványt kér", .server(nil, error: String(localized: "The server asks for a client certificate (mTLS) – import it under Client certificate."))),
        story("Szerver – betöltés", .server(.loading)),
        story("Szerver – kész", .server(.ready(entities: 412, dashboards: 6))),
        story("Wi-Fi – kérés előtt", .wifi(granted: false, current: nil)),
        story("Wi-Fi – SSID-vel", .wifi(granted: true, current: "Otthon-WiFi")),
        story("Wi-Fi – nincs Wi-Fi", .wifi(granted: true, current: nil)),
        story("Wi-Fi – elutasítva", .wifi(granted: false, current: nil, denied: true)),
        story("Értesítések – előtte", .push(.notAsked)),
        story("Értesítések – bekapcsolva", .push(.on)),
        story("Értesítések – elutasítva", .push(.denied)),
        story("Zene", .music),
        story("Dashboardok", .dashboards),
    ]

    static let dashboards = [
        DashboardInfo(urlPath: nil, title: "Áttekintés", icon: "mdi:home"),
        DashboardInfo(urlPath: "energia", title: "Energia", icon: "mdi:lightning-bolt"),
        DashboardInfo(urlPath: "music-assistant", title: "Zene", icon: "mdi:music", kind: .music),
        DashboardInfo(urlPath: "kamerak", title: "Kamerák", icon: "mdi:cctv"),
        DashboardInfo(urlPath: "kert", title: "Kert", icon: "mdi:flower"),
        DashboardInfo(urlPath: "admin", title: "Rendszer", icon: "mdi:cog", showInSidebar: false),
    ]

    static let reports: [String: DashboardCompatibility.Report] = [
        // Mixed: plugin-installable cards count as supported, only room-card is missing.
        "_default": .init(total: 44, unsupported: ["custom:room-card": 1],
                          viaPlugin: ["custom:weather-chart-card": 1, "custom:scheduler-card": 2]),
        "energia": .init(total: 18),
        "kamerak": .init(total: 9, unsupported: ["custom:webrtc-camera": 3, "custom:frigate-card": 1]),
        "kert": .init(total: 12, unsupported: ["custom:plant-card": 4]),
        "admin": .init(total: 0),
    ]
}

struct OnboardingStoryScreen: View {
    let story: OnboardingStory

    var body: some View {
        switch story.screen {
        case .welcome:
            OnboardingWelcome(pages: 6, animates: false) {}
        case .server(let status, let error):
            OnboardingServerStep(nav: nav(.server), status: status, error: error) { _ in }
        case .serverVPN(let local):
            OnboardingServerStep(nav: nav(.server), status: nil, vpn: true, local: local) { _ in }
        case .serverCertificate:
            OnboardingServerStep(nav: nav(.server), status: nil, certificate: ClientCertificate.Info(
                name: "homatic-iphone", expires: Date(timeIntervalSince1970: 1_830_297_600))) { _ in }
        case .wifi(let granted, let current, let denied):
            OnboardingWiFiStep(nav: nav(.wifi), saved: current.map { [$0] } ?? [], granted: granted, denied: denied,
                               current: current) { _ in }
        case .push(let permission):
            OnboardingPushStep(nav: nav(.push), preset: permission)
        case .music:
            OnboardingMusicStep(nav: nav(.music), players: MusicMock.speakers.map(\.name) + [MusicMock.hifi.name])
        case .dashboards:
            OnboardingDashboardsStep(nav: nav(.dashboards), dashboards: OnboardingStory.dashboards,
                                     reports: OnboardingStory.reports)
        }
    }

    private func nav(_ step: OnboardingStep) -> OnboardingNav {
        OnboardingNav(steps: Onboarding.steps(hasMusic: true), current: step, back: step == .server || step == .wifi ? nil : {})
    }
}
#endif
