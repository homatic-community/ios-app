import SwiftUI
import Charts

/// The Energy settings' power sensors (`stat_rate`): grid + = import, battery + = discharge, solar ≥ 0.
/// Battery sources with per-direction sensors (`power_config.stat_rate_to_home` …) are summed into a net rate.
struct PowerPrefs: Equatable {
    var solar: [String] = []
    var grid: [String] = []
    var battery: [String] = []
    /// Per-direction battery sensors, all ≥ 0: discharge (to home / grid) and charge (from grid / solar).
    var batteryOut: [String] = []
    var batteryIn: [String] = []
    var home: String?
    var devices: [(id: String, name: String?)] = []
    var loaded = false

    static func == (a: PowerPrefs, b: PowerPrefs) -> Bool {
        a.solar == b.solar && a.grid == b.grid && a.battery == b.battery && a.home == b.home && a.loaded == b.loaded
            && a.devices.map(\.id) == b.devices.map(\.id)
    }

    var isEmpty: Bool { solar.isEmpty && grid.isEmpty && battery.isEmpty && batteryOut.isEmpty && batteryIn.isEmpty }
    var allIDs: [String] { solar + grid + battery + batteryOut + batteryIn + [home].compactMap { $0 } + devices.map(\.id) }

    static func load(_ store: HAStore) async -> PowerPrefs {
        var p = PowerPrefs(loaded: true)
        guard let prefs = try? await store.connection.command(["type": "energy/get_prefs"]) else { return p }
        for s in prefs["energy_sources"]?.array ?? [] {
            let rate = s["stat_rate"]?.string
            switch s["type"]?.string {
            case "solar": p.solar += [rate].compactMap { $0 }
            case "grid": p.grid += [rate].compactMap { $0 }
            case "home": p.home = p.home ?? rate
            case "battery":
                let pc = s["power_config"]
                let out = [pc?["stat_rate_to_home"]?.string, pc?["stat_rate_to_grid"]?.string].compactMap { $0 }
                let inn = [pc?["stat_rate_from_grid"]?.string, pc?["stat_rate_from_solar"]?.string].compactMap { $0 }
                if !out.isEmpty || !inn.isEmpty {
                    p.batteryOut += out; p.batteryIn += inn
                } else if let rate {
                    p.battery.append(rate)
                }
            default: break
            }
        }
        // Only top-level devices: children (`included_in_stat`) are already inside their parent's reading.
        p.devices = (prefs["device_consumption"]?.array ?? []).compactMap { d in
            guard d["included_in_stat"]?.string == nil, let id = d["stat_rate"]?.string else { return nil }
            return (id, d["name"]?.string)
        }
        return p
    }

    /// A power reading in W (kW / MW sensors scaled), nil when not numeric.
    static func watts(_ value: Double?, unit: String?) -> Double? {
        guard let value else { return nil }
        switch unit {
        case "kW": return value * 1_000
        case "MW": return value * 1_000_000
        case "GW": return value * 1_000_000_000
        default: return value
        }
    }

    static func watts(_ e: EntityModel) -> Double? { watts(e.numericState, unit: e.unit) }

    static func text(_ w: Double) -> String {
        let a = abs(w)
        if a < 1_000 { return "\(Int(w.rounded())) W" }
        let kw = w / 1_000
        return "\(kw.formatted(.number.precision(.fractionLength(abs(kw) < 10 ? 2 : 1)))) kW"
    }
}

/// The live power flows between grid, solar, battery and home – HA's computeConsumptionSingle:
/// solar feeds the home first, then the battery, then the grid; whatever the battery sends to the grid comes after solar.
struct PowerFlows: Equatable {
    var solar = 0.0, fromGrid = 0.0, toGrid = 0.0, fromBattery = 0.0, toBattery = 0.0
    var solarToHome = 0.0, solarToBattery = 0.0, solarToGrid = 0.0
    var gridToHome = 0.0, gridToBattery = 0.0, batteryToHome = 0.0, batteryToGrid = 0.0
    var home = 0.0

    init() {}

    init(prefs p: PowerPrefs, watts: (String) -> Double?) {
        func sum(_ ids: [String]) -> Double { ids.reduce(0) { $0 + (watts($1) ?? 0) } }
        solar = max(0, p.solar.reduce(0) { $0 + max(0, watts($1) ?? 0) })
        for id in p.grid {
            let w = watts(id) ?? 0
            if w > 0 { fromGrid += w } else { toGrid += -w }
        }
        let net = sum(p.battery) + sum(p.batteryOut) - sum(p.batteryIn)
        if net > 0 { fromBattery = net } else { toBattery = -net }

        solarToGrid = min(toGrid, solar)
        batteryToGrid = min(max(0, toGrid - solarToGrid), fromBattery)
        solarToBattery = min(toBattery, max(0, solar - solarToGrid))
        gridToBattery = min(max(0, toBattery - solarToBattery), fromGrid)
        solarToHome = max(0, solar - solarToGrid - solarToBattery)
        batteryToHome = max(0, fromBattery - batteryToGrid)
        gridToHome = max(0, fromGrid - gridToBattery)
        let balance = solarToHome + batteryToHome + gridToHome
        home = max(0, p.home.flatMap(watts) ?? balance)
    }
}

/// power-sources-graph: today's power per source (5-minute means) stacked above zero, grid export / battery charge
/// below it, with home usage as a line; the legend shows the live readings.
struct PowerSourcesGraphCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var prefs = PowerPrefs()
    @State private var points: [Point] = []

    struct Point: Identifiable {
        let id = UUID()
        let date: Date
        let series: Series
        let watts: Double
    }

    enum Series: String, CaseIterable, Plottable {
        case solar, grid, battery, gridOut, batteryIn, usage

        var color: Color {
            switch self {
            case .solar: return HAColor.orange
            case .grid: return HAColor.blue
            case .gridOut: return HAColor.purple
            case .battery: return HAColor.pink
            case .batteryIn: return HAColor.green
            case .usage: return Theme.accent
            }
        }

        var label: String {
            switch self {
            case .solar: return String(localized: "Solar")
            case .grid: return String(localized: "Grid")
            case .gridOut: return String(localized: "To grid")
            case .battery: return String(localized: "Battery")
            case .batteryIn: return String(localized: "To battery")
            case .usage: return String(localized: "Usage")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle) }
            if !prefs.loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 160)
            } else if prefs.isEmpty {
                Text("No power sensors in the Energy settings").font(Typo.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                chart
                if config["show_legend"]?.bool != false { legend }
            }
        }
        .card()
        .task(id: store.epoch) {
            prefs = await PowerPrefs.load(store)
            while !Task.isCancelled {
                await loadHistory()
                try? await Task.sleep(nanoseconds: 300_000_000_000)
            }
        }
    }

    private var chart: some View {
        let day = Calendar.current.dateInterval(of: .day, for: Date.current)
        let areas = points.filter { $0.series != .usage }
        let usage = points.filter { $0.series == .usage }
        return Chart {
            ForEach(areas) { p in
                AreaMark(x: .value("Time", p.date), y: .value("Power", p.watts / 1_000), stacking: .standard)
                    .foregroundStyle(by: .value("Source", p.series))
                    .interpolationMethod(.monotone)
            }
            ForEach(usage) { p in
                LineMark(x: .value("Time", p.date), y: .value("Power", p.watts / 1_000), series: .value("Line", "usage"))
                    .foregroundStyle(Series.usage.color)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.monotone)
            }
            RuleMark(y: .value("Zero", 0)).foregroundStyle(.secondary.opacity(0.4)).lineStyle(StrokeStyle(lineWidth: 0.5))
        }
        .chartForegroundStyleScale(domain: Series.allCases.filter { $0 != .usage }, range: Series.allCases.filter { $0 != .usage }.map {
            $0.color.opacity(0.55)
        })
        .chartLegend(.hidden)
        .chartXScale(domain: (day?.start ?? Date.current)...(day?.end ?? Date.current))
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour())
            }
        }
        .chartYAxis {
            AxisMarks { v in
                AxisGridLine()
                AxisValueLabel { if let d = v.as(Double.self) { Text(verbatim: "\(d.formatted()) kW") } }
            }
        }
        .frame(height: 180)
    }

    /// Live readings per source, like HA's legend values.
    private var legend: some View {
        let f = PowerFlows(prefs: prefs) { PowerPrefs.watts(store.entity($0)) }
        var items: [(Series, Double)] = []
        if !prefs.solar.isEmpty { items.append((.solar, f.solar)) }
        if !prefs.grid.isEmpty { items.append((.grid, f.fromGrid - f.toGrid)) }
        if !(prefs.battery + prefs.batteryOut + prefs.batteryIn).isEmpty { items.append((.battery, f.fromBattery - f.toBattery)) }
        items.append((.usage, f.home))
        return LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                         alignment: .leading, spacing: 4) {
            ForEach(items, id: \.0) { s, w in
                HStack(spacing: 5) {
                    Circle().fill(s.color).frame(width: 8, height: 8)
                    Text(s.label).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(PowerPrefs.text(w)).monospacedDigit().lineLimit(1)
                }
                .font(Typo.caption)
            }
        }
    }

    private func loadHistory() async {
        let ids = prefs.allIDs.filter { !prefs.devices.map(\.id).contains($0) }
        guard !ids.isEmpty else { points = []; return }
        let start = Calendar.current.startOfDay(for: Date.current)
        guard let r = try? await store.statistics(ids: ids, start: start, end: Date.current, period: "5minute", types: ["mean"])
        else { return }
        // Bucket → series → W.
        var sums: [Date: [Series: Double]] = [:]
        var home: [Date: Double] = [:]
        func add(_ ids: [String], sign: Double = 1, _ split: (Double) -> Series) {
            for id in ids {
                let unit = store.entity(id).unit
                for p in r[id] ?? [] {
                    guard let w = PowerPrefs.watts(p.mean, unit: unit) else { continue }
                    let t = p.start.addingTimeInterval(p.end.timeIntervalSince(p.start) / 2)
                    sums[t, default: [:]][split(w * sign), default: 0] += w * sign
                }
            }
        }
        add(prefs.solar) { _ in .solar }
        add(prefs.grid) { $0 >= 0 ? .grid : .gridOut }
        add(prefs.battery + prefs.batteryOut) { $0 >= 0 ? .battery : .batteryIn }
        add(prefs.batteryIn, sign: -1) { _ in .batteryIn }
        if let h = prefs.home {
            let unit = store.entity(h).unit
            for p in r[h] ?? [] {
                if let w = PowerPrefs.watts(p.mean, unit: unit) {
                    home[p.start.addingTimeInterval(p.end.timeIntervalSince(p.start) / 2)] = w
                }
            }
        }
        var out: [Point] = []
        for t in sums.keys.sorted() {
            let row = sums[t] ?? [:]
            // Every series at every bucket, so the stacks don't jump where one is missing.
            for s in Series.allCases where s != .usage { out.append(Point(date: t, series: s, watts: row[s] ?? 0)) }
            out.append(Point(date: t, series: .usage, watts: home[t] ?? max(0, row.values.reduce(0, +))))
        }
        withAnimation { points = out }
    }
}

/// power-sankey: where the power goes right now – sources (solar, grid, battery) → home (and battery charge / grid
/// export) → the Energy settings' devices with a power sensor, plus "Untracked". Drawn top to bottom like HA's
/// mobile layout; the readings are listed under the diagram.
struct PowerSankeyCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var prefs = PowerPrefs()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle) }
            if !prefs.loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 160)
            } else if prefs.isEmpty {
                Text("No power sensors in the Energy settings").font(Typo.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                let g = graph()
                if g.layers.flatMap({ $0 }).contains(where: { $0.value > 0 }) {
                    SankeyView(layers: g.layers, links: g.links)
                        .frame(height: 220)
                        .animation(.snappy, value: g.layers.flatMap { $0 }.map(\.value))
                    legend(g.layers)
                } else {
                    Text("No power right now").font(Typo.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 60)
                }
            }
        }
        .card()
        .task(id: store.epoch) { prefs = await PowerPrefs.load(store) }
    }

    private static let palette: [Color] = [HAColor.teal, .indigo, HAColor.cyan, HAColor.deepOrange, .mint, HAColor.red,
                                           HAColor.lightBlue, HAColor.amber, .brown, HAColor.green]

    private func graph() -> (layers: [[SankeyView.Node]], links: [SankeyView.Link]) {
        let f = PowerFlows(prefs: prefs) { PowerPrefs.watts(store.entity($0)) }
        typealias N = SankeyView.Node
        var sources: [N] = [], middle: [N] = [], links: [SankeyView.Link] = []
        if f.solar > 0 { sources.append(N(id: "solar", label: String(localized: "Solar"), value: f.solar, color: HAColor.orange)) }
        if f.fromGrid > 0 { sources.append(N(id: "grid", label: String(localized: "Grid"), value: f.fromGrid, color: HAColor.blue)) }
        if f.fromBattery > 0 {
            sources.append(N(id: "battery", label: String(localized: "Battery"), value: f.fromBattery, color: HAColor.pink))
        }
        let homeName = config["name"]?.string ?? String(localized: "Home")
        middle.append(N(id: "home", label: homeName, value: f.home, color: Theme.accent))
        if f.toBattery > 0 {
            middle.append(N(id: "battery_in", label: String(localized: "To battery"), value: f.toBattery, color: HAColor.green))
        }
        if f.toGrid > 0 { middle.append(N(id: "grid_out", label: String(localized: "To grid"), value: f.toGrid, color: HAColor.purple)) }
        links += [("solar", "home", f.solarToHome), ("grid", "home", f.gridToHome), ("battery", "home", f.batteryToHome),
                  ("solar", "battery_in", f.solarToBattery), ("grid", "battery_in", f.gridToBattery),
                  ("solar", "grid_out", f.solarToGrid), ("battery", "grid_out", f.batteryToGrid)]
            .filter { $0.2 > 0 }.map { SankeyView.Link(source: $0.0, target: $0.1, value: $0.2) }

        // Devices: biggest first, at most `max_devices`; below 0.1 % of the home they're noise.
        let threshold = max(1, f.home * 0.001)
        let readings = prefs.devices.compactMap { d -> (String, String, Double)? in
            guard let w = PowerPrefs.watts(store.entity(d.id)), w > threshold else { return nil }
            return (d.id, d.name ?? store.entity(d.id).name, w)
        }.sorted { $0.2 > $1.2 }
        let shown = readings.prefix(max(1, config["max_devices"]?.int ?? 20))
        var devices = shown.enumerated().map { i, d in N(id: d.0, label: d.1, value: d.2, color: Self.palette[i % Self.palette.count]) }
        let untracked = f.home - devices.reduce(0) { $0 + $1.value }
        if untracked >= 1 {
            devices.append(N(id: "untracked", label: String(localized: "Untracked"), value: untracked, color: .gray))
        }
        links += devices.map { SankeyView.Link(source: "home", target: $0.id, value: $0.value) }
        return ([sources, middle, devices].filter { !$0.isEmpty }, links)
    }

    /// Every node with its reading – the diagram has no room for small nodes' labels.
    private func legend(_ layers: [[SankeyView.Node]]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading, spacing: 4) {
            ForEach(layers.flatMap { $0 }) { n in
                HStack(spacing: 5) {
                    Circle().fill(n.color).frame(width: 8, height: 8)
                    Text(n.label).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(PowerPrefs.text(n.value)).monospacedDigit().lineLimit(1)
                }
                .font(Typo.caption)
            }
        }
    }
}

/// A top-to-bottom Sankey diagram: each layer is a row of bars sized by value, links are ribbons between them.
/// Links leave a node in the order of their targets and arrive in the order of their sources, so ribbons don't cross
/// inside a node. A layer narrower than the widest one is centred under the node its links come from.
struct SankeyView: View {
    struct Node: Identifiable, Equatable {
        let id: String
        let label: String
        let value: Double
        let color: Color
    }

    struct Link: Equatable {
        let source: String
        let target: String
        let value: Double
    }

    let layers: [[Node]]
    let links: [Link]
    private let barHeight: CGFloat = 10
    private let gap: CGFloat = 6

    var body: some View {
        Canvas { ctx, size in
            let frames = layout(size)
            for l in links {
                guard let s = frames.out[l.source + ">" + l.target], let t = frames.into[l.source + ">" + l.target],
                      let sn = node(l.source), let tn = node(l.target) else { continue }
                var p = Path()
                let midY = (s.maxY + t.minY) / 2
                p.move(to: CGPoint(x: s.minX, y: s.maxY))
                p.addCurve(to: CGPoint(x: t.minX, y: t.minY), control1: CGPoint(x: s.minX, y: midY), control2: CGPoint(x: t.minX, y: midY))
                p.addLine(to: CGPoint(x: t.maxX, y: t.minY))
                p.addCurve(to: CGPoint(x: s.maxX, y: s.maxY), control1: CGPoint(x: t.maxX, y: midY), control2: CGPoint(x: s.maxX, y: midY))
                p.closeSubpath()
                ctx.fill(p, with: .linearGradient(Gradient(colors: [sn.color.opacity(0.35), tn.color.opacity(0.35)]),
                                                  startPoint: CGPoint(x: 0, y: s.maxY), endPoint: CGPoint(x: 0, y: t.minY)))
            }
            for (id, r) in frames.nodes {
                guard let n = node(id) else { continue }
                ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(n.color))
                // A label only where it fits; the card lists every reading below.
                let text = Text(n.label).font(.system(size: 10, weight: .semibold, design: .rounded))
                let resolved = ctx.resolve(text)
                let s = resolved.measure(in: CGSize(width: CGFloat.infinity, height: 14))
                if s.width <= r.width {
                    let above = layers.first?.contains(n) == true
                    ctx.draw(resolved, at: CGPoint(x: r.midX, y: above ? r.minY - 8 : r.maxY + 8))
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(layers.flatMap { $0 }.map { "\($0.label) \(PowerPrefs.text($0.value))" }.joined(separator: ", "))
    }

    private func node(_ id: String) -> Node? { layers.lazy.flatMap { $0 }.first { $0.id == id } }

    /// Node rects plus, per link, its slice of the source's bottom edge (`out`) and of the target's top edge (`into`).
    private func layout(_ size: CGSize) -> (nodes: [String: CGRect], out: [String: CGRect], into: [String: CGRect]) {
        let inset: CGFloat = 16
        let rows = max(1, layers.count - 1)
        let step = (size.height - 2 * inset - barHeight) / CGFloat(rows)
        // One scale for every layer, so a watt is equally wide everywhere.
        let k = layers.map { l -> CGFloat in
            let total = l.reduce(0) { $0 + $1.value }
            return total > 0 ? (size.width - gap * CGFloat(max(0, l.count - 1))) / total : .infinity
        }.min() ?? 1
        var nodes: [String: CGRect] = [:]
        for (i, layer) in layers.enumerated() {
            let width = layer.reduce(0) { $0 + $1.value } * k + gap * CGFloat(max(0, layer.count - 1))
            // Centre under the parent of this layer's links (e.g. devices under the home), kept on screen.
            var x = (size.width - width) / 2
            if i > 0, let parent = links.first(where: { l in layer.contains { $0.id == l.target } }).flatMap({ nodes[$0.source] }),
               layers[i - 1].count > 1 {
                x = min(max(0, parent.midX - width / 2), size.width - width)
            }
            for n in layer {
                let w = max(2, n.value * k)
                nodes[n.id] = CGRect(x: x, y: inset + CGFloat(i) * step, width: w, height: barHeight)
                x += w + gap
            }
        }
        var out: [String: CGRect] = [:], into: [String: CGRect] = [:]
        var outX: [String: CGFloat] = [:], inX: [String: CGFloat] = [:]
        for l in links.sorted(by: { (nodes[$0.target]?.minX ?? 0) < (nodes[$1.target]?.minX ?? 0) }) {
            guard let s = nodes[l.source] else { continue }
            let w = l.value * k, x = outX[l.source] ?? s.minX
            out[l.source + ">" + l.target] = CGRect(x: x, y: s.minY, width: w, height: s.height)
            outX[l.source] = x + w
        }
        for l in links.sorted(by: { (nodes[$0.source]?.minX ?? 0) < (nodes[$1.source]?.minX ?? 0) }) {
            guard let t = nodes[l.target] else { continue }
            let w = l.value * k, x = inX[l.target] ?? t.minX
            into[l.source + ">" + l.target] = CGRect(x: x, y: t.minY, width: w, height: t.height)
            inX[l.target] = x + w
        }
        return (nodes, out, into)
    }
}
