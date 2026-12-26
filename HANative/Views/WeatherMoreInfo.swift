import SwiftUI
import Charts

/// More-info header for a weather entity: big symbol, temperature, feels-like and today's high / low.
struct WeatherMoreInfoHeader: View {
    let entity: EntityModel
    let today: JSON?
    @Environment(HAStore.self) private var store

    var body: some View {
        let e = entity
        let night = store.entity("sun.sun").state == "below_horizon"
        VStack(spacing: 6) {
            WeatherSymbol(name: e.isUnavailable ? "cloud.fill" : WeatherCard.symbol(e.state, night: night), size: 64)
                .opacity(e.isUnavailable ? 0.35 : 1)
                .frame(height: 72)
            if let t = e.attributes["temperature"]?.double {
                Text(verbatim: "\(WeatherCard.number(t))°")
                    .font(.system(size: 56, weight: .light, design: .rounded))
                    .contentTransition(.numericText())
            }
            Text(e.isUnavailable ? Format.stateText(e) : Format.stateWord(e.state)).font(.title3.weight(.semibold))
            HStack(spacing: 10) {
                if let hi = today?["temperature"]?.double {
                    Label { Text(verbatim: "\(WeatherCard.number(hi))°") } icon: { Image(systemName: "arrow.up") }
                }
                if let lo = today?["templow"]?.double {
                    Label { Text(verbatim: "\(WeatherCard.number(lo))°") } icon: { Image(systemName: "arrow.down") }
                }
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
            .labelStyle(TightLabel())
            Text("Last changed: \(Format.relative(e.lastChanged))").font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) { configuration.icon.imageScale(.small); configuration.title }
    }
}

/// More-info body for a weather entity: forecast (type picker), the last 24 hours of temperature, and the details grid.
struct WeatherMoreInfoSections: View {
    let entity: EntityModel
    let forecast: ForecastModel
    @Binding var type: String
    @Environment(HAStore.self) private var store

    var body: some View {
        let e = entity
        let types = Self.supportedTypes(e)
        if !e.isUnavailable {
            Section {
                if types.count > 1 {
                    Picker("Forecast", selection: $type) {
                        ForEach(types, id: \.self) { t in Text(Self.typeName(t)).tag(t) }
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                }
                if forecast.items.isEmpty {
                    Text("Loading…").font(.footnote).foregroundStyle(.secondary)
                } else if type == "hourly" {
                    HourlyStrip(items: Array(forecast.items.prefix(24)))
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                } else {
                    let days = Array(forecast.items.prefix(type == "twice_daily" ? 14 : 10))
                    let lo = days.compactMap { $0["templow"]?.double ?? $0["temperature"]?.double }.min() ?? 0
                    let hi = days.compactMap { $0["temperature"]?.double }.max() ?? 1
                    ForEach(Array(days.enumerated()), id: \.offset) { i, f in
                        DayRow(item: f, first: i == 0, twiceDaily: type == "twice_daily", range: lo...max(hi, lo + 1))
                    }
                }
            } header: {
                Text("Forecast")
            }
            Section("Temperature (24 hours)") {
                WeatherTemperatureChart(entityID: e.id).padding(.vertical, 4)
            }
            Section("Details") {
                WeatherDetailsGrid(entity: e)
                    .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
            }
        }
    }

    /// Forecast types the entity supports (features: 1 daily, 2 hourly, 4 twice daily); unknown → daily.
    static func supportedTypes(_ e: EntityModel) -> [String] {
        let f = e.attributes["supported_features"]?.int ?? 1
        let all = [("daily", 1), ("hourly", 2), ("twice_daily", 4)].filter { f & $0.1 != 0 }.map(\.0)
        return all.isEmpty ? ["daily"] : all
    }

    static func typeName(_ t: String) -> String {
        switch t {
        case "hourly": return String(localized: "Hourly")
        case "twice_daily": return String(localized: "Twice daily")
        default: return String(localized: "Daily")
        }
    }
}

/// One day: weekday, symbol (+ rain chance), low, a range bar against the whole week, high.
private struct DayRow: View {
    let item: JSON
    let first: Bool
    let twiceDaily: Bool
    let range: ClosedRange<Double>

    var body: some View {
        let night = item["is_daytime"]?.bool == false
        let date = item["datetime"]?.string.flatMap(WeatherCard.parse)
        let hi = item["temperature"]?.double
        let lo = item["templow"]?.double
        let rain = item["precipitation_probability"]?.double ?? 0
        HStack(spacing: 10) {
            Text(label(date, night: night)).font(.body.weight(first ? .semibold : .regular))
                .frame(width: twiceDaily ? 84 : 56, alignment: .leading)
                .lineLimit(1)
            VStack(spacing: 0) {
                WeatherSymbol(name: WeatherCard.symbol(item["condition"]?.string ?? "", night: night), size: 20)
                    .frame(height: 22)
                if rain >= 30 {
                    Text(verbatim: "\(Int(rain.rounded())) %")
                        .font(.system(.caption2, design: .rounded, weight: .semibold)).foregroundStyle(.cyan)
                }
            }
            .frame(width: 38)
            Text(verbatim: lo.map { "\(WeatherCard.number($0))°" } ?? "")
                .foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
            RangeBar(low: lo ?? hi ?? 0, high: hi ?? lo ?? 0, range: range).frame(height: 5)
            Text(verbatim: hi.map { "\(WeatherCard.number($0))°" } ?? "").frame(width: 44, alignment: .trailing)
        }
        .font(.body.monospacedDigit())
        .padding(.vertical, 2)
    }

    private func label(_ d: Date?, night: Bool) -> String {
        guard let d else { return "" }
        let day = first && Calendar.current.isDate(d, inSameDayAs: .current) ? String(localized: "Today")
            : d.formatted(.dateTime.weekday(.abbreviated))
        return twiceDaily && night ? day + " · " + String(localized: "Night") : day
    }
}

/// Apple Weather style low–high bar: a track for the whole week, the day's span coloured by temperature.
struct RangeBar: View {
    let low: Double
    let high: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { geo in
            let span = range.upperBound - range.lowerBound
            let x0 = (min(low, high) - range.lowerBound) / span
            let x1 = (max(low, high) - range.lowerBound) / span
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(colors: [Self.color(min(low, high)), Self.color(max(low, high))],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(geo.size.width * (x1 - x0), geo.size.height))
                        .offset(x: geo.size.width * x0)
                }
        }
    }

    /// Cold blue → mild green / yellow → hot orange / red (°C), interpolated between stops.
    static func color(_ t: Double) -> Color {
        let stops: [(Double, (Double, Double, Double))] = [
            (-10, (0.40, 0.40, 1.00)), (0, (0.30, 0.70, 1.00)), (8, (0.30, 0.85, 0.75)), (15, (0.60, 0.88, 0.30)),
            (22, (1.00, 0.80, 0.20)), (28, (1.00, 0.55, 0.15)), (35, (1.00, 0.30, 0.20)),
        ]
        guard t > stops[0].0 else { let c = stops[0].1; return Color(red: c.0, green: c.1, blue: c.2) }
        for (a, b) in zip(stops, stops.dropFirst()) where t <= b.0 {
            let k = (t - a.0) / (b.0 - a.0)
            return Color(red: a.1.0 + (b.1.0 - a.1.0) * k, green: a.1.1 + (b.1.1 - a.1.1) * k, blue: a.1.2 + (b.1.2 - a.1.2) * k)
        }
        let c = stops[stops.count - 1].1
        return Color(red: c.0, green: c.1, blue: c.2)
    }
}

/// Next hours side by side: time, symbol, rain chance, temperature.
private struct HourlyStrip: View {
    let items: [JSON]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, f in
                    let date = f["datetime"]?.string.flatMap(WeatherCard.parse)
                    let rain = f["precipitation_probability"]?.double ?? 0
                    VStack(spacing: 6) {
                        Text(i == 0 ? String(localized: "Now") : date.map { WeatherCard.label($0, type: "hourly", night: false) } ?? "")
                            .font(.caption.weight(i == 0 ? .semibold : .regular)).foregroundStyle(.secondary)
                        WeatherSymbol(name: WeatherCard.symbol(f["condition"]?.string ?? "", night: f["is_daytime"]?.bool == false),
                                      size: 22)
                            .frame(height: 26)
                        Text(verbatim: rain >= 30 ? "\(Int(rain.rounded())) %" : " ")
                            .font(.system(.caption2, design: .rounded, weight: .semibold)).foregroundStyle(.cyan)
                        Text(verbatim: f["temperature"]?.double.map { "\(WeatherCard.number($0))°" } ?? "")
                            .font(.callout.weight(.medium).monospacedDigit())
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

/// The weather entity's `temperature` attribute over the last 24 hours (with a template weather fed by a local
/// sensor this is that sensor's curve).
struct WeatherTemperatureChart: View {
    let entityID: String
    @Environment(HAStore.self) private var store
    @State private var points: [(Date, Double)] = []

    var body: some View {
        let lo = points.map(\.1).min() ?? 0, hi = points.map(\.1).max() ?? 1
        let pad = max((hi - lo) * 0.15, 0.5)
        Chart(points.indices, id: \.self) { i in
            AreaMark(x: .value("Time", points[i].0), yStart: .value("Min", lo - pad), yEnd: .value("Temperature", points[i].1))
                .foregroundStyle(LinearGradient(colors: [Theme.accent.opacity(0.3), Theme.accent.opacity(0.02)],
                                                startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Time", points[i].0), y: .value("Temperature", points[i].1))
                .foregroundStyle(Theme.accent)
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .chartYScale(domain: (lo - pad)...(hi + pad))
        .chartXScale(domain: Date.current.addingTimeInterval(-24 * 3600)...Date.current)
        .chartXAxis {
            AxisMarks(values: Self.ticks()) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine()
                AxisValueLabel { if let d = v.as(Double.self) { Text(verbatim: "\(WeatherCard.number(d))°") } }
            }
        }
        .frame(height: 150)
        .task(id: store.epoch) { await load() }
    }

    /// Every 6 hours on the clock, but not right at the edges (the label would be cut off).
    static func ticks(now: Date = .current) -> [Date] {
        let start = now.addingTimeInterval(-24 * 3600)
        let cal = Calendar.current
        guard var t = cal.nextDate(after: start, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) else { return [] }
        var out: [Date] = []
        while t < now {
            if cal.component(.hour, from: t) % 6 == 0, t.timeIntervalSince(start) > 5400, now.timeIntervalSince(t) > 5400 { out.append(t) }
            t.addTimeInterval(3600)
        }
        return out
    }

    private func load() async {
        let end = Date.current, start = end.addingTimeInterval(-24 * 3600)
        guard let h = try? await store.historyWithAttributes(entityID: entityID, start: start, end: end) else { return }
        let raw = h.compactMap { p in p.2["temperature"]?.double.map { (p.0, $0) } }
        points = HistoryChart.smooth(raw, start: start, end: end, buckets: 96)
    }
}

/// Current conditions as small tiles (only the ones the entity has).
struct WeatherDetailsGrid: View {
    let entity: EntityModel

    private struct Item: Identifiable {
        let id: String, title: String, icon: String, value: String, note: String?
        var arrow: Double?
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(items) { it in
                VStack(alignment: .leading, spacing: 6) {
                    Label(it.title, systemImage: it.icon).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(verbatim: it.value).font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let a = it.arrow {
                            // Bearing is where the wind comes from; the arrow points where it blows.
                            Image(systemName: "location.north.fill").rotationEffect(.degrees(a + 180))
                                .foregroundStyle(Theme.accent).imageScale(.small)
                        }
                    }
                    if let n = it.note { Text(verbatim: n).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private var items: [Item] {
        let a = entity.attributes
        func n(_ k: String) -> Double? { a[k]?.double }
        func u(_ k: String, _ d: String) -> String { a[k]?.string ?? d }
        let tu = u("temperature_unit", "°C")
        var out: [Item] = []
        if let w = n("wind_speed") {
            let gust = n("wind_gust_speed").map { String(localized: "Gusts \(WeatherCard.number($0)) \(u("wind_speed_unit", "km/h"))") }
            let dir = n("wind_bearing").map(Self.compass)
            out.append(Item(id: "wind", title: String(localized: "Wind"), icon: "wind",
                            value: "\(WeatherCard.number(w)) \(u("wind_speed_unit", "km/h"))",
                            note: [dir, gust].compactMap { $0 }.joined(separator: " · ").nilIfEmpty, arrow: n("wind_bearing")))
        }
        if let h = n("humidity") {
            out.append(Item(id: "hum", title: String(localized: "Humidity"), icon: "humidity",
                            value: "\(Int(h.rounded())) %", note: n("dew_point").map { String(localized: "Dew point \(WeatherCard.number($0)) \(tu)") }))
        }
        if let p = n("pressure") {
            out.append(Item(id: "press", title: String(localized: "Pressure"), icon: "gauge.with.dots.needle.33percent",
                            value: "\(Int(p.rounded())) \(u("pressure_unit", "hPa"))", note: nil))
        }
        if let f = n("apparent_temperature") {
            out.append(Item(id: "feels", title: String(localized: "Feels like"), icon: "thermometer.medium",
                            value: "\(WeatherCard.number(f)) \(tu)", note: nil))
        }
        if let v = n("visibility") {
            out.append(Item(id: "vis", title: String(localized: "Visibility"), icon: "eye",
                            value: "\(WeatherCard.number(v)) \(u("visibility_unit", "km"))", note: nil))
        }
        if let uv = n("uv_index") {
            out.append(Item(id: "uv", title: String(localized: "UV index"), icon: "sun.max",
                            value: WeatherCard.number(uv), note: Self.uvLevel(uv)))
        }
        if let c = n("cloud_coverage") {
            out.append(Item(id: "cloud", title: String(localized: "Cloud coverage"), icon: "cloud",
                            value: "\(Int(c.rounded())) %", note: nil))
        }
        return out
    }

    /// 16-point compass from a bearing in degrees.
    static func compass(_ deg: Double) -> String {
        let names = [String(localized: "compass.n", defaultValue: "N"), String(localized: "compass.ne", defaultValue: "NE"),
                     String(localized: "compass.e", defaultValue: "E"), String(localized: "compass.se", defaultValue: "SE"),
                     String(localized: "compass.s", defaultValue: "S"), String(localized: "compass.sw", defaultValue: "SW"),
                     String(localized: "compass.w", defaultValue: "W"), String(localized: "compass.nw", defaultValue: "NW")]
        let i = Int(((deg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 45).rounded()) % 8
        return names[i]
    }

    static func uvLevel(_ uv: Double) -> String {
        switch uv {
        case ..<3: return String(localized: "uv.low", defaultValue: "Low")
        case ..<6: return String(localized: "uv.moderate", defaultValue: "Moderate")
        case ..<8: return String(localized: "uv.high", defaultValue: "High")
        case ..<11: return String(localized: "uv.very_high", defaultValue: "Very high")
        default: return String(localized: "uv.extreme", defaultValue: "Extreme")
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
