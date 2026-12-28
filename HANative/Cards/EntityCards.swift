import SwiftUI

/// Tap / hold handling shared by entity cards.
struct ActionArea: ViewModifier {
    let config: JSON
    let entityID: String?
    var defaultTap = "more-info"
    @Environment(HAStore.self) private var store
    @Environment(DashboardContext.self) private var ctx

    func body(content: Content) -> some View {
        let source = Actions.sourceKey(config, entityID: entityID)
        content
            .actionPending(source, store: store)
            .contentShape(Rectangle())
            .onTapGesture {
                Actions.perform(config["tap_action"], defaultAction: defaultTap, entityID: entityID, store: store, ctx: ctx,
                                icon: config["icon"]?.string, source: source)
            }
            .onLongPressGesture(minimumDuration: 0.45) {
                Actions.haptic()
                Actions.perform(config["hold_action"], defaultAction: "more-info", entityID: entityID, store: store, ctx: ctx,
                                icon: config["icon"]?.string, source: source)
            }
    }
}

extension View {
    func lovelaceActions(_ config: JSON, entityID: String?, defaultTap: String = "more-info") -> some View {
        modifier(ActionArea(config: config, entityID: entityID, defaultTap: defaultTap))
    }
}

struct TileCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @Environment(DashboardContext.self) private var ctx
    /// Drives the first slider feature – also from a hold-and-drag anywhere on the card.
    @State private var slider = SliderModel()
    @State private var cardWidth: CGFloat = 1
    @State private var holdStart: Double?
    @State private var holdMoved = false
    @State private var suppressTapUntil = Date.distantPast
    private let scale = UIScale()

    private var source: String { Actions.sourceKey(config, entityID: config["entity"]?.string) }

    var body: some View {
        let id = config["entity"]?.string
        let e = id.map { store.entity($0) }
        let configColor = config["color"]?.string ?? config["icon_color"]?.string
        let stateColor = e.flatMap { Format.stateColor($0, config: configColor) }
        let tint = (e.map(Format.tintsCard) ?? false) ? stateColor : nil
        let vertical = config["vertical"]?.bool == true || config["layout"]?.string == "vertical"
        let features = e.map { TileFeatures.list(config, entity: $0, pluginFeature: { t in
            if case .installed = store.plugins.status(forType: t, mount: .feature) { return true }
            return false
        }) } ?? []
        let inline = !vertical && config["features_position"]?.string == "inline"
        let sliderColor = stateColor ?? configColor.flatMap(Format.namedColor) ?? e.flatMap(Format.domainColorWhenOn) ?? Theme.accent

        if features.isEmpty {
            // On / off things toggle on tap (hold = details); locks, covers, gates keep more-info so a stray tap opens nothing.
            let tapToggles = e.map { ["light", "switch", "input_boolean", "fan"].contains($0.domain) } ?? false
            header(e, id: id, color: stateColor, vertical: vertical)
                .lovelaceActions(config, entityID: id, defaultTap: tapToggles ? "toggle" : "more-info")
                .card(padding: 10, interactive: true, tint: tint)
        } else if let e {
            Group {
                if inline {
                    HStack(spacing: 12) {
                        header(e, id: id, color: stateColor, vertical: false)
                        TileFeatureView(feature: features[0], entity: e, color: sliderColor, model: slider).frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        header(e, id: id, color: stateColor, vertical: vertical)
                        ForEach(Array(features.enumerated()), id: \.offset) { i, f in
                            TileFeatureView(feature: f, entity: e, color: sliderColor, model: i == 0 ? slider : nil)
                        }
                    }
                }
            }
            .card(padding: 10, interactive: true, tint: tint)
            .actionPending(source, store: store)
            .scaleEffect(holdStart != nil ? 0.97 : 1)
            .animation(.snappy(duration: 0.2), value: holdStart != nil)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardWidth = max($0, 1) }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            // Tap anywhere but the slider: tap_action (lights default to toggle).
            .onTapGesture {
                guard Date() > suppressTapUntil else { return }
                let def = e.domain == "light" ? "toggle" : "more-info"
                Actions.perform(config["tap_action"], defaultAction: def, entityID: id, store: store, ctx: ctx, icon: config["icon"]?.string,
                                source: source)
            }
            // Hold, then slide left / right anywhere on the card: adjusts the first slider. Hold without moving: hold_action.
            .gesture(HoldDragGesture { phase, dx in holdDrag(phase, dx, entity: e, feature: features[0]) })
        }
    }

    private func holdDrag(_ phase: GesturePhase, _ dx: CGFloat, entity e: EntityModel, feature: JSON) {
        guard let spec = SliderSpec(feature) else {
            // Nothing to drag (trend graph): a plain hold runs hold_action.
            if phase == .began {
                Actions.haptic()
                suppressTapUntil = Date().addingTimeInterval(0.4)
                Actions.perform(config["hold_action"], defaultAction: "more-info", entityID: e.id, store: store, ctx: ctx,
                                icon: config["icon"]?.string, source: source)
            }
            return
        }
        switch phase {
        case .began:
            guard !e.isUnavailable else { return }
            holdStart = slider.value(spec.read(e))
            holdMoved = false
            slider.adjusting = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            guard let start = holdStart else { return }
            if !holdMoved, abs(dx) < 6 { return }
            holdMoved = true
            slider.set(start + dx / cardWidth)
            if spec.live { slider.sendLive { spec.write(store, e, $0) } }
        case .ended, .cancelled:
            guard holdStart != nil else { return }
            holdStart = nil
            slider.adjusting = false
            suppressTapUntil = Date().addingTimeInterval(0.4)
            if holdMoved {
                slider.commit { spec.write(store, e, $0) }
            } else if phase == .ended {
                Actions.perform(config["hold_action"], defaultAction: "more-info", entityID: e.id, store: store, ctx: ctx,
                                icon: config["icon"]?.string, source: source)
            }
        }
    }

    @ViewBuilder private func header(_ e: EntityModel?, id: String?, color: Color?, vertical: Bool) -> some View {
        let showIcon = config["icon_type"]?.string != "none" && config["show_icon"]?.bool != false
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            if showIcon {
                let icon = EntityIcon(symbol: Icons.symbol(mdi: config["icon"]?.string, entity: e), color: color ?? .secondary,
                                      filled: color != nil)
                    .opacity(e?.isUnavailable == true ? 0.5 : 1)
                // A card with its own tap_action (and no icon_tap_action): the icon is just part of the card, so it runs
                // tap_action with its confirmation – door / gate tiles must never open from an unconfirmed icon tap.
                if config["icon_tap_action"] == nil, config["tap_action"] != nil {
                    icon
                } else {
                    icon
                        .contentShape(Circle())
                        .onTapGesture {
                            let def = e.map { Actions.isToggleable($0.domain) ? "toggle" : "more-info" } ?? "none"
                            Actions.perform(config["icon_tap_action"], defaultAction: def, entityID: id, store: store, ctx: ctx,
                                            icon: config["icon"]?.string, source: source)
                        }
                }
            }
            VStack(alignment: vertical ? .center : .leading, spacing: 1) {
                Text(config["name"]?.string ?? e?.name ?? "")
                    .font(Typo.tileName)
                    .lineLimit(vertical ? 2 : 1)
                    .multilineTextAlignment(vertical ? .center : .leading)
                if let v = slider.local, slider.adjusting || slider.steppers {
                    Text(verbatim: "\(Int((v * 100).rounded())) %")
                        .font(Typo.tileValue)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                } else if config["hide_state"]?.bool != true, config["secondary_info"]?.string != "none", let e {
                    Text(secondary(e))
                        .font(Typo.tileValue)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .animation(.default, value: e.state)
                }
            }
            if !vertical { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, minHeight: 40 * scale.value)
    }

    private func secondary(_ e: EntityModel) -> String {
        let sc = config["state_content"]
        let keys: [String] = sc?.array?.compactMap(\.string) ?? sc?.string.map { [$0] } ?? []
        if keys.isEmpty { return Format.tileSecondary(e) }
        if e.isUnavailable { return Format.stateText(e) }
        return keys.compactMap { Format.attributeText(e, $0) }.joined(separator: " · ")
    }
}

struct ButtonCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let id = config["entity"]?.string
        let e = id.map { store.entity($0) }
        let color = e.flatMap { Format.stateColor($0, config: config["color"]?.string) }
        VStack(spacing: 6) {
            if config["show_icon"]?.bool != false {
                Image(systemName: Icons.symbol(mdi: config["icon"]?.string, entity: e))
                    .font(.system(size: iconSize))
                    .frame(height: iconSize)
                    .foregroundStyle(color ?? .secondary)
                    .pendingIndicator()
            }
            if config["show_name"]?.bool != false {
                Text(config["name"]?.string ?? e?.name ?? "").font(Typo.caption).lineLimit(1)
            }
            if config["show_state"]?.bool == true, let e {
                Text(Format.stateText(e)).font(Typo.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40)
        .card(padding: 10, interactive: true, tint: (e.map(Format.tintsCard) ?? false) ? color : nil)
        .lovelaceActions(config, entityID: id, defaultTap: e.map { Actions.isToggleable($0.domain) ? "toggle" : "more-info" } ?? "none")
    }

    /// `icon_height` ("40px"), scaled down a bit – SF Symbols fill their box more than MDI icons. Default 26.
    private var iconSize: CGFloat {
        guard let s = config["icon_height"]?.string, let px = Double(s.filter { $0.isNumber || $0 == "." }), px > 0 else { return 26 }
        return min(px * 0.7, 60)
    }
}

struct HeadingCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @Environment(\.screenWidth) private var width

    var body: some View {
        let subtitle = config["heading_style"]?.string == "subtitle"
        HStack(spacing: 6) {
            if let icon = config["icon"]?.string {
                Image(systemName: Icons.symbol(mdi: icon, entity: nil))
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(subtitle ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accentGradient))
            }
            Text(config["heading"]?.string ?? "")
                .font(subtitle ? Typo.sectionSubtitle : Typo.sectionTitle)
                .foregroundStyle(subtitle ? .secondary : .primary)
            if config["tap_action"]?["action"]?.string == "navigate" {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ForEach(Array((config["badges"]?.array ?? []).enumerated()), id: \.offset) { _, b in
                if !Visibility.isVisible(b["visibility"], store: store, width: width) {
                    EmptyView()
                } else if b["type"]?.string == "button" {
                    // A button badge (generated area views: all lights on / off): icon + text, runs its tap_action.
                    let color = b["color"]?.string.flatMap(Format.namedColor)
                    HStack(spacing: 4) {
                        if let icon = b["icon"]?.string {
                            Image(systemName: Icons.symbol(mdi: icon, entity: nil)).foregroundStyle(color ?? .secondary)
                        }
                        if let text = b["text"]?.string { Text(text) }
                    }
                    .font(Typo.caption)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .glassBackground(Capsule(), interactive: true)
                    .lovelaceActions(b, entityID: nil, defaultTap: "none")
                } else if let id = b["entity"]?.string ?? b.string {
                    let e = store.entity(id)
                    HStack(spacing: 3) {
                        if b["show_icon"]?.bool != false {
                            Image(systemName: Icons.symbol(mdi: b["icon"]?.string, entity: e)).font(Typo.caption)
                                .foregroundStyle(Format.badgeColor(e, config: b["color"]?.string) ?? .secondary)
                                .pendingIndicator()
                        }
                        if b["show_state"]?.bool != false { Text(Format.stateText(e)).font(Typo.caption) }
                    }
                    .foregroundStyle(.secondary)
                    .lovelaceActions(b, entityID: id)
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .contentShape(Rectangle())
        .lovelaceActions(config, entityID: nil, defaultTap: "none")
    }
}

struct MushroomTitleCard: View {
    let config: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let t = config["title"]?.string {
                TemplateText(t) { Text($0).font(Typo.sectionTitle) }
            }
            if let s = config["subtitle"]?.string {
                TemplateText(s) { Text($0).font(Typo.sectionSubtitle).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }
}

struct MarkdownCard: View {
    let config: JSON
    var body: some View {
        let textOnly = config["text_only"]?.bool == true
        VStack(alignment: .leading, spacing: 6) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle) }
            TemplateText(config["content"]?.string ?? "") { s in
                MarkdownText(source: s)
            }
        }
        .modifier(OptionalCard(enabled: !textOnly))
    }
}

struct OptionalCard: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.card() } else { content.padding(.horizontal, 4) }
    }
}

struct EntitiesCard: View {
    let config: JSON

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle).padding(.bottom, 6) }
            ForEach(Array((config["entities"]?.array ?? []).enumerated()), id: \.offset) { _, row in
                EntitiesCardRow(row: row)
            }
            // A `buttons` footer (scenes on the generated default dashboard): its entities as rows below a divider.
            if let footer = config["footer"]?["entities"]?.array, !footer.isEmpty {
                Divider().padding(.vertical, 4)
                ForEach(Array(footer.enumerated()), id: \.offset) { _, row in
                    if let id = row.string ?? row["entity"]?.string { EntityRow(id: id, config: ["entity": .string(id)]) }
                }
            }
        }
        .card()
    }
}

/// One row of an entities card (also a plugin's `ChildCard as: "row"`): divider, section, a `custom:` plugin row, or an
/// entity row (an entity id or `{entity, …}`). An installed plugin's `custom:` row comes first (plugin rows often carry an
/// `entity` key too); an unknown `custom:` row with an entity falls back to the entity row.
struct EntitiesCardRow: View {
    let row: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let type = row["type"]?.string
        if type == "divider" {
            Divider().padding(.vertical, 4)
        } else if type == "section" {
            Text(row["label"]?.string ?? "").font(Typo.caption).foregroundStyle(.secondary).padding(.top, 8)
        } else if let t = type, t.hasPrefix("custom:"), case .installed(let plugin) = store.plugins.status(forType: t, mount: .row) {
            PluginCardView(config: row, plugin: plugin, placement: .row).padding(.vertical, 4)
        } else if let id = row.string ?? row["entity"]?.string {
            // also an unknown `custom:` row with an entity: the plain entity row is the closest fallback
            EntityRow(id: id, config: row.string == nil ? row : ["entity": .string(id)])
        } else if let t = type, t.hasPrefix("custom:") {
            Text(t).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct EntityRow: View {
    let id: String
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let e = store.entity(id)
        HStack(spacing: 10) {
            Image(systemName: Icons.symbol(mdi: config["icon"]?.string, entity: e))
                .foregroundStyle(Format.stateColor(e) ?? .secondary)
                .pendingIndicator()
                .frame(width: 26)
            Text(config["name"]?.string ?? e.name).font(Typo.rowName).lineLimit(1)
            Spacer()
            if ["light", "switch", "input_boolean", "fan", "automation"].contains(e.domain), !e.isUnavailable {
                Toggle("", isOn: Binding(get: { e.state == "on" }, set: { _ in store.toggle(e) }))
                    .labelsHidden()
                    // A near miss beside the switch toggles too, instead of opening the details. Behind the switch and
                    // larger than it: no layout change, the switch itself still gets its own taps.
                    .background {
                        Color.clear
                            .frame(width: 96, height: 48)
                            .contentShape(Rectangle())
                            .onTapGesture { store.toggle(e); Actions.haptic() }
                    }
            } else if ["button", "input_button", "script", "scene"].contains(e.domain), !e.isUnavailable, config["attribute"] == nil {
                // Like the frontend's scene / script / button rows: a button instead of the last-triggered time.
                Button { store.toggle(e); Actions.haptic() } label: { Text("Run").font(Typo.rowValue) }
                    .buttonStyle(.bordered).controlSize(.small)
            } else if let attr = config["attribute"]?.string {
                Text(Format.attributeText(e, attr) ?? "–").font(Typo.rowValue).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text(Format.stateText(e)).font(Typo.rowValue).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 6)
        .lovelaceActions(config, entityID: id)
    }
}

struct GlanceCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle) }
            HStack {
                ForEach(Array(entityList(config["entities"]).enumerated()), id: \.offset) { _, item in
                    let e = store.entity(item.0)
                    VStack(spacing: 4) {
                        Text(item.1 ?? e.name).font(Typo.caption).lineLimit(1)
                        Image(systemName: Icons.symbol(mdi: nil, entity: e))
                            .foregroundStyle(Format.stateColor(e) ?? .secondary)
                            .pendingIndicator()
                        if config["show_state"]?.bool != false {
                            Text(Format.stateText(e)).font(Typo.tileValue).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .lovelaceActions(["tap_action": config["tap_action"] ?? .null], entityID: item.0)
                }
            }
        }
        .card()
    }
}

struct GaugeCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let id = config["entity"]?.string ?? ""
        let e = store.entity(id)
        let minV = config["min"]?.double ?? 0
        let maxV = config["max"]?.double ?? 100
        let v = e.numericState ?? minV
        VStack(spacing: 6) {
            // The ring is scaled up on its own; the number sits on top at its own (smaller) scale.
            Gauge(value: min(max(v, minV), maxV), in: minV...maxV) {
                EmptyView()
            }
            .gaugeStyle(.accessoryCircular)
            .tint(Gradient(colors: [.green, .yellow, .red]))
            .scaleEffect(1.75)
            .overlay {
                Text(Format.numberText(v, raw: e.state)).font(Typo.cardTitle.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .frame(width: 44)
                    .scaleEffect(1.24)
            }
            .frame(height: 94)
            Text(config["name"]?.string ?? e.name).font(Typo.caption).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .card()
        .lovelaceActions(config, entityID: id)
    }
}

struct PictureEntityCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let id = config["entity"]?.string ?? config["camera_image"]?.string ?? ""
        let e = store.entity(id)
        ZStack(alignment: .bottomLeading) {
            // The frame keeps the card's ratio; the image keeps its own and is cropped (cover) or letterboxed (contain).
            Rectangle().fill(.quaternary)
                .aspectRatio(ratio, contentMode: .fit)
                .overlay {
                    if e.domain == "person", e.attributes["entity_picture"] == nil {
                        // A person without a picture: initials, like the frontend's generated avatar.
                        Text(Self.initials(e.name)).font(.system(size: 34, weight: .semibold)).foregroundStyle(.secondary)
                    } else {
                        CameraFeed(entityID: id, contain: config["fit_mode"]?.string == "contain",
                                   live: config["camera_view"]?.string == "live")
                    }
                }
                .clipped()
            if config["show_name"]?.bool != false {
                Text(config["name"]?.string ?? e.name)
                    .font(Typo.caption)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .glassBackground(Capsule())
                    .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .lovelaceActions(config, entityID: id)
    }

    /// First letters of the first two words ("Kovács István" → "KI").
    static func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap { $0.first.map { String($0).uppercased() } }.joined()
    }

    /// `aspect_ratio`: "1:1", "16x9", "16:9", "50%" (height / width) or a plain ratio ("1", "1.78") → width / height.
    /// Default 16:9.
    private var ratio: CGFloat {
        guard let s = config["aspect_ratio"]?.string else { return 16 / 9 }
        if s.hasSuffix("%"), let p = Double(s.dropLast()), p > 0 { return 100 / p }
        if let r = Double(s), r > 0 { return r }
        let n = s.split(whereSeparator: { $0 == ":" || $0 == "x" }).compactMap { Double($0) }
        if n.count == 2, n[0] > 0, n[1] > 0 { return n[0] / n[1] }
        return 16 / 9
    }
}

struct MediaCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let id = config["entity"]?.string ?? ""
        let e = store.entity(id)
        let on = !["off", "unavailable", "unknown", "standby"].contains(e.state)
        HStack(spacing: 10) {
            EntityIcon(symbol: Icons.symbol(mdi: config["icon"]?.string, entity: e), color: on ? .purple : .secondary, filled: on)
            VStack(alignment: .leading, spacing: 1) {
                Text(config["name"]?.string ?? e.name).font(Typo.tileName).lineLimit(1)
                Text(subtitle(e)).font(Typo.tileValue).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if on {
                Button { store.callService("media_player", "media_play_pause", entityID: id) } label: {
                    Image(systemName: e.state == "playing" ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.bordered).clipShape(Circle())
            }
            Button { store.callService("media_player", "toggle", entityID: id) } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.bordered).clipShape(Circle())
        }
        .card(padding: 10, interactive: true, tint: on ? .purple : nil)
        .lovelaceActions(config, entityID: id)
    }

    private func subtitle(_ e: EntityModel) -> String {
        let parts = [e.attributes["media_title"]?.string, e.attributes["media_artist"]?.string, e.attributes["source"]?.string].compactMap { $0 }
        return parts.isEmpty ? Format.stateText(e) : parts.joined(separator: " · ")
    }
}
