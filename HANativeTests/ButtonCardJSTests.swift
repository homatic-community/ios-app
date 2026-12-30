import Foundation
import Testing
@testable import HANative

@MainActor
@Suite(.serialized) struct ButtonCardJSTests {
    let store: HAStore

    init() {
        store = HAStore(mock: MockBackend())
        func set(_ id: String, _ state: String, _ attrs: [String: JSON] = [:]) {
            let e = store.entity(id)
            e.state = state
            e.attributes = attrs
            e.exists = true
        }
        set("input_boolean.det_room_03_flag_a", "off")
        set("input_boolean.det_room_03_flag_b", "off")
        set("input_text.det_room_03_details", #"{"smoke":false,"linkquality":80}"#)
        set("sensor.person_01_icon", "mdi:face-man")
        set("sensor.person_01_event", "Edzés", ["idopont": "18:00"])
        set("binary_sensor.person_01", "on")
        set("climate.nappali", "heat", ["hvac_action": "heating", "current_temperature": 21.46])
    }

    /// template_03-like: the entity id is built from a variable, `health` needs try/catch and JSON.parse.
    @Test func variablesEntityAndTryCatch() async throws {
        let card: JSON = [
            "type": "custom:button-card", "name": "Helyiség 03",
            "variables": [
                "detector": "room_03",
                "health": """
                [[[ const read = s => states['input_boolean.det_' + variables.detector + '_' + s]?.state;
                    if (read('flag_a') === 'on') return 'red';
                    let p; try { p = JSON.parse(states['input_text.det_' + variables.detector + '_details']?.state || ''); }
                    catch (_) { return 'orange'; }
                    return p.smoke || read('flag_b') === 'on' ? 'orange' : 'green'; ]]]
                """,
            ],
            "entity": "[[[ return 'input_boolean.det_' + variables.detector + '_flag_a'; ]]]",
            "styles": ["icon": [["color": "[[[ return ({red:'#ef5350',orange:'#ff9800',green:'#43a047'})[variables.health]; ]]]"]]],
        ]
        let r = try #require(await ButtonCardJS.resolve(card, store: store))
        #expect(r.config["entity"] == "input_boolean.det_room_03_flag_a")
        #expect(r.config["variables"]?["health"] == "green")
        #expect(r.config["styles"]?["icon"]?[0]?["color"] == "#43a047")
        #expect(r.deps.contains("input_text.det_room_03_details"))

        store.entity("input_boolean.det_room_03_flag_a").state = "on"
        let alarm = try #require(await ButtonCardJS.resolve(card, store: store))
        #expect(alarm.config["styles"]?["icon"]?[0]?["color"] == "#ef5350")

        store.entity("input_text.det_room_03_details").state = "not json"
        store.entity("input_boolean.det_room_03_flag_a").state = "off"
        let broken = try #require(await ButtonCardJS.resolve(card, store: store))
        #expect(broken.config["variables"]?["health"] == "orange")
    }

    /// The family cards: icon from another sensor, a label escaped with a regex, opacity from `entity`.
    @Test func regexLabelAndEntity() async throws {
        let card: JSON = [
            "type": "custom:button-card", "entity": "binary_sensor.person_01",
            "icon": "[[[ const i = states['sensor.person_01_icon']?.state; return i?.startsWith('mdi:') ? i : 'mdi:account'; ]]]",
            "label": """
            [[[ const e = states['sensor.person_01_event'];
                const esc = s => String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
                return '<b>' + esc(e.attributes.idopont) + '</b><br>' + esc(e.state + ' & más'); ]]]
            """,
            "styles": ["card": [["opacity": "[[[ return entity?.state === 'on' ? '1' : '0.65'; ]]]"]]],
            "tap_action": ["action": "call-service", "service": "[[[ return 'script.x' ]]]",
                           "navigation_path": "[[[ return '/d/' + entity.state ]]]"],
        ]
        let r = try #require(await ButtonCardJS.resolve(card, store: store))
        #expect(r.config["icon"] == "mdi:face-man")
        #expect(r.config["label"] == "<b>18:00</b><br>Edzés &amp; más")
        #expect(ButtonCardContent.plainText(r.config["label"]?.string ?? "") == "18:00\nEdzés & más")
        #expect(r.config["styles"]?["card"]?[0]?["opacity"] == "1")
        #expect(r.config["tap_action"]?["service"] == "[[[ return 'script.x' ]]]") // services stay as written
        #expect(r.config["tap_action"]?["navigation_path"] == "/d/on")
    }

    @Test func nestedCardsAndFailuresAreLeftAlone() async throws {
        let card: JSON = [
            "type": "custom:button-card",
            "name": "[[[ throw new Error('x') ]]]",
            "custom_fields": [
                "temp": "[[[ return states['climate.nappali'].attributes.current_temperature.toFixed(1) + ' °C' ]]]",
                "room": ["card": ["type": "custom:button-card", "name": "[[[ return 'child' ]]]"]],
            ],
        ]
        #expect(ButtonCardJS.hasTemplates(card))
        #expect(!ButtonCardJS.hasTemplates(["type": "custom:button-card", "custom_fields": ["room": ["card": ["name": "[[[ x ]]]"]]]]))
        let r = try #require(await ButtonCardJS.resolve(card, store: store))
        #expect(r.config["name"] == .null)
        #expect(r.config["custom_fields"]?["temp"] == "21.5 °C")
        #expect(r.config["custom_fields"]?["room"]?["card"]?["name"] == "[[[ return 'child' ]]]")
    }

    @Test func gridAreasBecomeColumns() {
        func cols(_ areas: String) -> [[String]]? {
            ButtonCardContent.columns(["styles": ["grid": [["grid-template-areas": .string(areas)]]]])
        }
        #expect(cols(#""room room graph" "room room graph""#) == [["room"], ["graph"]])
        #expect(cols(#""i n" "i temperature""#) == [["i"], ["n", "temperature"]])
        #expect(cols(#""i n s up stop down""#) == [["i"], ["n"], ["s"], ["up"], ["stop"], ["down"]])
        #expect(cols(#""i n up" "i s up""#) == [["i"], ["n", "s"], ["up"]])
        #expect(ButtonCardContent.columns(["styles": ["card": [["height": "40px"]]]]) == nil)
    }

    @Test func timersAndLiterals() {
        #expect(CustomButtonCard.seconds("30s") == 30)
        #expect(CustomButtonCard.seconds("500ms") == 1)
        #expect(CustomButtonCard.seconds("2m") == 120)
        #expect(CustomButtonCard.seconds(nil) == nil)
        let ids = ButtonCardJS.literalEntityIDs(["entity": "light.a", "icon": "mdi:sofa",
                                                 "name": "[[[ return states['sensor.b_c'].state ]]]"])
        #expect(ids.isSuperset(of: ["light.a", "sensor.b_c"]))
    }
}
