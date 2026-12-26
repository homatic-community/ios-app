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
}
