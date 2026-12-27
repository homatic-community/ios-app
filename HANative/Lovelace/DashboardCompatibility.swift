import Foundation

/// How much of a Lovelace dashboard renders natively: leaf cards in views, sections, view headers and container
/// cards (stacks, grid, conditional, layout-card), counted against `CardSupport.nativeTypes`. The rest shows the
/// "not implemented" placeholder.
enum DashboardCompatibility {
    struct Report: Equatable {
        var total = 0
        /// Card type → how many of them have no native implementation, no installed plugin and none to install.
        var unsupported: [String: Int] = [:]
        /// Card types rendered by an installed community plugin, and how many.
        var plugins: [String: Int] = [:]
        /// Card types a community plugin offers (installed on the dashboard's first open, with consent), and how
        /// many. Counted as supported.
        var viaPlugin: [String: Int] = [:]
        /// Of `unsupported`: types the registry knows, but not for this app version.
        var incompatible: Set<String> = []

        var supported: Int { total - unsupported.values.reduce(0, +) }
        /// Rounded down, so a single missing card never shows as 100%.
        var percent: Int { total == 0 ? 100 : supported * 100 / total }

        /// "button-card ×2, foo-card" – most frequent first, without the `custom:` prefix.
        var unsupportedText: String { Self.text(unsupported) }
        var viaPluginText: String { Self.text(viaPlugin) }

        private static func text(_ types: [String: Int]) -> String {
            types.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
                .map { t, n in
                    let name = t.hasPrefix("custom:") ? String(t.dropFirst(7)) : t
                    return n > 1 ? "\(name) ×\(n)" : name
                }
                .joined(separator: ", ")
        }
    }

    /// Cards whose children are rendered as cards of their own (counted instead of the container).
    private static let containers: Set<String> = ["vertical-stack", "horizontal-stack", "masonry", "grid", "conditional",
                                                  "custom:layout-card"]

    /// Card status per type: native / installed plugin / available / incompatible / unsupported. Without
    /// `plugins` every non-native type counts as unsupported.
    static func report(config: JSON, plugins: ((String) -> PluginHost.CardStatus)? = nil) -> Report {
        var r = Report()
        forEachCard(config) { card in
            let type = card["type"]?.string ?? ""
            r.total += 1
            if CardSupport.nativeTypes.contains(type) { return }
            switch plugins?(type) {
            case .installed: r.plugins[type, default: 0] += 1
            case .available: r.viaPlugin[type, default: 0] += 1
            case .incompatible:
                r.unsupported[type, default: 0] += 1
                r.incompatible.insert(type)
            default: r.unsupported[type, default: 0] += 1
            }
        }
        return r
    }

    /// Every leaf card of a dashboard (views, sections, view headers, inside containers), in order.
    static func forEachCard(_ config: JSON, _ body: (JSON) -> Void) {
        func add(_ card: JSON) {
            let type = card["type"]?.string ?? ""
            // Bubble pop-ups are sheets opened by `#hash` links, not cards on the page (as in `ViewRenderer`).
            if type == "custom:bubble-card", card["card_type"]?.string == "pop-up" { return }
            if containers.contains(type) {
                for c in card["cards"]?.array ?? [] { add(c) }
                if let c = card["card"] { add(c) }
                return
            }
            body(card)
        }
        for view in config["views"]?.array ?? [] {
            if let header = view["header"]?["card"] { add(header) }
            for c in view["cards"]?.array ?? [] { add(c) }
            for section in view["sections"]?.array ?? [] {
                for c in section["cards"]?.array ?? [] { add(c) }
            }
        }
    }

    /// Every Lovelace dashboard's report, keyed by `DashboardInfo.id`; configs load in parallel. Failed loads are left out.
    @MainActor
    static func load(_ store: HAStore) async -> [String: Report] {
        // Onboarding runs before the launch refresh may have finished: without the index, plugin cards would
        // count as unsupported. Unreachable registry → as before.
        await store.plugins.refresh()
        return await withTaskGroup(of: (String, Report?).self) { group in
            for d in store.dashboards where d.kind == .lovelace {
                group.addTask { @MainActor in
                    // Strategy dashboards count as generated (the default one too); an unsupported strategy has no report.
                    let config = try? await DashboardStrategy.resolve(await store.dashboardConfig(d.urlPath), store: store)
                    return (d.id, config.map { report(config: $0, plugins: store.plugins.status(forCardType:)) })
                }
            }
            var out: [String: Report] = [:]
            for await (id, r) in group { if let r { out[id] = r } }
            return out
        }
    }
}
