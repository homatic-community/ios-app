import SwiftUI

/// Per-dashboard UI context: pop-ups (Bubble Card hashes), more-info sheet, navigation.
@Observable
@MainActor
final class DashboardContext {
    var popups: [String: JSON] = [:]
    var presentedPopup: String?
    var moreInfoEntity: String?
    /// The card's `icon` for the more-info sheet (the entity alone doesn't know it).
    var moreInfoIcon: String?
    var pendingConfirmation: PendingAction?
    var navigateToPath: String?
    /// A `url` action's link, opened by `DashboardScreen` (a locked kiosk asks for the unlock first).
    var openURL: URL?
    /// The energy cards' period (energy-date-selection moves it).
    var energy = EnergyRange()

    struct PendingAction: Identifiable {
        let id = UUID()
        let text: String
        let run: () -> Void
    }

    /// Collects standalone Bubble Card pop-ups anywhere in the dashboard config.
    func indexPopups(_ config: JSON) {
        var found: [String: JSON] = [:]
        func walk(_ j: JSON) {
            switch j {
            case .object(let o):
                if o["type"]?.string == "custom:bubble-card", o["card_type"]?.string == "pop-up", let h = o["hash"]?.string {
                    found[h] = j
                }
                o.values.forEach(walk)
            case .array(let a): a.forEach(walk)
            default: break
            }
        }
        walk(config)
        popups = found
    }
}

/// tap_action / hold_action / double_tap_action handling.
@MainActor
enum Actions {
    /// `source`: the card's pending key (`sourceKey`) – its spinner, also when the call runs after a confirmation.
    static func perform(_ action: JSON?, defaultAction: String, entityID: String?, store: HAStore, ctx: DashboardContext,
                        icon: String? = nil, source: String? = nil) {
        let kind = action?["action"]?.string ?? defaultAction
        let source = source ?? entityID ?? targetEntity(action) ?? action.map(stableHash) ?? kind
        let run = {
            execute(kind: kind, action: action, entityID: entityID, icon: icon, source: source, store: store, ctx: ctx)
        }
        if let conf = action?["confirmation"], conf.bool != false, kind != "none", kind != "more-info" {
            let text = conf["text"]?.string ?? String(localized: "Are you sure?")
            ctx.pendingConfirmation = .init(text: text, run: run)
        } else {
            run()
        }
    }

    private static func execute(kind: String, action: JSON?, entityID: String?, icon: String?, source: String, store: HAStore,
                                ctx: DashboardContext) {
        let target = action?["entity"]?.string ?? entityID
        switch kind {
        case "toggle":
            if let id = target { store.toggle(store.entity(id), source: source); haptic() }
        case "more-info":
            if let id = target {
                ctx.moreInfoIcon = target == entityID ? icon : nil
                ctx.moreInfoEntity = id
            }
        case "navigate":
            guard let path = action?["navigation_path"]?.string else { return }
            if path.hasPrefix("#") { ctx.presentedPopup = path } else { ctx.navigateToPath = path }
        case "call-service", "perform-action":
            guard let svc = (action?["perform_action"] ?? action?["service"])?.string else { return }
            let parts = svc.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return }
            var data = (action?["data"] ?? action?["service_data"])?.object ?? [:]
            if let t = action?["target"]?.object { for (k, v) in t { data[k] = v } }
            let label = (targetEntity(action) ?? entityID).flatMap { store.existingEntity($0)?.name } ?? svc
            store.perform(parts[0], parts[1], data: data, source: source, label: label)
            haptic()
        case "url":
            if let u = action?["url_path"]?.string, let url = URL(string: u) { ctx.openURL = url }
        default: break
        }
    }

    /// Which card a call belongs to (its spinner): the card's entity, else the action's target entity, else a hash of the card.
    static func sourceKey(_ config: JSON, entityID: String?) -> String {
        entityID ?? targetEntity(config["tap_action"]) ?? targetEntity(config["hold_action"]) ?? stableHash(config)
    }

    /// The first entity an action targets (`target` / `data` / `service_data` `entity_id`).
    private static func targetEntity(_ action: JSON?) -> String? {
        guard let action else { return nil }
        for e in [action["target"]?["entity_id"], action["data"]?["entity_id"], action["service_data"]?["entity_id"]] {
            if let id = e?.string ?? e?.array?.first?.string { return id }
        }
        return nil
    }

    /// FNV-1a of the key-sorted JSON: the same config gives the same key across renders and launches.
    private static func stableHash(_ j: JSON) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        var h: UInt64 = 0xcbf29ce484222325
        for b in (try? enc.encode(j)) ?? Data() { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return "card:" + String(h, radix: 16)
    }

    static func haptic() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func selection() { UISelectionFeedbackGenerator().selectionChanged() }

    static func isToggleable(_ domain: String) -> Bool {
        ["light", "switch", "input_boolean", "fan", "lock", "cover", "automation", "siren", "humidifier", "media_player"].contains(domain)
    }
}

/// Card / section / badge `visibility` and conditional-card `conditions`.
@MainActor
enum Visibility {
    static func isVisible(_ conditions: JSON?, store: HAStore, width: CGFloat) -> Bool {
        guard let list = conditions?.array else { return true }
        return list.allSatisfy { check($0, store: store, width: width) }
    }

    /// Whether a card renders at all: its `visibility`, and a conditional card's `conditions`.
    /// Hidden cards are left out of grid layouts, like in HA.
    static func isShown(_ card: JSON, store: HAStore, width: CGFloat) -> Bool {
        isVisible(card["visibility"], store: store, width: width)
            && (card["type"]?.string != "conditional" || isVisible(card["conditions"], store: store, width: width))
    }

    static func check(_ c: JSON, store: HAStore, width: CGFloat) -> Bool {
        let kind = c["condition"]?.string ?? (c["entity"] != nil ? "state" : "")
        switch kind {
        case "screen":
            return mediaQuery(c["media_query"]?.string ?? "", width: width)
        case "view_columns":
            // The sections view's column count at this width (`ViewRenderer.columnCount` without the view's max).
            let n = max(1, min(4, Int(width / 340)))
            if let lo = c["min"]?.int, n < lo { return false }
            if let hi = c["max"]?.int, n > hi { return false }
            return true
        case "state":
            guard let id = c["entity"]?.string else { return true }
            let s = store.entity(id).state
            if let want = c["state"] { return values(want).contains(s) }
            if let not = c["state_not"] { return !values(not).contains(s) }
            return true
        case "numeric_state":
            guard let id = c["entity"]?.string, let v = store.entity(id).numericState else { return false }
            if let a = c["above"]?.double, !(v > a) { return false }
            if let b = c["below"]?.double, !(v < b) { return false }
            return true
        case "and":
            return (c["conditions"]?.array ?? []).allSatisfy { check($0, store: store, width: width) }
        case "or":
            return (c["conditions"]?.array ?? []).contains { check($0, store: store, width: width) }
        case "not":
            return !(c["conditions"]?.array ?? []).allSatisfy { check($0, store: store, width: width) }
        default:
            return true // user / location conditions: show
        }
    }

    private static func values(_ j: JSON) -> [String] {
        if let a = j.array { return a.compactMap(\.string) }
        return j.string.map { [$0] } ?? []
    }

    /// Supports the (min-width: Npx) / (max-width: Npx) queries HA's screen condition generates.
    static func mediaQuery(_ q: String, width: CGFloat) -> Bool {
        var ok = true
        let pattern = try! Regex<(Substring, Substring, Substring)>(#"\((min|max)-width:\s*(\d+)px\)"#)
        for m in q.matches(of: pattern) {
            let n = CGFloat(Int(m.output.2) ?? 0)
            ok = ok && (m.output.1 == "min" ? width >= n : width <= n)
        }
        return ok
    }
}

/// Live Jinja template rendering via `render_template` subscriptions.
@MainActor
@Observable
final class TemplateResult {
    var value: JSON?
    var error: String?
    @ObservationIgnored private var subID: Int?

    func subscribe(_ template: String, store: HAStore, variables: [String: JSON] = [:]) async {
        if let id = subID { store.connection.unsubscribe(id); subID = nil }
        guard template.contains("{{") || template.contains("{%") else {
            value = .string(template); return
        }
        do {
            subID = try await store.connection.subscribe([
                "type": "render_template", "template": .string(template),
                "variables": .object(variables), "report_errors": true, "strict": false,
            ]) { [weak self] ev in
                if let r = ev["result"] { self?.value = r; self?.error = nil }
                if let e = ev["error"]?.string { self?.error = e }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func cancel(store: HAStore) {
        if let id = subID { store.connection.unsubscribe(id); subID = nil }
    }
}

/// Small helper view: renders a template string live.
struct TemplateText<Content: View>: View {
    @Environment(HAStore.self) private var store
    let template: String
    let entityID: String?
    @ViewBuilder let content: (String) -> Content
    @State private var result = TemplateResult()

    init(_ template: String, entityID: String? = nil, @ViewBuilder content: @escaping (String) -> Content) {
        self.template = template
        self.entityID = entityID
        self.content = content
    }

    var body: some View {
        content(result.value?.displayString ?? "")
            .task(id: "\(store.epoch)|\(template)") {
                var vars: [String: JSON] = [:]
                if let entityID { vars["entity"] = .string(entityID); vars["config"] = ["entity": .string(entityID)] }
                await result.subscribe(template, store: store, variables: vars)
            }
            .onDisappear { result.cancel(store: store) }
    }
}
