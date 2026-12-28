import Foundation
import Testing
@testable import HANative

/// What a card nothing can draw is shown as: the entities its config names, and the native card for one.
@MainActor
@Suite struct CardFallbackTests {
    let known: Set<String> = ["climate.nappali", "light.nappali", "media_player.nappali", "switch.kavefozo",
                              "sensor.nappali_homerseklet"]

    @Test func mainEntityFirstThenNestedInOrderWithNames() {
        let config: JSON = ["type": "custom:room-card", "sensor": "sensor.nappali_homerseklet", "entity": "climate.nappali",
                            "entities": [["entity": "light.nappali", "name": "Mennyezeti"], "media_player.nappali"]]
        let found = CardFallback.entities(in: config) { known.contains($0) }
        #expect(found.map(\.id) == ["climate.nappali", "light.nappali", "media_player.nappali", "sensor.nappali_homerseklet"])
        #expect(found[1].name == "Mennyezeti")
    }

    @Test func skipsActionTargetsServicesAndUnknownIds() {
        let config: JSON = ["type": "custom:x", "entities": [
            ["entity": "light.nappali", "tap_action": ["action": "perform-action", "perform_action": "switch.turn_on",
                                                       "target": ["entity_id": "switch.kavefozo"]]],
            "sensor.nincs_ilyen", "mdi:home", "light.turn_on",
        ]]
        #expect(CardFallback.entities(in: config) { known.contains($0) }.map(\.id) == ["light.nappali"])
    }

    @Test func nativeCardByDomain() {
        func type(_ id: String, _ state: String, _ attrs: [String: JSON] = [:], config: JSON = [:]) -> String? {
            let e = EntityModel(id: id)
            e.state = state
            e.attributes = attrs
            return CardFallback.nativeCard(id, name: nil, config: config, entity: e)["type"]?.string
        }
        #expect(type("climate.x", "heat") == "thermostat")
        #expect(type("weather.x", "sunny") == "weather-forecast")
        #expect(type("sensor.x", "48", ["unit_of_measurement": "%"]) == "gauge")
        #expect(type("sensor.x", "1250", ["unit_of_measurement": "W"]) == "sensor")
        #expect(type("sensor.x", "1250", ["unit_of_measurement": "W"], config: ["max": 3000]) == "gauge")
        #expect(type("sensor.x", "on") == "tile")
        #expect(type("vacuum.x", "docked") == "tile")
    }

    @Test func title() {
        #expect(CardFallback.title("custom:simple-thermostat") == "Simple Thermostat")
        #expect(CardFallback.title("custom:navbar-card") == "Navbar")
    }
}
