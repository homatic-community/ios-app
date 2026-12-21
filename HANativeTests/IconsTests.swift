import Foundation
import UIKit
import Testing
@testable import HANative

@Suite struct IconsTests {
    @Test func mdiMapping() {
        #expect(Icons.symbol(mdi: "mdi:lightbulb", entity: nil) == "lightbulb")
        #expect(Icons.symbol(mdi: "sofa", entity: nil) == "sofa")
        // unknown names fall back to a keyword match
        #expect(Icons.symbol(mdi: "mdi:ceiling-fan-light", entity: nil) == "lightbulb") // first keyword in list order
        #expect(Icons.symbol(mdi: "mdi:snowman", entity: nil) == "snowflake")
        #expect(Icons.symbol(mdi: "mdi:zzz-unknown", entity: nil) == "square.grid.2x2")
        #expect(Icons.symbol(mdi: nil, entity: nil) == "square.grid.2x2")
    }

    /// Plugin icons: the bundled MDI 7.4 font, codepoints as in `@mdi/font`'s CSS (the storybook's set).
    @Test func pluginMDIGlyphs() {
        #expect(MDIIcons.glyph("mdi:account").unicodeScalars.first?.value == 0xF0004)
        #expect(MDIIcons.glyph("mdi:shield-off-outline").unicodeScalars.first?.value == 0xF099C)
        // other sets by their MDI namesake; unknown → help-circle-outline, like the web
        #expect(MDIIcons.glyph("hass:account") == MDIIcons.glyph("mdi:account"))
        #expect(MDIIcons.glyph("mdi:zzz-unknown") == MDIIcons.glyph("mdi:help-circle-outline"))
        #expect(MDIIcons.image("mdi:account", size: 20).size == CGSize(width: 20, height: 20))
        #expect(UIFont(name: MDIIcons.fontName, size: 17) != nil) // registered on first use
    }

    @Test func entityIconThenDomainFallback() {
        #expect(Icons.symbol(mdi: nil, entity: entity("switch.x", "on", ["icon": "mdi:television"])) == "tv")
        #expect(Icons.symbol(mdi: nil, entity: entity("light.x", "on")) == "lightbulb.fill")
        #expect(Icons.symbol(mdi: nil, entity: entity("light.x", "off")) == "lightbulb")
        // an explicit card icon wins over the entity's
        #expect(Icons.symbol(mdi: "mdi:sofa", entity: entity("switch.x", "on", ["icon": "mdi:television"])) == "sofa")
    }

    @Test func fallbacks() {
        #expect(Icons.fallback(entity("cover.g", "open", ["device_class": "garage"])) == "door.garage.open")
        #expect(Icons.fallback(entity("cover.g", "closed", ["device_class": "garage"])) == "door.garage.closed")
        #expect(Icons.fallback(entity("cover.b", "closed")) == "blinds.vertical.closed")
        #expect(Icons.fallback(entity("lock.l", "locked")) == "lock.fill")
        #expect(Icons.fallback(entity("lock.l", "unlocked")) == "lock.open.fill")
        #expect(Icons.fallback(entity("binary_sensor.d", "on", ["device_class": "door"])) == "door.left.hand.open")
        #expect(Icons.fallback(entity("binary_sensor.m", "off", ["device_class": "motion"])) == "figure.stand")
        #expect(Icons.fallback(entity("sensor.t", "20", ["device_class": "temperature"])) == "thermometer.medium")
        #expect(Icons.fallback(entity("sensor.x", "20")) == "chart.line.uptrend.xyaxis")
        #expect(Icons.fallback(entity("vacuum.x", "docked")) == "circle.grid.2x2")
    }

    @Test func narrowGlyphs() {
        #expect(Icons.isNarrow("thermometer.medium"))
        #expect(!Icons.isNarrow("lightbulb"))
        #expect(Icons.weight("thermometer.medium", default: .regular) == .bold)
        #expect(Icons.weight("lightbulb", default: .light) == .light)
    }
}
