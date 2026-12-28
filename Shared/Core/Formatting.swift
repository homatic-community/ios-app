import SwiftUI

extension Date {
    /// "Now" for rendering and data windows. Debug builds can pin it with `HA_NOW` (ISO 8601), so catalog
    /// screenshots come out the same on every run.
    static var current: Date {
        #if DEBUG
        if let pinned = pinnedNow { return pinned }
        #endif
        return Date()
    }

    #if DEBUG
    /// A fixture with its own `now` (the plugin gallery) moves it when loaded, before any store runs.
    nonisolated(unsafe) static var pinnedNow: Date? = ProcessInfo.processInfo.environment["HA_NOW"].flatMap { ISO8601DateFormatter().date(from: $0) }
    #endif
}

/// State text, icons and colors – a small native stand-in for the HA frontend's formatting.
enum Format {
    /// `state` overrides the entity's current state (e.g. a past one from the logbook), formatted the same way.
    static func stateText(_ e: EntityModel, state: String? = nil) -> String {
        let s = state ?? e.state
        switch s {
        case "unavailable": return String(localized: "Unavailable")
        case "unknown": return String(localized: "Unknown")
        default: break
        }
        if e.domain == "binary_sensor" {
            let on = s == "on"
            switch e.deviceClass {
            case "door", "window", "opening", "garage_door": return on ? String(localized: "Open") : String(localized: "Closed")
            case "moisture": return on ? String(localized: "Wet") : String(localized: "Dry")
            case "motion", "occupancy", "presence": return on ? String(localized: "Detected") : String(localized: "state.clear", defaultValue: "Clear")
            case "battery": return on ? String(localized: "Low") : String(localized: "Normal")
            case "connectivity": return on ? String(localized: "Connected") : String(localized: "Disconnected")
            case "lock": return on ? String(localized: "Unlocked") : String(localized: "Locked")
            case "problem": return on ? String(localized: "Problem") : String(localized: "OK")
            default: return on ? String(localized: "On") : String(localized: "Off")
            }
        }
        if let n = Double(s), ["sensor", "number", "input_number"].contains(e.domain) {
            let text = numberText(n, raw: s, precision: e.displayPrecision)
            if let u = e.unit { return u == "%" ? "\(text)%" : "\(text) \(u)" }
            return text
        }
        // Timestamp sensors, and domains whose state is when it was last pressed / activated / fired: "5 minutes ago".
        if (e.domain == "sensor" && e.deviceClass == "timestamp") || timestampDomains.contains(e.domain), let d = stateDate(s) {
            return relative(d)
        }
        return stateWord(s)
    }

    /// Domains whose state is a timestamp (the frontend's `TIMESTAMP_STATE_DOMAINS`): a scene's last activation, a
    /// button's last press, an event's last firing…
    static let timestampDomains: Set<String> = [
        "ai_task", "button", "conversation", "event", "image", "infrared", "input_button", "notify", "radio_frequency",
        "scene", "stt", "tag", "tts", "wake_word", "datetime",
    ]

    /// HA's state timestamps, with or without fractional seconds ("2026-12-01T20:00:00.123456+00:00").
    static func stateDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// "5 minutes ago" – against `Date.current`, so a pinned debug clock gives stable text.
    static func relative(_ d: Date) -> String {
        #if DEBUG
        if Date.pinnedNow != nil {
            let f = RelativeDateTimeFormatter()
            f.dateTimeStyle = .named
            return f.localizedString(for: d, relativeTo: .current)
        }
        #endif
        return d.formatted(.relative(presentation: .named))
    }

    static func numberText(_ n: Double, raw: String, precision: Int? = nil) -> String {
        if let p = precision { return n.formatted(.number.precision(.fractionLength(p))) }
        // keep the server's precision but drop float noise
        if let dot = raw.firstIndex(of: "."), raw.distance(from: dot, to: raw.endIndex) > 3 {
            return n.formatted(.number.precision(.fractionLength(0...2)))
        }
        return raw
    }

    /// A raw HA state / mode / weather word in the app's language (HA's own translations); unknown ones are humanized.
    static func stateWord(_ s: String) -> String {
        switch s {
        case "on": return String(localized: "state.on", defaultValue: "On")
        case "off": return String(localized: "state.off", defaultValue: "Off")
        case "home": return String(localized: "state.home", defaultValue: "Home")
        case "not_home": return String(localized: "state.not_home", defaultValue: "Away")
        case "open": return String(localized: "state.open", defaultValue: "Open")
        case "closed": return String(localized: "state.closed", defaultValue: "Closed")
        case "opening": return String(localized: "state.opening", defaultValue: "Opening")
        case "closing": return String(localized: "state.closing", defaultValue: "Closing")
        case "stopped": return String(localized: "state.stopped", defaultValue: "Stopped")
        case "locked": return String(localized: "state.locked", defaultValue: "Locked")
        case "unlocked": return String(localized: "state.unlocked", defaultValue: "Unlocked")
        case "locking": return String(localized: "state.locking", defaultValue: "Locking")
        case "unlocking": return String(localized: "state.unlocking", defaultValue: "Unlocking")
        case "jammed": return String(localized: "state.jammed", defaultValue: "Jammed")
        case "playing": return String(localized: "state.playing", defaultValue: "Playing")
        case "paused": return String(localized: "state.paused", defaultValue: "Paused")
        case "idle": return String(localized: "state.idle", defaultValue: "Idle")
        case "standby": return String(localized: "state.standby", defaultValue: "Standby")
        case "buffering": return String(localized: "state.buffering", defaultValue: "Buffering")
        case "heat": return String(localized: "state.heat", defaultValue: "Heat")
        case "cool": return String(localized: "state.cool", defaultValue: "Cool")
        case "heat_cool": return String(localized: "state.heat_cool", defaultValue: "Heat/Cool")
        case "auto": return String(localized: "state.auto", defaultValue: "Auto")
        case "dry": return String(localized: "state.dry", defaultValue: "Dry")
        case "fan_only": return String(localized: "state.fan_only", defaultValue: "Fan only")
        case "heating": return String(localized: "state.heating", defaultValue: "Heating")
        case "cooling": return String(localized: "state.cooling", defaultValue: "Cooling")
        case "drying": return String(localized: "state.drying", defaultValue: "Drying")
        case "humidifying": return String(localized: "Humidifying")
        case "fan": return String(localized: "state.fan", defaultValue: "Fan")
        case "preheating": return String(localized: "state.preheating", defaultValue: "Preheating")
        case "defrosting": return String(localized: "state.defrosting", defaultValue: "Defrosting")
        case "eco": return String(localized: "state.eco", defaultValue: "Eco")
        case "away": return String(localized: "state.away", defaultValue: "Away")
        case "boost": return String(localized: "state.boost", defaultValue: "Boost")
        case "comfort": return String(localized: "state.comfort", defaultValue: "Comfort")
        case "sleep": return String(localized: "state.sleep", defaultValue: "Sleep")
        case "activity": return String(localized: "state.activity", defaultValue: "Activity")
        case "disarmed": return String(localized: "state.disarmed", defaultValue: "Disarmed")
        case "armed_home": return String(localized: "state.armed_home", defaultValue: "Armed home")
        case "armed_away": return String(localized: "state.armed_away", defaultValue: "Armed away")
        case "armed_night": return String(localized: "state.armed_night", defaultValue: "Armed night")
        case "armed_vacation": return String(localized: "state.armed_vacation", defaultValue: "Armed vacation")
        case "armed_custom_bypass": return String(localized: "state.armed_custom_bypass", defaultValue: "Armed custom bypass")
        case "arming": return String(localized: "state.arming", defaultValue: "Arming")
        case "disarming": return String(localized: "state.disarming", defaultValue: "Disarming")
        case "pending": return String(localized: "state.pending", defaultValue: "Pending")
        case "triggered": return String(localized: "state.triggered", defaultValue: "Triggered")
        case "above_horizon": return String(localized: "state.above_horizon", defaultValue: "Above horizon")
        case "below_horizon": return String(localized: "state.below_horizon", defaultValue: "Below horizon")
        case "active": return String(localized: "state.active", defaultValue: "Active")
        case "docked": return String(localized: "state.docked", defaultValue: "Docked")
        case "cleaning": return String(localized: "state.cleaning", defaultValue: "Cleaning")
        case "returning": return String(localized: "state.returning", defaultValue: "Returning")
        case "error": return String(localized: "state.error", defaultValue: "Error")
        case "clear-night": return String(localized: "state.clear-night", defaultValue: "Clear night")
        case "cloudy": return String(localized: "state.cloudy", defaultValue: "Cloudy")
        case "exceptional": return String(localized: "state.exceptional", defaultValue: "Exceptional")
        case "fog": return String(localized: "state.fog", defaultValue: "Fog")
        case "hail": return String(localized: "state.hail", defaultValue: "Hail")
        case "lightning": return String(localized: "state.lightning", defaultValue: "Lightning")
        case "lightning-rainy": return String(localized: "state.lightning-rainy", defaultValue: "Lightning, rainy")
        case "partlycloudy": return String(localized: "state.partlycloudy", defaultValue: "Partly cloudy")
        case "pouring": return String(localized: "state.pouring", defaultValue: "Pouring")
        case "rainy": return String(localized: "state.rainy", defaultValue: "Rainy")
        case "snowy": return String(localized: "state.snowy", defaultValue: "Snowy")
        case "snowy-rainy": return String(localized: "state.snowy-rainy", defaultValue: "Snowy, rainy")
        case "sunny": return String(localized: "state.sunny", defaultValue: "Sunny")
        case "windy": return String(localized: "state.windy", defaultValue: "Windy")
        case "windy-variant": return String(localized: "state.windy-variant", defaultValue: "Windy, cloudy")
        default: return humanize(s)
        }
    }

    static func humanize(_ s: String) -> String {
        guard !s.isEmpty else { return s }
        let spaced = s.replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    static func attributeText(_ e: EntityModel, _ key: String) -> String? {
        switch key {
        case "state": return stateText(e)
        case "last_changed": return relative(e.lastChanged)
        case "last_updated": return relative(e.lastUpdated)
        case "current_temperature", "temperature", "target_temperature":
            let k = key == "target_temperature" ? "temperature" : key
            guard let v = e.attributes[k]?.double else { return nil }
            return "\(numberText(v, raw: e.attributes[k]?.string ?? "")) °C"
        case "current_humidity", "humidity":
            guard let v = e.attributes[key]?.double else { return nil }
            return "\(numberText(v, raw: e.attributes[key]?.string ?? "")) %"
        case "brightness":
            guard let b = e.attributes["brightness"]?.double else { return nil }
            return "\(Int((b / 255 * 100).rounded()))%"
        case "volume_level", "current_position":
            guard let v = e.attributes[key]?.double else { return nil }
            return "\(Int((key == "volume_level" ? v * 100 : v).rounded()))%"
        case "preset_mode":
            guard let v = e.attributes[key]?.string else { return nil }
            return v == "none" ? String(localized: "Manual") : stateWord(v)
        default:
            guard let v = e.attributes[key], !v.isNull else { return nil }
            return stateWord(v.displayString)
        }
    }

    /// Default secondary line of a tile, roughly like HA's.
    static func tileSecondary(_ e: EntityModel) -> String {
        if e.isUnavailable { return stateText(e) }
        switch e.domain {
        case "climate":
            var parts: [String] = []
            if let c = attributeText(e, "current_temperature") { parts.append(c) }
            if let a = e.attributes["hvac_action"]?.string { parts.append(stateWord(a)) } else { parts.append(stateWord(e.state)) }
            return parts.joined(separator: " · ")
        case "humidifier":
            var parts: [String] = []
            if let c = attributeText(e, "current_humidity") { parts.append(c) }
            if let a = e.attributes["action"]?.string, e.state == "on" { parts.append(stateWord(a)) } else { parts.append(stateWord(e.state)) }
            return parts.joined(separator: " · ")
        case "light":
            if e.state == "on", let b = attributeText(e, "brightness") { return b }
            return stateText(e)
        case "cover":
            if let p = e.attributes["current_position"]?.int, e.state == "open" { return String(localized: "Open · \(p)%") }
            return stateText(e)
        case "media_player":
            if let t = e.attributes["media_title"]?.string, e.state == "playing" || e.state == "paused" {
                return [stateWord(e.state), t].joined(separator: " · ")
            }
            return stateText(e)
        default:
            return stateText(e)
        }
    }

    /// Domains that are "active" whenever available (HA: stateActive).
    static let alwaysActiveDomains: Set<String> = ["button", "input_button", "scene", "event", "script", "sensor", "number",
                                                   "input_number", "input_select", "select", "input_text", "text", "weather"]

    /// Roughly HA's `stateActive`, except climate / water heater: lit only while actually heating or cooling.
    static func isActive(_ e: EntityModel) -> Bool {
        if e.isUnavailable { return false }
        if e.domain == "climate" || e.domain == "water_heater", let action = e.attributes["hvac_action"]?.string {
            return ["heating", "cooling", "drying", "fan", "preheating", "defrosting"].contains(action)
        }
        if alwaysActiveDomains.contains(e.domain) { return e.domain != "script" || e.state == "on" }
        switch e.domain {
        case "alarm_control_panel": return e.state != "disarmed"
        case "cover", "valve": return e.state != "closed"
        case "person", "device_tracker": return e.state != "not_home"
        case "lock": return e.state != "locked"
        case "media_player": return !["off", "standby", "idle"].contains(e.state)
        case "timer": return e.state == "active"
        case "vacuum": return !["docked", "idle", "off"].contains(e.state)
        case "camera": return e.state == "streaming"
        default: return !["off", "idle", "closed", "not_home"].contains(e.state)
        }
    }

    /// Whether the whole card should take the entity's colour (stateful things that are switched on).
    static func tintsCard(_ e: EntityModel) -> Bool {
        isActive(e) && !alwaysActiveDomains.contains(e.domain)
    }

    /// Icon colour like HA's tile: a configured `color` applies while active, otherwise the domain's state colour.
    /// nil = inactive / uncoloured (grey).
    static func stateColor(_ e: EntityModel, config: String? = nil) -> Color? {
        if let config, config != "state" {
            if config == "none" { return nil }
            return isActive(e) ? namedColor(config) : nil
        }
        return domainColor(e)
    }

    /// Badge icon colour: a configured colour is always used (HA entity badge).
    static func badgeColor(_ e: EntityModel, config: String?) -> Color? {
        if let config, config != "state" { return config == "none" ? nil : namedColor(config) }
        return domainColor(e)
    }

    static func domainColor(_ e: EntityModel) -> Color? {
        let s = e.state
        switch e.domain {
        case "lock":
            switch s {
            case "locked": return HAColor.green
            case "unlocked", "jammed", "open": return HAColor.red
            case "locking", "unlocking", "opening": return HAColor.orange
            default: return nil
            }
        case "alarm_control_panel":
            if s == "triggered" { return HAColor.red }
            if s.hasPrefix("armed") { return HAColor.green }
            return ["arming", "pending"].contains(s) ? HAColor.orange : nil
        case "sensor" where e.deviceClass == "battery":
            guard let v = e.numericState else { return nil }
            return v >= 70 ? HAColor.green : v >= 30 ? HAColor.orange : HAColor.red
        default: break
        }
        guard isActive(e) else { return nil }
        if let c = lightColor(e) { return c }
        switch e.domain {
        case "light", "switch", "input_boolean", "automation", "script", "group", "remote", "schedule", "calendar", "timer",
             "sun", "camera":
            return HAColor.amber
        case "climate", "water_heater":
            switch e.attributes["hvac_action"]?.string ?? s {
            case "cooling", "cool": return HAColor.blue
            case "drying", "dry": return HAColor.orange
            case "fan", "fan_only": return HAColor.cyan
            case "auto": return HAColor.green
            case "heat_cool": return HAColor.amber
            default: return HAColor.deepOrange
            }
        case "binary_sensor":
            switch e.deviceClass {
            case "battery", "carbon_monoxide", "gas", "heat", "moisture", "problem", "safety", "smoke", "tamper", "lock":
                return HAColor.red
            case "cold": return HAColor.blue
            default: return HAColor.amber
            }
        case "cover": return HAColor.purple
        case "valve": return HAColor.blue
        case "fan": return HAColor.cyan
        case "humidifier", "vacuum", "lawn_mower": return HAColor.teal
        case "media_player": return HAColor.lightBlue
        case "person", "device_tracker": return s == "home" ? HAColor.green : HAColor.blue
        case "alert", "siren", "plant": return HAColor.red
        case "update": return HAColor.orange
        default: return nil
        }
    }

    /// A lit light's own colour (`rgb_color`), like HA's icon. Near-white (cool white, unsaturated) stays amber,
    /// else it would vanish on a light background.
    static func lightColor(_ e: EntityModel) -> Color? {
        guard e.domain == "light", e.state == "on",
              let rgb = e.attributes["rgb_color"]?.array?.compactMap(\.double), rgb.count == 3,
              rgb.min()! < 200 else { return nil }
        return Color(red: rgb[0] / 255, green: rgb[1] / 255, blue: rgb[2] / 255)
    }

    /// Colour a slider uses even while the entity is off.
    static func domainColorWhenOn(_ e: EntityModel) -> Color? {
        switch e.domain {
        case "light", "switch", "fan": return HAColor.amber
        case "media_player": return HAColor.lightBlue
        case "cover": return HAColor.purple
        default: return nil
        }
    }

    /// HA colour names (and #hex / rgb()) → colour.
    static func namedColor(_ name: String) -> Color? {
        switch name {
        case "red": return HAColor.red
        case "pink": return HAColor.pink
        case "purple": return HAColor.purple
        case "deep-purple": return HAColor.hex(0x6E41AB)
        case "indigo": return HAColor.hex(0x3F51B5)
        case "blue": return HAColor.blue
        case "light-blue": return HAColor.lightBlue
        case "cyan": return HAColor.cyan
        case "teal": return HAColor.teal
        case "green": return HAColor.green
        case "light-green": return HAColor.hex(0x8BC34A)
        case "lime": return HAColor.hex(0xCDDC39)
        case "yellow": return HAColor.hex(0xFFEB3B)
        case "amber": return HAColor.amber
        case "orange": return HAColor.orange
        case "deep-orange": return HAColor.deepOrange
        case "brown": return HAColor.hex(0x795548)
        case "light-grey", "disabled": return HAColor.hex(0xBDBDBD)
        case "grey": return HAColor.hex(0x9E9E9E)
        case "dark-grey": return HAColor.hex(0x606060)
        case "blue-grey": return HAColor.hex(0x607D8B)
        case "black": return .black
        case "white": return .white
        case "primary", "accent": return Theme.accent
        default:
            if name.hasPrefix("#"), let v = UInt32(name.dropFirst().prefix(6), radix: 16), name.count >= 7 { return HAColor.hex(v) }
            if name.hasPrefix("rgb") {
                let n = name.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
                if n.count >= 3 { return Color(red: n[0] / 255, green: n[1] / 255, blue: n[2] / 255) }
            }
            return nil
        }
    }
}

/// Home Assistant's palette.
enum HAColor {
    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    static let red = hex(0xF44336), pink = hex(0xE91E63), purple = hex(0x926BC7), blue = hex(0x2196F3)
    static let lightBlue = hex(0x03A9F4), cyan = hex(0x00BCD4), teal = hex(0x009688), green = hex(0x4CAF50)
    static let amber = hex(0xFFC107), orange = hex(0xFF9800), deepOrange = hex(0xFF6F22)
}
