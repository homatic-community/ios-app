import SwiftUI

/// The numbered onboarding steps (the welcome page comes before them, unnumbered).
enum OnboardingStep: Hashable {
    case server, wifi, push, music, dashboards

    var title: String {
        switch self {
        case .server: return String(localized: "Server")
        case .wifi: return String(localized: "Wi-Fi")
        case .push: return String(localized: "Notifications")
        case .music: return String(localized: "Music")
        case .dashboards: return String(localized: "Dashboards")
        }
    }
}

enum Onboarding {
    /// UserDefaults: the onboarding has been finished (cleared on sign-out).
    static let doneKey = "onboarding_done"

    /// Once, on the first launch of a build with onboarding: someone already signed in has nothing to set up again.
    static func migrate(_ defaults: UserDefaults = .standard, signedIn: Bool) {
        guard defaults.object(forKey: doneKey) == nil else { return }
        defaults.set(signedIn, forKey: doneKey)
    }

    /// Music only with Music Assistant (same condition as the Music tab). No home Wi-Fi over a VPN (always local).
    static func steps(hasMusic: Bool, viaVPN: Bool = false) -> [OnboardingStep] {
        [.server] + (viaVPN ? [] : [.wifi]) + [.push] + (hasMusic ? [.music] : []) + [.dashboards]
    }

    /// `ssid` trimmed and appended unless empty or already listed.
    static func adding(_ ssid: String, to list: [String]) -> [String] {
        let s = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !list.contains(s) else { return list }
        return list + [s]
    }
}

/// First launch (and after sign-out): welcome → server → Wi-Fi → notifications → music (with MA) → dashboards.
/// The store starts right after sign-in and is handed to the app at the end, so nothing loads twice.
struct OnboardingView: View {
    let onFinish: (Credentials, HAStore) -> Void
    @State private var welcome = true
    @State private var step = OnboardingStep.server
    @State private var store: HAStore?
    @State private var reports: [String: DashboardCompatibility.Report]?
    @State private var startedAt = Date()
    @State private var signedInAt: Date?

    /// `credentials`: already signed in (the app was closed mid-onboarding) – the server step shows the connection.
    init(credentials: Credentials?, onFinish: @escaping (Credentials, HAStore) -> Void) {
        self.onFinish = onFinish
        _store = State(initialValue: credentials.map { HAStore(credentials: $0) })
    }

    private var loaded: Bool { (store?.epoch ?? 0) > 0 }

    /// While the store loads, the music step stays in the list (it is where the user waits).
    private var steps: [OnboardingStep] {
        Onboarding.steps(hasMusic: loaded ? store?.hasMusic == true : step == .music,
                         viaVPN: store?.credentials.viaVPN == true)
    }

    var body: some View {
        Group {
            if welcome {
                OnboardingWelcome(pages: steps.count + 1) {
                    Telemetry.signal("Onboarding.step", ["step": "server"])
                    withAnimation { welcome = false }
                }
            } else {
                current
            }
        }
        .transition(.opacity)
        .animation(.default, value: step)
        .onAppear {
            store?.start()
            Telemetry.once("Onboarding.started", ["resumed": String(store != nil)])
        }
        .onChange(of: step) { _, s in Telemetry.signal("Onboarding.step", ["step": "\(s)"]) }
        .onChange(of: loaded) { _, isLoaded in
            guard isLoaded, let store else { return }
            Telemetry.signal("Onboarding.homeLoaded", ["entities": Telemetry.bucket(store.entityIDs.count),
                                                       "dashboards": Telemetry.bucket(store.dashboards.count),
                                                       "music": String(store.hasMusic)],
                             value: signedInAt.map { Date().timeIntervalSince($0) })
        }
        .onChange(of: reports) { _, r in
            guard let r else { return }
            let total = r.values.reduce(0) { $0 + $1.total }, supported = r.values.reduce(0) { $0 + $1.supported }
            let percent = total == 0 ? 100 : supported * 100 / total
            let viaPlugin = r.values.reduce(0) { $0 + $1.viaPlugin.values.reduce(0, +) }
            Telemetry.signal("Onboarding.compatibility", ["coverage": String(percent / 10 * 10), "cards": Telemetry.bucket(total),
                                                          "viaPlugin": Telemetry.bucket(viaPlugin)],
                             value: Double(percent))
        }
        .onChange(of: store?.epoch) {
            // Waited on the music step and there is no MA: straight on.
            if step == .music, loaded, store?.hasMusic != true { step = .dashboards }
            if reports == nil, loaded, let store { Task { reports = await DashboardCompatibility.load(store) } }
        }
    }

    @ViewBuilder private var current: some View {
        let nav = OnboardingNav(steps: steps, current: step, next: next, back: back)
        switch step {
        case .server:
            OnboardingServerStep(nav: nav, status: serverStatus, onSignedIn: signedIn)
        case .wifi:
            OnboardingWiFiStep(nav: nav, saved: store?.credentials.homeSSIDs ?? [], live: true) { ssids in
                Telemetry.signal("Onboarding.wifi", ["networks": Telemetry.bucket(ssids.count)])
                guard let store, ssids != store.credentials.homeSSIDs else { return }
                var c = store.credentials
                c.homeSSIDs = ssids
                store.connection.update(c)
            }
        case .push:
            OnboardingPushStep(nav: nav, live: true, userName: userName)
        case .music:
            if let store, loaded {
                OnboardingMusicStep(nav: nav, players: store.musicPlayers.map { store.entity($0).name })
            } else {
                loading(nav)
            }
        case .dashboards:
            if let store, loaded {
                OnboardingDashboardsStep(nav: nav, dashboards: store.dashboards, reports: reports)
            } else {
                loading(nav)
            }
        }
    }

    private func loading(_ nav: OnboardingNav) -> some View {
        OnboardingPage(nav: nav, primary: "Continue", primaryDisabled: true, action: {}, later: next) {
            LoadingView(text: loadingText)
                .frame(maxWidth: .infinity, minHeight: 360)
        }
    }

    private var loadingText: String {
        if case .failed(let m) = store?.connection.status { return m }
        return String(localized: "Loading your home…")
    }

    private var serverStatus: OnboardingServerStep.Status? {
        guard let store else { return nil }
        if case .failed(let m) = store.connection.status, !loaded { return .failed(m) }
        return loaded ? .ready(entities: store.entityIDs.count, dashboards: store.dashboards.count) : .loading
    }

    private func signedIn(_ c: Credentials) {
        signedInAt = Date()
        let s = HAStore(credentials: c)
        store = s
        reports = nil
        s.start()
    }

    private func next() {
        guard let i = steps.firstIndex(of: step) else { return }
        // Music isn't known before the store loads: wait on its step (it moves on by itself without MA).
        if step == .push, !loaded { step = .music; return }
        if i + 1 < steps.count { step = steps[i + 1] } else { finish() }
    }

    private var back: (() -> Void)? {
        guard let i = steps.firstIndex(of: step), i > 1 else { return nil } // not back into the signed-in server step
        return { step = steps[i - 1] }
    }

    private func finish() {
        guard let store else { return }
        Telemetry.signal("Onboarding.completed", ["push": String(PushManager.shared.isOn),
                                                  "homeWiFi": Telemetry.bucket(store.credentials.homeSSIDs.count)],
                         value: Date().timeIntervalSince(startedAt))
        onFinish(store.credentials, store)
    }

    /// The signed-in HA user's display name, for the push device's name. Capped: it runs before the button shows busy.
    private func userName() async -> String {
        (try? await store?.connection.command(.object(["type": .string("auth/current_user")]), timeout: 3))?["name"]?.string ?? ""
    }
}
