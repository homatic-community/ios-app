#if DEBUG
import SwiftUI

/// Debug launch modes (launch environment):
/// `HA_GALLERY=1` catalog · `HA_STORY=<shot id>` one story full screen (screenshots; `HA_STORY_PAGE=n` scrolls to page n,
/// `HA_SCHEME=light` light mode) · `HA_STORY=list` prints every shot id with its schemes and quits · `HA_FIXTURE=<name>` the whole app on a fixture snapshot, offline · `HA_FIXTURE_STORIES=<dir or name>` adds the views of
/// those fixtures (e.g. `plugin-gallery`) as stories, shot in dark and light.
enum GalleryLaunch {
    case gallery, list, story(String), fixture(String)

    static let current: GalleryLaunch? = {
        let env = ProcessInfo.processInfo.environment
        if let f = env["HA_FIXTURE"], !f.isEmpty { return .fixture(f) }
        if let s = env["HA_STORY"], !s.isEmpty { return s == "list" ? .list : .story(s) }
        if env["HA_GALLERY"] == "1" { return .gallery }
        // On a phone (no launch env from the home screen): a fixture name in Documents/fixtures/launch.txt, empty = off.
        let launch = MockBackend.fixturesDirectory.appendingPathComponent("launch.txt")
        if let f = try? String(contentsOf: launch, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty {
            return .fixture(f)
        }
        return nil
    }()

    /// Story screenshots force their scheme on the whole window (glass renders from the window's trait, so an
    /// environment-only override isn't faithful); everything else follows the app's appearance setting.
    var colorScheme: ColorScheme? {
        guard case .story = self else { return nil }
        return ProcessInfo.processInfo.environment["HA_SCHEME"] == "light" ? .light : .dark
    }

    /// Unbuffered stdout line – `scripts/stories.mjs` waits for these.
    static func emit(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

struct GalleryLaunchView: View {
    let launch: GalleryLaunch

    var body: some View {
        switch launch {
        case .gallery:
            GalleryScreen()
        case .list:
            Color.clear.onAppear {
                // "<shot id> dark light" – whole dashboards are shot in dark only (the pages would double).
                for s in Stories.all {
                    let schemes = if case .view = s.kind, !RealDashboards.requested.contains(where: { $0.id == s.id }) { "dark" } else { "dark light" }
                    for v in s.variants { GalleryLaunch.emit("\(s.shotID(v)) \(schemes)") }
                }
                for s in RealDashboards.requested { GalleryLaunch.emit("FIXTURE_STORY \(s.id)") }
                GalleryLaunch.emit("STORY_LIST_END")
                // Give the console pty time to drain – an immediate exit truncates the list.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(0) }
            }
        case .story(let id):
            StoryShotView(shotID: id)
        case .fixture(let name):
            FixtureRootView(name: name)
        }
    }
}

/// The real app (tabs, dashboards, more-info, statistics) on a fixture snapshot.
struct FixtureRootView: View {
    let name: String
    @State private var store: HAStore?

    init(name: String) {
        self.name = name
        _store = State(initialValue: (try? MockBackend.loadFixture(name)).map { HAStore(mock: MockBackend(fixture: $0)) })
    }

    /// Off until the fixture's plugins are installed (a dashboard drawn earlier would show install placeholders).
    @State private var ready = false

    var body: some View {
        if let store {
            if ready || store.connection.mock?.pluginsPreinstall == nil {
                RootView(store: store) {}
            } else {
                ProgressView("Pluginok telepítése…")
                    .task { await store.plugins.preinstallFixturePlugins(); ready = true }
            }
        } else {
            ContentUnavailableView("Nincs ilyen fixture", systemImage: "doc.questionmark",
                                   description: Text(MockBackend.fixturesDirectory.appendingPathComponent("\(name).json").path))
        }
    }
}

// MARK: - Catalog

struct GalleryScreen: View {
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(Stories.groups, id: \.self) { g in
                    let items = Stories.all.filter { $0.group == g && matches($0) }
                    if !items.isEmpty {
                        Section(g) {
                            ForEach(items) { s in
                                NavigationLink(value: s.id) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(s.title)
                                        if s.variants.count > 1 {
                                            Text(s.variants.map(\.name).joined(separator: " · "))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $search)
            .navigationTitle("Katalógus")
            .navigationDestination(for: String.self) { id in
                if let s = Stories.all.first(where: { $0.id == id }) { StoryDetail(story: s) }
            }
        }
    }

    private func matches(_ s: Story) -> Bool {
        search.isEmpty || "\(s.group) \(s.title)".localizedCaseInsensitiveContains(search)
    }
}

/// One story: every width × dark / light, a state picker and the mock's service-call log.
struct StoryDetail: View {
    let story: Story
    @State private var variant: String
    @State private var mock: MockBackend
    @State private var store: HAStore
    @State private var showConfig = false

    init(story: Story) {
        self.story = story
        let v = story.variants[0]
        let m = story.mock(v)
        _variant = State(initialValue: v.name)
        _mock = State(initialValue: m)
        _store = State(initialValue: story.store(m))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if story.variants.count > 3 {
                    variantPicker.pickerStyle(.menu)
                } else if story.variants.count > 1 {
                    variantPicker.pickerStyle(.segmented)
                }
                ForEach(story.widths, id: \.self) { w in
                    ForEach([ColorScheme.dark, .light], id: \.self) { scheme in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(Int(w)) pt · \(scheme == .dark ? "sötét" : "világos")")
                                .font(.caption2.monospaced()).foregroundStyle(.secondary)
                            StoryCanvas(story: story, width: w, scheme: scheme)
                        }
                    }
                }
                callLog
                DisclosureGroup("Config", isExpanded: $showConfig) {
                    Text(story.config.prettyText).font(.caption2.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote)
            }
            .padding(12)
        }
        .storyHost(store: store, config: story.config)
        .navigationTitle(story.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { store.start(); await story.prepare(store) }
        .onChange(of: variant) { _, name in
            if let v = story.variants.first(where: { $0.name == name }) { mock.replaceStates(v.states) }
        }
    }

    private var variantPicker: some View {
        Picker("Állapot", selection: $variant) {
            ForEach(story.variants) { Text($0.name).tag($0.name) }
        }
    }

    @ViewBuilder private var callLog: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Szolgáltatáshívások").font(.footnote.weight(.semibold))
            if mock.calls.isEmpty {
                Text("Még nincs – koppints / húzz a kártyán.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(mock.calls.enumerated().reversed()), id: \.offset) { _, c in
                Text(c).font(.caption.monospaced())
            }
        }
    }
}

// MARK: - Rendering

/// A story as it would sit on a dashboard: a card in a one-card section, or a whole view, at `width`.
struct StoryCanvas: View {
    let story: Story
    let width: CGFloat
    let scheme: ColorScheme

    var body: some View {
        if case .music(let music) = story.kind {
            // A whole screen: no section padding, the screen's own height.
            MusicStoryScreen(screen: music.screen)
                .frame(width: width, height: music.height)
                .background(AppBackground())
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.screenWidth, width)
                .environment(\.colorScheme, scheme)
        } else if case .siri(let siri) = story.kind {
            SiriStoryScreen(story: siri)
                .frame(width: width, height: siri.height)
                .background(AppBackground())
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.screenWidth, width)
                .environment(\.colorScheme, scheme)
        } else if case .profile(let profile) = story.kind {
            ProfileStoryScreen(story: profile)
                .frame(width: width, height: profile.height)
                .background(AppBackground())
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.screenWidth, width)
                .environment(\.colorScheme, scheme)
        } else if case .onboarding(let onboarding) = story.kind {
            OnboardingStoryScreen(story: onboarding)
                .frame(width: width, height: onboarding.height)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.screenWidth, width)
                .environment(\.colorScheme, scheme)
        } else if case .widget(let widget) = story.kind {
            WidgetStoryCanvas(story: widget)
                .frame(width: width, alignment: .topLeading)
                .padding(.vertical, 8)
                .background(AppBackground())
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.colorScheme, scheme)
        } else if case .connection(let kind) = story.kind {
            ConnectionPill(kind: kind)
                .frame(width: width, height: 64)
                .background(AppBackground())
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.colorScheme, scheme)
        } else if case .moreInfo(let height, let landscape) = story.kind {
            // Sideways: laid out landscape (height × width), then turned so it reads like the rotated phone.
            MoreInfoSheet(entityID: story.config["entity"]?.string ?? "")
                .environment(\.verticalSizeClass, landscape ? .compact : .regular)
                .frame(width: landscape ? height : width, height: landscape ? width : height)
                .rotationEffect(.degrees(landscape ? 90 : 0))
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.screenWidth, width)
                .environment(\.colorScheme, scheme)
        } else if case .strategy(let height) = story.kind {
            StrategyStoryScreen(config: story.config)
                .frame(width: width, height: height)
                .background(AppBackground())
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.screenWidth, width)
                .environment(\.colorScheme, scheme)
        } else if case .plugin(let p) = story.kind, !p.isCard {
            PluginStoryScreen(story: p)
                .frame(width: width, height: p.height)
                .background(AppBackground())
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.screenWidth, width)
                .environment(\.colorScheme, scheme)
        } else if case .loading(let height) = story.kind {
            LoadingView(animates: false)
                .frame(width: width, height: height)
                .background(AppBackground())
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.colorScheme, scheme)
        } else {
            canvas
        }
    }

    private var canvas: some View {
        Group {
            switch story.kind {
            case .card, .plugin: SectionView(section: ["cards": [story.config]])
            case .view: ViewRenderer(view: story.config, width: width)
            case .music, .siri, .profile, .loading, .widget, .onboarding, .connection, .moreInfo, .strategy: EmptyView()
            }
        }
        .padding(12)
        .frame(maxWidth: width, alignment: .topLeading)
        .frame(minHeight: 40, alignment: .top)
        .background(AppBackground())
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .environment(\.screenWidth, width)
        .environment(\.colorScheme, scheme)
        .textSize(story.textSize)
    }
}

/// What a dashboard screen provides around its cards: the store, a context, more-info and pop-up sheets.
private struct StoryHost: ViewModifier {
    let store: HAStore
    let config: JSON
    @State private var ctx = DashboardContext()

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { ctx.moreInfoEntity.map(IdentifiedString.init) }, set: { ctx.moreInfoEntity = $0?.id })) { item in
                MoreInfoSheet(entityID: item.id, icon: ctx.moreInfoIcon)
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: Binding(get: { ctx.presentedPopup.map(IdentifiedString.init) }, set: { ctx.presentedPopup = $0?.id })) { item in
                PopupSheet(hash: item.id)
                    .presentationDetents([.medium, .large])
            }
            .alert(ctx.pendingConfirmation?.text ?? "", isPresented: Binding(
                get: { ctx.pendingConfirmation != nil }, set: { if !$0 { ctx.pendingConfirmation = nil } })) {
                Button("Mégse", role: .cancel) { ctx.pendingConfirmation = nil }
                Button("Igen") { ctx.pendingConfirmation?.run(); ctx.pendingConfirmation = nil }
            }
            .environment(ctx)
            .environment(store)
            .errorToast(store)
            .onAppear { ctx.indexPopups(config) }
    }
}

/// Screenshots: a spinner keeps turning whatever the animation settings, so each shot would catch another frame.
/// Indeterminate progress becomes a still symbol; bars (a known fraction) stay as they are.
private struct StillProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        if let f = configuration.fractionCompleted {
            ProgressView(value: f).progressViewStyle(.automatic)
        } else {
            Image(systemName: "progress.indicator").foregroundStyle(.secondary)
        }
    }
}

extension View {
    func storyHost(store: HAStore, config: JSON) -> some View { modifier(StoryHost(store: store, config: config)) }
}

/// Screenshot mode: one story variant in the window's scheme (`HA_SCHEME`), nothing else on screen.
/// Prints `STORY_READY pages=<n> crop=<top>,<bottom>` once settled (the safe-area insets in pixels: the runner cuts the
/// status bar / Dynamic Island and the home indicator off); `HA_STORY_PAGE=k` first scrolls down k screens.
struct StoryShotView: View {
    let shotID: String
    private let found: (Story, Story.Variant)?
    @State private var store: HAStore?
    @State private var position = ScrollPosition(edge: .top)
    @State private var geometry = CGSize.zero // (content height, viewport height)
    @Environment(\.colorScheme) private var scheme

    init(shotID: String) {
        self.shotID = shotID
        found = Stories.find(shotID)
        _store = State(initialValue: found.map { $0.0.store($0.0.mock($0.1)) })
    }

    var body: some View {
        if let (story, _) = found, let store {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(shotID).font(.caption2.monospaced()).foregroundStyle(.secondary)
                    ForEach(story.widths, id: \.self) { w in
                        StoryCanvas(story: story, width: w, scheme: scheme)
                    }
                }
                .padding(.horizontal, 6)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGSize.self) {
                CGSize(width: $0.contentSize.height, height: $0.containerSize.height)
            } action: { _, g in geometry = g }
            .scrollIndicators(.hidden)
            .background(scheme == .dark ? Color.black : Color.white)
            .storyHost(store: store, config: story.config)
            .transaction { $0.disablesAnimations = true }
            .progressViewStyle(StillProgressStyle())
            .task {
                UIView.setAnimationsEnabled(false)
                store.start()
                await story.prepare(store)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                // Plugin cards on a whole view keep growing the page: wait until its height holds still.
                var last = geometry.width, still = 0
                let settles = if case .view = story.kind { true } else { false }
                for _ in 0..<(settles ? 20 : 0) where still < 2 {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    still = geometry.width == last ? still + 1 : 0
                    last = geometry.width
                }
                // Plugin data (statistics, history…) still on its way would be shot as empty cards.
                if settles {
                    await Self.waitForPlugins()
                }
                let page = Int(ProcessInfo.processInfo.environment["HA_STORY_PAGE"] ?? "") ?? 0
                if page > 0 {
                    // The last page ends at the content's bottom (overscrolling would bounce back elsewhere).
                    position.scrollTo(y: min(CGFloat(page) * geometry.height, max(0, geometry.width - geometry.height)))
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    // Lazily built cards that just scrolled in ask for their data now.
                    if settles { await Self.waitForPlugins() }
                }
                let pages = geometry.height > 0 ? max(1, Int(ceil(geometry.width / geometry.height - 0.02))) : 1
                let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
                let insets = window?.safeAreaInsets ?? .zero, scale = window?.screen.scale ?? 1
                GalleryLaunch.emit("STORY_READY pages=\(pages) crop=\(Int(insets.top * scale)),\(Int(insets.bottom * scale))")
            }
        } else {
            Text("Nincs ilyen story: \(shotID)")
                .onAppear { GalleryLaunch.emit("STORY_MISSING") }
        }
    }

    /// Plugin cards: until the JS thread has rendered the answers that came in (at most 10 s; a view of 40 heavy
    /// cards of one plugin queues up its renders), then a moment for the commits to land. A request the mock never
    /// answers would hold `inFlight` up forever, so "quiet" is an idle JS thread and no request finishing for 0.6 s.
    private static func waitForPlugins() async {
        var quiet = 0, last = PluginSession.inFlight
        for _ in 0..<50 where quiet < 3 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            let now = PluginSession.inFlight
            quiet = now == last && PluginRuntime.shared.isIdle ? quiet + 1 : 0
            last = now
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
    }
}

extension JSON {
    /// Indented, key-sorted JSON text.
    var prettyText: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}
#endif
