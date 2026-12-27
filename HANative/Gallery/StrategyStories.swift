#if DEBUG
import SwiftUI

/// Catalog cases for strategy dashboards (`{"strategy": {"type": …}}`): generated from the variant's states like the app does.
@MainActor
enum StrategyStories {
    private static func story(_ title: String, _ type: String, _ variants: [(String, [String: JSON])]) -> Story {
        var s = Story("Dashboard strategy", title, ["strategy": ["type": .string(type)]], variants: variants)
        s.kind = .strategy(height: 560)
        return s
    }

    private static let home = st("2", ["friendly_name": "Otthon", "latitude": 47.52, "longitude": 19.08, "radius": 300])
    private static let away = st("not_home", ["friendly_name": "István", "latitude": 47.4979, "longitude": 19.0402,
                                              "source": "device_tracker.istvan_iphone"])
    /// The person's own tracker: shown through the person, not as a second pin.
    private static let tracker = st("not_home", ["friendly_name": "István iPhone", "latitude": 47.4979, "longitude": 19.0402])
    private static let lilla = st("home", ["friendly_name": "Lilla", "latitude": 47.5203, "longitude": 19.0805])

    static let all: [Story] = [
        story("Térkép", "map", [
            ("emberek", ["zone.home": home, "person.istvan": away, "device_tracker.istvan_iphone": tracker, "person.lilla": lilla]),
            ("senki", ["person.istvan": st("unknown", ["friendly_name": "István"])]),
        ]),
        story("Nincs beállítva", "original-states", [("alap", [:])]),
        story("Ismeretlen", "energy", [("alap", [:])]),
    ]
}

/// A strategy dashboard as `DashboardScreen` shows it: the generated full-size map, or why it can't be shown.
struct StrategyStoryScreen: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        Group {
            switch Result(catching: { try DashboardStrategy.resolve(config, store: store) }) {
            case .success(let c):
                if let view = c["views"]?[0], let map = DashboardScreen.fullScreenMap(view) {
                    CardView(config: map).environment(\.fillsPanel, true).padding(12)
                }
            case .failure(let e):
                ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle", description: Text(e.localizedDescription))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
