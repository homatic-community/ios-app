import Charts
import SwiftUI

/// apexcharts-card config, the declarative part: series with `statistics` / `group_by`, `graph_span` + `span`,
/// `type` line / column / area, `yaxis` (+ `yaxis_id`), colors, `stacked`. JS (`data_generator`, `transform`) is ignored.
/// Cards without any `statistics` series keep the history fallback (`HistoryGraphCard`).
struct ApexSpec {
    struct Series {
        let entity: String
        let name: String?
        let color: Color?
        let kind: String           // line / column / area
        let axis: String?
        let unit: String?
        let precision: Int?
        let statType: String       // mean / min / max / sum / state / change
        let period: String         // 5minute / hour / day / week / month
        let groupFunc: String?     // avg / min / max / sum / first / last / median / delta / diff
        let groupBy: Duration?
        let inLegend: Bool
        let inChart: Bool
        let dataLabels: Bool
        /// Shown among the header states (`show.in_header`, default on).
        let inHeader: Bool
        /// The series has a `statistics:` block.
        let statSource: Bool
    }

    struct Axis {
        let id: String?
        let min: Double?
        let max: Double?
        let decimals: Int?
        let log: Bool
    }

    /// A calendar-aligned step (`1y`, `1month`, `1w`, `1d`) or a fixed one (`4h`, `30min`).
    struct Duration: Equatable {
        let value: Int
        let unit: Calendar.Component

        static func parse(_ s: String?) -> Duration? {
            guard let s = s?.trimmingCharacters(in: .whitespaces).lowercased(), !s.isEmpty else { return nil }
            let digits = s.prefix { $0.isNumber }
            let n = digits.isEmpty ? 1 : Int(digits) ?? 1
            let units: [(String, Calendar.Component)] = [
                ("months", .month), ("month", .month), ("min", .minute), ("ms", .nanosecond),
                ("years", .year), ("year", .year), ("y", .year), ("weeks", .weekOfYear), ("week", .weekOfYear), ("w", .weekOfYear),
                ("days", .day), ("day", .day), ("d", .day), ("hours", .hour), ("hour", .hour), ("h", .hour),
                ("m", .minute), ("s", .second),
            ]
            let rest = String(s.dropFirst(digits.count)).trimmingCharacters(in: .whitespaces)
            guard let u = units.first(where: { $0.0 == rest })?.1, u != .nanosecond, n > 0 else { return nil }
            return Duration(value: n, unit: u)
        }

        func add(to d: Date, _ times: Int = 1, cal: Calendar = .current) -> Date {
            cal.date(byAdding: unit, value: value * times, to: d) ?? d
        }
    }

    let title: String?
    /// The header's big per-series values (`header.show_states`; on whenever the header is, like the web card here).
    let showStates: Bool
    let series: [Series]
    let axes: [Axis]
    let span: Duration
    let spanEnd: String?
    let stacked: Bool

    var usesStatistics: Bool { series.contains { $0.groupBy != nil || $0.statSource } }

    init(_ c: JSON) {
        title = c["header"]?["show"]?.bool == false ? nil : c["header"]?["title"]?.string
        showStates = c["header"]?["show"]?.bool != false && c["header"]?["show_states"]?.bool != false && c["header"] != nil
        span = Duration.parse(c["graph_span"]?.string) ?? Duration(value: 1, unit: .day)
        spanEnd = c["span"]?["end"]?.string
        stacked = c["stacked"]?.bool ?? false
        axes = (c["yaxis"]?.array ?? []).map {
            Axis(id: $0["id"]?.string, min: $0["min"]?.double, max: $0["max"]?.double, decimals: $0["decimals"]?.double.map(Int.init),
                 log: $0["logarithmic"]?.bool ?? $0["apex_config"]?["logarithmic"]?.bool ?? false)
        }
        series = (c["series"]?.array ?? []).compactMap { s in
            guard let e = s["entity"]?.string else { return nil }
            let st = s["statistics"]
            return Series(entity: e, name: s["name"]?.string, color: s["color"]?.string.flatMap(MiniGraphCard.cssColor),
                          kind: s["type"]?.string ?? "line",
                          axis: s["yaxis_id"]?.string, unit: s["unit"]?.string,
                          precision: s["float_precision"]?.double.map(Int.init),
                          statType: st?["type"]?.string ?? "mean", period: st?["period"]?.string ?? "hour",
                          groupFunc: s["group_by"]?["func"]?.string, groupBy: Duration.parse(s["group_by"]?["duration"]?.string),
                          inLegend: s["show"]?["in_legend"]?.bool ?? true, inChart: s["show"]?["in_chart"]?.bool ?? true,
                          dataLabels: s["show"]?["datalabels"]?.bool ?? false,
                          inHeader: s["show"]?["in_header"]?.bool ?? true,
                          statSource: st != nil)
        }
    }

    /// The visible window: `graph_span` back from now, or from the end of the current `span.end` unit (`year` → Dec 31).
    func window(now: Date = .current, cal: Calendar = .current) -> (Date, Date) {
        var end = now
        let units: [String: Calendar.Component] = ["minute": .minute, "hour": .hour, "day": .day, "week": .weekOfYear,
                                                   "isoWeek": .weekOfYear, "month": .month, "year": .year]
        if let u = spanEnd.flatMap({ units[$0] }), let iv = cal.dateInterval(of: u, for: now) { end = iv.end }
        return (span.add(to: end, -1, cal: cal), end)
    }

    /// Group `pts` (time-sorted) into `d`-long buckets; calendar units align to their own start (a year bucket is Jan 1…).
    static func group(_ pts: [(Date, Double)], by d: Duration, func f: String, from start: Date, cal: Calendar = .current)
        -> [(Date, Double)] {
        guard !pts.isEmpty else { return [] }
        let aligned = [.year, .month, .weekOfYear, .day, .hour].contains(d.unit) && d.value == 1
        var bucketStart = aligned ? (cal.dateInterval(of: d.unit, for: start)?.start ?? start) : start
        var out: [(Date, Double)] = [], cur: [Double] = []
        var i = 0
        while i < pts.count, pts[i].0 < bucketStart { i += 1 }
        while i < pts.count {
            let next = d.add(to: bucketStart, cal: cal)
            cur.removeAll(keepingCapacity: true)
            while i < pts.count, pts[i].0 < next { cur.append(pts[i].1); i += 1 }
            if let v = reduce(cur, f) { out.append((bucketStart, v)) }
            bucketStart = next
        }
        return out
    }

    /// The x range: from the start of the first unit to the end of the last, so edge columns are whole.
    static func xDomain(start: Date, end: Date, unit: Calendar.Component, cal: Calendar = .current) -> ClosedRange<Date> {
        let lo = cal.dateInterval(of: unit, for: start)?.start ?? start
        let last = cal.dateInterval(of: unit, for: end.addingTimeInterval(-1))
        return lo...max(lo, last?.end ?? end)
    }

    /// Every n-th x unit gets a label so they fit a phone: 14 daily "dec. 13." labels overlapped. Day/hour labels are
    /// long (about 5 fit), month/year ones short (7 months fit).
    static func xLabelStride(_ x: ClosedRange<Date>, unit: Calendar.Component, maxLabels: Int? = nil, cal: Calendar = .current) -> Int {
        let n = cal.dateComponents([unit], from: x.lowerBound, to: x.upperBound).value(for: unit) ?? 0
        let fit = maxLabels ?? ([.day, .hour, .minute].contains(unit) ? 5 : 7)
        return Swift.max(1, Int((Double(n) / Double(Swift.max(fit, 1))).rounded(.up)))
    }

    /// On a log axis a value under the bottom (e.g. a 0.07 kWh day with min 0.5) has no bar; drawn, it hangs below the axis.
    static func drawable(_ v: Double, log: Bool, domain: ClosedRange<Double>) -> Bool {
        !log || v >= domain.lowerBound
    }

    /// A round tick step (1, 2, 2.5, 5 × 10ⁿ) giving about `count` intervals, at least one unit of the last decimal.
    static func step(_ span: Double, count: Int, decimals: Int?) -> Double {
        let raw = span / Double(max(count, 1))
        let mag = pow(10, Foundation.floor(log10(raw)))
        let step = [1.0, 2, 2.5, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? 10 * mag
        return decimals.map { max(step, pow(10, -Double($0))) } ?? step
    }

    /// Round y ticks over `d`, never finer than `decimals` allow (no "15 15 15" with decimals: 0).
    static func ticks(_ d: ClosedRange<Double>, count: Int, decimals: Int?) -> (values: [Double], decimals: Int) {
        let span = d.upperBound - d.lowerBound
        guard span > 0, count > 0 else { return ([d.lowerBound], decimals ?? 0) }
        let step = step(span, count: count, decimals: decimals)
        let first = (d.lowerBound / step).rounded(.up) * step
        let values = stride(from: first, through: d.upperBound + step * 1e-9, by: step).map { ($0 / step).rounded() * step }
        var shown = 0
        while decimals == nil, shown < 4, abs(step * pow(10, Double(shown)) - (step * pow(10, Double(shown))).rounded()) > 1e-6 { shown += 1 }
        return (values, decimals ?? shown)
    }

    /// Log axis: from the decade below the smallest positive value to the decade above the largest; ticks at 10ⁿ.
    static func logAxis(_ values: [Double], min lo: Double?, max hi: Double?)
        -> (ClosedRange<Double>, (values: [Double], decimals: Int)) {
        let pos = values.filter { $0 > 0 }
        let a = lo.flatMap { $0 > 0 ? $0 : nil } ?? pow(10, Foundation.floor(log10(pos.min() ?? 1)))
        let b = hi ?? pow(10, (log10(pos.max() ?? 10) - 1e-9).rounded(.up))
        let top = Swift.max(b, a * 10)
        let ticks = stride(from: Foundation.floor(log10(a)), through: log10(top) + 1e-9, by: 1).map { pow(10, $0) }.filter { $0 >= a && $0 <= top }
        return (a...top, (ticks, ticks.first.map { $0 < 1 ? Int(-log10($0).rounded()) : 0 } ?? 0))
    }

    /// Widen a free bound to the next round tick so every panel gets at least two labelled lines.
    static func niceAxis(_ d: ClosedRange<Double>, count: Int, decimals: Int?, fixedMin: Bool, fixedMax: Bool)
        -> (ClosedRange<Double>, (values: [Double], decimals: Int)) {
        let t = ticks(d, count: count, decimals: decimals)
        guard !(fixedMin && fixedMax), d.upperBound > d.lowerBound else { return (d, t) }
        let step = step(d.upperBound - d.lowerBound, count: count, decimals: decimals)
        let lo = fixedMin ? d.lowerBound : Foundation.floor(d.lowerBound / step) * step
        let hi = fixedMax ? d.upperBound : (d.upperBound / step).rounded(.up) * step
        let nd = lo...max(hi, lo + step)
        return (nd, ticks(nd, count: count, decimals: decimals))
    }

    static func reduce(_ v: [Double], _ f: String) -> Double? {
        guard let first = v.first, let last = v.last else { return nil }
        switch f {
        case "min": return v.min()
        case "max": return v.max()
        case "sum": return v.reduce(0, +)
        case "first": return first
        case "last": return last
        case "delta": return (v.max() ?? 0) - (v.min() ?? 0)
        case "diff": return last - first
        case "median":
            let s = v.sorted(), m = s.count / 2
            return s.count % 2 == 0 ? (s[m - 1] + s[m]) / 2 : s[m]
        default: return v.reduce(0, +) / Double(v.count)
        }
    }
}

/// apexcharts-card with long-term statistics: one panel per y axis (a shared time axis instead of a second scale),
/// columns grouped side by side (or stacked), lines with points, a tappable legend. Tap the chart → statistics screen.
struct ApexChartsCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var data: [Int: [(Date, Double)]] = [:]
    @State private var loaded = false
    @State private var hidden: Set<Int> = []
    /// The tapped bucket: a bubble with every series' value in it (the values aren't printed on the marks).
    @State private var selected: Date?

    private var spec: ApexSpec { ApexSpec(config) }

    var body: some View {
        let spec = self.spec
        VStack(alignment: .leading, spacing: 10) {
            if let t = spec.title {
                // the chart itself answers taps with the value bubble; the statistics screen opens from the title
                Text(t).font(Typo.cardTitle).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    .opensStatistics(title: t, entities: spec.series.map { ($0.entity, $0.name) },
                                     hours: spec.window().1.timeIntervalSince(spec.window().0) / 3600, config: config)
            }
            if spec.showStates && loaded { headerStates(spec).padding(.bottom, 10) } else { legend(spec) }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 140)
            } else {
                let panels = self.panels(spec)
                ForEach(Array(panels.enumerated()), id: \.offset) { n, p in
                    panel(spec, axis: p.axis, series: p.series, first: n == 0)
                }
            }
        }
        .card()
        .task(id: store.epoch) { await load(spec) }
    }

    private func name(_ s: ApexSpec.Series) -> String { s.name ?? store.entity(s.entity).name }
    private func color(_ spec: ApexSpec, _ i: Int) -> Color { spec.series[i].color ?? chartPalette[i % chartPalette.count] }

    /// Each series' last value, big and in its color, its name under it; tap toggles the series like the legend does.
    private func headerStates(_ spec: ApexSpec) -> some View {
        FlowLayout(spacing: 18) {
            ForEach(Array(spec.series.enumerated()).filter { $0.element.inHeader && $0.element.inChart }, id: \.offset) { i, s in
                Button {
                    if hidden.contains(i) { hidden.remove(i) } else { hidden.insert(i) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(data[i]?.last.map { Self.valueText($0.1, precision: s.precision) } ?? "–")
                                .font(Typo.bigValue).foregroundStyle(color(spec, i))
                            if let u = s.unit ?? store.entity(s.entity).unit {
                                Text(u).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 4) {
                            Circle().fill(color(spec, i)).frame(width: 7, height: 7)
                            Text(name(s)).font(Typo.caption).foregroundStyle(.secondary)
                        }
                    }
                    .opacity(hidden.contains(i) ? 0.35 : 1)
                }
                .buttonStyle(.plain)
            }
        }
    }

    static func valueText(_ v: Double, precision: Int?) -> String {
        v.formatted(.number.precision(.fractionLength(precision ?? (abs(v) >= 100 ? 0 : 2))))
    }

    private func legend(_ spec: ApexSpec) -> some View {
        FlowLayout(spacing: 12) {
            ForEach(Array(spec.series.enumerated()).filter { $0.element.inLegend && $0.element.inChart }, id: \.offset) { i, s in
                Button {
                    if hidden.contains(i) { hidden.remove(i) } else { hidden.insert(i) }
                } label: {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(color(spec, i))
                            .frame(width: 10, height: s.kind == "line" ? 3 : 10)
                        Text(name(s)).font(Typo.caption).foregroundStyle(.secondary)
                    }
                    .opacity(hidden.contains(i) ? 0.35 : 1)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Series grouped by y axis, in `yaxis:` order; series without `yaxis_id` go on the first axis.
    private func panels(_ spec: ApexSpec) -> [(axis: ApexSpec.Axis?, series: [Int])] {
        let ids = spec.axes.isEmpty ? [nil] : spec.axes.map(\.id)
        var out: [(ApexSpec.Axis?, [Int])] = ids.map { id in (spec.axes.first { $0.id == id }, []) }
        for (i, s) in spec.series.enumerated() where s.inChart {
            let k = ids.firstIndex { $0 == s.axis } ?? 0
            out[k].1.append(i)
        }
        return out.filter { !$0.1.isEmpty }.map { (axis: $0.0, series: $0.1) }
    }

    private struct Mark: Identifiable {
        let id: String, series: String, date: Date, value: Double, kind: String, label: String?
    }

    @ViewBuilder
    private func panel(_ spec: ApexSpec, axis: ApexSpec.Axis?, series: [Int], first: Bool) -> some View {
        let (start, end) = spec.window()
        let shown = series.filter { !hidden.contains($0) }
        let log = axis?.log ?? false
        let marks = shown.flatMap { i in
            let s = spec.series[i]
            return (data[i] ?? []).filter { !log || $0.1 > 0 }.map {
                Mark(id: "\(i)-\($0.0.timeIntervalSince1970)", series: name(s), date: $0.0, value: $0.1, kind: s.kind,
                     label: s.dataLabels ? $0.1.formatted(.number.precision(.fractionLength(s.precision ?? ($0.1 >= 100 ? 0 : 1)))) : nil)
            }
        }
        let unit = barUnit(spec, series)
        let names = series.map { name(spec.series[$0]) }, colors = series.map { color(spec, $0) }
        let (domain, ticks) = log
            ? ApexSpec.logAxis(marks.map(\.value), min: axis?.min, max: axis?.max)
            : ApexSpec.niceAxis(yDomain(axis, marks), count: first ? 4 : 3, decimals: axis?.decimals,
                                fixedMin: axis?.min != nil, fixedMax: axis?.max != nil)
        let base = log ? domain.lowerBound : 0
        let drawn = marks.filter { ApexSpec.drawable($0.value, log: log, domain: domain) }
        let frac: (Double) -> Double = { v in
            log ? Foundation.log(v / domain.lowerBound) / Foundation.log(domain.upperBound / domain.lowerBound)
                : (v - domain.lowerBound) / (domain.upperBound - domain.lowerBound)
        }
        let inside: (Mark) -> Bool = { m in (m.label?.count ?? 0) > 3 && frac(m.value) > 0.4 }
        let units = Set(series.map { spec.series[$0].unit ?? store.entity(spec.series[$0].entity).unit ?? "" })
        let x = ApexSpec.xDomain(start: start, end: end, unit: unit)
        let unitLabel = units.count == 1 ? units.first.flatMap { $0.isEmpty ? nil : $0 } : nil
        VStack(alignment: .leading, spacing: 10) {
        if let u = unitLabel { Text(u).font(.caption2).foregroundStyle(.tertiary) }
        Chart {
            ForEach(drawn) { m in
            switch m.kind {
            case "column":
                if spec.stacked {
                    BarMark(x: .value("Time", m.date, unit: unit), y: .value("Value", m.value))
                        .foregroundStyle(by: .value("Series", m.series))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                } else {
                    BarMark(x: .value("Time", m.date, unit: unit), yStart: .value("Value", base), yEnd: .value("Value", m.value))
                        .foregroundStyle(by: .value("Series", m.series))
                        .position(by: .value("Series", m.series), span: .ratio(0.85))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
                        .annotation(position: inside(m) ? .overlay : .top, alignment: .top, spacing: 2) {
                            if let l = m.label {
                                let t = Text(l).font(.system(size: 8, weight: .semibold).monospacedDigit())
                                if inside(m) {
                                    t.foregroundStyle(.white).fixedSize().rotationEffect(.degrees(-90)).frame(width: 10, height: 34)
                                } else {
                                    t.foregroundStyle(.secondary)
                                }
                            }
                        }
                }
            case "area":
                AreaMark(x: .value("Time", m.date), y: .value("Value", m.value))
                    .foregroundStyle(by: .value("Series", m.series))
                    .opacity(0.35)
            default:
                LineMark(x: .value("Time", m.date, unit: unit), y: .value("Value", m.value))
                    .foregroundStyle(by: .value("Series", m.series))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                PointMark(x: .value("Time", m.date, unit: unit), y: .value("Value", m.value))
                    .foregroundStyle(by: .value("Series", m.series))
                    .symbolSize(28)
            }
            }
            if let sel = selected, x.contains(sel) {
                RuleMark(x: .value("Time", sel, unit: unit))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        bubble(spec, series: shown, at: sel, unit: unit)
                    }
            }
        }
        .chartForegroundStyleScale(domain: names, range: colors)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onTapGesture { p in
                        guard let plot = proxy.plotFrame else { return }
                        let px = p.x - geo[plot].origin.x
                        guard px >= 0, px <= geo[plot].width, let d: Date = proxy.value(atX: px) else { selected = nil; return }
                        let b = Self.floor(d, unit)
                        selected = selected == b ? nil : b
                    }
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: x)
        .chartYScale(domain: domain, type: log ? .log : .linear)
        .chartYAxis {
            AxisMarks(position: .leading, values: ticks.values) { v in
                AxisGridLine()
                AxisValueLabel {
                    if let d = v.as(Double.self) {
                        Text(d.formatted(.number.precision(.fractionLength(ticks.decimals))))
                            .frame(width: 40, alignment: .trailing)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: unit, count: ApexSpec.xLabelStride(x, unit: unit))) { _ in
                AxisGridLine()
                AxisValueLabel(format: xFormat(unit), centered: true)
            }
        }
        .frame(height: first ? 180 : 110)
        }
        .padding(.top, first ? 0 : 8)
    }

    /// The tapped bucket's values for this panel's series.
    private func bubble(_ spec: ApexSpec, series: [Int], at d: Date, unit: Calendar.Component) -> some View {
        let lines: [(Color, String)] = series.compactMap { i in
            let s = spec.series[i]
            guard let v = data[i]?.first(where: { Self.floor($0.0, unit) == d })?.1 else { return nil }
            let u = s.unit ?? store.entity(s.entity).unit
            let text = Self.valueText(v, precision: s.precision)
            return (color(spec, i), "\(name(s)): \(text)\(u.map { " " + $0 } ?? "")")
        }
        return SelectionBubble(date: d, span: 0, lines: lines, format: xFormat(unit))
    }

    private func yDomain(_ axis: ApexSpec.Axis?, _ marks: [Mark]) -> ClosedRange<Double> {
        let vals = marks.map(\.value)
        let hasBars = marks.contains { $0.kind == "column" }
        var lo = axis?.min ?? min(vals.min() ?? 0, hasBars ? 0 : .infinity)
        var hi = axis?.max ?? (vals.max() ?? 1)
        if spec.stacked, hasBars, axis?.max == nil {
            let sums = Dictionary(grouping: marks.filter { $0.kind == "column" }, by: \.date).values.map { $0.reduce(0) { $0 + $1.value } }
            hi = max(hi, sums.max() ?? hi)
        }
        if axis?.max == nil { hi += (hi - lo) * 0.08 }
        if lo == hi { lo -= 1; hi += 1 }
        return lo...hi
    }

    /// The x unit columns occupy: the group_by step, else the statistics period.
    private func barUnit(_ spec: ApexSpec, _ series: [Int]) -> Calendar.Component {
        if let g = series.compactMap({ spec.series[$0].groupBy }).first, g.value == 1 { return g.unit }
        return Self.periodUnit(series.first.map { spec.series[$0].period })
    }

    static func periodUnit(_ period: String?) -> Calendar.Component {
        switch period ?? "hour" {
        case "day": return .day
        case "week": return .weekOfYear
        case "month": return .month
        default: return .hour
        }
    }

    private func xFormat(_ u: Calendar.Component) -> Date.FormatStyle {
        switch u {
        case .year: return .dateTime.year()
        case .month: return .dateTime.month(.abbreviated)
        case .weekOfYear, .day: return .dateTime.month(.abbreviated).day()
        default: return .dateTime.hour()
        }
    }

    static func floor(_ d: Date, _ u: Calendar.Component) -> Date { Calendar.current.dateInterval(of: u, for: d)?.start ?? d }

    private func load(_ spec: ApexSpec) async {
        let (start, end) = spec.window()
        let fetchStart = Self.floor(start, spec.series.first.flatMap(\.groupBy).map(\.unit) ?? Self.periodUnit(spec.series.first?.period))
        // One request per (period, type) pair.
        let groups = Dictionary(grouping: spec.series.indices) { "\(spec.series[$0].period)|\(spec.series[$0].statType)" }
        var out: [Int: [(Date, Double)]] = [:]
        for (_, idx) in groups {
            let s0 = spec.series[idx[0]]
            let type = s0.statType
            guard let r = try? await store.statistics(ids: Array(Set(idx.map { spec.series[$0].entity })), start: fetchStart, end: end,
                                                      period: s0.period, types: [type]) else { continue }
            for i in idx {
                let s = spec.series[i]
                let pts = (r[s.entity] ?? []).compactMap { p in p[type].map { (p.start, $0) } }.sorted { $0.0 < $1.0 }
                out[i] = s.groupBy.map { ApexSpec.group(pts, by: $0, func: s.groupFunc ?? "avg", from: fetchStart) } ?? pts
            }
        }
        data = out
        loaded = true
    }
}
