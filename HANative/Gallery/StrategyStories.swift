#if DEBUG
import SwiftUI

/// Catalog cases for strategy dashboards (`{"strategy": {"type": …}}`): generated from the variant's states like the app does.
@MainActor
enum StrategyStories {
    private static func story(_ title: String, _ type: String, _ variants: [(String, [String: JSON])],
                              height: CGFloat = 560, areas: [JSON] = [], registry: [JSON] = []) -> Story {
        var s = Story("Dashboard strategy", title, ["strategy": ["type": .string(type)]], variants: variants)
        s.kind = .strategy(height: height)
        s.areas = areas
        s.registry = registry
        return s
    }

    private static let home = st("2", ["friendly_name": "Otthon", "latitude": 47.52, "longitude": 19.08, "radius": 300])
    private static let away = st("not_home", ["friendly_name": "István", "latitude": 47.4979, "longitude": 19.0402,
                                              "source": "device_tracker.istvan_iphone"])
    /// The person's own tracker: shown through the person, not as a second pin.
    private static let tracker = st("not_home", ["friendly_name": "István iPhone", "latitude": 47.4979, "longitude": 19.0402])
    private static let lilla = st("home", ["friendly_name": "Lilla", "latitude": 47.5203, "longitude": 19.0805])

    /// The generated default dashboard: two rooms (one with a thermostat, so its section is a grid, and a scene in its
    /// entities card's footer), the rest by domain (a scene row, helpers), people, and hidden / diagnostic entities
    /// that stay out.
    private static let defaultHome: [String: JSON] = [
        "light.nappali": st("on", ["friendly_name": "Nappali lámpa", "brightness": 180]),
        "switch.nappali_tv": st("off", ["friendly_name": "TV konnektor"]),
        "sensor.nappali_homerseklet": st("22.4", ["friendly_name": "Nappali hőmérséklet", "unit_of_measurement": "°C",
                                                  "device_class": "temperature"]),
        "climate.nappali": st("heat", ["friendly_name": "Nappali termosztát", "current_temperature": 22.4, "temperature": 23,
                                       "min_temp": 7, "max_temp": 30, "hvac_modes": ["off", "heat"]]),
        "light.halo": st("off", ["friendly_name": "Hálószoba lámpa"]),
        "cover.halo": st("open", ["friendly_name": "Hálószoba redőny", "current_position": 100]),
        "scene.mozi": st("2026-12-01T20:00:00+00:00", ["friendly_name": "Mozi"]),
        "scene.alvas": st("2026-12-01T22:00:00+00:00", ["friendly_name": "Alvás"]),
        "light.kert": st("off", ["friendly_name": "Kerti lámpa"]),
        "input_boolean.vendeg": st("off", ["friendly_name": "Vendég mód"]),
        "person.istvan": st("home", ["friendly_name": "István"]),
        "person.lilla": st("not_home", ["friendly_name": "Lilla"]),
        "automation.reggel": st("on", ["friendly_name": "Reggeli rutin"]),
        "sensor.nappali_rssi": st("-60", ["friendly_name": "Nappali lámpa RSSI"]),
    ]
    private static let defaultAreas: [JSON] = [["area_id": "nappali", "name": "Nappali"], ["area_id": "halo", "name": "Hálószoba"]]
    private static let defaultRegistry: [JSON] = [
        ["ei": "light.nappali", "ai": "nappali"], ["ei": "switch.nappali_tv", "ai": "nappali"],
        ["ei": "sensor.nappali_homerseklet", "ai": "nappali"], ["ei": "climate.nappali", "ai": "nappali"],
        ["ei": "scene.mozi", "ai": "nappali"], ["ei": "light.halo", "ai": "halo"], ["ei": "cover.halo", "ai": "halo"],
        ["ei": "sensor.nappali_rssi", "ai": "nappali", "ec": 1],
    ]

    static let all: [Story] = [
        story("Térkép", "map", [
            ("emberek", ["zone.home": home, "person.istvan": away, "device_tracker.istvan_iphone": tracker, "person.lilla": lilla]),
            ("senki", ["person.istvan": st("unknown", ["friendly_name": "István"])]),
        ]),
        story("Alap dashboard", "original-states", [
            ("lakás", defaultHome),
            ("üres", [:]),
        ], height: 1500, areas: defaultAreas, registry: defaultRegistry),
        story("Ismeretlen", "energy", [("alap", [:])]),
    ]
}

/// A strategy dashboard as `DashboardScreen` shows it: the generated full-size map or view, or why it can't be shown.
struct StrategyStoryScreen: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var result: Result<JSON, Error>?

    var body: some View {
        GeometryReader { geo in
            switch result {
            case .success(let c):
                if let view = c["views"]?[0] {
                    if let map = DashboardScreen.fullScreenMap(view) {
                        CardView(config: map).environment(\.fillsPanel, true).padding(12)
                    } else {
                        ViewRenderer(view: view, width: geo.size.width).padding(12)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .environment(\.screenWidth, geo.size.width)
                    }
                }
            case .failure(let e):
                ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle", description: Text(e.localizedDescription))
            case nil:
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Like `DashboardScreen`: once connected, and again when the states arrive.
        .task(id: "\(store.epoch)/\(store.entityIDs.count)") {
            guard store.epoch > 0 else { return }
            do { result = .success(try await DashboardStrategy.resolve(config, store: store)) } catch { result = .failure(error) }
        }
    }
}
#endif
