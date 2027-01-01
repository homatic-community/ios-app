import AuthenticationServices
import SwiftUI

@main
struct HANativeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var credentials: Credentials?
    /// The store the onboarding signed in and loaded with; `RootView` takes it over.
    @State private var handoff: HAStore?
    @AppStorage(Appearance.key) private var appearance = Appearance.dark.rawValue
    @AppStorage(TextSize.key) private var textSize = TextSize.system.rawValue
    @AppStorage(Onboarding.doneKey) private var onboardingDone = false

    init() {
        // Covers (music) and dashboard pictures come back from disk instead of the network.
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        AppIntentsBridge.shared.install()
        let c = Credentials.load()
        _credentials = State(initialValue: c)
        #if DEBUG
        if Self.isUnitTestHost || Self.isEnvironmentSession { return } // never persist the flag from a test / env run
        #endif
        Onboarding.migrate(signedIn: c != nil)
        FeedbackSchedule.launch(onboarded: UserDefaults.standard.bool(forKey: Onboarding.doneKey))
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if Self.isUnitTestHost {
                    Color.clear // unit tests: no connection, no saved credentials touched
                } else if let launch = GalleryLaunch.current {
                    GalleryLaunchView(launch: launch)
                } else {
                    app
                }
                #else
                app
                #endif
            }
            .fontDesign(.rounded)
            .textSize(TextSize(rawValue: textSize) ?? .system)
            .preferredColorScheme(launchScheme ?? Appearance(rawValue: appearance)?.colorScheme ?? .dark)
        }
    }

    #if DEBUG
    /// Hosting `HANativeTests` (the scheme's test action sets `HA_UNIT_TESTS`).
    static let isUnitTestHost = ProcessInfo.processInfo.environment["HA_UNIT_TESTS"] != nil
    /// Pointed at a server by `HA_URL` / `HA_TOKEN`: straight to the app, no onboarding.
    static let isEnvironmentSession = ProcessInfo.processInfo.environment["HA_TOKEN"] != nil
    #endif

    private var showsApp: Bool {
        #if DEBUG
        if Self.isEnvironmentSession { return true }
        #endif
        return onboardingDone
    }

    private var launchScheme: ColorScheme? {
        #if DEBUG
        return GalleryLaunch.current?.colorScheme
        #else
        return nil
        #endif
    }

    @ViewBuilder private var app: some View {
        if let credentials, showsApp {
            RootView(store: handoff.flatMap { $0.credentials.auth == credentials.auth ? $0 : nil } ?? HAStore(credentials: credentials),
                     onSignIn: { handoff = nil; self.credentials = $0 }) {
                handoff = nil
                self.credentials = nil
                onboardingDone = false
                FeedbackSchedule.reset()
            }
            .id(credentials.auth.id)
        } else {
            OnboardingView(credentials: credentials) { c, store in
                handoff = store
                self.credentials = c
                onboardingDone = true
                FeedbackSchedule.setupFinished()
            }
        }
    }
}

/// Megjelenés – alapból sötét.
enum Appearance: String, CaseIterable, Identifiable {
    case dark, light, system
    static let key = "appearance"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dark: return String(localized: "Dark")
        case .light: return String(localized: "Light")
        case .system: return String(localized: "System")
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

/// In-app text size (like the web app's page zoom): the iOS setting by default, or a fixed Dynamic Type size.
/// Cards scale their icons and padding with it (`UIScale`), so a smaller size fits more on a row.
enum TextSize: String, CaseIterable, Identifiable {
    case system = "", xSmall, small, medium, large, xLarge
    static let key = "text_size"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return String(localized: "System")
        case .xSmall: return String(localized: "Extra small")
        case .small: return String(localized: "Small")
        case .medium: return String(localized: "Default")
        case .large: return String(localized: "Large")
        case .xLarge: return String(localized: "Extra large")
        }
    }
    var dynamicTypeSize: DynamicTypeSize? {
        switch self {
        case .system: return nil
        case .xSmall: return .xSmall
        case .small: return .small
        case .medium: return .large
        case .large: return .xLarge
        case .xLarge: return .xxLarge
        }
    }
}

extension View {
    @ViewBuilder func textSize(_ size: TextSize) -> some View {
        if let d = size.dynamicTypeSize { self.dynamicTypeSize(d) } else { self }
    }
}

/// App language: the OS language by default, or a fixed one. iOS picks the language when the app starts
/// (`AppleLanguages`), so a change shows after a restart.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "", en, hu
    static let key = "app_language"
    /// The choice the running app was started with.
    static let atLaunch = AppLanguage(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return String(localized: "System")
        case .en: return "English"
        case .hu: return "Magyar"
        }
    }

    static func apply(_ raw: String) {
        if raw.isEmpty { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        else { UserDefaults.standard.set([raw], forKey: "AppleLanguages") }
    }
}

struct RootView: View {
    var onSignIn: (Credentials) -> Void = { _ in }
    let onSignOut: () -> Void
    @State private var store: HAStore
    @State private var tab = ""
    @State private var profilePath: [DashboardInfo] = []
    /// Set after the first failed attempt: the loading screen offers the server settings (e.g. away without a remote URL).
    @State private var connectFailed = false
    @State private var showServerSettings = false
    /// Opened from a widget / Live Activity (`homatic://entity/<id>`).
    @State private var linkedEntity: String?
    /// The top feedback offer (`FeedbackSchedule`) and the survey it opens.
    @State private var feedbackBanner: FeedbackSchedule.Trigger?
    @State private var feedbackSheet: FeedbackSchedule.Trigger?
    @AppStorage("last_dashboard") private var lastDashboard = ""
    @AppStorage(DashboardOrder.key) private var dashboardOrder = ""
    @AppStorage(TabBarSettings.minimizeKey) private var minimizeTabBar = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var kiosk = KioskController()
    @State private var kioskLink = KioskLink()
    @AppStorage(KioskSettings.enabledKey) private var kioskEnabled = false
    @AppStorage(KioskSettings.dashboardKey) private var kioskDashboardID = ""
    @AppStorage(KioskSettings.idleReturnKey) private var kioskIdleReturn = KioskSettings.defaultIdleReturn
    @AppStorage(KioskSettings.dimAfterKey) private var kioskDimAfter = KioskSettings.defaultDimAfter
    @AppStorage(KioskSettings.dimBrightnessKey) private var kioskDimBrightness = KioskSettings.defaultDimBrightness
    @AppStorage(KioskSettings.wakeBrightnessKey) private var kioskWakeBrightness = KioskSettings.defaultWakeBrightness
    @AppStorage(KioskSettings.keepAwakeKey) private var kioskKeepAwake = KioskSettings.KeepAwake.always.rawValue
    @AppStorage(KioskSettings.requireAuthKey) private var kioskRequireAuth = true
    @AppStorage(KioskSettings.clockKey) private var kioskClock = true
    @AppStorage(KioskSettings.statusLineKey) private var kioskStatusLine = true
    @AppStorage(KioskSettings.entitiesKey) private var kioskEntities = ""
    @AppStorage(KioskSettings.hideStatusBarKey) private var kioskHideStatusBar = true

    /// Bottom bar: up to 4 sidebar dashboards + Profil (max 5 items).
    static let maxDashboardTabs = 4
    static let profileTab = "_profil"

    /// `store`: a new one for saved credentials, the onboarding's already loaded one, or a mock (`HA_FIXTURE`).
    init(store: HAStore, onSignIn: @escaping (Credentials) -> Void = { _ in }, onSignOut: @escaping () -> Void) {
        _store = State(initialValue: store)
        self.onSignIn = onSignIn
        self.onSignOut = onSignOut
    }

    /// The app's own order (Profil → Dashboardok sorrendje), else the HA sidebar order.
    private var orderedDashboards: [DashboardInfo] { DashboardOrder.apply(store.dashboards, raw: dashboardOrder) }
    private var tabDashboards: [DashboardInfo] { KioskSettings.tabs(DashboardOrder.tabs(orderedDashboards), kiosk: kioskDashboard) }
    /// Kiosk mode's start dashboard (nil: kiosk mode off).
    private var kioskDashboard: DashboardInfo? {
        guard kioskEnabled else { return nil }
        return KioskSettings.dashboard(saved: kioskDashboardID, tabs: DashboardOrder.tabs(orderedDashboards), all: orderedDashboards)
    }

    private var kioskConfig: KioskController.Config {
        var unit: TimeInterval = 60
        #if DEBUG
        // Simulator checks: the minutes in the settings count as seconds.
        if ProcessInfo.processInfo.environment["HA_KIOSK_SECONDS"] != nil { unit = 1 }
        #endif
        return .make(enabled: kioskEnabled, idleReturn: kioskIdleReturn, dimAfter: kioskDimAfter,
                     dimBrightness: kioskDimBrightness, wakeBrightness: kioskWakeBrightness, keepAwake: kioskKeepAwake, requireAuth: kioskRequireAuth, unit: unit)
    }
    private var otherDashboards: [DashboardInfo] {
        let ids = Set(tabDashboards.map(\.id))
        return orderedDashboards.filter { !ids.contains($0.id) }
    }

    var body: some View {
        Group {
            if store.connection.needsLogin {
                ReloginView(credentials: store.credentials, onSignIn: onSignIn, onSignOut: signOut)
            } else if store.dashboards.isEmpty {
                VStack(spacing: 12) {
                    LoadingView(text: statusText)
                    if connectFailed {
                        Button { showServerSettings = true } label: {
                            Label("Server settings", systemImage: "server.rack")
                        }
                        .buttonStyle(.bordered)
                        .padding(.top, 8)
                        Button("Sign out", role: .destructive, action: signOut)
                            .font(.footnote)
                    }
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppBackground())
                .animation(.default, value: connectFailed)
                .onChange(of: store.connection.status) { _, s in
                    if case .failed = s { connectFailed = true }
                }
                .sheet(isPresented: $showServerSettings) {
                    NavigationStack {
                        ServerSettingsView()
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showServerSettings = false } }
                            }
                    }
                    .environment(store)
                }
            } else {
                TabView(selection: $tab) {
                    ForEach(tabDashboards) { d in
                        Tab(d.title, systemImage: Icons.symbol(mdi: d.icon, entity: nil), value: d.id) {
                            NavigationStack {
                                Group {
                                    if d.kind == .music {
                                        MusicScreen()
                                    } else {
                                        DashboardScreen(dashboard: d, onOpenDashboard: openFromCard, isRoot: true)
                                    }
                                }
                                .kioskTabBar(kiosk)
                            }
                        }
                    }
                    Tab(value: Self.profileTab) {
                        NavigationStack(path: $profilePath) {
                            ProfileView(others: otherDashboards, onSignOut: signOut)
                                .scrollContentBackground(.hidden)
                                .background(AppBackground())
                                .kioskTabBar(kiosk)
                                .navigationDestination(for: DashboardInfo.self) { d in
                                    Group {
                                        if d.kind == .music {
                                            MusicScreen()
                                        } else {
                                            DashboardScreen(dashboard: d, onOpenDashboard: openFromCard)
                                        }
                                    }
                                    .kioskTabBar(kiosk)
                                }
                        }
                    } label: {
                        Label {
                            Text("Profile")
                        } icon: {
                            if let icon = store.avatar.tabIcon {
                                Image(uiImage: icon).renderingMode(.original)
                            } else {
                                Image(systemName: "person.crop.circle")
                            }
                        }
                    }
                }
                .themedTabBar(minimize: minimizeTabBar)
                .background(KioskTouchLayer(controller: kiosk, enabled: kioskEnabled))
                .task(id: store.avatarKey) { await store.refreshAvatar() }
                // Under the navigation bar, the same one on every tab and pushed screen.
                .overlay(alignment: .top) { ConnectionIndicator().padding(.top, 52) }
                .overlay(alignment: .top) {
                    if let t = feedbackBanner {
                        FeedbackBanner {
                            FeedbackSchedule.answered()
                            Telemetry.signal("Feedback.bannerTapped", ["trigger": t.rawValue])
                            feedbackBanner = nil
                            feedbackSheet = t
                        } onDismiss: { byUser in
                            if byUser {
                                FeedbackSchedule.answered()
                                Telemetry.signal("Feedback.dismissed", ["trigger": t.rawValue])
                            }
                            feedbackBanner = nil
                        }
                        .padding(.horizontal, 16).padding(.top, 4)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.35), value: feedbackBanner)
                .task(id: scenePhase) { await offerFeedback() }
                .sheet(item: $feedbackSheet) { t in
                    NavigationStack {
                        FeedbackView(trigger: t)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { feedbackSheet = nil } }
                            }
                    }
                    .environment(store)
                }
            }
        }
        .environment(store)
        .environment(kiosk)
        .environment(\.kioskResetEpoch, kiosk.resetEpoch)
        .errorToast(store)
        .overlay {
            if kiosk.dimmed {
                KioskScreensaverLive(dashboard: kioskDashboard, showsClock: kioskClock, showsStatus: kioskStatusLine,
                                     entities: KioskSettings.entities(kioskEntities)) { kiosk.activity() }
                    .environment(store)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.6), value: kiosk.dimmed)
        // Over the screen saver too: a ring wakes the kiosk.
        .doorbell(kiosk)
        .environment(store)
        .statusBarHidden(kioskEnabled && kioskHideStatusBar)
        .persistentSystemOverlays(kioskEnabled ? .hidden : .automatic)
        .onChange(of: kioskConfig, initial: true) { _, c in kiosk.config = c }
        .task(id: kioskEnabled) { if kioskEnabled { await kiosk.run() } }
        .task(id: "\(kioskEnabled)|\(store.epoch)") {
            if kioskEnabled { await kioskLink.connected(store, kiosk) } else { kioskLink.stop(kiosk) }
        }
        .onChange(of: kiosk.resetEpoch) { resetToKiosk() }
        .onChange(of: kiosk.pendingOpen) { _, o in
            guard let o else { return }
            kiosk.pendingOpen = nil
            if let id = o.dashboard, let d = store.dashboards.first(where: { $0.id == id || $0.urlPath == id }) { open(d) }
            if let e = o.entityID { linkedEntity = e }
        }
        .onAppear {
            store.start()
            #if DEBUG
            if store.connection.mock != nil { return } // offline run: Siri keeps using the real server
            #endif
            AppIntentsBridge.shared.store = store
        }
        .onChange(of: store.dashboards) { _, list in
            guard tab.isEmpty else { return }
            var wanted = lastDashboard
            #if DEBUG
            if let d = ProcessInfo.processInfo.environment["HA_DASHBOARD"] { wanted = d }
            #endif
            if let k = kioskDashboard { tab = k.id; return }
            if let d = list.first(where: { $0.id == wanted }) { open(d) } else { tab = tabDashboards.first?.id ?? Self.profileTab }
        }
        .onChange(of: tab) { _, t in if t != Self.profileTab { lastDashboard = t } }
        .onChange(of: store.epoch) { _, e in
            // The home's shape, once per launch: sizes as buckets, nothing that names anything.
            guard e > 0 else { return }
            Telemetry.once("App.home", ["entities": Telemetry.bucket(store.entityIDs.count),
                                        "dashboards": Telemetry.bucket(store.dashboards.count),
                                        "music": String(store.hasMusic), "route": store.connection.route.map { "\($0)" } ?? "-"])
        }
        .onOpenURL { url in
            Telemetry.signal("App.deepLink", ["entity": String(DeepLink.entityID(url) != nil)])
            if let id = DeepLink.entityID(url) { linkedEntity = id }
        }
        .onChange(of: PushManager.shared.pendingLink, initial: true) { _, url in
            // A tapped notification (also the one that launched the app).
            guard let url else { return }
            PushManager.shared.pendingLink = nil
            if let id = DeepLink.entityID(url) { linkedEntity = id }
        }
        .sheet(item: Binding(get: { linkedEntity.map(IdentifiedString.init) }, set: { linkedEntity = $0?.id })) { item in
            MoreInfoSheet(entityID: item.id)
                .presentationDetents([.medium, .large])
                .environment(store)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.connection.appBecameActive(); kiosk.foregrounded() }
            if phase == .background { kiosk.backgrounded() }
        }
    }

    /// A few seconds after coming to the foreground, if it's due and nothing else is up.
    private func offerFeedback() async {
        guard scenePhase == .active, feedbackBanner == nil, !kioskEnabled else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        guard !Task.isCancelled, linkedEntity == nil, feedbackSheet == nil, let t = FeedbackSchedule.due() else { return }
        FeedbackSchedule.shown()
        Telemetry.signal("Feedback.shown", ["trigger": t.rawValue])
        feedbackBanner = t
    }

    /// Kiosk idle reset: everything open closes, the start dashboard comes back (its own sheets: `kioskResetEpoch`).
    private func resetToKiosk() {
        linkedEntity = nil
        feedbackSheet = nil
        feedbackBanner = nil
        showServerSettings = false
        profilePath = []
        if let k = kioskDashboard { tab = k.id }
    }

    /// A card's `navigate` to another dashboard: in a locked kiosk only after the unlock (`KioskController.allowLeave`),
    /// otherwise nothing happens. HA's own `command_kiosk_open` still goes through `open` directly.
    private func openFromCard(_ d: DashboardInfo) {
        guard kioskEnabled, kiosk.hidesChrome, d.id != kioskDashboard?.id else { return open(d) }
        Task { if await kiosk.allowLeave() { open(d) } }
    }

    /// Tab dashboards switch tab; the rest open under Profil.
    private func open(_ d: DashboardInfo) {
        if tabDashboards.contains(d) {
            tab = d.id
        } else {
            tab = Self.profileTab
            profilePath = [d]
        }
    }

    private func signOut() {
        #if DEBUG
        if store.connection.mock != nil { return } // offline run: keep the real saved credentials
        #endif
        Telemetry.signal("Settings.signOut")
        Telemetry.setServer(nil)
        let connection = store.connection
        // Stops now, revokes the refresh token in the background – with the client certificate (mTLS), deleted after.
        let certificate = ClientCertificate.info
        Task {
            await connection.signOut()
            if let certificate { ClientCertificate.remove(unlessReplaced: certificate) }
        }
        Credentials.clear()
        EntityCatalog.clear()
        WidgetSync.clear()
        UserAvatar.clear()
        store.plugins.endAllSessions()
        PluginHost.wipeAll()
        onSignOut()
    }

    private var statusText: String {
        switch store.connection.status {
        case .failed(let m): return m
        default: return String(localized: "Connecting…")
        }
    }
}

struct ProfileView: View {
    let others: [DashboardInfo]
    let onSignOut: () -> Void
    @Environment(HAStore.self) private var store
    @Environment(KioskController.self) private var kiosk
    @AppStorage(KioskSettings.enabledKey) private var kioskEnabled = false
    @AppStorage(Appearance.key) private var appearance = Appearance.dark.rawValue
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system.rawValue

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    AvatarView(size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.avatar.name).font(.headline)
                        Text(store.avatar.role).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            if kioskEnabled, kiosk.chromeVisible {
                Section {
                    Button { kiosk.hideChrome() } label: {
                        Label("Back to kiosk mode", systemImage: "rectangle.inset.filled")
                    }
                }
            }
            if !others.isEmpty {
                Section("More dashboards") {
                    ForEach(others) { d in
                        NavigationLink(value: d) {
                            Label(d.title, systemImage: Icons.symbol(mdi: d.icon, entity: nil))
                        }
                    }
                }
            }
            Section("Server") {
                NavigationLink { ServerSettingsView() } label: {
                    LabeledContent {
                        Text(store.connection.shortStatus)
                    } label: {
                        Label("Server", systemImage: "server.rack")
                        if let url = store.connection.baseURL { Text(url.host() ?? url.absoluteString) }
                    }
                }
                if store.isAdmin {
                    NavigationLink { HASettingsView() } label: {
                        Label("Home Assistant settings", systemImage: "gearshape.2")
                    }
                }
            }
            Section("On this iPhone") {
                NavigationLink { NotificationSettingsView() } label: {
                    LabeledContent {
                        Text(PushManager.shared.isOn ? "On" : "Off")
                    } label: {
                        Label("Notifications", systemImage: "bell")
                    }
                }
                NavigationLink { LocationSettingsView() } label: {
                    LabeledContent {
                        Text(LocationTracker.shared.isEnabled ? "On" : "Off")
                    } label: {
                        Label("Location", systemImage: "location")
                    }
                }
                NavigationLink { SiriSettingsScreen() } label: {
                    Label("Siri, Widgets & Shortcuts", systemImage: "waveform")
                }
            }
            Section("App") {
                NavigationLink { AppearanceSettingsView() } label: {
                    LabeledContent {
                        Text((Appearance(rawValue: appearance) ?? .dark).title)
                    } label: {
                        Label("Appearance", systemImage: "circle.lefthalf.filled")
                    }
                }
                NavigationLink { LanguageSettingsView() } label: {
                    LabeledContent {
                        Text((AppLanguage(rawValue: language) ?? .system).title)
                    } label: {
                        Label("Language", systemImage: "globe")
                    }
                }
                NavigationLink { DashboardOrderView() } label: {
                    Label("Tab bar", systemImage: "dock.rectangle")
                }
                NavigationLink { KioskSettingsView() } label: {
                    LabeledContent {
                        Text(kioskEnabled ? "On" : "Off")
                    } label: {
                        Label("Kiosk mode", systemImage: "rectangle.inset.filled")
                    }
                }
                NavigationLink { DoorbellSettingsView() } label: {
                    Label("Doorbell", systemImage: "video.doorbell")
                }
                NavigationLink { CommunityExtensionsView() } label: {
                    LabeledContent {
                        let n = store.plugins.installed.count
                        if n > 0 { Text("\(n)") }
                    } label: {
                        Label("Community extensions", systemImage: "puzzlepiece.extension")
                    }
                }
            }
            Section {
                NavigationLink { DiagnosticsView() } label: {
                    Label("Diagnostics", systemImage: "stethoscope")
                }
                NavigationLink { FeedbackView(trigger: .profile) } label: {
                    Label("Feedback", systemImage: "bubble.left.and.text.bubble.right")
                }
            }
            Section {
                Button("Sign out", role: .destructive, action: onSignOut)
            }
        }
        .navigationTitle("Profile")
        .task(id: store.avatarKey) { await store.refreshAvatar() }
    }
}

/// HA login for the given addresses: on the https remote if set, else on the local address once it answers as HA.
enum LoginFlow {
    /// Saved credentials with the new refresh token; nil if the user closed the login page.
    @MainActor
    static func run(_ c: Credentials, webAuth: WebAuthenticationSession) async throws -> Credentials? {
        let base: URL
        if let r = c.remoteURL { base = r }
        else if let l = c.localURL, await HAConnection.looksLikeHA(l, timeout: 5) { base = l }
        else { throw ServerAddress.Invalid(message: String(localized: "The local address doesn't answer as Home Assistant")) }
        let auth: Credentials.Auth
        do {
            auth = try await HAAuth.login(base: base) { url in
                // mTLS: the browser sheet can't present the client certificate.
                if ClientCertificate.isSet { return try await InAppLogin.authenticate(url) }
                return try await webAuth.authenticate(using: url, callback: .customScheme("homatic"),
                                                      preferredBrowserSession: .ephemeral, additionalHeaderFields: [:])
            }
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            return nil
        }
        var signedIn = c
        signedIn.auth = auth
        signedIn.save()
        return signedIn
    }
}

/// The refresh token was revoked in HA: sign in again (same addresses) or sign out.
struct ReloginView: View {
    let credentials: Credentials
    let onSignIn: (Credentials) -> Void
    let onSignOut: () -> Void
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var signingIn = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 44)).foregroundStyle(.secondary)
            Text("The session has expired. Please sign in again.")
                .multilineTextAlignment(.center)
            if let error { Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
            Button { Task { await signIn() } } label: {
                if signingIn { ProgressView() } else { Text("Sign in") }
            }
            .buttonStyle(.borderedProminent)
            .disabled(signingIn)
            .padding(.top, 6)
            Button("Sign out", role: .destructive, action: onSignOut).font(.footnote)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppBackground())
    }

    private func signIn() async {
        error = nil
        signingIn = true; defer { signingIn = false }
        do { if let c = try await LoginFlow.run(credentials, webAuth: webAuth) { onSignIn(c) } }
        catch { self.error = ClientCertificate.explain(error) ?? error.localizedDescription }
    }
}
