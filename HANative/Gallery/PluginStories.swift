#if DEBUG
import SwiftUI

/// Catalog cases for community plugins, on the signed fixture registries (`fixtures/plugins/registry/<scenario>`,
/// the test vectors from homatic-plugins): the hello plugin installed, the Install offer, failures, revocation,
/// the consent sheet and Settings → Community extensions.
@MainActor
enum PluginStories {
    static var all: [Story] { cards + screens }

    static let helloConfig: JSON = ["type": "custom:homatic-hello-card", "name": "Homatic",
                                    "sensor": "sensor.nappali_homerseklet", "light": "light.nappali"]
    static let helloStates: [String: JSON] = ["sensor.nappali_homerseklet": Stories.temp("21.46"), "light.nappali": Stories.lightOn]

    static func plugin(_ title: String, _ config: JSON, states: [String: JSON] = helloStates,
                       variants: [(String, [String: JSON])]? = nil, _ p: PluginStory) -> Story {
        var s = Story("Közösségi bővítmény", title, config, variants: variants ?? [("alap", states)])
        s.kind = .plugin(p)
        return s
    }

    static let cards: [Story] = [
        plugin("Hello kártya", helloConfig, variants: [
            ("lámpa be", helloStates),
            ("lámpa ki", ["sensor.nappali_homerseklet": Stories.temp("21.46"), "light.nappali": Stories.lightOff]),
            ("nem elérhető", ["sensor.nappali_homerseklet": Stories.unavailable, "light.nappali": Stories.unavailable]),
        ], PluginStory { _, store in await store.plugins.preinstall(["hello"]) }),
        plugin("Telepítés gomb", helloConfig, PluginStory { _, store in await store.plugins.refresh(force: true) }),
        plugin("Sérült csomag", helloConfig, PluginStory(registry: "tampered-artifact") { _, store in
            await store.plugins.refresh(force: true)
            if case .available(let e) = store.plugins.status(forCardType: "custom:homatic-hello-card") {
                try? await store.plugins.install(e, silent: false)
            }
        }),
        plugin("Visszavonva", helloConfig, PluginStory { mock, store in
            await store.plugins.preinstall(["hello"])
            mock.pluginRegistry = MockBackend.pluginRegistry("revoked")
            await store.plugins.refresh(force: true)
        }),
        plugin("Lejárt lista", helloConfig, PluginStory(registry: "expired") { _, store in await store.plugins.refresh(force: true) }),
        plugin("Konfigurációs hiba", ["type": "custom:story-broken-card"], PluginStory { _, store in
            _ = store.plugins.runForTests(manifest: manifest("story-broken"),
                                          bundle: bundle("throw new Error('Set \\\"entity\\\" in the card config.');"))
        }),
        plugin("Lefagyott bővítmény", ["type": "custom:story-hang-card"], PluginStory { _, store in
            _ = store.plugins.runForTests(manifest: manifest("story-hang"), bundle: bundle("for (;;) {}"))
        }),
        plugin("Ismeretlen kártya", ["type": "custom:nincs-ilyen-kartya"], PluginStory { _, store in await store.plugins.refresh(force: true) }),
    ]

    static let screens: [Story] = [
        plugin("Hozzájárulás – új", helloConfig, PluginStory(screen: .consent) { _, store in
            await store.plugins.refresh(force: true)
            store.plugins.detect(config: ["views": [["cards": [helloConfig]]]])
        }),
        plugin("Hozzájárulás – bővülő frissítés", helloConfig, PluginStory(screen: .consent) { mock, store in
            await store.plugins.preinstall(["hello"])
            mock.pluginRegistry = MockBackend.pluginRegistry("update")
            await store.plugins.refresh(force: true)
            store.plugins.detect(config: ["views": [["cards": [helloConfig]]]])
        }),
        plugin("Telepítés felugróban", popupConfig, PluginStory(screen: .popup("#utemezes")) { _, store in
            await store.plugins.refresh(force: true)
            // The pop-up is up by now; the placeholder's Install button asks for consent over it.
            try? await Task.sleep(nanoseconds: 700_000_000)
            if case .available(let e) = store.plugins.status(forCardType: "custom:homatic-hello-card") {
                store.plugins.requestConsent(for: e, cards: [helloConfig])
            }
        }),
        plugin("Beállítások – üres", helloConfig, PluginStory(screen: .settings, height: 420)),
        plugin("Beállítások – telepítve", helloConfig, PluginStory(screen: .settings, height: 420) { _, store in
            await store.plugins.preinstall(["hello"])
        }),
    ]

    /// A Bubble Card pop-up holding a plugin card (as on the Fűtés dashboard: scheduler-card in `#utemezes`).
    static let popupConfig: JSON = ["type": "vertical-stack", "cards": [
        ["type": "custom:bubble-card", "card_type": "pop-up", "hash": "#utemezes", "name": "Ütemezés", "cards": [helloConfig]],
    ]]

    // MARK: - Unsigned story plugins (DEBUG `runForTests`)

    static func manifest(_ id: String) -> JSON {
        ["id": .string(id), "name": .string(id), "version": "1.0.0", "description": "Story plugin", "author": ["name": "Homatic"],
         "license": "MIT", "source": "https://homatic.app", "cardTypes": .array([.string("custom:\(id)-card")]), "sdk": "^0.1.0",
         "permissions": ["entities": ["fromConfig": true]]]
    }

    static func bundle(_ body: String) -> String {
        """
        (function () {
          var h = __homatic.modules["react"].createElement;
          var sdk = __homatic.modules["@homatic/sdk"];
          __homatic.define(function Card() { \(body) });
        })();
        """
    }
}

/// The consent sheet (as the dashboard presents it) or Settings → Community extensions, on the story's store.
struct PluginStoryScreen: View {
    let story: PluginStory
    @Environment(HAStore.self) private var store

    var body: some View {
        switch story.screen {
        case .consent:
            if let r = store.plugins.consent {
                PluginConsentSheet(request: r, preview: true)
            } else {
                ProgressView()
            }
        case .settings:
            NavigationStack { CommunityExtensionsView() }
        case .popup(let hash):
            PluginPopupStoryScreen(hash: hash)
        case .card:
            EmptyView()
        }
    }
}

/// The dashboard behind a pop-up: opens it on appear (`StoryHost` presents it like `DashboardScreen` does).
private struct PluginPopupStoryScreen: View {
    let hash: String
    @Environment(DashboardContext.self) private var ctx

    var body: some View {
        Color.clear.onAppear { ctx.presentedPopup = hash }
    }
}
#endif
