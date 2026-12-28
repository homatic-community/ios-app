import SwiftUI
import Charts

/// energy-grid-neutrality-gauge: today's net grid import (right) / export (left), from the Energy dashboard's grid sources.
struct GridNeutralityGaugeCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var fromGrid: Double?
    @State private var toGrid: Double?
    @State private var failed = false

    private static let returnColor = Color(red: 0.64, green: 0.50, blue: 0.85)
    private static let importColor = Color(red: 0.73, green: 0.73, blue: 0.93)

    var body: some View {
        VStack(spacing: 6) {
            if let from = fromGrid, let to = toGrid {
                let net = from - to
                let range = max(from, to, 0.001)
                SemiGauge(value: net / range, left: Self.returnColor, right: Self.importColor) {
                    Text(verbatim: "\(String(format: "%.2f", abs(net))) kWh")
                        .font(Typo.bigValue)
                        .contentTransition(.numericText())
                }
                .frame(maxWidth: 260)
                Text(net > 0 ? String(localized: "Net import from the grid") : String(localized: "Net export to the grid"))
                    .font(Typo.caption)
                    .foregroundStyle(.secondary)
            } else if failed {
                Text("No grid source in the Energy settings").font(Typo.caption).foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .frame(maxWidth: .infinity)
        .card()
        .task(id: store.epoch) {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 300_000_000_000)
            }
        }
    }

    /// Sums today's hourly `change` of every grid import / export statistic (old flow_from/flow_to and new flat grid formats).
    private func load() async {
        guard let prefs = try? await store.connection.command(["type": "energy/get_prefs"]) else { return }
        var from: [String] = [], to: [String] = []
        for s in prefs["energy_sources"]?.array ?? [] where s["type"]?.string == "grid" {
            if let id = s["stat_energy_from"]?.string { from.append(id) }
            if let id = s["stat_energy_to"]?.string { to.append(id) }
            from += (s["flow_from"]?.array ?? []).compactMap { $0["stat_energy_from"]?.string }
            to += (s["flow_to"]?.array ?? []).compactMap { $0["stat_energy_to"]?.string }
        }
        guard !from.isEmpty || !to.isEmpty else { failed = true; return }
        let start = Calendar.current.startOfDay(for: Date.current)
        guard let r = try? await store.connection.command([
            "type": "recorder/statistics_during_period",
            "start_time": .string(ISO8601DateFormatter().string(from: start)),
            "statistic_ids": .array((from + to).map { .string($0) }),
            "period": "hour", "types": ["change"],
            "units": ["energy": "kWh"],
        ]) else { return }
        func sum(_ ids: [String]) -> Double {
            ids.reduce(0) { acc, id in acc + (r[id]?.array ?? []).reduce(0) { $0 + ($1["change"]?.double ?? 0) } }
        }
        withAnimation {
            fromGrid = sum(from)
            toGrid = sum(to)
        }
    }
}

/// Half-circle gauge for a value in -1…1: left half `left`, right half `right`, a marker at the value.
struct SemiGauge<Label: View>: View {
    let value: Double
    let left: Color
    let right: Color
    @ViewBuilder let label: () -> Label

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let thickness = w * 0.14
            let r = w / 2 - thickness / 2
            let center = CGPoint(x: w / 2, y: w / 2)
            let v = min(max(value, -1), 1)
            let marker = thickness * 0.75
            // -1 → 180°, 0 → 270° (top), 1 → 360°; pulled in at the ends so the marker stays inside the arc.
            let inset = asin(min(1, marker / 2 / r)) * 180 / .pi
            let angle = Angle(degrees: 270 + (90 - inset) * v)
            ZStack {
                arc(center, r, 180, 270).stroke(left, style: StrokeStyle(lineWidth: thickness))
                arc(center, r, 270, 360).stroke(right, style: StrokeStyle(lineWidth: thickness))
                Circle()
                    .fill(.white)
                    .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1.5))
                    .frame(width: marker, height: marker)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .position(x: center.x + r * cos(angle.radians), y: center.y + r * sin(angle.radians))
                    .animation(.spring(duration: 0.5), value: v)
                label()
                    .position(x: center.x, y: center.y - thickness * 0.9)
            }
        }
        // Room under the arc's baseline for the marker, so it doesn't sit on the caption.
        .aspectRatio(1.75, contentMode: .fit)
        .padding(.top, 4)
    }

    private func arc(_ c: CGPoint, _ r: CGFloat, _ from: Double, _ to: Double) -> Path {
        Path { p in p.addArc(center: c, radius: r, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false) }
    }
}

// MARK: - Energy dashboard cards

/// The period the energy cards show; `energy-date-selection` moves it (shared per dashboard via `DashboardContext`).
struct EnergyRange: Equatable {
    enum Unit: String, CaseIterable { case day, week, month, year }
    var unit: Unit = .day
    var anchor: Date = Date.current

    private var component: Calendar.Component {
        switch unit {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        case .year: return .year
        }
    }

    var interval: DateInterval {
        Calendar.current.dateInterval(of: component, for: anchor) ?? DateInterval(start: anchor, duration: 86400)
    }
    /// Statistics period of one bar.
    var bucket: String { unit == .day ? "hour" : unit == .year ? "month" : "day" }
    var bucketUnit: Calendar.Component { unit == .day ? .hour : unit == .year ? .month : .day }
    var isCurrent: Bool { interval.contains(Date.current) }
    var key: String { "\(unit.rawValue)|\(interval.start.timeIntervalSince1970)" }

    mutating func step(_ n: Int) {
        anchor = Calendar.current.date(byAdding: component, value: n, to: anchor) ?? anchor
    }

    var title: String {
        let i = interval, cal = Calendar.current
        switch unit {
        case .day:
            if cal.isDate(i.start, inSameDayAs: Date.current) { return String(localized: "Today") }
            return i.start.formatted(.dateTime.month(.wide).day().weekday(.abbreviated))
        case .week:
            let end = i.end.addingTimeInterval(-1)
            return "\(i.start.formatted(.dateTime.month(.abbreviated).day())) – \(end.formatted(.dateTime.month(.abbreviated).day()))"
        case .month: return i.start.formatted(.dateTime.year().month(.wide))
        case .year: return i.start.formatted(.dateTime.year())
        }
    }

    static func label(_ u: Unit) -> String {
        switch u {
        case .day: return String(localized: "Day")
        case .week: return String(localized: "Week")
        case .month: return String(localized: "Month")
        case .year: return String(localized: "Year")
        }
    }
}

/// The Energy settings' statistics and their per-bar `change` over the selected period.
@Observable
@MainActor
final class EnergyModel {
    struct Device { let id: String; let name: String }
    var gridFrom: [String] = []
    var gridTo: [String] = []
    var solar: [String] = []
    var batteryOut: [String] = []
    var batteryIn: [String] = []
    var gas: [String] = []
    var water: [String] = []
    var devices: [Device] = []
    /// Statistic id → bar start → change.
    var changes: [String: [Date: Double]] = [:]
    var buckets: [Date] = []
    var loaded = false
    var noPrefs = false

    func load(_ store: HAStore, range: EnergyRange) async {
        guard let prefs = try? await store.connection.command(["type": "energy/get_prefs"]) else { loaded = true; return }
        gridFrom = []; gridTo = []; solar = []; batteryOut = []; batteryIn = []; gas = []; water = []
        for s in prefs["energy_sources"]?.array ?? [] {
            let from = s["stat_energy_from"]?.string, to = s["stat_energy_to"]?.string
            switch s["type"]?.string {
            case "grid":
                gridFrom += [from].compactMap { $0 } + (s["flow_from"]?.array ?? []).compactMap { $0["stat_energy_from"]?.string }
                gridTo += [to].compactMap { $0 } + (s["flow_to"]?.array ?? []).compactMap { $0["stat_energy_to"]?.string }
            case "solar": solar += [from].compactMap { $0 }
            case "battery": batteryOut += [from].compactMap { $0 }; batteryIn += [to].compactMap { $0 }
            case "gas": gas += [from].compactMap { $0 }
            case "water": water += [from].compactMap { $0 }
            default: break
            }
        }
        devices = (prefs["device_consumption"]?.array ?? []).compactMap { d in
            d["stat_consumption"]?.string.map { Device(id: $0, name: d["name"]?.string ?? store.entity($0).name) }
        }
        let ids = gridFrom + gridTo + solar + batteryOut + batteryIn + gas + water + devices.map(\.id)
        noPrefs = ids.isEmpty
        guard !ids.isEmpty else { loaded = true; return }
        let i = range.interval
        let end = min(i.end, Date.current)
        if let r = try? await store.statistics(ids: ids, start: i.start, end: end, period: range.bucket, types: ["change"]) {
            var out: [String: [Date: Double]] = [:]
            for (id, pts) in r { out[id] = Dictionary(pts.compactMap { p in p.change.map { (p.start, $0) } }, uniquingKeysWith: +) }
            changes = out
        }
        var b: [Date] = [], t = i.start
        while t < end {
            b.append(t)
            t = Calendar.current.date(byAdding: range.bucketUnit, value: 1, to: t) ?? end
        }
        buckets = b
        loaded = true
    }

    func at(_ ids: [String], _ d: Date) -> Double { ids.reduce(0) { $0 + (changes[$1]?[d] ?? 0) } }
    func total(_ ids: [String]) -> Double { ids.reduce(0) { acc, id in acc + (changes[id]?.values.reduce(0, +) ?? 0) } }

    var fromGrid: Double { total(gridFrom) }
    var toGrid: Double { total(gridTo) }
    var solarTotal: Double { total(solar) }
    var batteryOutTotal: Double { total(batteryOut) }
    var batteryInTotal: Double { total(batteryIn) }
    /// Home consumption: everything in minus what went back out.
    var consumption: Double { max(0, fromGrid + solarTotal + batteryOutTotal - toGrid - batteryInTotal) }

    func unit(_ ids: [String], store: HAStore, default def: String) -> String {
        ids.first.flatMap { store.existingEntity($0)?.unit } ?? def
    }
}

/// Loads an `EnergyModel` for the dashboard's selected period.
private struct EnergyLoader: ViewModifier {
    let model: EnergyModel
    @Environment(HAStore.self) private var store
    @Environment(DashboardContext.self) private var ctx

    func body(content: Content) -> some View {
        content.task(id: "\(ctx.energy.key)|\(store.epoch)") { await model.load(store, range: ctx.energy) }
    }
}

/// Tap → the statistics screen for the card's sources over the selected period (unless the card has a tap_action).
private struct EnergyStatisticsLink: ViewModifier {
    let title: String
    let series: [(String, String?)]
    let config: JSON
    @Environment(DashboardContext.self) private var ctx

    func body(content: Content) -> some View {
        let i = ctx.energy.interval
        content.opensStatistics(title: title, entities: series,
                                hours: max(24, min(i.end, Date.current).timeIntervalSince(i.start) / 3600), config: config)
    }
}

extension View {
    fileprivate func loadsEnergy(_ model: EnergyModel) -> some View { modifier(EnergyLoader(model: model)) }
    fileprivate func energyStatistics(_ title: String, _ series: [(String, String?)], config: JSON) -> some View {
        modifier(EnergyStatisticsLink(title: title, series: series, config: config))
    }
}

extension EnergyModel {
    /// Every configured source as (statistic id, label) – what a tap on a summary card opens.
    var allSeries: [(String, String?)] {
        func named(_ ids: [String], _ label: String) -> [(String, String?)] { ids.map { ($0, label) } }
        return named(gridFrom, String(localized: "From grid")) + named(gridTo, String(localized: "To grid"))
            + named(solar, String(localized: "Solar")) + named(batteryOut, String(localized: "From battery"))
            + named(batteryIn, String(localized: "To battery"))
    }
    var deviceSeries: [(String, String?)] { devices.map { ($0.id, $0.name) } }
    var gasWaterSeries: [(String, String?)] {
        gas.map { ($0, String(localized: "Gas")) } + water.map { ($0, String(localized: "Water")) }
    }
    var gridFromSeries: [(String, String?)] { gridFrom.map { ($0, String(localized: "From grid")) } }
    var gridToSeries: [(String, String?)] { gridTo.map { ($0, String(localized: "To grid")) } }
    var solarSeries: [(String, String?)] { solar.map { ($0, String(localized: "Solar")) } }
}

private func kWh(_ v: Double, unit: String = "kWh") -> String {
    "\(v.formatted(.number.precision(.fractionLength(abs(v) < 10 ? 2 : 1)))) \(unit)"
}

/// Spinner / "no energy settings" / the content.
private struct EnergyState<Content: View>: View {
    let model: EnergyModel
    var empty = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        if !model.loaded {
            ProgressView().frame(maxWidth: .infinity, minHeight: 100)
        } else if model.noPrefs || empty {
            Text("Not set up in the Energy settings").font(Typo.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 60)
        } else {
            content()
        }
    }
}

/// energy-date-selection: day / week / month / year and back / forward.
struct EnergyDateSelectionCard: View {
    @Environment(DashboardContext.self) private var ctx

    var body: some View {
        @Bindable var ctx = ctx
        VStack(spacing: 10) {
            Picker("Period", selection: $ctx.energy.unit) {
                ForEach(EnergyRange.Unit.allCases, id: \.self) { Text(EnergyRange.label($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Button { ctx.energy.step(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 36) }
                Spacer()
                Text(ctx.energy.title).font(Typo.tileName).contentTransition(.numericText())
                Spacer()
                Button { ctx.energy.step(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 36) }
                    .disabled(ctx.energy.isCurrent)
            }
            .buttonStyle(.plain)
            if !ctx.energy.isCurrent {
                Button("Back to now") { ctx.energy.anchor = Date.current }.font(Typo.caption)
            }
        }
        .card()
    }
}

/// Bar charts of the period: usage (stacked sources, returns below zero), solar, gas, water, per-device detail.
struct EnergyBarsCard: View {
    enum Kind { case usage, solar, gas, water, devicesDetail }
    let config: JSON
    let kind: Kind
    @Environment(HAStore.self) private var store
    @Environment(DashboardContext.self) private var ctx
    @State private var model = EnergyModel()

    struct Bar: Identifiable { let id = UUID(); let date: Date; let series: String; let value: Double }

    var body: some View {
        let bars = series()
        VStack(alignment: .leading, spacing: 8) {
            Text(config["title"]?.string ?? defaultTitle).font(Typo.cardTitle)
            EnergyState(model: model, empty: bars.bars.isEmpty) {
                Chart(bars.bars) { b in
                    BarMark(x: .value("Time", b.date, unit: ctx.energy.bucketUnit), y: .value(bars.unit, b.value))
                        .foregroundStyle(by: .value("Series", b.series))
                }
                .chartForegroundStyleScale(domain: bars.names, range: bars.colors)
                .chartXAxis { timeAxis(start: ctx.energy.interval.start, end: ctx.energy.interval.end) }
                .chartLegend(position: .bottom, spacing: 6)
                .frame(height: 180)
                Text(verbatim: summary(bars)).font(Typo.caption).foregroundStyle(.secondary)
            }
        }
        .card()
        .loadsEnergy(model)
        .energyStatistics(config["title"]?.string ?? defaultTitle, statSeries, config: config)
    }

    private var statSeries: [(String, String?)] {
        switch kind {
        case .usage: return model.allSeries
        case .solar: return model.solar.map { ($0, String(localized: "Solar")) }
        case .gas: return model.gas.map { ($0, String(localized: "Gas")) }
        case .water: return model.water.map { ($0, String(localized: "Water")) }
        case .devicesDetail: return model.deviceSeries
        }
    }

    private var defaultTitle: String {
        switch kind {
        case .usage: return String(localized: "Energy usage")
        case .solar: return String(localized: "Solar production")
        case .gas: return String(localized: "Gas consumption")
        case .water: return String(localized: "Water consumption")
        case .devicesDetail: return String(localized: "Device usage")
        }
    }

    private func summary(_ b: (bars: [Bar], names: [String], colors: [Color], unit: String)) -> String {
        let total = b.bars.filter { $0.value > 0 }.reduce(0) { $0 + $1.value }
        return "\(String(localized: "Total")): \(kWh(total, unit: b.unit))"
    }

    private func series() -> (bars: [Bar], names: [String], colors: [Color], unit: String) {
        let m = model
        var bars: [Bar] = []
        func add(_ name: String, _ f: (Date) -> Double) {
            for d in m.buckets { let v = f(d); if v != 0 { bars.append(Bar(date: d, series: name, value: v)) } }
        }
        switch kind {
        case .usage:
            let grid = String(localized: "From grid"), sun = String(localized: "Solar"), bat = String(localized: "From battery")
            let back = String(localized: "To grid"), charge = String(localized: "To battery")
            add(grid) { m.at(m.gridFrom, $0) }
            add(sun) { max(0, m.at(m.solar, $0) - m.at(m.gridTo, $0) - m.at(m.batteryIn, $0)) }
            add(bat) { m.at(m.batteryOut, $0) }
            add(back) { -m.at(m.gridTo, $0) }
            add(charge) { -m.at(m.batteryIn, $0) }
            // Only the sources that are set up (no battery → no battery entries in the legend).
            let all: [(String, Color, Bool)] = [(grid, HAColor.blue, !m.gridFrom.isEmpty), (sun, HAColor.orange, !m.solar.isEmpty),
                                                (bat, HAColor.green, !m.batteryOut.isEmpty), (back, HAColor.purple, !m.gridTo.isEmpty),
                                                (charge, HAColor.teal, !m.batteryIn.isEmpty)]
            let used = all.filter(\.2)
            return (bars, used.map(\.0), used.map(\.1), "kWh")
        case .solar:
            let sun = String(localized: "Solar")
            add(sun) { m.at(m.solar, $0) }
            return (bars, [sun], [HAColor.orange], "kWh")
        case .gas:
            let gas = String(localized: "Gas")
            add(gas) { m.at(m.gas, $0) }
            return (bars, [gas], [HAColor.deepOrange], m.unit(m.gas, store: store, default: "m³"))
        case .water:
            let water = String(localized: "Water")
            add(water) { m.at(m.water, $0) }
            return (bars, [water], [HAColor.lightBlue], m.unit(m.water, store: store, default: "L"))
        case .devicesDetail:
            for d in m.devices { add(d.name) { m.at([d.id], $0) } }
            let names = m.devices.map(\.name)
            return (bars, names, names.indices.map { chartPalette[$0 % chartPalette.count] }, "kWh")
        }
    }
}

/// energy-devices-graph: each device's total for the period, largest first.
struct EnergyDevicesCard: View {
    let config: JSON
    @State private var model = EnergyModel()

    var body: some View {
        let rows = model.devices.map { ($0.name, model.total([$0.id])) }.sorted { $0.1 > $1.1 }
        VStack(alignment: .leading, spacing: 8) {
            Text(config["title"]?.string ?? String(localized: "Device usage")).font(Typo.cardTitle)
            EnergyState(model: model, empty: rows.isEmpty) {
                // Name above its bar (not a chart y axis, which the bars would cover), value at the end.
                let top = max(rows.first?.1 ?? 0, 0.001)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(r.0).font(Typo.caption).lineLimit(1)
                                Spacer()
                                Text(kWh(r.1)).font(Typo.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            GeometryReader { geo in
                                Capsule().fill(.quaternary)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(chartPalette[i % chartPalette.count])
                                            .frame(width: max(6, geo.size.width * r.1 / top))
                                    }
                            }
                            .frame(height: 8)
                        }
                    }
                }
            }
        }
        .card()
        .loadsEnergy(model)
        .energyStatistics(config["title"]?.string ?? String(localized: "Device usage"), model.deviceSeries, config: config)
    }
}

/// energy-sources-table: every source's total for the period.
struct EnergySourcesTableCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var model = EnergyModel()

    var body: some View {
        let m = model
        let rows: [(String, String, Color, [String], String)] = [
            (String(localized: "From grid"), "bolt.fill", HAColor.blue, m.gridFrom, "kWh"),
            (String(localized: "To grid"), "arrow.uturn.left", HAColor.purple, m.gridTo, "kWh"),
            (String(localized: "Solar"), "sun.max.fill", HAColor.orange, m.solar, "kWh"),
            (String(localized: "From battery"), "battery.75percent", HAColor.green, m.batteryOut, "kWh"),
            (String(localized: "To battery"), "battery.100percent.bolt", HAColor.teal, m.batteryIn, "kWh"),
            (String(localized: "Gas"), "flame.fill", HAColor.deepOrange, m.gas, m.unit(m.gas, store: store, default: "m³")),
            (String(localized: "Water"), "drop.fill", HAColor.lightBlue, m.water, m.unit(m.water, store: store, default: "L")),
        ].filter { !$0.3.isEmpty }
        VStack(alignment: .leading, spacing: 0) {
            Text(config["title"]?.string ?? String(localized: "Sources")).font(Typo.cardTitle).padding(.bottom, 6)
            EnergyState(model: model) {
                ForEach(rows, id: \.0) { r in
                    HStack(spacing: 10) {
                        Image(systemName: r.1).foregroundStyle(r.2).frame(width: 24)
                        Text(r.0).font(Typo.rowName)
                        Spacer()
                        Text(kWh(m.total(r.3), unit: r.4)).font(Typo.rowValue).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    Divider().opacity(0.5)
                }
                HStack {
                    Text("Home consumption").font(Typo.rowName.weight(.semibold))
                    Spacer()
                    Text(kWh(m.consumption)).font(Typo.rowValue)
                }
                .padding(.top, 6)
            }
        }
        .card()
        .loadsEnergy(model)
        .energyStatistics(config["title"]?.string ?? String(localized: "Sources"), m.allSeries + m.gasWaterSeries, config: config)
    }
}

/// Percentage gauges: solar consumed locally, self-sufficiency, low-carbon share (needs a CO2 Signal fossil-fuel sensor).
struct EnergyPercentGaugeCard: View {
    enum Kind { case solarConsumed, selfSufficiency, carbon }
    let config: JSON
    let kind: Kind
    @Environment(HAStore.self) private var store
    @State private var model = EnergyModel()

    var body: some View {
        let v = percent()
        VStack(spacing: 6) {
            EnergyState(model: model, empty: v == nil) {
                Gauge(value: v ?? 0, in: 0...100) { EmptyView() } currentValueLabel: {
                    Text(verbatim: "\(Int((v ?? 0).rounded())) %").font(Typo.cardTitle.monospacedDigit())
                }
                .gaugeStyle(.accessoryCircular)
                .tint(Gradient(colors: [HAColor.red, HAColor.amber, HAColor.green]))
                .scaleEffect(1.3)
                .frame(height: 70)
            }
            Text(config["name"]?.string ?? title).font(Typo.caption).multilineTextAlignment(.center).lineLimit(2)
        }
        .frame(maxWidth: .infinity)
        .card()
        .loadsEnergy(model)
        .energyStatistics(config["name"]?.string ?? title, statSeries, config: config)
    }

    /// What the percentage is made of.
    private var statSeries: [(String, String?)] {
        switch kind {
        case .solarConsumed: return model.solarSeries + model.gridToSeries
        case .selfSufficiency: return model.gridFromSeries + model.solarSeries
        case .carbon:
            let fossil = store.entityIDs.first { $0.hasSuffix("fossil_fuel_percentage") }
            return model.gridFromSeries + (fossil.map { [($0, nil)] } ?? [])
        }
    }

    private var title: String {
        switch kind {
        case .solarConsumed: return String(localized: "Self-consumed solar energy")
        case .selfSufficiency: return String(localized: "Self-sufficiency")
        case .carbon: return String(localized: "Low-carbon energy consumed")
        }
    }

    private func percent() -> Double? {
        let m = model
        switch kind {
        case .solarConsumed:
            guard m.solarTotal > 0 else { return nil }
            return min(100, max(0, (m.solarTotal - m.toGrid) / m.solarTotal * 100))
        case .selfSufficiency:
            guard m.consumption > 0 else { return nil }
            return min(100, max(0, (1 - m.fromGrid / m.consumption) * 100))
        case .carbon:
            guard m.consumption > 0,
                  let fossil = store.entityIDs.first(where: { $0.hasSuffix("fossil_fuel_percentage") }).flatMap({ store.entity($0).numericState })
            else { return nil }
            return min(100, max(0, (m.consumption - m.fromGrid * fossil / 100) / m.consumption * 100))
        }
    }
}

/// energy-distribution: grid, solar, battery and home with the period's flows between them.
struct EnergyDistributionCard: View {
    let config: JSON
    @State private var model = EnergyModel()

    var body: some View {
        let m = model
        VStack(alignment: .leading, spacing: 8) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle) }
            EnergyState(model: model) {
                GeometryReader { geo in
                    let w = geo.size.width, h = geo.size.height
                    let grid = CGPoint(x: w * 0.15, y: h * 0.5), home = CGPoint(x: w * 0.85, y: h * 0.5)
                    let sun = CGPoint(x: w * 0.5, y: h * 0.14), bat = CGPoint(x: w * 0.5, y: h * 0.86)
                    let hasSolar = !m.solar.isEmpty, hasBattery = !m.batteryOut.isEmpty || !m.batteryIn.isEmpty
                    ZStack {
                        flow(grid, home, HAColor.blue, active: m.fromGrid > 0)
                        if hasSolar {
                            flow(sun, home, HAColor.orange, active: m.solarTotal > 0)
                            flow(sun, grid, HAColor.purple, active: m.toGrid > 0)
                        }
                        if hasBattery { flow(bat, home, HAColor.green, active: m.batteryOutTotal > 0) }
                        node(String(localized: "Grid"), "bolt.fill", HAColor.blue,
                             lines: ["↓ \(kWh(m.fromGrid))"] + (m.gridTo.isEmpty ? [] : ["↑ \(kWh(m.toGrid))"])).position(grid)
                        node(String(localized: "Home"), "house.fill", Theme.accent, lines: [kWh(m.consumption)]).position(home)
                        if hasSolar { node(String(localized: "Solar"), "sun.max.fill", HAColor.orange, lines: [kWh(m.solarTotal)]).position(sun) }
                        if hasBattery {
                            node(String(localized: "Battery"), "battery.75percent", HAColor.green,
                                 lines: ["↓ \(kWh(m.batteryInTotal))", "↑ \(kWh(m.batteryOutTotal))"]).position(bat)
                        }
                    }
                }
                .frame(height: 250)
            }
        }
        .card()
        .loadsEnergy(model)
        .energyStatistics(config["title"]?.string ?? String(localized: "Energy distribution"), m.allSeries, config: config)
    }

    private func flow(_ a: CGPoint, _ b: CGPoint, _ color: Color, active: Bool) -> some View {
        Path { p in
            p.move(to: a)
            // Diagonal flows bow outwards, like HA's.
            p.addQuadCurve(to: b, control: a.y == b.y ? CGPoint(x: (a.x + b.x) / 2, y: a.y) : CGPoint(x: b.x, y: a.y))
        }
        .stroke(color.opacity(active ? 0.8 : 0.2), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: active ? [] : [4, 4]))
    }

    private func node(_ title: String, _ symbol: String, _ color: Color, lines: [String]) -> some View {
        VStack(spacing: 2) {
            Image(systemName: symbol).foregroundStyle(color)
            ForEach(lines, id: \.self) { Text($0).font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit()).lineLimit(1) }
        }
        .frame(width: 76, height: 76)
        .background(Circle().fill(.background.opacity(0.6)))
        .overlay(Circle().stroke(color, lineWidth: 2))
        .overlay(alignment: .bottom) { Text(title).font(Typo.caption).foregroundStyle(.secondary).offset(y: 18) }
    }
}

/// energy-grid-balance: the period's grid import − export = net, as an equation and a two-sided bar
/// (export grows left, import right from the centre, the net darker on its side).
struct GridBalanceCard: View {
    let config: JSON
    @State private var model = EnergyModel()
    private let scale = UIScale()

    private static let importColor = HAColor.blue
    private static let exportColor = HAColor.purple

    var body: some View {
        let m = model
        let imported = m.fromGrid, exported = m.toGrid, net = imported - exported
        let title = config["title"]?.string ?? String(localized: "Grid balance")
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                EntityIcon(symbol: "bolt.fill", color: .secondary, filled: false)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Typo.tileName).lineLimit(1)
                    if !m.loaded {
                        Text("Loading…").font(Typo.tileValue).foregroundStyle(.secondary)
                    } else if m.gridFrom.isEmpty && m.gridTo.isEmpty {
                        Text("Not set up in the Energy settings").font(Typo.tileValue).foregroundStyle(.secondary)
                    } else {
                        (Text(kWh(imported)).foregroundStyle(Self.importColor)
                         + Text(verbatim: " − ").foregroundStyle(.secondary)
                         + Text(kWh(exported)).foregroundStyle(Self.exportColor)
                         + Text(verbatim: " = ").foregroundStyle(.secondary)
                         + Text(kWh(net)).foregroundStyle(net >= 0 ? Self.importColor : Self.exportColor))
                            .font(Typo.tileValue)
                            .lineLimit(2)
                            .contentTransition(.numericText())
                    }
                }
                Spacer(minLength: 0)
            }
            if m.loaded, !(m.gridFrom.isEmpty && m.gridTo.isEmpty) {
                bar(imported: imported, exported: exported)
                    .accessibilityElement()
                    .accessibilityLabel(net >= 0 ? String(localized: "Net import from the grid") : String(localized: "Net export to the grid"))
                    .accessibilityValue(kWh(abs(net)))
            }
        }
        .card(padding: 10)
        .loadsEnergy(model)
        .energyStatistics(title, m.gridFromSeries + m.gridToSeries, config: config)
    }

    private func bar(imported: Double, exported: Double) -> some View {
        let top = max(imported, exported, 0.000_1)
        let net = imported - exported
        let h = 30 * scale.value
        return GeometryReader { geo in
            let half = geo.size.width / 2
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.secondary.opacity(0.12))
                // Export: from the centre to the left.
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.exportColor.opacity(0.35))
                    .frame(width: half * exported / top).offset(x: half - half * exported / top)
                // Import: from the centre to the right.
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.importColor.opacity(0.35))
                    .frame(width: half * imported / top).offset(x: half)
                // Net on its own side, solid and thinner.
                let w = half * abs(net) / top
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(net >= 0 ? Self.importColor : Self.exportColor)
                    .frame(width: w, height: h * 0.4)
                    .offset(x: net >= 0 ? half : half - w)
                Rectangle().fill(.primary.opacity(0.5)).frame(width: 2).offset(x: half - 1)
            }
            .animation(.snappy, value: net)
        }
        .frame(height: h)
    }
}
