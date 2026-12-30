import SwiftUI
import Charts
import MapKit
import WebKit

/// Small line chart of the last `hours` (sensor card graph, mini-graph-card). No axes; optional area fill.
struct SparkChart: View {
    let series: [(id: String, color: Color)]
    let hours: Double
    var fill = true
    var height: CGFloat = 70
    @Environment(HAStore.self) private var store
    @State private var points: [HistoryChart.Point] = []

    var body: some View {
        Chart(points) { p in
            if fill, series.count == 1 {
                AreaMark(x: .value("Time", p.date), yStart: .value("Min", lower), yEnd: .value("Value", p.value))
                    .foregroundStyle(LinearGradient(colors: [color(p.series).opacity(0.35), color(p.series).opacity(0.02)],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
            }
            LineMark(x: .value("Time", p.date), y: .value("Value", p.value))
                .foregroundStyle(by: .value("Series", p.series))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .chartForegroundStyleScale(domain: series.map(\.id), range: series.map(\.color))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: lower...upper)
        .frame(height: height)
        .task(id: store.epoch) { await load() }
    }

    private func color(_ id: String) -> Color { series.first { $0.id == id }?.color ?? Theme.accent }
    private var lower: Double { (points.map(\.value).min() ?? 0) - pad }
    private var upper: Double { (points.map(\.value).max() ?? 1) + pad }
    private var pad: Double {
        let span = (points.map(\.value).max() ?? 1) - (points.map(\.value).min() ?? 0)
        return max(span * 0.12, 0.1)
    }

    private func load() async {
        guard let d = try? await store.history(entityIDs: series.map(\.id), hours: hours) else { return }
        let end = Date.current, start = end.addingTimeInterval(-hours * 3600)
        points = series.flatMap { s in
            let raw = (d[s.id] ?? []).compactMap { p in Double(p.1).map { (p.0, $0) } }
            return HistoryChart.smooth(raw, start: start, end: end, buckets: 60).map { HistoryChart.Point(series: s.id, date: $0.0, value: $0.1) }
        }
    }
}

/// sensor card: icon, name, big value; `graph: line` adds the last `hours_to_show` underneath.
struct SensorCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let id = config["entity"]?.string ?? ""
        let e = store.entity(id)
        let color = config["color"]?.string.flatMap(Format.namedColor) ?? Format.stateColor(e) ?? Theme.accent
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(config["name"]?.string ?? e.name).font(Typo.tileName).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Image(systemName: Icons.symbol(mdi: config["icon"]?.string, entity: e)).foregroundStyle(.secondary)
            }
            Text(Format.stateText(e)).font(Typo.bigValue).contentTransition(.numericText())
            if config["graph"]?.string == "line", e.numericState != nil {
                SparkChart(series: [(id, color)], hours: config["hours_to_show"]?.double ?? 24)
                    .padding(.horizontal, -12).padding(.bottom, -12)
            }
        }
        .card()
        .lovelaceActions(config, entityID: id)
    }
}

/// custom:mini-graph-card: name + icon, the first entity's value, a line per entity.
struct MiniGraphCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let items = entityList(config["entities"] ?? config["entity"].map { .array([$0]) })
        let colors = (config["entities"]?.array ?? []).enumerated().map { i, j in
            j["color"]?.string.flatMap(Self.cssColor) ?? (config["line_color"]?.string.flatMap(Self.cssColor)) ?? chartPalette[i % chartPalette.count]
        }
        let first = items.first.map { store.entity($0.0) }
        let show = config["show"]
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if show?["icon"]?.bool != false {
                    Image(systemName: Icons.symbol(mdi: config["icon"]?.string, entity: first)).foregroundStyle(.secondary)
                }
                if show?["name"]?.bool != false {
                    Text(config["name"]?.string ?? items.first?.1 ?? first?.name ?? "").font(Typo.tileName).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            if show?["state"]?.bool != false, let first {
                Text(Format.stateText(first)).font(Typo.bigValue).contentTransition(.numericText())
            }
            if show?["graph"]?.string != "false", show?["graph"]?.bool != false {
                SparkChart(series: items.enumerated().map { i, it in (it.0, colors.indices.contains(i) ? colors[i] : chartPalette[i % chartPalette.count]) },
                           hours: config["hours_to_show"]?.double ?? 24, fill: show?["fill"]?.bool != false,
                           height: (config["height"]?.double).map { CGFloat($0) * 0.6 } ?? 70)
                    .padding(.horizontal, -12).padding(.bottom, -12)
            }
            if items.count > 1, show?["legend"]?.bool != false {
                HStack(spacing: 10) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                        Label { Text(it.1 ?? store.entity(it.0).name).lineLimit(1) } icon: {
                            Circle().fill(colors.indices.contains(i) ? colors[i] : chartPalette[i % chartPalette.count]).frame(width: 8, height: 8)
                        }
                        .font(Typo.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 14)
            }
        }
        .card()
        .lovelaceActions(config, entityID: items.first?.0)
    }

    /// "#ff9800", "red", "var(--accent-color)" (→ nil).
    static func cssColor(_ s: String) -> Color? {
        if s.hasPrefix("#"), let v = UInt32(s.dropFirst().prefix(6), radix: 16) { return HAColor.hex(v) }
        return Format.namedColor(s)
    }
}

/// distribution card: the entities' values as one segmented bar, legend underneath. Tapping a segment opens more-info,
/// tapping a legend item hides / shows its segment. More than 4 items collapse behind "More" unless `expand_legend`.
struct DistributionCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @Environment(DashboardContext.self) private var ctx
    @State private var hidden: Set<String> = []
    @State private var expanded = false

    private struct Item: Identifiable {
        let id: String, name: String, color: Color, value: Double?, text: String
    }

    var body: some View {
        let items = self.items
        let shown = items.filter { !hidden.contains($0.id) && ($0.value ?? 0) > 0 }
        let collapsible = config["expand_legend"]?.bool != true && items.count > 4
        let legend = collapsible && !expanded ? Array(items.prefix(4)) : items
        VStack(alignment: .leading, spacing: 10) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle) }
            bar(shown)
            FlowLayout(spacing: 12) {
                ForEach(legend) { legendItem($0) }
                if collapsible {
                    Button(expanded ? String(localized: "Less") : String(localized: "More")) {
                        withAnimation(.snappy) { expanded.toggle() }
                    }
                    .font(Typo.caption.weight(.medium))
                }
            }
        }
        .card()
    }

    private var items: [Item] {
        let raw = config["entities"]?.array ?? []
        return entityList(config["entities"]).enumerated().map { i, it in
            let e = store.entity(it.0)
            let color = raw.indices.contains(i) ? raw[i]["color"]?.string.flatMap(MiniGraphCard.cssColor) : nil
            return Item(id: it.0, name: it.1 ?? e.name, color: color ?? chartPalette[i % chartPalette.count],
                        value: e.numericState.map { max($0, 0) }, text: Format.stateText(e))
        }
    }

    private func bar(_ shown: [Item]) -> some View {
        let sum = shown.reduce(0) { $0 + ($1.value ?? 0) }
        return GeometryReader { geo in
            let gap: CGFloat = 2
            let usable = max(geo.size.width - gap * CGFloat(max(shown.count - 1, 0)), 0)
            HStack(spacing: gap) {
                ForEach(shown) { it in
                    Button { ctx.moreInfoEntity = it.id } label: {
                        Rectangle().fill(it.color).frame(width: usable * CGFloat((it.value ?? 0) / sum))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(it.name), \(it.text)")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(.quaternary)
        }
        .frame(height: 14)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .animation(.default, value: shown.map(\.value))
    }

    private func legendItem(_ it: Item) -> some View {
        let off = hidden.contains(it.id)
        return Button {
            withAnimation(.snappy) { if off { hidden.remove(it.id) } else { hidden.insert(it.id) } }
        } label: {
            HStack(spacing: 5) {
                Group {
                    if off { Circle().strokeBorder(it.color, lineWidth: 1.5) } else { Circle().fill(it.color) }
                }
                .frame(width: 9, height: 9)
                Text(it.name).foregroundStyle(.secondary).strikethrough(off)
                Text(it.text).contentTransition(.numericText())
            }
            .font(Typo.caption).lineLimit(1)
            .opacity(off || it.value == nil ? 0.45 : 1)
        }
        .buttonStyle(.plain)
    }
}

/// clock card: the time (and optionally seconds), local time zone or `time_zone`.
struct ClockCard: View {
    let config: JSON

    var body: some View {
        let size = config["clock_size"]?.string ?? "small"
        let font: CGFloat = size == "large" ? 64 : size == "medium" ? 46 : 32
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = Date.current
            VStack(spacing: 2) {
                if let t = config["title"]?.string { Text(t).font(Typo.caption).foregroundStyle(.secondary) }
                Text(now.formatted(format))
                    .font(.system(size: font, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                if config["show_date"]?.bool == true || size == "large" {
                    Text(now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                        .font(Typo.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .card()
    }

    private var format: Date.FormatStyle {
        var f = Date.FormatStyle.dateTime.hour(config["time_format"]?.string == "12" ? .defaultDigits(amPM: .abbreviated) : .twoDigits(amPM: .omitted)).minute(.twoDigits)
        if config["show_seconds"]?.bool == true { f = f.second(.twoDigits) }
        if let tz = config["time_zone"]?.string, let zone = TimeZone(identifier: tz) { f.timeZone = zone }
        return f
    }
}

/// picture card: a static image (`image`, or `image_entity`'s picture) with tap / hold actions.
struct PictureCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let entityPic = config["image_entity"]?.string.flatMap { store.entity($0).attributes["entity_picture"]?.string }
        let src = entityPic ?? config["image"]?.string ?? config["image"]?["media_content_id"]?.string
        RemoteImage(path: src)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .lovelaceActions(config, entityID: config["image_entity"]?.string ?? config["entity"]?.string, defaultTap: "none")
    }
}

/// An image from the HA server (relative path) or the web; a neutral 16:9 box until it loads.
struct RemoteImage<Overlay: View>: View {
    let path: String?
    var overlay: Overlay

    @Environment(HAStore.self) private var store

    var body: some View {
        if let path, let url = store.connection.absolute(path) {
            HAAsyncImage(url: url, transaction: .init(animation: .easeInOut)) { phase in
                if let img = phase.image {
                    img.resizable().scaledToFit().overlay { overlay }
                } else {
                    Rectangle().fill(.quaternary).aspectRatio(16 / 9, contentMode: .fit).overlay { overlay }
                }
            }
        } else {
            Rectangle().fill(.quaternary).aspectRatio(16 / 9, contentMode: .fit).overlay { overlay }
        }
    }
}

extension RemoteImage where Overlay == EmptyView {
    init(path: String?) { self.init(path: path, overlay: EmptyView()) }
}

/// picture-elements: the image with state icons / labels / badges / icons / buttons placed by `style.top` / `style.left`.
struct PictureElementsCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @Environment(\.screenWidth) private var width

    var body: some View {
        let camera = config["camera_image"]?.string.flatMap { store.entity($0).attributes["entity_picture"]?.string }
        RemoteImage(path: camera ?? config["image"]?.string, overlay: GeometryReader { geo in
            PictureElementsLayout {
                ForEach(Array(elements(config["elements"]).enumerated()), id: \.offset) { _, el in
                    let t = PictureElementTransform(style: el["style"])
                    element(el, in: geo.size)
                        .scaleEffect(x: t.sx, y: t.sy)
                        .layoutValue(key: PictureElementPlacement.self,
                                     value: .init(left: percent(el["style"]?["left"], 50), top: percent(el["style"]?["top"], 50), transform: t))
                }
            }
        })
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if let t = config["title"]?.string {
                Text(t).font(Typo.caption).padding(.horizontal, 10).padding(.vertical, 6).glassBackground(Capsule()).padding(8)
            }
        }
    }

    /// Flattens `conditional` elements whose conditions hold.
    private func elements(_ j: JSON?) -> [JSON] {
        (j?.array ?? []).flatMap { el -> [JSON] in
            guard el["type"]?.string == "conditional" else { return [el] }
            let conds: JSON = .array((el["conditions"]?.array ?? []).map { c in
                guard c["condition"] == nil else { return c }
                var o = c.object ?? [:]
                o["condition"] = "state"
                return .object(o)
            })
            return Visibility.isVisible(conds, store: store, width: width) ? elements(el["elements"]) : []
        }
    }

    private func percent(_ j: JSON?, _ def: Double) -> CGFloat {
        guard let s = j?.string, s.hasSuffix("%"), let v = Double(s.dropLast()) else { return def / 100 }
        return v / 100
    }

    /// `style.width` as points: a percentage of the card or plain px.
    private func length(_ j: JSON?, of total: CGFloat) -> CGFloat? {
        guard let s = j?.string?.trimmingCharacters(in: .whitespaces) else { return j?.double.map { CGFloat($0) } }
        if s.hasSuffix("%"), let v = Double(s.dropLast()) { return total * v / 100 }
        return Double(s.hasSuffix("px") ? String(s.dropLast(2)) : s).map { CGFloat($0) }
    }

    @ViewBuilder private func element(_ el: JSON, in size: CGSize) -> some View {
        let id = el["entity"]?.string
        let e = id.map { store.entity($0) }
        switch el["type"]?.string {
        case "image":
            // An overlay picture (state_image per state, else image / the camera still), centred on left/top like HA.
            let path = e.flatMap { el["state_image"]?[$0.state]?.string }
                ?? el["camera_image"]?.string.flatMap { store.entity($0).attributes["entity_picture"]?.string }
                ?? el["image"]?.string
            if let path, let url = store.connection.absolute(path) {
                HAAsyncImage(url: url, transaction: .init(animation: .easeInOut)) { phase in
                    if let img = phase.image { img.resizable().scaledToFit() } else { Color.clear }
                }
                .frame(width: length(el["style"]?["width"], of: size.width) ?? size.width,
                       height: length(el["style"]?["height"], of: size.height))
                .opacity(el["style"]?["opacity"]?.string.flatMap(Double.init) ?? el["style"]?["opacity"]?.double ?? 1)
                .allowsHitTesting(id != nil || el["tap_action"] != nil)
                .lovelaceActions(el, entityID: id, defaultTap: id == nil ? "none" : "more-info")
            }
        case "state-icon":
            // HA's state-badge box is 40 × 40 with the icon in the middle: a transform without translate offsets by it.
            Image(systemName: Icons.symbol(mdi: el["icon"]?.string, entity: e))
                .font(.title3)
                .foregroundStyle(e.flatMap { Format.stateColor($0) } ?? .white)
                .shadow(color: .black.opacity(0.5), radius: 2)
                .pendingIndicator()
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
                .lovelaceActions(el, entityID: id)
                .actionPending(id ?? "", store: store)
        case "state-label":
            if let e {
                let text = el["attribute"]?.string.flatMap { Format.attributeText(e, $0) } ?? Format.stateText(e)
                Text((el["prefix"]?.string ?? "") + text + (el["suffix"]?.string ?? ""))
                    .font(Typo.caption).padding(.horizontal, 6).padding(.vertical, 3)
                    .glassBackground(Capsule())
                    .lovelaceActions(el, entityID: id)
            }
        case "state-badge":
            if let e {
                Text(Format.stateText(e)).font(Typo.badgeValue).lineLimit(1).minimumScaleFactor(0.6)
                    .frame(width: 44, height: 44)
                    .glassBackground(Circle())
                    .overlay(Circle().stroke(Format.stateColor(e) ?? .secondary, lineWidth: 2))
                    .lovelaceActions(el, entityID: id)
            }
        case "icon":
            Image(systemName: Icons.symbol(mdi: el["icon"]?.string, entity: nil))
                .font(.title3).foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 2)
                .lovelaceActions(el, entityID: id, defaultTap: "none")
        case "service-button", "perform-action-button":
            let svc = (el["action"] ?? el["service"])?.string ?? ""
            Button(el["title"]?.string ?? svc) {
                let parts = svc.split(separator: ".", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return }
                var data = (el["data"] ?? el["service_data"])?.object ?? [:]
                if let t = el["target"]?.object { for (k, v) in t { data[k] = v } }
                store.perform(parts[0], parts[1], data: data, label: el["title"]?.string)
            }
            .font(Typo.caption).buttonStyle(.bordered)
        default:
            EmptyView()
        }
    }
}

/// An element's CSS `transform` as HA applies it: the card centres every element with `translate(-50%, -50%)`, and a
/// `style.transform` *replaces* that (so `scale(0.7)` alone puts the box's top-left corner on left / top). Translations are
/// a fraction of the element's box (`tx`, `ty`) plus px (`dx`, `dy`); scales are about the box's centre. Functions apply
/// in CSS order (a translate after a scale is scaled); others (rotate, skew…) are ignored. Parity: `fixtures/parity/picture.json`.
struct PictureElementTransform: Equatable {
    var sx = 1.0, sy = 1.0, tx = 0.0, ty = 0.0, dx = 0.0, dy = 0.0

    init(sx: Double = 1, sy: Double = 1, tx: Double = 0, ty: Double = 0, dx: Double = 0, dy: Double = 0) {
        self.sx = sx; self.sy = sy; self.tx = tx; self.ty = ty; self.dx = dx; self.dy = dy
    }

    init(style: JSON?) {
        guard let css = style?["transform"]?.string?.trimmingCharacters(in: .whitespaces), !css.isEmpty else {
            self.init(tx: -0.5, ty: -0.5)
            return
        }
        self.init()
        for m in css.matches(of: /([a-zA-Z]+)\(([^)]*)\)/) {
            let args = m.output.2.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            func len(_ i: Int) -> (Double, Double) { // (fraction of the box, px)
                guard i < args.count else { return (0, 0) }
                let a = args[i]
                if a.hasSuffix("%") { return ((Double(a.dropLast()) ?? 0) / 100, 0) }
                return (0, Double(a.hasSuffix("px") ? String(a.dropLast(2)) : a) ?? 0)
            }
            func num(_ i: Int) -> Double? {
                guard i < args.count else { return nil }
                let a = args[i]
                return a.hasSuffix("%") ? Double(a.dropLast()).map { $0 / 100 } : Double(a)
            }
            func translate(_ x: (Double, Double), _ y: (Double, Double)) {
                tx += sx * x.0; dx += sx * x.1; ty += sy * y.0; dy += sy * y.1
            }
            switch m.output.1.lowercased() {
            case "translate": translate(len(0), len(1))
            case "translatex": translate(len(0), (0, 0))
            case "translatey": translate((0, 0), len(0))
            case "scale": if let x = num(0) { sx *= x; sy *= num(1) ?? x }
            case "scalex": if let x = num(0) { sx *= x }
            case "scaley": if let y = num(0) { sy *= y }
            default: break
            }
        }
    }
}

/// Where a picture element goes: left / top as fractions of the card, and its transform.
struct PictureElementPlacement: LayoutValueKey {
    struct Value { var left: CGFloat, top: CGFloat, transform: PictureElementTransform }
    static let defaultValue = Value(left: 0.5, top: 0.5, transform: .init(tx: -0.5, ty: -0.5))
}

/// Places picture elements like HA: the box's top-left on left / top, shifted by the transform's translate (scales are
/// drawn by the element itself, about its centre).
struct PictureElementsLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let fit = ProposedViewSize(width: bounds.width, height: bounds.height)
        for v in subviews {
            let p = v[PictureElementPlacement.self], t = p.transform
            let size = v.sizeThatFits(fit)
            v.place(at: CGPoint(x: bounds.minX + bounds.width * p.left + t.tx * size.width + t.dx,
                                y: bounds.minY + bounds.height * p.top + t.ty * size.height + t.dy),
                    anchor: .topLeading, proposal: fit)
        }
    }
}

/// plant-status: the plant's readings; the ones listed in `problem` turn red.
struct PlantStatusCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    private static let readings: [(key: String, symbol: String, unit: String)] = [
        ("moisture", "drop.fill", "%"), ("temperature", "thermometer.medium", "°C"), ("conductivity", "leaf.fill", "µS/cm"),
        ("brightness", "sun.max.fill", "lx"), ("battery", "battery.75percent", "%"),
    ]

    var body: some View {
        let id = config["entity"]?.string ?? ""
        let e = store.entity(id)
        let problem = e.attributes["problem"]?.string ?? ""
        let shown = Self.readings.filter { e.attributes[$0.key] != nil }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                EntityIcon(symbol: Icons.symbol(mdi: config["icon"]?.string ?? "mdi:flower", entity: nil),
                           color: problem.isEmpty || problem == "none" ? HAColor.green : HAColor.red, filled: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(config["name"]?.string ?? e.name).font(Typo.tileName)
                    Text(Format.stateText(e)).font(Typo.tileValue).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 0) {
                ForEach(shown, id: \.key) { r in
                    let bad = problem.contains(r.key)
                    VStack(spacing: 3) {
                        Image(systemName: r.symbol).foregroundStyle(bad ? HAColor.red : .secondary)
                        Text(verbatim: "\(e.attributes[r.key]?.displayString ?? "–") \(e.attributes["unit_of_measurement_dict"]?[r.key]?.string ?? r.unit)")
                            .font(Typo.caption).foregroundStyle(bad ? HAColor.red : .primary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .card()
        .lovelaceActions(config, entityID: id)
    }
}

/// statistic card: one long-term statistic (change / mean / min / max) over a calendar period, fixed period or rolling window.
struct StatisticCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var value: Double?
    @State private var loaded = false

    var body: some View {
        let id = config["entity"]?.string ?? ""
        let e = store.entity(id)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(config["name"]?.string ?? e.name).font(Typo.tileName).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Image(systemName: Icons.symbol(mdi: config["icon"]?.string, entity: e)).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let value {
                    Text(Format.numberText(value, raw: "", precision: abs(value) < 100 ? 1 : 0)).font(Typo.bigValue)
                        .contentTransition(.numericText())
                } else {
                    Text(loaded ? "–" : " ").font(Typo.bigValue)
                }
                if let u = config["unit"]?.string ?? e.unit { Text(u).font(Typo.tileValue).foregroundStyle(.secondary) }
            }
            Text(periodText).font(Typo.caption).foregroundStyle(.secondary)
        }
        .card()
        .lovelaceActions(config, entityID: id)
        .task(id: store.epoch) { await load(id) }
    }

    private var calendarPeriod: String? { config["period"]?["calendar"]?["period"]?.string ?? (config["period"] == nil ? "day" : nil) }

    private var periodText: String {
        let type = config["stat_type"]?.string ?? "change"
        let what: String
        switch type {
        case "mean": what = String(localized: "Average")
        case "min": what = String(localized: "Minimum")
        case "max": what = String(localized: "Maximum")
        default: what = String(localized: "Change")
        }
        let when: String
        switch calendarPeriod {
        case "day": when = String(localized: "today")
        case "week": when = String(localized: "this week")
        case "month": when = String(localized: "this month")
        case "year": when = String(localized: "this year")
        default: when = ""
        }
        return when.isEmpty ? what : "\(what) · \(when)"
    }

    private func range() -> (Date, Date) {
        let now = Date.current, cal = Calendar.current
        if let fixed = config["period"]?["fixed_period"] {
            let f = ISO8601DateFormatter()
            return (fixed["start"]?.string.flatMap { f.date(from: $0) } ?? cal.startOfDay(for: now),
                    fixed["end"]?.string.flatMap { f.date(from: $0) } ?? now)
        }
        if let d = config["period"]?["rolling_window"]?["duration"] {
            let secs = (d["days"]?.double ?? 0) * 86400 + (d["hours"]?.double ?? 0) * 3600 + (d["minutes"]?.double ?? 0) * 60
            return (now.addingTimeInterval(-max(secs, 3600)), now)
        }
        let unit: Calendar.Component
        switch calendarPeriod {
        case "week": unit = .weekOfYear
        case "month": unit = .month
        case "year": unit = .year
        default: unit = .day
        }
        let offset = config["period"]?["calendar"]?["offset"]?.int ?? 0
        let base = cal.date(byAdding: unit, value: offset, to: now) ?? now
        let interval = cal.dateInterval(of: unit, for: base) ?? DateInterval(start: cal.startOfDay(for: now), end: now)
        return (interval.start, min(interval.end, now))
    }

    private func load(_ id: String) async {
        let type = config["stat_type"]?.string ?? "change"
        let (start, end) = range()
        let period = end.timeIntervalSince(start) > 40 * 86400 ? "month" : end.timeIntervalSince(start) > 2 * 86400 ? "day" : "hour"
        guard let r = try? await store.statistics(ids: [id], start: start, end: end, period: period, types: [type]) else {
            loaded = true; return
        }
        let vals = (r[id] ?? []).compactMap { $0.values[type] }
        withAnimation {
            switch type {
            case "mean": value = vals.isEmpty ? nil : vals.reduce(0, +) / Double(vals.count)
            case "min": value = vals.min()
            case "max": value = vals.max()
            default: value = vals.isEmpty ? nil : vals.reduce(0, +)
            }
        }
        loaded = true
    }
}

/// iframe card: a web page in a non-persistent web view (no cookies or storage kept).
struct IframeCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle).padding(.horizontal, 12).padding(.top, 10) }
            if let s = config["url"]?.string, let url = URL(string: s), ["http", "https"].contains(url.scheme) {
                WebView(url: url, certificateHost: store.connection.baseURL?.host())
                    .aspectRatio(ratio, contentMode: .fit)
            } else {
                Text("Invalid address").font(Typo.caption).foregroundStyle(.secondary).padding(12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassBackground(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var ratio: CGFloat {
        guard let s = config["aspect_ratio"]?.string else { return 2 }
        if s.hasSuffix("%"), let p = Double(s.dropLast()), p > 0 { return 100 / p }
        let n = s.split(whereSeparator: { $0 == ":" || $0 == "x" }).compactMap { Double($0) }
        return n.count == 2 && n[1] > 0 ? n[0] / n[1] : 2
    }
}

struct WebView: UIViewRepresentable {
    let url: URL
    /// The HA server's host: a page there gets the client certificate (mTLS), no other site does.
    var certificateHost: String?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: .zero, configuration: cfg)
        context.coordinator.certificateHost = certificateHost
        v.navigationDelegate = context.coordinator
        v.isOpaque = false
        v.backgroundColor = .clear
        v.load(URLRequest(url: url))
        return v
    }

    func updateUIView(_ v: WKWebView, context: Context) {
        context.coordinator.certificateHost = certificateHost
        if v.url != url, !v.isLoading { v.load(URLRequest(url: url)) }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var certificateHost: String?

        func webView(_ web: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard let certificateHost, challenge.protectionSpace.host == certificateHost else { return (.performDefaultHandling, nil) }
            return HATLSDelegate.answer(challenge)
        }
    }
}

private struct FillsPanelKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The card is a panel view's only card, shown full size (the map strategy): fill the height instead of a fixed one.
    var fillsPanel: Bool {
        get { self[FillsPanelKey.self] }
        set { self[FillsPanelKey.self] = newValue }
    }
}

/// map card: entities with coordinates (person, device_tracker, zone) as pins.
struct MapCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @Environment(\.fillsPanel) private var fillsPanel

    var body: some View {
        let ids = entityList(config["entities"]).map(\.0)
        let pins: [(id: String, name: String, coord: CLLocationCoordinate2D, zone: Bool)] = ids.compactMap { id in
            let e = store.entity(id)
            guard let lat = e.attributes["latitude"]?.double, let lon = e.attributes["longitude"]?.double else { return nil }
            return (id, e.name, CLLocationCoordinate2D(latitude: lat, longitude: lon), e.domain == "zone")
        }
        VStack(alignment: .leading, spacing: 0) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle).padding(12) }
            if pins.isEmpty {
                Text("No location to show").font(Typo.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120, maxHeight: fillsPanel ? .infinity : nil)
            } else {
                Map(initialPosition: .region(region(pins.map(\.coord)))) {
                    ForEach(pins, id: \.id) { p in
                        if p.zone {
                            MapCircle(center: p.coord, radius: store.entity(p.id).attributes["radius"]?.double ?? 100)
                                .foregroundStyle(HAColor.orange.opacity(0.2))
                        } else {
                            Annotation(p.name, coordinate: p.coord) {
                                EntityIcon(symbol: Icons.symbol(mdi: nil, entity: store.entity(p.id)), color: Theme.accent, size: 32, filled: true)
                                    .background(Circle().fill(.background))
                            }
                        }
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .frame(height: fillsPanel ? nil : (config["aspect_ratio"]?.string).flatMap { Double($0.dropLast()) }.map { CGFloat($0) * 3.4 } ?? 240)
                .frame(maxHeight: fillsPanel ? .infinity : nil)
            }
        }
        .glassBackground(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .task(id: store.epoch) { logPins(ids: ids, shown: pins.count) }
    }

    /// Once per connection: what the card got, and the entities it couldn't place (no / unknown coordinates).
    private func logPins(ids: [String], shown: Int) {
        let missing = ids.filter { store.entity($0).attributes["latitude"]?.double == nil }
        AppLog.dashboard.notice("map: \(shown) of \(ids.count) entities placed")
        if !missing.isEmpty {
            AppLog.dashboard.notice("map: no coordinates for \(missing.joined(separator: ", "), privacy: .public)")
        }
    }

    private func region(_ cs: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        let lats = cs.map(\.latitude), lons = cs.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2, longitude: (lons.min()! + lons.max()!) / 2)
        let zoom = config["default_zoom"]?.double
        let minSpan = zoom.map { 360 / pow(2, $0) } ?? 0.02
        return MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: max((lats.max()! - lats.min()!) * 1.5, minSpan),
                                                                         longitudeDelta: max((lons.max()! - lons.min()!) * 1.5, minSpan)))
    }
}

/// entity-filter: only the entities passing the filters, in `card` (entities by default). Filters: `conditions`
/// (state / numeric_state, all must hold) or legacy `state_filter` (any may match), per card or per entity.
struct EntityFilterCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let shown = (config["entities"]?.array ?? []).filter(passes)
        if !shown.isEmpty || config["show_empty"]?.bool == true {
            CardView(config: wrapped(shown))
        }
    }

    private func wrapped(_ entities: [JSON]) -> JSON {
        var card = config["card"]?.object ?? [:]
        if card["type"] == nil { card["type"] = "entities" }
        card["entities"] = .array(entities)
        return .object(card)
    }

    private func passes(_ item: JSON) -> Bool {
        guard let id = item.string ?? item["entity"]?.string else { return false }
        let e = store.entity(id)
        if let conds = (item["conditions"] ?? config["conditions"])?.array {
            return conds.allSatisfy { Self.condition($0, e) }
        }
        if let filters = (item["state_filter"] ?? config["state_filter"])?.array {
            return filters.contains { Self.legacy($0, e) }
        }
        return true
    }

    static func condition(_ c: JSON, _ e: EntityModel) -> Bool {
        switch c["condition"]?.string {
        case "numeric_state":
            guard let v = e.numericState else { return false }
            if let a = c["above"]?.double, v <= a { return false }
            if let b = c["below"]?.double, v >= b { return false }
            return true
        default:
            func list(_ j: JSON?) -> [String]? { j.map { $0.array?.map(\.displayString) ?? [$0.displayString] } }
            if let s = list(c["state"]), !s.contains(e.state) { return false }
            if let s = list(c["state_not"]), s.contains(e.state) { return false }
            return true
        }
    }

    /// `"on"` or `{value, operator, attribute}`.
    static func legacy(_ f: JSON, _ e: EntityModel) -> Bool {
        if f.object == nil { return e.state == f.displayString }
        let actual = f["attribute"]?.string.flatMap { e.attributes[$0]?.displayString } ?? e.state
        let want = f["value"]?.displayString ?? ""
        let op = f["operator"]?.string ?? "=="
        if let a = Double(actual), let w = Double(want) {
            switch op {
            case "<": return a < w
            case "<=": return a <= w
            case ">": return a > w
            case ">=": return a >= w
            case "!=": return a != w
            default: return a == w
            }
        }
        switch op {
        case "!=": return actual != want
        case "regex": return (try? Regex(want)).map { actual.contains($0) } ?? false
        case "in": return f["value"]?.array?.map(\.displayString).contains(actual) ?? false
        case "not in": return !(f["value"]?.array?.map(\.displayString).contains(actual) ?? false)
        default: return actual == want
        }
    }
}

/// custom:layout-card: its cards stacked (masonry / vertical), side by side (horizontal) or in a grid.
struct LayoutCard: View {
    let config: JSON

    var body: some View {
        let type = config["layout_type"]?.string ?? "masonry"
        let cards = config["cards"]?.array ?? []
        if type.contains("horizontal") {
            HStack(alignment: .top, spacing: 8) { items(cards) }
        } else if type.contains("grid"), let cols = gridColumns, cols > 1 {
            GridCard(config: ["columns": .number(Double(cols)), "square": false, "cards": .array(cards)])
        } else {
            VStack(spacing: 8) { items(cards) }
        }
    }

    /// `grid-template-columns: 1fr 1fr` / `repeat(3, 1fr)` → column count.
    private var gridColumns: Int? {
        guard let t = config["layout"]?["grid-template-columns"]?.string else { return nil }
        if let m = t.firstMatch(of: /repeat\(\s*(\d+)/), let n = Int(m.1) { return n }
        return t.split(separator: " ").count
    }

    private func items(_ cards: [JSON]) -> some View {
        ForEach(Array(cards.enumerated()), id: \.offset) { _, c in CardView(config: c) }
    }
}

/// custom:button-card: icon, name, state, label and nested `custom_fields` cards; per-state overrides from `state:`;
/// laid out in columns from `styles.grid` `grid-template-areas`. JS templates (`[[[ … ]]]`) go through
/// `ButtonCardJS`, only for cards that have them; until they resolve (or with JS off) they're left out.
struct CustomButtonCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var resolved: ButtonCardJS.Result?

    var body: some View {
        if ButtonCardJS.hasTemplates(config) {
            // Observing the entities the templates read: a change re-runs them.
            let key = (resolved?.deps ?? []).filter { $0.contains(".") }.sorted().map { id in
                let e = store.entity(id)
                return "\(e.state)|\(e.lastUpdated.timeIntervalSince1970)"
            }.joined(separator: ",")
            ButtonCardContent(config: resolved?.config ?? config)
                .task(id: key) {
                    let every = Self.seconds(config["update_timer"]?.string)
                    repeat {
                        if let r = await ButtonCardJS.resolve(config, store: store), r != resolved { resolved = r }
                        guard let every else { return }
                        try? await Task.sleep(for: .seconds(every))
                    } while !Task.isCancelled
                }
        } else {
            ButtonCardContent(config: config)
        }
    }

    /// `update_timer`: "30s", "500ms", "2m" or plain seconds; at least a second.
    static func seconds(_ s: String?) -> Double? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        let v: Double? = s.hasSuffix("ms") ? Double(s.dropLast(2)).map { $0 / 1000 }
            : s.hasSuffix("s") ? Double(s.dropLast()) : s.hasSuffix("m") ? Double(s.dropLast()).map { $0 * 60 } : Double(s)
        return v.map { max($0, 1) }
    }
}

/// One button card from a config without (or with already resolved) templates.
struct ButtonCardContent: View {
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        let id = config["entity"]?.string
        let e = id.map { store.entity($0) }
        let over = e.flatMap(override)
        let colorName = style("icon", "color") ?? text(over?["color"]) ?? text(config["color"])
        let color = colorName.flatMap { $0 == "auto" ? nil : MiniGraphCard.cssColor($0) } ?? e.flatMap { Format.stateColor($0) }
        let cardTint = config["color_type"]?.string == "card" || config["color_type"]?.string == "label-card"
        let tint = cardTint ? color : (e.map(Format.tintsCard) ?? false) ? color : nil
        let plain = ["none", "transparent"].contains(style("card", "background") ?? style("card", "background-color") ?? "")
        Group {
            if let cols = Self.columns(config) {
                HStack(spacing: 8) {
                    ForEach(Array(cols.enumerated()), id: \.offset) { _, col in
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(col, id: \.self) { area($0, e: e, over: over, iconColor: cardTint ? .primary : (color ?? .secondary), row: true) }
                        }
                        .frame(maxWidth: col == ["i"] ? nil : .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: px(style("card", "height")).map { min($0, 44) }, alignment: .leading)
            } else {
                VStack(spacing: 6) {
                    ForEach(["i", "n", "s", "l"] + fieldNames.sorted(), id: \.self) {
                        area($0, e: e, over: over, iconColor: cardTint ? .primary : (color ?? .secondary), row: false)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .frame(width: px(style("card", "width")))
        .modifier(ButtonCardChrome(plain: plain, tint: tint))
        .opacity(style("card", "opacity").flatMap(Double.init) ?? 1)
        .lovelaceActions(config, entityID: id, defaultTap: e.map { Actions.isToggleable($0.domain) ? "toggle" : "more-info" } ?? "none")
        .actionPending(id ?? "", store: store)
    }

    /// One grid area: `i` icon, `n` name, `s` state, `l` label, anything else a custom field.
    @ViewBuilder private func area(_ key: String, e: EntityModel?, over: JSON?, iconColor: Color, row: Bool) -> some View {
        switch key {
        case "i":
            if config["show_icon"]?.bool != false {
                Image(systemName: Icons.symbol(mdi: text(over?["icon"]) ?? text(config["icon"]), entity: e))
                    .font(.system(size: row ? (px(style("icon", "width")).map { $0 * 0.8 } ?? 22) : 30))
                    .frame(minWidth: row ? 28 : nil)
                    .frame(height: row ? nil : 34)
                    .foregroundStyle(iconColor)
                    .pendingIndicator()
            }
        case "n":
            if config["show_name"]?.bool != false {
                let name = text(over?["name"]) ?? text(config["name"]) ?? e?.name ?? ""
                Text(name).font(row ? Typo.tileName : Typo.caption).lineLimit(2).multilineTextAlignment(row ? .leading : .center)
            }
        case "s":
            if config["show_state"]?.bool == true, let e {
                Text(text(over?["state_display"]) ?? text(config["state_display"]) ?? Format.stateText(e))
                    .font(Typo.caption).foregroundStyle(.secondary)
            }
        case "l":
            if config["show_label"]?.bool == true, let l = text(over?["label"]) ?? text(config["label"]) {
                Text(Self.plainText(l)).font(Typo.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(row ? .leading : .center)
            }
        default:
            let f = config["custom_fields"]?[key]
            if let card = f?["card"] {
                CardView(config: card)
            } else if let s = text(f) {
                Text(Self.plainText(s)).font(Typo.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var fieldNames: [String] { config["custom_fields"]?.object.map { Array($0.keys) } ?? [] }

    /// `styles.grid` `grid-template-areas` → columns of area names top to bottom (a name spanning columns goes in
    /// the first; neighbouring equal columns merge). nil without areas.
    static func columns(_ config: JSON) -> [[String]]? {
        guard let areas = style(config, "grid", "grid-template-areas") else { return nil }
        let rows = areas.split(separator: "\"", omittingEmptySubsequences: false).enumerated()
            .filter { $0.offset % 2 == 1 }.map { $0.element.split(separator: " ").map(String.init) }.filter { !$0.isEmpty }
        let width = rows.map(\.count).max() ?? 0
        guard width > 0 else { return nil }
        var cols: [[String]] = []
        for c in 0..<width {
            var col: [String] = []
            for r in rows where c < r.count && r[c] != "." && !col.contains(r[c]) { col.append(r[c]) }
            if col != cols.last { cols.append(col) }
        }
        var seen: Set<String> = []
        let unique = cols.map { $0.filter { seen.insert($0).inserted } }.filter { !$0.isEmpty }
        return unique.isEmpty ? nil : unique
    }

    /// A `styles` value: `styles.<section>` is a list of one-key objects (or one object); the last one wins.
    static func style(_ config: JSON, _ section: String, _ key: String) -> String? {
        switch config["styles"]?[section] {
        case .array(let a)?: return a.compactMap { $0[key]?.string }.last.flatMap { ButtonCardJS.isTemplate($0) ? nil : $0 }
        case .object(let o)?: return o[key]?.string.flatMap { ButtonCardJS.isTemplate($0) ? nil : $0 }
        default: return nil
        }
    }

    private func style(_ section: String, _ key: String) -> String? { Self.style(config, section, key) }

    private func px(_ s: String?) -> CGFloat? {
        guard let s, s.hasSuffix("px"), let v = Double(s.dropLast(2)) else { return nil }
        return CGFloat(v)
    }

    /// Label / field HTML as plain text: `<br>` breaks lines, other tags go, the common entities decode.
    static func plainText(_ s: String) -> String {
        guard s.contains("<") || s.contains("&") else { return s }
        var t = s.replacing(/<br\s*\/?>/.ignoresCase(), with: "\n").replacing(/<[^>]+>/, with: "")
        for (k, v) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        return t
    }

    /// The first `state:` entry matching the entity (`value` with `operator`, default ==).
    private func override(_ e: EntityModel) -> JSON? {
        (config["state"]?.array ?? []).first { s in
            if s["operator"]?.string == "default" { return true }
            return EntityFilterCard.legacy(s, e)
        }
    }

    private func text(_ j: JSON?) -> String? {
        guard let s = j?.string, !ButtonCardJS.isTemplate(s) else { return nil }
        return s
    }
}

/// The card background, or none when the card's style turns it off (a button nested in another card).
private struct ButtonCardChrome: ViewModifier {
    let plain: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        if plain { content.contentShape(Rectangle()) } else { content.card(padding: 10, interactive: true, tint: tint) }
    }
}

/// alarm-panel: state, arm / disarm buttons, keypad when the panel wants a numeric code.
struct AlarmPanelCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var code = ""

    var body: some View {
        let id = config["entity"]?.string ?? ""
        let e = store.entity(id)
        let armed = e.state.hasPrefix("armed") || e.state == "triggered"
        let modes = (config["states"]?.array?.compactMap(\.string)) ?? ["arm_home", "arm_away"]
        let needsCode = e.attributes["code_format"]?.string == "number"
        let color = Self.color(e.state)
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                EntityIcon(symbol: Self.symbol(e.state), color: color, filled: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(config["name"]?.string ?? e.name).font(Typo.tileName)
                    Text(Format.stateWord(e.state)).font(Typo.tileValue).foregroundStyle(color)
                }
                Spacer()
            }
            .lovelaceActions(["tap_action": ["action": "more-info"]], entityID: id)
            if needsCode {
                Text(String(repeating: "●", count: code.count) + String(repeating: "○", count: max(0, 4 - code.count)))
                    .font(.title3.monospaced()).foregroundStyle(.secondary)
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["⌫", "0", "C"]], id: \.self) { row in
                        GridRow {
                            ForEach(row, id: \.self) { k in
                                Button { key(k) } label: {
                                    Text(k).font(.title3.weight(.medium)).frame(maxWidth: .infinity, minHeight: 40)
                                }
                                .buttonStyle(.plain)
                                .glassBackground(Capsule(), interactive: true)
                            }
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                if armed {
                    actionButton(String(localized: "Disarm"), service: "alarm_disarm", entity: e)
                } else {
                    ForEach(modes, id: \.self) { m in actionButton(Self.label(m), service: "alarm_\(m)", entity: e) }
                }
            }
        }
        .card()
        .actionPending(id, store: store)
    }

    private func key(_ k: String) {
        Actions.selection()
        switch k {
        case "⌫": if !code.isEmpty { code.removeLast() }
        case "C": code = ""
        default: if code.count < 8 { code += k }
        }
    }

    private func actionButton(_ title: String, service: String, entity e: EntityModel) -> some View {
        Button {
            var data: [String: JSON] = [:]
            if !code.isEmpty { data["code"] = .string(code) }
            store.perform("alarm_control_panel", service, entityID: e.id, data: data)
            code = ""
            Actions.haptic()
        } label: {
            Text(title).font(Typo.tileName).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.plain)
        .glassBackground(Capsule(), interactive: true)
        .disabled(e.isUnavailable)
    }

    static func label(_ mode: String) -> String {
        switch mode {
        case "arm_home": return String(localized: "Arm home")
        case "arm_away": return String(localized: "Arm away")
        case "arm_night": return String(localized: "Arm night")
        case "arm_vacation": return String(localized: "Arm vacation")
        case "arm_custom_bypass": return String(localized: "Custom bypass")
        default: return Format.humanize(mode)
        }
    }

    static func color(_ state: String) -> Color {
        switch state {
        case "disarmed": return HAColor.green
        case "triggered": return HAColor.red
        case "arming", "pending", "disarming": return HAColor.orange
        case "unavailable", "unknown": return .secondary
        default: return HAColor.red
        }
    }

    static func symbol(_ state: String) -> String {
        switch state {
        case "disarmed": return "lock.open.fill"
        case "triggered": return "light.beacon.max.fill"
        case "arming", "pending": return "clock.fill"
        case "armed_home": return "house.fill"
        case "armed_night": return "moon.fill"
        case "armed_vacation": return "airplane"
        default: return "lock.shield.fill"
        }
    }
}
