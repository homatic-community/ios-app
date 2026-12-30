import Foundation
import Testing
@testable import HANative

@Suite struct ButtonCardTemplatesTests {
    private let templates: [String: JSON] = [
        "base": ["show_state": true, "color_type": "card", "styles": ["card": [["height": "80px"]]],
                 "state": [["id": "on", "value": "on", "color": "orange"], ["value": "off", "color": "grey"]]],
        "smoke": ["template": "base", "icon": "mdi:smoke-detector",
                  "state": [["id": "on", "icon": "mdi:smoke-detector-alert"]]],
        "loop": ["template": "loop", "name": "x"],
    ]

    @Test func cardKeysWinAndTemplatesNest() {
        let card: JSON = ["type": "custom:button-card", "template": "smoke", "entity": "binary_sensor.iroda", "show_state": false]
        let r = ButtonCardTemplates.apply(card, templates: templates)
        #expect(r["entity"] == "binary_sensor.iroda")
        #expect(r["icon"] == "mdi:smoke-detector")
        #expect(r["color_type"] == "card")
        #expect(r["show_state"] == false)
        #expect(r["template"] == nil)
    }

    @Test func statesMergeByIdAndAppendTheRest() {
        let card: JSON = ["type": "custom:button-card", "template": "smoke",
                          "state": [["id": "on", "name": "Füst!"], ["value": "unavailable", "color": "red"]]]
        let s = ButtonCardTemplates.apply(card, templates: templates)["state"]?.array ?? []
        #expect(s.count == 3)
        #expect(s[0] == ["id": "on", "value": "on", "color": "orange", "icon": "mdi:smoke-detector-alert", "name": "Füst!"])
        #expect(s[1]["value"] == "off")
        #expect(s[2]["value"] == "unavailable")
    }

    @Test func listsConcatenateAndTemplateListsApplyInOrder() {
        let t: [String: JSON] = ["a": ["name": "A", "styles": ["card": [["height": "80px"]]]], "b": ["name": "B"]]
        let card: JSON = ["type": "custom:button-card", "template": ["a", "b"], "styles": ["card": [["color": "red"]]]]
        let r = ButtonCardTemplates.apply(card, templates: t)
        #expect(r["name"] == "B")
        #expect(r["styles"]?["card"] == [["height": "80px"], ["color": "red"]])
    }

    @Test func missingTemplatesAndCyclesDoNotBreak() {
        let r = ButtonCardTemplates.apply(["type": "custom:button-card", "template": ["nope", "loop"], "entity": "light.x"],
                                          templates: templates)
        #expect(r["entity"] == "light.x")
        #expect(r["name"] == "x")
    }

    @Test func expandsNestedCardsAcrossTheDashboard() {
        let dash: JSON = [
            "button_card_templates": .object(templates),
            "views": [["cards": [["type": "vertical-stack", "cards": [
                ["type": "custom:button-card", "template": "smoke", "entity": "binary_sensor.boti"],
                ["type": "tile", "template": "smoke", "entity": "light.x"],
            ]]]]],
        ]
        let cards = ButtonCardTemplates.expand(dash)["views"]?[0]?["cards"]?[0]?["cards"]
        #expect(cards?[0]?["icon"] == "mdi:smoke-detector")
        #expect(cards?[1]?["icon"] == nil)
        #expect(ButtonCardTemplates.expand(["views": []]) == ["views": []])
    }
}
