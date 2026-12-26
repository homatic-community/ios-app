import SwiftUI

/// weather-forecast card: current condition + temperature (today's high / low under it), then a row of forecast slots
/// (`forecast_type` daily / hourly / twice_daily, `forecast_slots`, default 5). `show_current` / `show_forecast` like HA.
struct WeatherCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @State private var forecast = ForecastModel()

    var body: some View {
        let id = config["entity"]?.string ?? ""
        let e = store.entity(id)
        let type = Self.forecastType(config, entity: e)
        let showCurrent = config["show_current"]?.bool != false
        let showForecast = config["show_forecast"]?.bool != false && !e.isUnavailable
        let slots = Array(forecast.items.prefix(max(1, config["forecast_slots"]?.int ?? 5)))
        let unit = e.attributes["temperature_unit"]?.string ?? "°C"
        VStack(alignment: .leading, spacing: 14) {
            if showCurrent { current(e, unit: unit, today: type == "hourly" || e.isUnavailable ? nil : forecast.items.first) }
            if showForecast, !slots.isEmpty {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(slots.enumerated()), id: \.offset) { _, f in
                        slot(f, type: type).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .card()
        .lovelaceActions(config, entityID: id)
        .task(id: "\(store.epoch)|\(id)|\(type)|\(e.isUnavailable)") {
            guard !e.isUnavailable else { forecast.cancel(store: store); return }
            await forecast.subscribe(entity: id, type: type, store: store)
        }
        .onDisappear { forecast.cancel(store: store) }
    }

    private func current(_ e: EntityModel, unit: String, today: JSON?) -> some View {
        HStack(spacing: 12) {
            WeatherSymbol(name: e.isUnavailable ? "cloud.fill" : Self.symbol(e.state, night: isNight), size: 38)
                .opacity(e.isUnavailable ? 0.35 : 1)
                .frame(width: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.isUnavailable ? Format.stateText(e) : Format.stateWord(e.state)).font(Typo.cardTitle).lineLimit(1)
                Text(config["name"]?.string ?? e.name).font(Typo.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if let t = e.attributes["temperature"]?.double {
                    Text(verbatim: "\(Self.number(t)) \(unit)").font(Typo.bigValue).contentTransition(.numericText())
                }
                if let line = secondLine(e, unit: unit, today: today) {
                    Text(verbatim: line).font(Typo.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    /// `secondary_info_attribute` if set, otherwise today's high / low like HA ("5.4 °C / -3.3 °C").
    private func secondLine(_ e: EntityModel, unit: String, today: JSON?) -> String? {
        if let attr = config["secondary_info_attribute"]?.string, let v = e.attributes[attr] {
            if let n = v.double { return Self.number(n) + (Self.units[attr].map { " " + (e.attributes[$0]?.string ?? Self.defaultUnit(attr)) } ?? "") }
            return v.string
        }
        guard let hi = today?["temperature"]?.double else { return nil }
        guard let lo = today?["templow"]?.double else { return "\(Self.number(hi)) \(unit)" }
        return "\(Self.number(hi)) \(unit) / \(Self.number(lo)) \(unit)"
    }

    private func slot(_ f: JSON, type: String) -> some View {
        let date = f["datetime"]?.string.flatMap(Self.parse)
        let night = f["is_daytime"]?.bool == false
        let rain = f["precipitation_probability"]?.double ?? 0
        return VStack(spacing: 5) {
            Text(verbatim: date.map { Self.label($0, type: type, night: night) } ?? "")
                .font(Typo.caption).foregroundStyle(.secondary).lineLimit(1)
            WeatherSymbol(name: Self.symbol(f["condition"]?.string ?? "", night: night), size: 22)
                .frame(height: 26)
            // Rain chance under the icon (like iOS Weather), only when it's worth noticing.
            Text(verbatim: rain >= 30 ? "\(Int(rain.rounded())) %" : " ")
                .font(.system(.caption2, design: .rounded, weight: .semibold)).foregroundStyle(.cyan)
            if let t = f["temperature"]?.double {
                Text(verbatim: "\(Self.number(t))°").font(Typo.tileValue)
            }
            if let lo = f["templow"]?.double {
                Text(verbatim: "\(Self.number(lo))°").font(Typo.tileValue).foregroundStyle(.secondary)
            }
        }
    }

    /// The sun is down: clear / partly cloudy get their night symbols (HA does the same with sun.sun).
    private var isNight: Bool { store.entity("sun.sun").state == "below_horizon" }

    /// The configured type if the entity supports it, otherwise the first supported one (features: 1 daily, 2 hourly, 4 twice daily).
    static func forecastType(_ config: JSON, entity e: EntityModel) -> String {
        let wanted = config["forecast_type"]?.string ?? "daily"
        guard let features = e.attributes["supported_features"]?.int, features & 7 != 0 else { return wanted }
        let bits = ["daily": 1, "hourly": 2, "twice_daily": 4]
        if let b = bits[wanted], features & b != 0 { return wanted }
        return ["daily", "hourly", "twice_daily"].first { features & bits[$0]! != 0 } ?? wanted
    }

    /// One decimal at most, no trailing ".0" noise ("5.4", "7", "-3.3").
    static func number(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...1))) }

    private static let units = ["humidity": "", "pressure": "pressure_unit", "wind_speed": "wind_speed_unit", "visibility": "visibility_unit",
                                "dew_point": "temperature_unit", "apparent_temperature": "temperature_unit"]
    private static func defaultUnit(_ attr: String) -> String {
        switch attr {
        case "humidity": return "%"
        case "pressure": return "hPa"
        case "wind_speed": return "km/h"
        case "visibility": return "km"
        default: return "°C"
        }
    }

    static func parse(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    /// Daily: weekday ("Szo"); twice daily: weekday, the night slot with a moon; hourly: "14:00".
    static func label(_ d: Date, type: String, night: Bool) -> String {
        if type == "hourly" { return d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()) }
        let day = d.formatted(.dateTime.weekday(.abbreviated))
        return type == "twice_daily" && night ? day + " ☾" : day
    }

    static func symbol(_ s: String, night: Bool = false) -> String {
        switch s {
        case "sunny": return night ? "moon.stars.fill" : "sun.max.fill"
        case "clear-night": return "moon.stars.fill"
        case "partlycloudy": return night ? "cloud.moon.fill" : "cloud.sun.fill"
        case "cloudy": return "cloud.fill"
        case "rainy": return "cloud.rain.fill"
        case "pouring": return "cloud.heavyrain.fill"
        case "snowy": return "cloud.snow.fill"
        case "snowy-rainy": return "cloud.sleet.fill"
        case "hail": return "cloud.hail.fill"
        case "fog": return "cloud.fog.fill"
        case "lightning": return "cloud.bolt.fill"
        case "lightning-rainy": return "cloud.bolt.rain.fill"
        case "windy", "windy-variant": return "wind"
        case "exceptional": return "exclamationmark.triangle.fill"
        default: return "cloud.sun.fill"
        }
    }
}

/// A weather SF symbol in palette colours: multicolor draws clouds and the moon white, which vanish on a light card.
struct WeatherSymbol: View {
    let name: String
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let (primary, secondary) = colors
        Image(systemName: name)
            .symbolRenderingMode(.palette)
            .foregroundStyle(primary, secondary)
            .font(.system(size: size))
    }

    private var colors: (Color, Color) {
        let cloud = scheme == .dark ? Color.white : Color(white: 0.68)
        let moon = scheme == .dark ? Color(white: 0.92) : Color(white: 0.55)
        let sun = Color.yellow
        let water = Color.cyan
        switch name {
        case "sun.max.fill": return (sun, sun)
        case "moon.stars.fill": return (moon, sun)
        case "cloud.sun.fill", "cloud.bolt.fill", "cloud.bolt.rain.fill": return (cloud, sun)
        case "cloud.moon.fill": return (cloud, moon)
        case "exclamationmark.triangle.fill": return (.orange, .orange)
        default:
            return name.hasPrefix("cloud.") && name != "cloud.fill" && name != "cloud.fog.fill" ? (cloud, water) : (cloud, cloud)
        }
    }
}

/// The card's `weather/subscribe_forecast` subscription (HA pushes the forecast on subscribe and whenever it changes).
@Observable
@MainActor
final class ForecastModel {
    var items: [JSON] = []
    @ObservationIgnored private var subscription: Int?
    @ObservationIgnored private var key = ""

    func subscribe(entity: String, type: String, store: HAStore) async {
        let k = entity + "|" + type
        if k != key { items = [] }
        cancel(store: store)
        key = k
        guard entity.hasPrefix("weather.") else { return }
        let msg: JSON = ["type": "weather/subscribe_forecast", "entity_id": .string(entity), "forecast_type": .string(type)]
        let id = try? await store.connection.subscribe(msg) { [weak self] ev in
            guard let self, self.key == k else { return }
            self.items = ev["forecast"]?.array ?? []
        }
        guard key == k else { if let id { store.connection.unsubscribe(id) }; return }
        subscription = id
    }

    func cancel(store: HAStore) {
        if let s = subscription { store.connection.unsubscribe(s) }
        subscription = nil
    }
}
