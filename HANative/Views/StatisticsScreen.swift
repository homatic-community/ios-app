import SwiftUI
import Charts

enum StatsRange: String, CaseIterable, Identifiable {
    case day, week, month, year

    var id: String { rawValue }
    var title: String {
        switch self {
        case .day: return String(localized: "24 hours")
        case .week: return String(localized: "7 days")
        case .month: return String(localized: "30 days")
        case .year: return String(localized: "1 year")
        }
    }
    var seconds: TimeInterval {
        switch self {
        case .day: return 86400
        case .week: return 7 * 86400
        case .month: return 30 * 86400
        case .year: return 365 * 86400
        }
    }
    /// Long-term statistics period for measurements (day uses raw history instead).
    var meanPeriod: String {
        switch self {
        case .day, .week: return "hour"
        case .month: return "day"
        case .year: return "week"
        }
    }
    /// Bar period for counters (energy etc.).
    var changePeriod: (name: String, unit: Calendar.Component, title: String) {
        switch self {
        case .day: return ("hour", .hour, String(localized: "Hourly change"))
        case .week, .month: return ("day", .day, String(localized: "Daily change"))
        case .year: return ("month", .month, String(localized: "Monthly change"))
        }
    }

    /// Pinch zoom limit: about an hour / 6 hours / a day / a week on screen.
    var maxZoom: Double {
        switch self {
        case .day: return 24
        case .week: return 28
        case .month: return 30
        case .year: return 52
        }
    }

    /// The closest range to a card's `hours_to_show` / `days_to_show`.
    init(hours: Double) {
        switch hours {
        case ...30: self = .day
        case ...(24 * 8): self = .week
        case ...(24 * 40): self = .month
        default: self = .year
        }
    }
}

extension View {
    /// Tap on a graph card → statistics screen in a sheet. A card's own `tap_action` wins.
    func opensStatistics(title: String?, entities: [(String, String?)], hours: Double, config: JSON?) -> some View {
        modifier(StatisticsLink(title: title, entities: entities, range: StatsRange(hours: hours), config: config))
    }
}

private struct StatisticsLink: ViewModifier {
    let title: String?
    let entities: [(String, String?)]
    let range: StatsRange
    let config: JSON?
    @State private var shown = false

    func body(content: Content) -> some View {
        if let config, config["tap_action"] != nil {
            content.lovelaceActions(config, entityID: entities.first?.0)
        } else {
            content
                .contentShape(Rectangle())
                .onTapGesture { shown = true }
                .sheet(isPresented: $shown) {
                    NavigationStack {
                        StatisticsScreen(title: title, entities: entities, range: range)
                    }
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                }
        }
    }
}

/// General statistics for one or more entities: range + period stepping, a chart per kind of entity
/// (measurement lines with min–max band, counter bars, thermostat, state timeline), drag-to-inspect, summary tiles.
struct StatisticsScreen: View {
    let title: String?
    let entities: [(String, String?)]
    @Environment(HAStore.self) private var store
    @State private var range: StatsRange
    /// How many whole ranges back from now.
    @State private var offset = 0
    @State private var hidden: Set<String> = []
    @State private var data = StatsData()
    @State private var loading = true
    @State private var selection: Date?
    /// Pinch zoom, shared by every time chart on the screen (they scroll together).
    @State private var zoom = ChartZoom()

    init(title: String?, entities: [(String, String?)], range: StatsRange = .day) {
        self.title = title
        self.entities = entities
        _range = State(initialValue: range)
    }

    enum Kind { case measurement, counter, climate, timeline }

    var body: some View {
        List {
            Section {
                Picker("Range", selection: $range) {
                    ForEach(StatsRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack {
                    Button { offset += 1 } label: { Image(systemName: "chevron.left") }
                    Spacer()
                    Text(periodTitle).font(.subheadline.weight(.medium)).monospacedDigit()
                    Spacer()
                    Button { offset -= 1 } label: { Image(systemName: "chevron.right") }
                        .disabled(offset == 0)
                }
                .buttonStyle(.borderless)
                if zoom.isZoomed {
                    Button { withAnimation { zoom = ChartZoom() } } label: {
                        Label("Zoom \(zoom.scale.formatted(.number.precision(.fractionLength(0...1))))× – show all",
                              systemImage: "arrow.down.right.and.arrow.up.left")
                            .font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                }
                if entities.count > 1 { chips }
            }
            if loading {
                Section { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
            } else {
                content
            }
        }
        .navigationTitle(title ?? (entities.count == 1 ? label(entities[0].0) : String(localized: "Statistics")))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: range) { _, _ in offset = 0; zoom = ChartZoom() }
        .onChange(of: offset) { _, _ in zoom = ChartZoom() }
        .task(id: "\(range.rawValue)|\(offset)|\(store.epoch)") { await load() }
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        let ids = visibleIDs
        let meas = ids.filter { kind($0) == .measurement }
        let counters = ids.filter { kind($0) == .counter }
        let climates = ids.filter { kind($0) == .climate }
        let timelines = ids.filter { kind($0) == .timeline }
        if !meas.isEmpty {
            Section("Measurements") { measurementChart(meas) }
        }
        // One bar chart per unit: kWh next to litres would flatten one of them.
        let units = counters.reduce(into: [String]()) { acc, id in
            let u = store.entity(id).unit ?? ""
            if !acc.contains(u) { acc.append(u) }
        }
        ForEach(units, id: \.self) { u in
            Section(units.count > 1 && !u.isEmpty ? "\(range.changePeriod.title) · \(u)" : range.changePeriod.title) {
                counterChart(counters.filter { (store.entity($0).unit ?? "") == u })
            }
        }
        ForEach(climates, id: \.self) { id in
            Section(climates.count > 1 || entities.count > 1 ? label(id)
                    : isHumidifier(id) ? String(localized: "Humidity and humidifier") : String(localized: "Temperature and heating")) { climateSection(id) }
        }
        if !timelines.isEmpty {
            Section("Status") { timelineSection(timelines) }
        }
        Section("Summary") {
            ForEach(ids, id: \.self) { id in summary(id) }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(entities, id: \.0) { id, _ in
                    let on = !hidden.contains(id)
                    Button {
                        if on { if hidden.count + 1 < entities.count { hidden.insert(id) } } else { hidden.remove(id) }
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(on ? color(id) : .secondary.opacity(0.4)).frame(width: 8, height: 8)
                            Text(label(id)).font(.caption).lineLimit(1)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(on ? color(id).opacity(0.15) : Color.secondary.opacity(0.08), in: Capsule())
                        .foregroundStyle(on ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private func measurementChart(_ ids: [String]) -> some View {
        let pts = ids.flatMap { id in (data.meas[id] ?? []).map { (id, $0) } }
        if pts.isEmpty {
            noData
        } else {
            let band = ids.count == 1
            Chart {
                ForEach(Array(pts.enumerated()), id: \.offset) { _, item in
                    let (id, p) = item
                    if band, let lo = p.min, let hi = p.max {
                        AreaMark(x: .value("Time", p.date), yStart: .value("Min", lo), yEnd: .value("Max", hi))
                            .foregroundStyle(color(id).opacity(0.18))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Time", p.date), y: .value("Value", p.mean), series: .value("Series", id))
                        .foregroundStyle(color(id))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                }
                if let d = selection {
                    RuleMark(x: .value("Selection", d))
                        .foregroundStyle(.secondary)
                        .annotation(position: .top, overflowResolution: selectionOverflow) {
                            SelectionBubble(date: d, span: range.seconds, lines: ids.compactMap { id in
                                nearest(data.meas[id] ?? [], d).map { (color(id), "\(short(id))\(valueText(id, $0.mean))") }
                            })
                        }
                }
            }
            .chartXScale(domain: data.start...data.end)
            .chartXAxis { timeAxis(start: visible.0, end: visible.1) }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXSelection(value: $selection)
            .frame(height: 220)
            .zoomableTimeAxis($zoom, start: data.start, end: data.end, maxScale: range.maxZoom)
            if band, data.meas[ids[0]]?.contains(where: { $0.min != nil }) == true {
                Text("Line: average · band: min–max").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func counterChart(_ ids: [String]) -> some View {
        let bars = ids.flatMap { id in (data.change[id] ?? []).map { (id, $0) } }
        if bars.isEmpty {
            noData
        } else {
            let unit = range.changePeriod.unit
            Chart {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, item in
                    let (id, b) = item
                    BarMark(x: .value("Time", b.0, unit: unit), y: .value("Value", b.1))
                        .foregroundStyle(color(id))
                        .position(by: .value("Series", id))
                }
                if let d = selection {
                    RuleMark(x: .value("Selection", d, unit: unit))
                        .foregroundStyle(.secondary)
                        .annotation(position: .top, overflowResolution: selectionOverflow) {
                            SelectionBubble(date: d, span: range.seconds, lines: ids.compactMap { id in
                                bucket(data.change[id] ?? [], d, unit).map { (color(id), "\(short(id))\(valueText(id, $0))") }
                            })
                        }
                }
            }
            .chartXScale(domain: data.start...data.end)
            .chartXAxis {
                if zoom.isZoomed { timeAxis(start: visible.0, end: visible.1) } else { bucketAxis(unit) }
            }
            .chartXSelection(value: $selection)
            .frame(height: 200)
            .zoomableTimeAxis($zoom, start: data.start, end: data.end, maxScale: range.maxZoom)
        }
    }

    @ViewBuilder private func climateSection(_ id: String) -> some View {
        if range == .month || range == .year {
            Text("Detailed thermostat history only covers a few days – pick 24 hours or 7 days.")
                .font(.callout).foregroundStyle(.secondary)
        } else if let s = data.climate[id], !s.isEmpty {
            ClimateChart(series: s, start: data.start, end: data.end, unit: unit(id),
                         selection: $selection, zoom: $zoom, maxZoom: range.maxZoom)
            ClimateLegend(series: s, start: data.start, end: data.end)
            if range == .week {
                dailyHours(title: s.humidity ? String(localized: "Running per day") : s.isCooling ? String(localized: "Cooling per day") : String(localized: "Heating per day"),
                           [(id, days.map { ($0.0, s.activeSeconds(from: $0.0, to: $0.1)) })],
                           tint: s.activeColor)
            }
        } else {
            noData
        }
    }

    @ViewBuilder private func timelineSection(_ ids: [String]) -> some View {
        let rows = ids.filter { data.raw[$0]?.isEmpty == false }
        if rows.isEmpty {
            noData
        } else {
            TimelineChart(rows: rows.map { ($0, label($0)) },
                          spans: rows.flatMap { TimelineChart.spans(store.entity($0), data.raw[$0] ?? [], start: data.start, end: data.end) },
                          start: data.start, end: data.end, selection: $selection, zoom: $zoom, maxZoom: range.maxZoom)
            if let first = rows.compactMap({ data.raw[$0]?.first?.0 }).min(), first > data.start.addingTimeInterval(range.seconds * 0.05) {
                Text("History from: \(first.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let onOff = rows.filter { !Format.alwaysActiveDomains.contains(store.entity($0).domain) }
            if range == .week || range == .month, !onOff.isEmpty {
                dailyHours(title: String(localized: "On time per day"), onOff.map { id in
                    (id, days.map { d in (d.0, activeSeconds(id, from: d.0, to: d.1)) })
                }, tint: onOff.count == 1 ? Format.domainColorWhenOn(store.entity(onOff[0])) : nil)
            }
        }
    }

    /// Hours per day as bars (heating time, on time).
    private func dailyHours(title: String, _ series: [(String, [(Date, Double)])], tint: Color?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(series, id: \.0) { id, values in
                    ForEach(values, id: \.0) { day, secs in
                        BarMark(x: .value("Day", day, unit: .day), y: .value("Hours", secs / 3600))
                            .foregroundStyle(tint ?? color(id))
                            .position(by: .value("Series", id))
                    }
                }
                if let d = selection {
                    RuleMark(x: .value("Selection", d, unit: .day))
                        .foregroundStyle(.secondary)
                        .annotation(position: .top, overflowResolution: selectionOverflow) {
                            SelectionBubble(date: d, span: range.seconds, dayOnly: true, lines: series.compactMap { id, values in
                                values.first { Calendar.current.isDate($0.0, inSameDayAs: d) }
                                    .map { (tint ?? color(id), "\(series.count > 1 ? short(id) : "")\(durationText($0.1))") }
                            })
                        }
                }
            }
            .chartXSelection(value: $selection)
            .chartXScale(domain: data.start...data.end)
            .chartXAxis { bucketAxis(.day) }
            .chartYAxis { AxisMarks { v in
                AxisGridLine()
                AxisValueLabel { if let h = v.as(Double.self) { Text("\(Int(h)) h") } }
            } }
            .frame(height: 140)
        }
    }

    // MARK: - Summary

    private func summary(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if visibleIDs.count > 1 {
                HStack(spacing: 6) {
                    Circle().fill(color(id)).frame(width: 8, height: 8)
                    Text(label(id)).font(.subheadline.weight(.semibold))
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(Array(tiles(id).enumerated()), id: \.offset) { _, t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.1).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                        Text(t.0).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func tiles(_ id: String) -> [(String, String)] {
        let e = store.entity(id)
        var out: [(String, String)] = []
        if offset == 0 { out.append((String(localized: "Now"), Format.tileSecondary(e))) }
        switch kind(id) {
        case .measurement:
            let pts = data.meas[id] ?? []
            guard !pts.isEmpty else { return out }
            let lo = pts.compactMap { $0.min ?? $0.mean }.min(), hi = pts.compactMap { $0.max ?? $0.mean }.max()
            if let avg = data.average[id] { out.append((String(localized: "Average"), valueText(id, avg))) }
            if let lo { out.append(("Min", valueText(id, lo))) }
            if let hi { out.append(("Max", valueText(id, hi))) }
        case .counter:
            let bars = data.change[id] ?? []
            guard !bars.isEmpty else { return out }
            let total = bars.reduce(0) { $0 + $1.1 }
            out.append((String(localized: "Total"), valueText(id, total)))
            if range != .day { out.append((String(localized: "Daily average"), valueText(id, total / max(1, range.seconds / 86400)))) }
            if let top = bars.max(by: { $0.1 < $1.1 }) {
                out.append((String(localized: "Peak (\(top.0.formatted(chartTimeFormat(span: range.seconds))))"), valueText(id, top.1)))
            }
        case .climate:
            guard let s = data.climate[id], !s.isEmpty, range == .day || range == .week else { return out }
            let vals = s.measured.map(\.1)
            if let avg = data.average[id] { out.append((String(localized: "Average"), valueText(avg, id))) }
            if let lo = vals.min() { out.append(("Min", valueText(lo, id))) }
            if let hi = vals.max() { out.append(("Max", valueText(hi, id))) }
            let activeTitle = s.humidity ? (s.isCooling ? String(localized: "Drying time") : String(localized: "Humidifying time"))
                : s.isCooling ? String(localized: "Cooling time") : String(localized: "Heating time")
            out.append((activeTitle, durationText(s.activeSeconds(from: data.start, to: data.end))))
        case .timeline:
            guard !Format.alwaysActiveDomains.contains(e.domain), let pts = data.raw[id], !pts.isEmpty else { return out }
            out.append((String(localized: "On time"), durationText(activeSeconds(id, from: data.start, to: data.end))))
            out.append((String(localized: "Turn-ons"), "\(turnOns(id))×"))
        }
        return out
    }

    // MARK: - Data

    struct MeasPoint { let date: Date; let mean: Double; let min: Double?; let max: Double? }

    struct StatsData {
        var start = Date.current.addingTimeInterval(-86400)
        var end = Date.current
        /// Raw state history (timelines; measurements on short ranges).
        var raw: [String: [(Date, String)]] = [:]
        var meas: [String: [MeasPoint]] = [:]
        /// Time-weighted (raw) or per-period (statistics) average.
        var average: [String: Double] = [:]
        var change: [String: [(Date, Double)]] = [:]
        var climate: [String: ClimateSeries] = [:]
    }

    private func load() async {
        loading = true
        selection = nil
        let end = Date.current.addingTimeInterval(-Double(offset) * range.seconds)
        let start = end.addingTimeInterval(-range.seconds)
        var d = StatsData(start: start, end: end)
        let ids = entities.map(\.0)
        // Measurements with long-term statistics use them beyond 24 h; everything else needs raw history.
        let ltsMeas = ids.filter { kind($0) == .measurement && hasStatistics($0) && range != .day }
        let rawIDs = ids.filter { (kind($0) == .measurement && !ltsMeas.contains($0)) || kind($0) == .timeline }
        let counters = ids.filter { kind($0) == .counter }

        if !rawIDs.isEmpty, let r = try? await store.history(entityIDs: rawIDs, start: start, end: end) {
            d.raw = r
            for id in rawIDs where kind(id) == .measurement {
                let pts = (r[id] ?? []).compactMap { p in Double(p.1).map { (p.0, $0) } }
                let smooth = HistoryChart.smooth(pts, start: start, end: end)
                d.meas[id] = smooth.map { MeasPoint(date: $0.0, mean: $0.1, min: nil, max: nil) }
                d.average[id] = timeWeightedMean(pts, start: start, end: end)
            }
        }
        if !ltsMeas.isEmpty,
           let r = try? await store.statistics(ids: ltsMeas, start: start, end: end, period: range.meanPeriod, types: ["mean", "min", "max"]) {
            for id in ltsMeas {
                let pts = (r[id] ?? []).compactMap { p in p.mean.map { MeasPoint(date: p.start, mean: $0, min: p.min, max: p.max) } }
                d.meas[id] = pts
                if !pts.isEmpty { d.average[id] = pts.reduce(0) { $0 + $1.mean } / Double(pts.count) }
            }
        }
        if !counters.isEmpty,
           let r = try? await store.statistics(ids: counters, start: start, end: end, period: range.changePeriod.name, types: ["change"]) {
            for id in counters { d.change[id] = (r[id] ?? []).compactMap { p in p.change.map { (p.start, $0) } } }
        }
        if range == .day || range == .week {
            for id in ids where kind(id) == .climate {
                guard let rows = try? await store.historyWithAttributes(entityID: id, start: start, end: end) else { continue }
                let s = ClimateSeries.parse(rows, start: start, end: end, humidity: isHumidifier(id))
                d.climate[id] = s
                d.average[id] = timeWeightedMean(Array(s.measured.dropLast()), start: start, end: end)
            }
        }
        guard !Task.isCancelled else { return }
        data = d
        loading = false
    }

    // MARK: - Helpers

    /// The zoomed part of the period (x axis labels follow it).
    private var visible: (Date, Date) { zoom.window(start: data.start, end: data.end) }

    private var visibleIDs: [String] { entities.map(\.0).filter { !hidden.contains($0) } }

    func kind(_ id: String) -> Kind {
        let e = store.entity(id)
        if e.domain == "climate" || e.domain == "water_heater" || e.domain == "humidifier" { return .climate }
        switch e.attributes["state_class"]?.string {
        case "measurement": return .measurement
        case "total", "total_increasing": return .counter
        default: break
        }
        if ["sensor", "number", "input_number"].contains(e.domain), e.numericState != nil || e.unit != nil { return .measurement }
        return .timeline
    }

    /// Sensors with a state_class have long-term statistics in the recorder.
    private func hasStatistics(_ id: String) -> Bool {
        let e = store.entity(id)
        return e.domain == "sensor" && e.attributes["state_class"] != nil
    }

    private func label(_ id: String) -> String { entities.first { $0.0 == id }?.1 ?? store.entity(id).name }

    /// Name prefix in the selection bubble, only when several series are shown.
    private func short(_ id: String) -> String { visibleIDs.count > 1 ? "\(label(id)): " : "" }

    private func color(_ id: String) -> Color {
        let i = entities.firstIndex { $0.0 == id } ?? 0
        return chartPalette[i % chartPalette.count]
    }

    private func valueText(_ id: String, _ v: Double) -> String {
        let e = store.entity(id)
        let text = Format.numberText(v, raw: String(v), precision: e.displayPrecision ?? (abs(v) < 100 ? 1 : 0))
        guard let u = e.unit else { return text }
        return u == "%" ? "\(text)%" : "\(text) \(u)"
    }

    private func valueText(_ v: Double, _ id: String) -> String { "\(v.formatted(.number.precision(.fractionLength(1)))) \(unit(id))" }

    private func isHumidifier(_ id: String) -> Bool { store.entity(id).domain == "humidifier" }

    /// Unit of a thermostat / humidifier chart.
    private func unit(_ id: String) -> String {
        isHumidifier(id) ? "%" : store.entity(id).attributes["temperature_unit"]?.string ?? "°C"
    }

    private var noData: some View {
        Text("No data in this period").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
    }

    private var periodTitle: String {
        if offset == 0 { return String(localized: "Last \(range.title)") }
        let f: Date.FormatStyle = switch range {
        case .day: .dateTime.month(.abbreviated).day().hour().minute()
        case .week, .month: .dateTime.month(.abbreviated).day()
        case .year: .dateTime.year().month(.abbreviated)
        }
        return "\(data.start.formatted(f)) – \(data.end.formatted(f))"
    }

    /// x axis for bars per hour / day / month: one label per bar (or every few), centred under it.
    private func bucketAxis(_ unit: Calendar.Component) -> some AxisContent {
        let (count, format): (Int, Date.FormatStyle) = switch (unit, range) {
        case (.hour, _): (6, .dateTime.hour())
        case (.day, .week): (1, .dateTime.weekday(.abbreviated))
        case (.day, _): (7, .dateTime.month(.abbreviated).day())
        default: (2, .dateTime.month(.abbreviated))
        }
        return AxisMarks(values: .stride(by: unit, count: count)) { _ in
            AxisGridLine()
            AxisValueLabel(format: format, centered: count == 1)
        }
    }

    /// Calendar days overlapping the window, clipped to it.
    private var days: [(Date, Date)] {
        let cal = Calendar.current
        var out: [(Date, Date)] = []
        var day = cal.startOfDay(for: data.start)
        while day < data.end {
            let next = cal.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86400)
            out.append((max(day, data.start), min(next, data.end)))
            day = next
        }
        return out
    }

    private func activeSeconds(_ id: String, from a: Date, to b: Date) -> Double {
        let e = store.entity(id)
        let pts = data.raw[id] ?? []
        var total = 0.0
        for (i, p) in pts.enumerated() where Format.isActive(e.snapshot(state: p.1)) {
            let s = max(p.0, a), en = min(i + 1 < pts.count ? pts[i + 1].0 : data.end, b)
            if en > s { total += en.timeIntervalSince(s) }
        }
        return total
    }

    private func turnOns(_ id: String) -> Int {
        let e = store.entity(id)
        let active = (data.raw[id] ?? []).map { Format.isActive(e.snapshot(state: $0.1)) }
        return zip(active, active.dropFirst()).filter { !$0 && $1 }.count
    }

    private func timeWeightedMean(_ pts: [(Date, Double)], start: Date, end: Date) -> Double? {
        var acc = 0.0, covered = 0.0
        for (i, p) in pts.enumerated() {
            let s = max(p.0, start), e = min(i + 1 < pts.count ? pts[i + 1].0 : end, end)
            if e > s { acc += p.1 * e.timeIntervalSince(s); covered += e.timeIntervalSince(s) }
        }
        return covered > 0 ? acc / covered : nil
    }

    private func nearest(_ pts: [MeasPoint], _ d: Date) -> MeasPoint? {
        pts.min { abs($0.date.timeIntervalSince(d)) < abs($1.date.timeIntervalSince(d)) }
    }

    /// The bar whose period contains `d`.
    private func bucket(_ bars: [(Date, Double)], _ d: Date, _ unit: Calendar.Component) -> Double? {
        bars.first { Calendar.current.isDate($0.0, equalTo: d, toGranularity: unit) }?.1
    }
}
