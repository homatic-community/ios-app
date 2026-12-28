import Foundation
import SwiftUI
import Testing
@testable import HANative

/// The scheme runs the tests in Hungarian (hu_HU): expected texts are the app's Hungarian ones.
@Suite struct FormatStateTextTests {
    @Test func unavailableAndUnknown() {
        #expect(Format.stateText(entity("light.x", "unavailable")) == "Nem elérhető")
        #expect(Format.stateText(entity("light.x", "unknown")) == String(localized: "Unknown"))
    }

    @Test func binarySensorByDeviceClass() {
        #expect(Format.stateText(entity("binary_sensor.d", "on", ["device_class": "door"])) == "Nyitva")
        #expect(Format.stateText(entity("binary_sensor.d", "off", ["device_class": "window"])) == "Zárva")
        #expect(Format.stateText(entity("binary_sensor.m", "on", ["device_class": "motion"])) == "Észlelve")
        #expect(Format.stateText(entity("binary_sensor.m", "off", ["device_class": "occupancy"])) == "Nincs észlelés")
        #expect(Format.stateText(entity("binary_sensor.b", "on", ["device_class": "battery"])) == String(localized: "Low"))
        #expect(Format.stateText(entity("binary_sensor.x", "on")) == String(localized: "On"))
        #expect(Format.stateText(entity("binary_sensor.x", "off")) == String(localized: "Off"))
    }

    @Test func numbersWithUnitsAndPrecision() {
        #expect(Format.stateText(entity("sensor.t", "21.5", ["unit_of_measurement": "°C"])) == "21.5 °C") // raw kept
        #expect(Format.stateText(entity("sensor.h", "48", ["unit_of_measurement": "%"])) == "48%")
        #expect(Format.stateText(entity("sensor.n", "7")) == "7")
        #expect(Format.stateText(entity("sensor.t", "21.456", ["unit_of_measurement": "°C"], precision: 1)) == "21,5 °C")
        #expect(Format.stateText(entity("input_number.n", "3")) == "3")
        // a number in a non-numeric domain is a word
        #expect(Format.stateText(entity("input_select.s", "3")) == "3")
    }

    @Test func overrideState() {
        let e = entity("light.x", "on")
        #expect(Format.stateText(e, state: "off") == "Ki")
    }

    @Test func timestampSensorIsRelative() {
        let e = entity("sensor.ts", "2026-12-01T09:36:00Z", ["device_class": "timestamp"])
        #expect(Format.stateText(e) == Format.relative(date("2026-12-01T09:36:00Z")))
        #expect(Format.stateText(e) != e.state)
    }

    /// Scenes, buttons, events…: their state is the last activation, shown as a relative time like in HA – also with
    /// HA's microseconds.
    @Test func timestampDomainsAreRelative() {
        let scene = entity("scene.mozi", "2026-12-01T09:35:59.123456+00:00", [:])
        #expect(Format.stateText(scene) == Format.relative(date("2026-12-01T09:36:00Z")))
        #expect(Format.stateText(entity("button.b", "2026-12-01T09:36:00+00:00", [:])) == Format.relative(date("2026-12-01T09:36:00Z")))
        #expect(Format.stateText(entity("input_text.t", "2026-12-01T09:36:00+00:00", [:])) == "2026-12-01T09:36:00+00:00")
    }

    @Test func numberText() {
        #expect(Format.numberText(21.5, raw: "21.5") == "21.5")
        #expect(Format.numberText(21.123456, raw: "21.123456") == "21,12") // float noise dropped (locale format)
        #expect(Format.numberText(3, raw: "3.0", precision: 0) == "3")
        #expect(Format.numberText(3, raw: "3", precision: 2) == "3,00")
    }

    @Test func stateWordAndHumanize() {
        #expect(Format.stateWord("on") == "Be")
        #expect(Format.stateWord("not_home") == "Távol")
        #expect(Format.stateWord("some_custom_mode") == "Some custom mode")
        #expect(Format.humanize("") == "")
        #expect(Format.humanize("a_b") == "A b")
    }
}

@Suite struct FormatAttributeTests {
    @Test func attributeText() {
        let c = entity("climate.n", "heat", ["current_temperature": 21.5, "temperature": 22, "preset_mode": "none",
                                            "hvac_action": "heating", "fan_modes": ["auto", "low"]])
        #expect(Format.attributeText(c, "current_temperature") == "21.5 °C")
        #expect(Format.attributeText(c, "target_temperature") == "22 °C")
        #expect(Format.attributeText(c, "preset_mode") == "Kézi")
        #expect(Format.attributeText(c, "missing") == nil)
        #expect(Format.attributeText(c, "state") == Format.stateText(c))
        #expect(Format.attributeText(entity("light.l", "on", ["brightness": 128]), "brightness") == "50%")
        #expect(Format.attributeText(entity("media_player.m", "on", ["volume_level": 0.33]), "volume_level") == "33%")
        #expect(Format.attributeText(entity("cover.c", "open", ["current_position": 40]), "current_position") == "40%")
        #expect(Format.attributeText(entity("light.l", "on", ["x": nil]), "x") == nil)
    }

    @Test func tileSecondary() {
        #expect(Format.tileSecondary(entity("light.l", "on", ["brightness": 255])) == "100%")
        #expect(Format.tileSecondary(entity("light.l", "off")) == "Ki")
        #expect(Format.tileSecondary(entity("cover.c", "open", ["current_position": 40])) == "Nyitva · 40%")
        #expect(Format.tileSecondary(entity("cover.c", "closed", ["current_position": 0])) == Format.stateWord("closed"))
        let climate = entity("climate.c", "heat", ["current_temperature": 20, "hvac_action": "heating"])
        #expect(Format.tileSecondary(climate) == "20 °C · \(Format.stateWord("heating"))")
        let player = entity("media_player.m", "playing", ["media_title": "Song"])
        #expect(Format.tileSecondary(player) == "\(Format.stateWord("playing")) · Song")
        #expect(Format.tileSecondary(entity("light.l", "unavailable")) == "Nem elérhető")
    }
}

@Suite struct FormatActivityTests {
    @Test(arguments: [
        ("light.x", "on", true), ("light.x", "off", false), ("switch.x", "unavailable", false),
        ("cover.x", "closed", false), ("cover.x", "opening", true), ("lock.x", "locked", false), ("lock.x", "unlocked", true),
        ("person.x", "not_home", false), ("person.x", "work", true), ("media_player.x", "idle", false),
        ("media_player.x", "playing", true), ("timer.x", "active", true), ("timer.x", "idle", false),
        ("vacuum.x", "docked", false), ("vacuum.x", "cleaning", true), ("alarm_control_panel.x", "disarmed", false),
        ("alarm_control_panel.x", "armed_away", true), ("sensor.x", "12", true), ("scene.x", "2026-01-01", true),
        ("script.x", "off", false), ("script.x", "on", true), ("camera.x", "idle", false), ("camera.x", "streaming", true),
    ])
    func isActive(id: String, state: String, expected: Bool) {
        #expect(Format.isActive(entity(id, state)) == expected)
    }

    @Test func climateFollowsHvacAction() {
        #expect(Format.isActive(entity("climate.x", "heat", ["hvac_action": "heating"])))
        #expect(!Format.isActive(entity("climate.x", "heat", ["hvac_action": "idle"])))
        #expect(Format.isActive(entity("climate.x", "heat"))) // no action reported: state decides
        #expect(!Format.isActive(entity("climate.x", "off")))
    }

    @Test func tintsCardOnlyForStatefulDomains() {
        #expect(Format.tintsCard(entity("light.x", "on")))
        #expect(!Format.tintsCard(entity("sensor.x", "5")))
        #expect(!Format.tintsCard(entity("light.x", "off")))
    }
}

@Suite struct FormatColorTests {
    @Test func lockAndAlarmColorsIgnoreActivity() {
        #expect(Format.domainColor(entity("lock.x", "locked")) == HAColor.green)
        #expect(Format.domainColor(entity("lock.x", "jammed")) == HAColor.red)
        #expect(Format.domainColor(entity("lock.x", "unlocking")) == HAColor.orange)
        #expect(Format.domainColor(entity("alarm_control_panel.x", "triggered")) == HAColor.red)
        #expect(Format.domainColor(entity("alarm_control_panel.x", "armed_night")) == HAColor.green)
        #expect(Format.domainColor(entity("alarm_control_panel.x", "pending")) == HAColor.orange)
        #expect(Format.domainColor(entity("alarm_control_panel.x", "disarmed")) == nil)
    }

    @Test func batteryLevels() {
        let b = { (s: String) in Format.domainColor(entity("sensor.b", s, ["device_class": "battery"])) }
        #expect(b("80") == HAColor.green)
        #expect(b("50") == HAColor.orange)
        #expect(b("10") == HAColor.red)
        #expect(b("n/a") == nil)
    }

    @Test func activeDomainColors() {
        #expect(Format.domainColor(entity("light.x", "on")) == HAColor.amber)
        #expect(Format.domainColor(entity("light.x", "off")) == nil)
        #expect(Format.domainColor(entity("climate.x", "cool", ["hvac_action": "cooling"])) == HAColor.blue)
        #expect(Format.domainColor(entity("climate.x", "heat", ["hvac_action": "heating"])) == HAColor.deepOrange)
        #expect(Format.domainColor(entity("binary_sensor.x", "on", ["device_class": "smoke"])) == HAColor.red)
        #expect(Format.domainColor(entity("binary_sensor.x", "on", ["device_class": "door"])) == HAColor.amber)
        #expect(Format.domainColor(entity("person.x", "home")) == HAColor.green)
        #expect(Format.domainColor(entity("person.x", "work")) == HAColor.blue)
        #expect(Format.domainColor(entity("cover.x", "open")) == HAColor.purple)
        #expect(Format.domainColor(entity("sensor.x", "1")) == nil)
    }

    @Test func configuredColors() {
        let on = entity("light.x", "on"), off = entity("light.x", "off")
        #expect(Format.stateColor(on, config: "red") == HAColor.red)
        #expect(Format.stateColor(off, config: "red") == nil)
        #expect(Format.stateColor(on, config: "none") == nil)
        #expect(Format.stateColor(on, config: "state") == HAColor.amber)
        #expect(Format.badgeColor(off, config: "red") == HAColor.red) // badges: always
        #expect(Format.badgeColor(off, config: "none") == nil)
        #expect(Format.domainColorWhenOn(off) == HAColor.amber)
        #expect(Format.domainColorWhenOn(entity("sensor.x", "1")) == nil)
    }

    @Test func namedColors() {
        #expect(Format.namedColor("teal") == HAColor.teal)
        #expect(Format.namedColor("#FF0000") == HAColor.hex(0xFF0000))
        #expect(Format.namedColor("#F00") == nil) // short hex unsupported
        #expect(Format.namedColor("rgb(255, 0, 0)") == Color(red: 1, green: 0, blue: 0))
        #expect(Format.namedColor("rgb(1,2)") == nil)
        #expect(Format.namedColor("no-such-colour") == nil)
    }
}
