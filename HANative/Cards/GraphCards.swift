import SwiftUI
import Charts

let chartPalette: [Color] = [.blue, .orange, .red, .green, .purple, .teal, .pink, .brown]

/// Time labels for a chart spanning start…end (format follows the span), minus one right at the end
/// that the chart's edge would cut off.
func timeAxis(start: Date, end: Date) -> some AxisContent {
    let span = end.timeIntervalSince(start)
    return AxisMarks(values: .automatic(desiredCount: 5)) { v in
        AxisGridLine()
        if let d = v.as(Date.self), end.timeIntervalSince(d) > span * 0.06 {
            AxisValueLabel(format: chartTimeFormat(span: span))
        }
    }
}

func chartTimeFormat(span: TimeInterval) -> Date.FormatStyle {
    switch span {
    case ..<(36 * 3600): return .dateTime.hour().minute()
    case ..<(8 * 86400): return .dateTime.weekday(.abbreviated)
    case ..<(40 * 86400): return .dateTime.month(.abbreviated).day()
    default: return .dateTime.month(.abbreviated)
    }
}

/// Hour labels for a "last N hours" chart.
func hourAxis(hours: Double) -> some AxisContent {
    let end = Date.current
    return timeAxis(start: end.addingTimeInterval(-hours * 3600), end: end)
}

/// history-graph (and apexcharts fallback): title + `HistoryChart` in a card. Tap → statistics screen
/// (unless the card has its own tap_action).
struct HistoryGraphCard: View {
    let title: String?
    let entities: [(String, String?)]
    let hours: Double
    var config: JSON? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(Typo.cardTitle) }
            HistoryChart(entities: entities, hours: hours, height: Self.chartHeight(config, title: title != nil))
        }
        .card()
        .opensStatistics(title: title, entities: entities, hours: hours, config: config)
    }

    /// The chart's height: HA's section grid when the card sets `grid_options.rows` (56 pt rows, 8 pt gaps), minus the
    /// card's padding and title; never below the default.
    static func chartHeight(_ config: JSON?, title: Bool) -> CGFloat {
        guard let rows = config?["grid_options"]?["rows"]?.double, rows > 0 else { return HistoryChart.defaultHeight }
        let card = rows * 56 + (rows - 1) * 8
        return max(HistoryChart.defaultHeight, card - 24 - (title ? 30 : 0))
    }
}

/// Frameless history chart: numeric entities → lines, others → timeline bars. Also used by the more-info sheet.
struct HistoryChart: View {
    let entities: [(String, String?)]
    let hours: Double
    var height: CGFloat = HistoryChart.defaultHeight
    static let defaultHeight: CGFloat = 170
    @Environment(HAStore.self) private var store
    @State private var data: [String: [(Date, String)]] = [:]
    @State private var loaded = false
    /// Smoothed line points, computed once per load (not on every render).
    @State private var linePoints: [Point] = []

    struct Point: Identifiable { let id = UUID(); let series: String; let date: Date; let value: Double }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if numericIDs.isEmpty == false {
                lineChart
            }
            if loaded, !timelineIDs.isEmpty { timeline }
        }
        .task(id: store.epoch) { await load() }
    }

    private var numericIDs: [String] { Self.numericIDs(entities.map(\.0), data) }
    private var timelineIDs: [String] { entities.map(\.0).filter { !numericIDs.contains($0) && data[$0] != nil } }

    /// Entities whose history is mostly numbers (→ lines rather than a timeline).
    static func numericIDs(_ ids: [String], _ data: [String: [(Date, String)]]) -> [String] {
        ids.filter { id in
            let pts = data[id] ?? []
            let numeric = pts.filter { Double($0.1) != nil }.count
            return numeric > 0 && numeric * 2 >= pts.count
        }
    }

    private func label(_ id: String) -> String {
        entities.first { $0.0 == id }?.1 ?? store.entity(id).name
    }

    private var lineChart: some View {
        let unit = numericIDs.first.flatMap { store.entity($0).unit } ?? ""
        return Chart(linePoints) { p in
            LineMark(x: .value("Time", p.date), y: .value(unit, p.value))
                .foregroundStyle(by: .value("Series", p.series))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .chartForegroundStyleScale(range: chartPalette)
        .chartXAxis { hourAxis(hours: hours) }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartLegend(numericIDs.count > 1 ? .visible : .hidden)
        .chartLegend(position: .bottom, spacing: 6)
        .frame(height: height)
    }

    private var timeline: some View {
        let end = Date.current, start = end.addingTimeInterval(-hours * 3600)
        let ids = timelineIDs
        return TimelineChart(rows: ids.map { ($0, label($0)) },
                             spans: ids.flatMap { TimelineChart.spans(store.entity($0), data[$0] ?? [], start: start, end: end) },
                             start: start, end: end)
    }

    /// Time-weighted mean per bucket (~150 per chart): sensor noise and 0.1-step quantisation stop looking like stairs.
    static func smooth(_ pts: [(Date, Double)], start: Date, end: Date, buckets: Int = 150) -> [(Date, Double)] {
        guard pts.count > 2 else {
            return pts + (pts.last.map { [(end, $0.1)] } ?? [])
        }
        let t0 = max(start, pts[0].0).timeIntervalSince1970, t1 = end.timeIntervalSince1970
        guard t1 > t0 else { return pts }
        let size = (t1 - t0) / Double(buckets)
        var out: [(Date, Double)] = []
        out.reserveCapacity(buckets + 1)
        var i = 0
        for b in 0..<buckets {
            let bs = t0 + Double(b) * size, be = bs + size
            // Value in force at the bucket start = last point at or before bs.
            while i + 1 < pts.count, pts[i + 1].0.timeIntervalSince1970 <= bs { i += 1 }
            var j = i, acc = 0.0, covered = 0.0
            while j < pts.count {
                let ps = max(pts[j].0.timeIntervalSince1970, bs)
                let pe = min(j + 1 < pts.count ? pts[j + 1].0.timeIntervalSince1970 : t1, be)
                if ps >= be { break }
                if pe > ps { acc += pts[j].1 * (pe - ps); covered += pe - ps }
                j += 1
            }
            if covered > 0 { out.append((Date(timeIntervalSince1970: bs + size / 2), acc / covered)) }
        }
        if let first = out.first, let firstRaw = pts.first, firstRaw.0.timeIntervalSince1970 >= t0 {
            out.insert((firstRaw.0, first.1), at: 0)
        }
        if let last = pts.last { out.append((end, last.1)) }
        return out
    }

    private func load() async {
        guard !entities.isEmpty else { loaded = true; return }
        if let d = try? await store.history(entityIDs: entities.map(\.0), hours: hours) {
            data = d
            let end = Date.current, start = end.addingTimeInterval(-hours * 3600)
            linePoints = numericIDs.flatMap { id in
                let raw = (d[id] ?? []).compactMap { p in Double(p.1).map { (p.0, $0) } }
                let name = label(id)
                return Self.smooth(raw, start: start, end: end).map { Point(series: name, date: $0.0, value: $0.1) }
            }
        }
        loaded = true
    }
}

/// State timeline: one row of coloured spans per entity. Names sit in their own column (not the y axis),
/// so long names truncate instead of sliding onto the bars.
struct TimelineChart: View {
    struct Span: Identifiable {
        let id = UUID(); let row: String; let start: Date; let end: Date; let color: Color
        var state = ""
    }

    let rows: [(id: String, label: String)]
    let spans: [Span]
    let start: Date
    let end: Date
    /// Tap / drag → the states at that time under the chart (the plot is too short for a bubble).
    var selection: Binding<Date?>? = nil
    var zoom: Binding<ChartZoom>? = nil
    var maxZoom = 1.0

    /// Row height; the label column uses the same, so names line up with their bars.
    static let rowHeight: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if rows.count == 1 {
                chart
            } else {
                LabelColumnLayout {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows, id: \.id) { row in
                            Text(row.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .leading)
                        }
                    }
                    chart
                }
            }
            if let d = selection?.wrappedValue, d >= start, d <= end { detail(d) }
        }
    }

    private var chart: some View {
        // Rows are keyed by entity id: two entities may share a name.
        let ids = rows.map(\.id)
        let visible = zoom?.wrappedValue.window(start: start, end: end) ?? (start, end)
        let chart = Chart {
            ForEach(spans) { s in
                BarMark(xStart: .value("Start", s.start), xEnd: .value("End", s.end), y: .value("Series", s.row), height: .fixed(18))
                    .foregroundStyle(s.color)
            }
            if let d = selection?.wrappedValue {
                RuleMark(x: .value("Selection", d)).foregroundStyle(.secondary)
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: ids)
        .chartYAxis(.hidden)
        .chartXAxis { timeAxis(start: visible.0, end: visible.1) }
        .chartPlotStyle { $0.frame(height: CGFloat(ids.count) * Self.rowHeight) }
        .zoomableTimeAxis(zoom, start: start, end: end, maxScale: maxZoom)
        return Group { if let selection { chart.chartXSelection(value: selection) } else { chart } }
    }

    /// "14:20 · Lámpa: On · 1h 20m (13:05–14:25)" per row.
    private func detail(_ d: Date) -> some View {
        let span = end.timeIntervalSince(start)
        let time: Date.FormatStyle = span > 36 * 3600 ? .dateTime.month(.abbreviated).day().hour().minute() : .dateTime.hour().minute()
        return VStack(alignment: .leading, spacing: 3) {
            Text(d.formatted(time)).font(.caption2).foregroundStyle(.secondary)
            ForEach(rows, id: \.id) { row in
                if let s = spans.first(where: { $0.row == row.id && $0.start <= d && d < $0.end }) {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(s.color).frame(width: 10, height: 10)
                        Text(rows.count > 1 ? "\(row.label): \(s.state)" : s.state).font(.caption.weight(.semibold))
                        Text(verbatim: "\(durationText(s.end.timeIntervalSince(s.start))) (\(s.start.formatted(time))–\(s.end.formatted(time)))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                }
            }
        }
    }

    /// History points → spans clipped to start…end, coloured by state.
    static func spans(_ e: EntityModel, _ pts: [(Date, String)], start: Date, end: Date) -> [Span] {
        pts.enumerated().compactMap { i, p in
            let s = max(p.0, start), en = min(i + 1 < pts.count ? pts[i + 1].0 : end, end)
            guard en > s else { return nil }
            return Span(row: e.id, start: s, end: en, color: color(e, state: p.1), state: Format.stateText(e, state: p.1))
        }
    }

    /// Active states in the entity's colour, inactive grey; multi-state entities (select, sensor…) get one colour per state.
    static func color(_ e: EntityModel, state: String) -> Color {
        if state == "unavailable" || state == "unknown" { return .gray.opacity(0.15) }
        if Format.alwaysActiveDomains.contains(e.domain) {
            let i = state.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
            return chartPalette[i % chartPalette.count].opacity(0.75)
        }
        let snap = e.snapshot(state: state)
        return Format.isActive(snap) ? (Format.domainColor(snap) ?? HAColor.amber) : .gray.opacity(0.45)
    }
}

/// A thermostat's history: measured temperature, target (with gaps while off) and heating / cooling spans.
struct ClimateSeries {
    struct Active: Identifiable { let id = UUID(); let start: Date; let end: Date; let cooling: Bool }

    var measured: [(Date, Double)] = []
    /// (time, target, segment): a new segment starts after each off / unavailable gap.
    var target: [(Date, Double, Int)] = []
    var active: [Active] = []
    var end = Date()
    /// A humidifier: humidity instead of temperature, humidifying / drying instead of heating / cooling.
    var humidity = false

    var isEmpty: Bool { measured.isEmpty && target.isEmpty }
    var isCooling: Bool { !active.isEmpty && active.allSatisfy(\.cooling) }

    /// The target line and the shading of running spans.
    var accent: Color { humidity ? HAColor.lightBlue : HAColor.deepOrange }
    func activeColor(cooling: Bool) -> Color { humidity ? (cooling ? HAColor.amber : HAColor.lightBlue) : (cooling ? HAColor.blue : HAColor.deepOrange) }
    var activeColor: Color { activeColor(cooling: isCooling) }

    /// "Heating", "Cooling", "Humidifying", "Drying".
    var activeWord: String {
        humidity ? (isCooling ? String(localized: "Drying") : String(localized: "Humidifying"))
                 : (isCooling ? String(localized: "Cooling") : String(localized: "Heating"))
    }

    /// Seconds spent heating / cooling within a…b.
    func activeSeconds(from a: Date, to b: Date) -> Double {
        active.reduce(0) { acc, x in acc + max(0, min(x.end, b).timeIntervalSince(max(x.start, a))) }
    }

    /// Values in force at `d` (for the selection bubble).
    func values(at d: Date) -> (measured: Double?, target: Double?, active: Bool) {
        let m = measured.last { $0.0 <= d }?.1
        var t: Double?
        if let i = target.lastIndex(where: { $0.0 <= d }) {
            // The last point of a segment before the end closes it: off from there on.
            let closing = (i + 1 == target.count || target[i + 1].2 != target[i].2) && target[i].0 < end
            t = closing ? nil : target[i].1
        }
        return (m, t, active.contains { $0.start <= d && d < $0.end })
    }

    static func parse(_ rows: [(Date, String, [String: JSON])], start: Date, end: Date, humidity: Bool = false) -> ClimateSeries {
        var out = ClimateSeries()
        out.end = end
        out.humidity = humidity
        let (measuredKey, targetKey, actionKey) = humidity ? ("current_humidity", "humidity", "action")
                                                           : ("current_temperature", "temperature", "hvac_action")
        var runStart: Date?, runCooling = false, segment = 0, inGap = true
        for (date, state, attrs) in rows {
            let d = max(date, start)
            // Only keep changes: thermostats report every few seconds, mostly with the same values.
            if let v = attrs[measuredKey]?.double, out.measured.last?.1 != v { out.measured.append((d, v)) }
            // No target while off (or unavailable): break the stepped line instead of drawing a stale value.
            let tv = state == "off" || state == "unavailable" ? nil : attrs[targetKey]?.double
            if let tv {
                if inGap { segment += 1; inGap = false; out.target.append((d, tv, segment)) }
                else if out.target.last?.1 != tv { out.target.append((d, tv, segment)) }
            } else if !inGap, let last = out.target.last {
                out.target.append((d, last.1, segment)); inGap = true
            }
            let action = attrs[actionKey]?.string ?? ""
            let running = ["heating", "preheating", "cooling", "humidifying", "drying"].contains(action)
            let cooling = action == "cooling" || action == "drying"
            if let s = runStart, !running || cooling != runCooling {
                out.active.append(Active(start: s, end: d, cooling: runCooling)); runStart = nil
            }
            if running, runStart == nil { runStart = d; runCooling = cooling }
        }
        if let s = runStart { out.active.append(Active(start: s, end: end, cooling: runCooling)) }
        // Extend both lines to the end so the last value reaches the right edge.
        if let last = out.measured.last { out.measured.append((end, last.1)) }
        if !inGap, let last = out.target.last { out.target.append((end, last.1, last.2)) }
        return out
    }
}

/// Measured (blue), target (dashed, stepped) and heating spans (shaded). Optional drag-to-inspect.
struct ClimateChart: View {
    let series: ClimateSeries
    let start: Date
    let end: Date
    var unit = "°C"
    var selection: Binding<Date?>? = nil
    var zoom: Binding<ChartZoom>? = nil
    var maxZoom = 1.0

    var body: some View {
        let visible = zoom?.wrappedValue.window(start: start, end: end) ?? (start, end)
        let chart = Chart {
            ForEach(series.active) { a in
                RectangleMark(xStart: .value("Start", a.start), xEnd: .value("End", a.end))
                    .foregroundStyle(series.activeColor(cooling: a.cooling).opacity(0.18))
            }
            ForEach(Array(series.target.enumerated()), id: \.offset) { _, p in
                LineMark(x: .value("Time", p.0), y: .value("°C", p.1), series: .value("Series", "target \(p.2)"))
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(series.accent)
                    .lineStyle(StrokeStyle(lineWidth: 1.4, dash: [4, 3]))
            }
            ForEach(Array(series.measured.enumerated()), id: \.offset) { _, p in
                LineMark(x: .value("Time", p.0), y: .value("°C", p.1), series: .value("Series", "measured"))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(HAColor.blue)
                    .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            }
            if let d = selection?.wrappedValue {
                let v = series.values(at: d)
                RuleMark(x: .value("Selection", d))
                    .foregroundStyle(.secondary)
                    .annotation(position: .top, overflowResolution: selectionOverflow) {
                        SelectionBubble(date: d, span: end.timeIntervalSince(start), lines: [
                            v.measured.map { (HAColor.blue, String(localized: "Measured: \(Format.numberText($0, raw: String($0))) \(unit)")) },
                            v.target.map { (series.accent, String(localized: "Target: \(Format.numberText($0, raw: String($0))) \(unit)")) },
                            v.active ? (series.activeColor, series.activeWord) : nil,
                        ].compactMap { $0 })
                    }
            }
        }
        .chartXScale(domain: start...end)
        .chartXAxis { timeAxis(start: visible.0, end: visible.1) }
        .chartYScale(domain: .automatic(includesZero: false))
        .frame(height: 190)
        .zoomableTimeAxis(zoom, start: start, end: end, maxScale: maxZoom)
        if let selection { chart.chartXSelection(value: selection) } else { chart }
    }
}

/// "— Mért  - - Cél  ▮ Fűtés 5ó 20p" under a climate chart.
struct ClimateLegend: View {
    let series: ClimateSeries
    let start: Date
    let end: Date

    var body: some View {
        let on = series.activeSeconds(from: start, to: end)
        let color = series.activeColor
        HStack(spacing: 14) {
            item(String(localized: "Measured"), HAColor.blue, dashed: false)
            item(String(localized: "Target"), series.accent, dashed: true)
            if !series.active.isEmpty {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.35)).frame(width: 12, height: 10)
                    Text(legendText(durationText(on)))
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendText(_ d: String) -> String {
        switch (series.humidity, series.isCooling) {
        case (false, false): return String(localized: "Heating \(d)")
        case (false, true): return String(localized: "Cooling \(d)")
        case (true, false): return String(localized: "Humidifying \(d)")
        case (true, true): return String(localized: "Drying \(d)")
        }
    }

    private func item(_ text: String, _ color: Color, dashed: Bool) -> some View {
        HStack(spacing: 5) {
            Path { $0.move(to: CGPoint(x: 0, y: 1)); $0.addLine(to: CGPoint(x: 16, y: 1)) }
                .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : []))
                .frame(width: 16, height: 2)
            Text(text)
        }
    }
}

func durationText(_ seconds: Double) -> String {
    Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
}

/// The little value box above a selection rule.
struct SelectionBubble: View {
    let date: Date
    let span: TimeInterval
    /// Daily bars: the day, no time.
    var dayOnly = false
    let lines: [(Color, String)]
    /// Overrides the span-based date format (e.g. just the year for yearly buckets).
    var format: Date.FormatStyle? = nil

    private var dateFormat: Date.FormatStyle {
        if let format { return format }
        if dayOnly { return .dateTime.weekday(.abbreviated).month(.abbreviated).day() }
        return span > 36 * 3600 ? .dateTime.month(.abbreviated).day().hour().minute() : .dateTime.hour().minute()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(date.formatted(dateFormat))
                .font(.caption2).foregroundStyle(.secondary)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                HStack(spacing: 4) {
                    Circle().fill(l.0).frame(width: 6, height: 6)
                    Text(l.1).font(.caption.monospacedDigit())
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        // Opaque, not a material: a blur re-samples the chart under it on every drag step and flickers.
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator, lineWidth: 0.5))
        .fixedSize()
    }
}

/// Where a selection bubble may go: kept inside the chart's own frame, so the list row never clips it.
let selectionOverflow = AnnotationOverflowResolution(x: .fit(to: .chart), y: .fit(to: .chart))

/// Zoom on a time axis: `scale`× magnified, the visible window starting at `origin`. Shared by the charts of a screen.
struct ChartZoom: Equatable {
    var scale = 1.0
    var origin: Date?

    var isZoomed: Bool { scale > 1.01 }

    /// The visible part of start…end.
    func window(start: Date, end: Date) -> (Date, Date) {
        let length = end.timeIntervalSince(start) / scale
        let s = min(max(origin ?? start, start), end.addingTimeInterval(-length))
        return (s, s.addingTimeInterval(length))
    }
}

extension View {
    /// Pinch to zoom the x axis (up to `maxScale`), then scroll sideways. Nil binding: no zoom.
    func zoomableTimeAxis(_ zoom: Binding<ChartZoom>?, start: Date, end: Date, maxScale: Double) -> some View {
        modifier(ZoomableTimeAxis(zoom: zoom, start: start, end: end, maxScale: maxScale))
    }
}

private struct ZoomableTimeAxis: ViewModifier {
    let zoom: Binding<ChartZoom>?
    let start: Date
    let end: Date
    let maxScale: Double
    @State private var pinchBase: Double?

    func body(content: Content) -> some View {
        if let zoom {
            let span = end.timeIntervalSince(start)
            content
                .chartScrollableAxes(zoom.wrappedValue.isZoomed ? .horizontal : [])
                .chartXVisibleDomain(length: span / zoom.wrappedValue.scale)
                .chartScrollPosition(x: Binding(get: { zoom.wrappedValue.window(start: start, end: end).0 },
                                                set: { zoom.wrappedValue.origin = $0 }))
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { v in
                        if pinchBase == nil { pinchBase = zoom.wrappedValue.scale }
                        zoom.wrappedValue = rescaled(zoom.wrappedValue, to: (pinchBase ?? 1) * v.magnification, span: span)
                    }
                    .onEnded { _ in pinchBase = nil })
        } else {
            content
        }
    }

    /// New scale around the centre of the current window.
    private func rescaled(_ z: ChartZoom, to s: Double, span: TimeInterval) -> ChartZoom {
        let scale = min(max(s, 1), maxScale)
        let (a, b) = z.window(start: start, end: end)
        let centre = a.addingTimeInterval(b.timeIntervalSince(a) / 2)
        let length = span / scale
        return ChartZoom(scale: scale, origin: centre.addingTimeInterval(-length / 2))
    }
}

/// Thermostat history in the more-info sheet (last `hours`).
struct ClimateHistoryChart: View {
    let entityID: String
    let hours: Double
    /// A humidifier (humidity, %).
    var humidity = false
    @Environment(HAStore.self) private var store
    @State private var series = ClimateSeries()
    @State private var window = (Date(), Date())
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 170)
            } else if series.isEmpty {
                Text("No data").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ClimateChart(series: series, start: window.0, end: window.1, unit: humidity ? "%" : "°C")
                ClimateLegend(series: series, start: window.0, end: window.1)
            }
        }
        .task(id: store.epoch) { await load() }
    }

    private func load() async {
        let end = Date.current, start = end.addingTimeInterval(-hours * 3600)
        if let rows = try? await store.historyWithAttributes(entityID: entityID, start: start, end: end) {
            series = ClimateSeries.parse(rows, start: start, end: end, humidity: humidity)
            window = (start, end)
        }
        loaded = true
    }
}

/// Two children side by side: a label column at its natural width but at most `fraction` of the row, then the rest.
struct LabelColumnLayout: Layout {
    var fraction: CGFloat = 0.35
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let (lw, cw) = widths(width, subviews)
        let h = max(subviews[0].sizeThatFits(ProposedViewSize(width: lw, height: nil)).height,
                    subviews[1].sizeThatFits(ProposedViewSize(width: cw, height: nil)).height)
        return CGSize(width: width, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (lw, cw) = widths(bounds.width, subviews)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: lw, height: nil))
        subviews[1].place(at: CGPoint(x: bounds.minX + lw + spacing, y: bounds.minY),
                          proposal: ProposedViewSize(width: cw, height: bounds.height))
    }

    private func widths(_ total: CGFloat, _ subviews: Subviews) -> (CGFloat, CGFloat) {
        let lw = min(ceil(subviews[0].sizeThatFits(.unspecified).width), total * fraction)
        return (lw, max(0, total - lw - spacing))
    }
}

/// statistics-graph: long-term statistics (mean per hour/day). Tap → statistics screen.
struct StatisticsGraphCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var points: [(String, Date, Double)] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let t = config["title"]?.string { Text(t).font(Typo.cardTitle) }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart(Array(points.enumerated()), id: \.offset) { _, p in
                    if bars {
                        BarMark(x: .value("Time", p.1, unit: barUnit), y: .value("Value", p.2))
                            .foregroundStyle(by: .value("Series", p.0))
                    } else {
                        LineMark(x: .value("Time", p.1), y: .value("Value", p.2))
                            .foregroundStyle(by: .value("Series", p.0))
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    }
                }
                .chartForegroundStyleScale(range: chartPalette)
                .chartYScale(domain: .automatic(includesZero: bars))
                .chartLegend(position: .bottom)
                .frame(height: 170)
            }
        }
        .card()
        .opensStatistics(title: config["title"]?.string, entities: entityList(config["entities"]),
                         hours: (config["days_to_show"]?.double ?? 30) * 24, config: config)
        .task(id: store.epoch) { await load() }
    }

    private var bars: Bool { config["chart_type"]?.string == "bar" }

    private var barUnit: Calendar.Component {
        switch config["period"]?.string ?? "day" {
        case "5minute", "hour": return .hour
        case "week": return .weekOfYear
        case "month": return .month
        default: return .day
        }
    }

    private func load() async {
        let ids = entityList(config["entities"])
        let days = config["days_to_show"]?.double ?? 30
        let period = config["period"]?.string ?? "day"
        let type = (config["stat_types"]?.array?.first?.string) ?? "mean"
        guard let r = try? await store.statistics(ids: ids.map(\.0), start: Date.current.addingTimeInterval(-days * 86400),
                                                  period: period, types: [type]) else { loaded = true; return }
        var out: [(String, Date, Double)] = []
        for (id, name) in ids {
            for p in r[id] ?? [] {
                guard let v = p[type] else { continue }
                out.append((name ?? store.entity(id).name, p.start, v))
            }
        }
        points = out
        loaded = true
    }
}
