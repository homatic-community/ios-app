import SwiftUI

/// Mushroom template card: primary / secondary / icon / icon_color are Jinja templates.
struct TemplateTileCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var primary = TemplateResult()
    @State private var secondary = TemplateResult()
    @State private var icon = TemplateResult()
    @State private var color = TemplateResult()
    private let scale = UIScale()

    var body: some View {
        let id = config["entity"]?.string
        let e = id.map { store.entity($0) }
        let iconName = icon.value?.string ?? config["icon"]?.string
        let tint = (color.value?.string ?? config["icon_color"]?.string).flatMap(Format.namedColor) ?? .secondary
        let vertical = config["layout"]?.string == "vertical"
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            EntityIcon(symbol: Icons.symbol(mdi: iconName, entity: e), color: tint, filled: tint != .secondary)
            VStack(alignment: vertical ? .center : .leading, spacing: 1) {
                let p = primary.value?.displayString ?? ""
                if !p.isEmpty { Text(p).font(Typo.tileName).lineLimit(vertical ? 2 : 1) }
                let s = secondary.value?.displayString ?? ""
                if !s.isEmpty { Text(s).font(Typo.tileValue).foregroundStyle(.secondary).lineLimit(2) }
            }
            .multilineTextAlignment(vertical ? .center : .leading)
            if !vertical { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: vertical ? .infinity : nil)
        .frame(minHeight: 40 * scale.value)
        .card(padding: 10, interactive: true, tint: tint == .secondary ? nil : tint)
        .lovelaceActions(config, entityID: id)
        .task(id: store.epoch) {
            var vars: [String: JSON] = [:]
            if let id { vars["entity"] = .string(id); vars["config"] = ["entity": .string(id)] }
            await primary.subscribe(config["primary"]?.string ?? config["content"]?.string ?? "", store: store, variables: vars)
            await secondary.subscribe(config["secondary"]?.string ?? "", store: store, variables: vars)
            if let i = config["icon"]?.string { await icon.subscribe(i, store: store, variables: vars) }
            if let c = config["icon_color"]?.string { await color.subscribe(c, store: store, variables: vars) }
        }
        .onDisappear { [primary, secondary, icon, color].forEach { $0.cancel(store: store) } }
    }
}

/// Mushroom chips: small capsules (entity / template chips).
struct ChipsCard: View {
    let config: JSON
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array((config["chips"]?.array ?? []).enumerated()), id: \.offset) { _, chip in
                    Chip(config: chip)
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

struct Chip: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @Environment(\.screenWidth) private var width

    var body: some View {
        let type = config["type"]?.string ?? "entity"
        if type == "conditional" {
            if Visibility.isVisible(config["conditions"], store: store, width: width), let c = config["chip"] {
                Chip(config: c)
            }
        } else if type == "template" {
            TemplateText(config["content"]?.string ?? "", entityID: config["entity"]?.string) { text in
                capsule(icon: Icons.symbol(mdi: config["icon"]?.string, entity: nil), text: text)
            }
        } else if let id = config["entity"]?.string {
            let e = store.entity(id)
            capsule(icon: Icons.symbol(mdi: config["icon"]?.string, entity: e), text: Format.stateText(e))
        }
    }

    private func capsule(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(Typo.caption).pendingIndicator()
            if !text.isEmpty { Text(text).font(Typo.badgeValue) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .glassBackground(Capsule(), interactive: true)
        .lovelaceActions(config, entityID: config["entity"]?.string)
    }
}

/// auto-entities: the filter template is evaluated by HA, the result is rendered natively.
struct AutoEntitiesCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var result = TemplateResult()

    var body: some View {
        let items = itemCards()
        Group {
            if items.isEmpty, config["show_empty"]?.bool == false {
                // Not EmptyView: modifiers on an empty view never run, so the template would never be subscribed.
                Color.clear.frame(height: 0)
            } else if let wrapped = wrapperConfig(items) {
                CardView(config: wrapped)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, c in CardView(config: c) }
                }
            }
        }
        .task(id: store.epoch) {
            if let t = config["filter"]?["template"]?.string { await result.subscribe(t, store: store) }
        }
        .onDisappear { result.cancel(store: store) }
    }

    private func wrapperConfig(_ items: [JSON]) -> JSON? {
        guard let wrapper = config["card"], let t = wrapper["type"]?.string, t == "entities" || t == "glance" else { return nil }
        var o = wrapper.object ?? [:]
        o["entities"] = .array(items)
        return .object(o)
    }

    private func itemCards() -> [JSON] {
        var raw: [JSON] = []
        if let a = result.value?.array { raw = a }
        else if let s = result.value?.string, let d = s.data(using: .utf8), let parsed = try? JSON.from(data: d), let a = parsed.array { raw = a }
        else if let s = result.value?.string { raw = s.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) } }
        let wrapperType = config["card"]?["type"]?.string
        return raw.compactMap { item in
            if wrapperType == "entities" || wrapperType == "glance" { return item }
            if item["type"] != nil { return item }
            if let id = item["entity"]?.string { var o = item.object ?? [:]; o["type"] = "tile"; o["entity"] = .string(id); return .object(o) }
            if let id = item.string, id.contains(".") { return ["type": "tile", "entity": .string(id)] }
            return nil
        }
    }
}
