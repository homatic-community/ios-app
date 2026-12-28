import SwiftUI

private struct HAWebPathKey: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    /// The current dashboard view in HA's web UI (`/lovelace/0`): where a fallback card's "Open in HA" goes.
    var haWebPath: String? {
        get { self[HAWebPathKey.self] }
        set { self[HAWebPathKey.self] = newValue }
    }
}

/// What a card nothing can draw (no native view, no plugin) is shown as instead of a hole: its one main entity as the
/// native card that fits its domain (thermostat dial, weather, media, gauge…), several entities as an entities card,
/// none as a small tile. Under it a line says it's simplified, with "Request" and "Open in HA".
@MainActor
enum CardFallback {
    enum Plan: Equatable {
        case card(JSON)
        case entities(JSON)
        case none
    }

    /// Entity ids anywhere in the config (nested cards too), in order, with the name configured next to them.
    /// Actions are skipped: an entity there is a target, not something the card shows. Only entities the server has.
    static func entities(in config: JSON, exists: (String) -> Bool) -> [(id: String, name: String?)] {
        var out: [(String, String?)] = [], seen: Set<String> = []
        func add(_ s: String, _ name: String?) {
            guard s.wholeMatch(of: /[a-z0-9_]+\.[a-z0-9_]+/) != nil, !seen.contains(s), exists(s) else { return }
            seen.insert(s); out.append((s, name))
        }
        func walk(_ j: JSON, depth: Int) {
            guard depth < 8 else { return }
            switch j {
            case .string(let s): add(s, nil)
            case .array(let a): a.forEach { walk($0, depth: depth + 1) }
            case .object(let o):
                if let e = o["entity"]?.string { add(e, o["name"]?.string) }
                for (k, v) in o.sorted(by: { $0.key < $1.key }) where k != "entity" {
                    if k.hasSuffix("_action") || ["action", "service", "perform_action", "target", "data"].contains(k) { continue }
                    walk(v, depth: depth + 1)
                }
            default: break
            }
        }
        // The card's own `entity` first: it's the main one, whatever else the config mentions.
        if let main = config["entity"]?.string { add(main, nil) }
        walk(config, depth: 0)
        return out
    }

    static func plan(_ config: JSON, store: HAStore) -> Plan {
        // `entity(_:).exists`, not `existingEntity`: the per-entity model is observed, so the card updates when states arrive.
        let found = entities(in: config) { store.entity($0).exists }
        let name = config["name"]?.string ?? config["title"]?.string
        if let main = found.first, config["entity"]?.string == main.id || found.count == 1 {
            return .card(nativeCard(main.id, name: name ?? main.name, config: config, entity: store.entity(main.id)))
        }
        guard !found.isEmpty else { return .none }
        var c: [String: JSON] = ["type": "entities", "entities": .array(found.prefix(12).map { e in
            var row: [String: JSON] = ["entity": .string(e.id)]
            if let n = e.name { row["name"] = .string(n) }
            return .object(row)
        })]
        if let name { c["title"] = .string(name) }
        return .entities(.object(c))
    }

    /// The native card that shows one entity best, by its domain.
    static func nativeCard(_ id: String, name: String?, config: JSON, entity e: EntityModel) -> JSON {
        var c: [String: JSON] = ["entity": .string(id)]
        if let name { c["name"] = .string(name) }
        switch e.domain {
        case "climate": c["type"] = "thermostat"
        case "humidifier": c["type"] = "humidifier"
        case "weather": c["type"] = "weather-forecast"; c["show_forecast"] = true
        case "media_player": c["type"] = "media-control"
        case "camera": c["type"] = "picture-entity"; c["show_state"] = false
        case let d where ["sensor", "number", "input_number"].contains(d) && e.numericState != nil:
            // Bars / dials / percentages read best as a gauge; other numbers as a big value with its graph.
            if e.unit == "%" || config["max"]?.double != nil {
                c["type"] = "gauge"
                c["min"] = .number(config["min"]?.double ?? 0)
                c["max"] = .number(config["max"]?.double ?? 100)
            } else {
                c["type"] = "sensor"; c["graph"] = "line"
            }
        case "light":
            c["type"] = "tile"; c["features"] = [["type": "light-brightness"]]
        case "cover" where e.attributes["current_position"] != nil:
            c["type"] = "tile"; c["features"] = [["type": "cover-position"]]
        default:
            c["type"] = "tile"
        }
        return .object(c)
    }

    /// `custom:simple-thermostat` → "Simple Thermostat".
    static func title(_ type: String) -> String {
        var t = type.replacingOccurrences(of: "custom:", with: "")
        if t.hasSuffix("-card") { t.removeLast(5) }
        return t.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}

struct FallbackCard: View {
    let type: String
    let config: JSON
    /// Already ported, but this app is too old for it: "update" instead of "request".
    var needsUpdate = false
    @Environment(HAStore.self) private var store

    var body: some View {
        switch CardFallback.plan(config, store: store) {
        case .card(let c), .entities(let c):
            VStack(alignment: .leading, spacing: 4) {
                CardView(config: c)
                FallbackFooter(type: type, needsUpdate: needsUpdate)
            }
        case .none:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(config["name"]?.string ?? config["title"]?.string ?? CardFallback.title(type))
                            .font(Typo.tileName).lineLimit(1)
                        Text(needsUpdate ? String(localized: "Needs a newer version of the app")
                                         : String(localized: "Not available in Homatic yet"))
                            .font(Typo.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                FallbackActions(type: type, needsUpdate: needsUpdate)
            }
            .card()
        }
    }
}

/// "Simplified view · <card>" under a stand-in card, with the actions.
private struct FallbackFooter: View {
    let type: String
    let needsUpdate: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(needsUpdate ? String(localized: "Simplified view · needs a newer app")
                                 : String(localized: "Simplified view · \(type.replacingOccurrences(of: "custom:", with: ""))"))
                    .lineLimit(1).truncationMode(.middle)
            } icon: { Image(systemName: "square.dashed") }
            FallbackActions(type: type, needsUpdate: needsUpdate)
        }
        .font(Typo.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }
}

/// "Request" (once per card type, remembered) and "Open in HA" (the dashboard view in HA's web UI).
private struct FallbackActions: View {
    let type: String
    let needsUpdate: Bool
    @AppStorage("requestedCardTypes") private var requested = ""
    @State private var showWeb = false
    @Environment(\.haWebPath) private var webPath

    private var isRequested: Bool { requested.split(separator: "\n").contains { $0 == type } }

    var body: some View {
        HStack(spacing: 6) {
            if !needsUpdate {
                Button {
                    guard !isRequested else { return }
                    // The user asked for it: the exact card type goes out (passive usage only sends known names).
                    Telemetry.signal("Dashboard.cardRequested", ["cardType": type])
                    requested = (requested.isEmpty ? "" : requested + "\n") + type
                } label: {
                    Label(isRequested ? String(localized: "Requested") : String(localized: "Request"),
                          systemImage: isRequested ? "checkmark" : "hand.raised")
                }
                .disabled(isRequested)
            }
            Button { showWeb = true } label: { Label("Open in HA", systemImage: "safari") }
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .fixedSize()
        .sheet(isPresented: $showWeb) { HAWebSheet(path: webPath ?? "/") }
    }
}

/// HA's own web UI for one page, signed in with the app's session.
struct HAWebSheet: View {
    let path: String
    @Environment(HAStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ZStack {
                if let base = store.connection.baseURL {
                    HAFrontendView(base: base, path: path, connection: store.connection, loading: $loading, error: $error)
                        .opacity(loading || error != nil ? 0 : 1)
                }
                if let error {
                    ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if store.connection.baseURL == nil {
                    ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle")
                } else if loading {
                    LoadingView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(AppBackground())
            .navigationTitle("Home Assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
