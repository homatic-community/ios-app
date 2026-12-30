#if DEBUG
import SwiftUI

/// One catalog case: a card (or a whole dashboard view) with one or more entity state sets, rendered offline.
struct Story: Identifiable {
    struct Variant: Identifiable {
        let name: String
        let states: [String: JSON]
        var id: String { name }
    }

    enum Kind {
        /// `config` is a card; it renders inside a one-card section (same column rules as a dashboard).
        case card
        /// `config` is a Lovelace view from a fixture snapshot.
        case view(fixture: String)
        /// A music screen on `MusicMock`'s speakers / Music Assistant (`config` unused).
        case music(MusicStory)
        /// Profile → Siri, Widgets & Shortcuts on `SiriMock`'s entities (`config` unused).
        case siri(SiriStory)
        /// The Profile tab or one of its pages on the mock store (`config` unused).
        case profile(ProfileStory)
        /// An onboarding page, full screen (`config` unused).
        case onboarding(OnboardingStory)
        /// The loading screen (`LoadingView`, gradient stopped), `height` tall (`config` unused).
        case loading(height: CGFloat)
        /// The app-wide connection capsule (`ConnectionPill`) over a strip of background (`config` unused).
        case connection(ConnectionPill.Kind)
        /// A widget / Live Activity view (`Shared/WidgetViews/`) in its system size, on the variant's states (`config` unused).
        case widget(WidgetStory)
        /// The more-info sheet of `config.entity`, `height` tall; `landscape`: a phone turned sideways (compact height).
        case moreInfo(height: CGFloat, landscape: Bool = false)
        /// A strategy dashboard (`config` is its `{"strategy": …}`), generated on the variant's states, `height` tall.
        case strategy(height: CGFloat)
        /// Community plugins on an offline signed registry: `config` as a card, or the consent sheet / Settings page.
        case plugin(PluginStory)
    }

    let group: String
    let title: String
    let config: JSON
    var variants: [Variant]
    /// Layout widths (CSS px ≈ pt): screen visibility conditions and section columns follow them.
    var widths: [CGFloat] = [390]
    var templates: [String: JSON] = [:]
    /// Area registry + entity registry rows ({ei, ai}) for area cards.
    var areas: [JSON] = []
    var registry: [JSON] = []
    var kind: Kind = .card
    /// How the mock answers service calls (try the spinner / snackbar by tapping in the catalog).
    var serviceBehavior: MockBackend.ServiceBehavior = .instant
    /// Preset pending sources / snackbar – the screenshot runner can't tap.
    var slow: Set<String> = []
    var toast: ActionError?
    /// Cameras streaming a mock live frame (`MockBackend.liveCameras`).
    var liveCameras: Set<String> = []
    /// Profile → Appearance → Text size, as if picked in the app.
    var textSize: TextSize = .system

    var id: String { Self.slug(group) + "-" + Self.slug(title) }

    /// Screenshot target: one story in one variant ("tile-light@off").
    func shotID(_ v: Variant) -> String { variants.count > 1 ? "\(id)@\(Self.slug(v.name))" : id }

    /// "Lámpa, hosszú név" → "lampa-hosszu-nev".
    static func slug(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en"))
        let parts = folded.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return parts.joined(separator: "-")
    }

    @MainActor func mock(_ v: Variant) -> MockBackend {
        let m: MockBackend
        switch kind {
        case .card, .widget, .moreInfo, .strategy:
            m = MockBackend(states: v.states, registry: registry, templates: templates, areas: areas)
        case .plugin(let p):
            m = MockBackend(states: v.states, registry: registry, templates: templates, areas: areas)
            m.pluginRegistry = MockBackend.pluginRegistry(p.registry)
        case .view(let fixture):
            m = (try? MockBackend.loadFixture(fixture)).map { MockBackend(fixture: $0) } ?? MockBackend()
        case .music(let music):
            m = MockBackend(states: v.states, registry: MusicMock.registry)
            m.musicAssistant = MusicMock.api
            if music.queue { m.musicAssistant?.queue = MusicMock.queue(favorite: music.favorite) }
        case .profile:
            m = MockBackend(states: v.states, templates: templates)
        case .siri, .loading, .onboarding, .connection:
            m = MockBackend()
        }
        m.serviceBehavior = serviceBehavior
        m.liveCameras = liveCameras
        return m
    }

    /// Offline store on `mock`, with the preset pending / snackbar state.
    @MainActor func store(_ mock: MockBackend) -> HAStore {
        let s = HAStore(mock: mock)
        s.slow = slow
        s.toast = toast
        if case .music(let music) = kind { s.music.preset(selected: music.selected, hidden: music.hidden) }
        return s
    }

    /// The same story with pending / snackbar presets and a service behaviour.
    func with(behavior: MockBackend.ServiceBehavior = .instant, slow: Set<String> = [], toast: ActionError? = nil) -> Story {
        var s = self
        s.serviceBehavior = behavior
        s.slow = slow
        s.toast = toast
        return s
    }
}

/// Entity state in the compressed `subscribe_entities` shape; `ago` = seconds since last change.
func st(_ state: String, _ attrs: [String: JSON] = [:], ago: TimeInterval = 3600) -> JSON {
    let t = JSON.number((Date.current.timeIntervalSince1970 - ago).rounded())
    return ["s": .string(state), "a": .object(attrs), "lc": t, "lu": t]
}

extension Story {
    /// Single-variant story.
    /// Runs a plugin story's setup on its connected store (installs, registry swaps, consent requests).
    @MainActor func prepare(_ store: HAStore) async {
        guard let mock = store.connection.mock else { return }
        switch kind {
        case .plugin(let p): await p.prepare(mock, store)
        case .view where mock.pluginsPreinstall != nil: await store.plugins.preinstallFixturePlugins()
        default: break
        }
    }

    init(_ group: String, _ title: String, _ config: JSON, states: [String: JSON], widths: [CGFloat] = [390],
         templates: [String: JSON] = [:]) {
        self.init(group: group, title: title, config: config, variants: [Variant(name: "alap", states: states)],
                  widths: widths, templates: templates)
    }

    /// One story, several state sets (variant picker in the catalog, one screenshot each).
    init(_ group: String, _ title: String, _ config: JSON, variants: [(String, [String: JSON])], widths: [CGFloat] = [390],
         templates: [String: JSON] = [:]) {
        self.init(group: group, title: title, config: config, variants: variants.map { Variant(name: $0.0, states: $0.1) },
                  widths: widths, templates: templates)
    }
}

/// A community-plugin case: which signed fixture registry the mock serves, what to show, and the setup to run.
struct PluginStory {
    /// `popup`: the story config's Bubble Card pop-up opened as the dashboard opens it (a sheet), consent over it.
    enum Screen { case card, consent, settings, popup(String) }
    /// `fixtures/plugins/registry/<registry>` (the signed test vectors from homatic-plugins).
    var registry = "v1"
    var screen = Screen.card
    var height: CGFloat = 700
    /// Runs once the store is connected, before the screenshot.
    var prepare: @MainActor (MockBackend, HAStore) async -> Void = { _, _ in }

    var isCard: Bool { if case .card = screen { true } else { false } }
}
#endif
