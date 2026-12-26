import Foundation
import Testing
@testable import HANative

/// weather-forecast card: which forecast type it subscribes to, symbols, and the trend-graph tile feature filter.
@MainActor
@Suite struct WeatherCardTests {
    private func weather(features: Int?) -> EntityModel {
        let e = EntityModel(id: "weather.x")
        e.state = "sunny"
        if let features { e.attributes["supported_features"] = .number(Double(features)) }
        return e
    }

    @Test func forecastTypeFallsBackToSupported() {
        #expect(WeatherCard.forecastType([:], entity: weather(features: 1)) == "daily")
        #expect(WeatherCard.forecastType(["forecast_type": "twice_daily"], entity: weather(features: 1)) == "daily")
        #expect(WeatherCard.forecastType(["forecast_type": "daily"], entity: weather(features: 2)) == "hourly")
        #expect(WeatherCard.forecastType(["forecast_type": "hourly"], entity: weather(features: 3)) == "hourly")
        // Unknown support (no attribute / 0): trust the config.
        #expect(WeatherCard.forecastType(["forecast_type": "hourly"], entity: weather(features: nil)) == "hourly")
        #expect(WeatherCard.forecastType(["forecast_type": "twice_daily"], entity: weather(features: 0)) == "twice_daily")
    }

    @Test func nightSymbols() {
        #expect(WeatherCard.symbol("sunny") == "sun.max.fill")
        #expect(WeatherCard.symbol("sunny", night: true) == "moon.stars.fill")
        #expect(WeatherCard.symbol("partlycloudy", night: true) == "cloud.moon.fill")
        #expect(WeatherCard.symbol("clear-night") == "moon.stars.fill")
        #expect(WeatherCard.symbol("rainy", night: true) == "cloud.rain.fill")
        #expect(WeatherCard.symbol("something-new") == "cloud.sun.fill")
    }

    @Test func forecastDates() {
        #expect(WeatherCard.parse("2026-12-26T06:00:00+00:00") != nil)
        #expect(WeatherCard.parse("2026-12-26T06:00:00.123+00:00") != nil)
        #expect(WeatherCard.parse("tomorrow") == nil)
    }

    @Test func trendGraphOnlyForNumericSensors() {
        let config: JSON = ["features": [["type": "trend-graph"]]]
        let temp = EntityModel(id: "sensor.kint")
        temp.state = "-1.6"
        temp.attributes["unit_of_measurement"] = "°C"
        #expect(TileFeatures.list(config, entity: temp).map { $0["type"]?.string } == ["trend-graph"])
        let text = EntityModel(id: "sensor.mode")
        text.state = "Auto"
        #expect(TileFeatures.list(config, entity: text).isEmpty)
        let light = EntityModel(id: "light.x")
        light.state = "on"
        #expect(TileFeatures.list(config, entity: light).isEmpty)
    }

    @Test func compassAndUV() {
        #expect(WeatherDetailsGrid.compass(0) == WeatherDetailsGrid.compass(360))
        #expect(WeatherDetailsGrid.compass(44) == WeatherDetailsGrid.compass(46))
        #expect(WeatherDetailsGrid.compass(44) != WeatherDetailsGrid.compass(0))
        #expect(WeatherDetailsGrid.compass(-90) == WeatherDetailsGrid.compass(270))
        #expect(WeatherDetailsGrid.uvLevel(1) != WeatherDetailsGrid.uvLevel(7))
        #expect(WeatherDetailsGrid.uvLevel(11) == WeatherDetailsGrid.uvLevel(14))
    }

    /// Chart labels every 6 hours on the clock, never within 1.5 h of either edge.
    @Test func temperatureChartTicks() {
        let now = Date.current
        let ticks = WeatherTemperatureChart.ticks(now: now)
        #expect(!ticks.isEmpty && ticks.count <= 4)
        for t in ticks {
            #expect(Calendar.current.component(.hour, from: t) % 6 == 0 && Calendar.current.component(.minute, from: t) == 0)
            #expect(now.timeIntervalSince(t) > 5400 && t.timeIntervalSince(now.addingTimeInterval(-86400)) > 5400)
        }
    }

    @Test func supportedForecastTypes() {
        #expect(WeatherMoreInfoSections.supportedTypes(weather(features: 3)) == ["daily", "hourly"])
        #expect(WeatherMoreInfoSections.supportedTypes(weather(features: 4)) == ["twice_daily"])
        #expect(WeatherMoreInfoSections.supportedTypes(weather(features: nil)) == ["daily"])
        #expect(WeatherMoreInfoSections.supportedTypes(weather(features: 0)) == ["daily"])
    }
}
