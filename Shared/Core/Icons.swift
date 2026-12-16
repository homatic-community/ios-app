import SwiftUI

/// Maps Material Design Icon names (mdi:*) to SF Symbols, with domain / device-class fallbacks.
enum Icons {
    static func symbol(mdi: String?, entity: EntityModel?) -> String {
        if let mdi, let s = map[mdi.replacingOccurrences(of: "mdi:", with: "")] { return s }
        if let mdi {
            let n = mdi.replacingOccurrences(of: "mdi:", with: "")
            for (key, s) in fuzzy where n.contains(key) { return s }
        }
        guard let e = entity else { return "square.grid.2x2" }
        if let i = e.icon, let s = map[i.replacingOccurrences(of: "mdi:", with: "")] { return s }
        return fallback(e)
    }

    static func fallback(_ e: EntityModel) -> String {
        let on = Format.isActive(e)
        switch e.domain {
        case "light": return on ? "lightbulb.fill" : "lightbulb"
        case "switch", "input_boolean": return on ? "power.circle.fill" : "power.circle"
        case "climate": return "thermometer.medium"
        case "water_heater": return "water.waves"
        case "fan": return "fan"
        case "cover":
            if e.deviceClass == "garage" { return on ? "door.garage.open" : "door.garage.closed" }
            if e.deviceClass == "gate" { return "door.sliding.left.hand.closed" }
            return on ? "blinds.vertical.open" : "blinds.vertical.closed"
        case "lock": return e.state == "locked" ? "lock.fill" : "lock.open.fill"
        case "media_player": return "hifispeaker"
        case "camera": return "video"
        case "person": return "person.fill"
        case "device_tracker": return "iphone"
        case "scene": return "theatermasks"
        case "script": return "scroll"
        case "automation": return "gearshape.2"
        case "input_select", "select": return "list.bullet"
        case "input_number", "number": return "slider.horizontal.3"
        case "input_button", "button": return "button.programmable"
        case "weather": return "cloud.sun"
        case "sun": return "sun.max"
        case "update": return "arrow.down.circle"
        case "schedule": return "calendar.badge.clock"
        case "binary_sensor":
            switch e.deviceClass {
            case "door": return on ? "door.left.hand.open" : "door.left.hand.closed"
            case "garage_door": return on ? "door.garage.open" : "door.garage.closed"
            case "window": return on ? "window.vertical.open" : "window.vertical.closed"
            case "opening": return on ? "rectangle.portrait.and.arrow.right" : "rectangle.portrait"
            case "motion", "occupancy", "presence": return on ? "figure.walk.motion" : "figure.stand"
            case "moisture": return on ? "drop.fill" : "drop"
            case "smoke": return "smoke"
            case "battery": return on ? "battery.25" : "battery.100"
            case "connectivity": return on ? "wifi" : "wifi.slash"
            case "problem": return on ? "exclamationmark.triangle.fill" : "checkmark.circle"
            default: return on ? "circle.inset.filled" : "circle"
            }
        case "sensor":
            switch e.deviceClass {
            case "temperature": return "thermometer.medium"
            case "humidity": return "humidity"
            case "power": return "bolt"
            case "energy": return "bolt.circle"
            case "battery": return "battery.75"
            case "illuminance": return "sun.max"
            case "pressure": return "gauge.with.dots.needle.33percent"
            case "carbon_dioxide", "pm25", "pm10", "volatile_organic_compounds": return "aqi.medium"
            case "timestamp": return "clock"
            case "water", "volume": return "drop"
            case "voltage", "current": return "bolt.horizontal"
            default: return "chart.line.uptrend.xyaxis"
            }
        default: return "circle.grid.2x2"
        }
    }

    /// Thermometer glyphs are narrow and hairline at small sizes – draw them larger, heavier and solid.
    static func isNarrow(_ symbol: String) -> Bool { symbol.hasPrefix("thermometer") }

    static func weight(_ symbol: String, default w: Font.Weight) -> Font.Weight {
        isNarrow(symbol) ? .bold : w
    }

    private static let map: [String: String] = [
        "hand-wave": "hand.wave", "message-text": "text.bubble", "puzzle": "puzzlepiece.extension",
        "lightbulb": "lightbulb", "lightbulb-on": "lightbulb.fill", "lightbulb-group": "lightbulb.2", "ceiling-light": "light.recessed",
        "floor-lamp": "lamp.floor", "lamp": "lamp.table", "led-strip-variant": "light.strip.2", "string-lights": "light.strip.2",
        "outdoor-lamp": "light.cylindrical.ceiling", "wall-sconce": "light.panel",
        "thermometer": "thermometer.medium", "thermometer-water": "thermometer.and.liquid.waves", "water-thermometer": "thermometer.and.liquid.waves",
        "water-boiler": "water.waves", "water-circle": "drop.circle", "water": "drop", "water-pump": "drop.triangle", "pipe": "spigot",
        "heat-pump": "heat.waves", "heat-pump-outline": "heat.waves", "radiator": "heater.vertical", "radiator-disabled": "heater.vertical",
        "heating-coil": "heat.element.windshield", "fire": "flame", "snowflake": "snowflake", "fan": "fan",
        "home": "house", "home-outline": "house", "home-thermometer": "house.and.flag", "home-account": "house",
        "sofa": "sofa", "bed": "bed.double", "bed-king": "bed.double", "silverware-fork-knife": "fork.knife", "shower": "shower",
        "bathtub": "bathtub", "desk": "desktopcomputer", "garage": "door.garage.closed", "garage-open": "door.garage.open",
        "gate": "door.sliding.left.hand.closed", "gate-open": "door.sliding.left.hand.open", "door": "door.left.hand.closed",
        "door-open": "door.left.hand.open", "lock": "lock.fill", "lock-open": "lock.open.fill", "shield-home": "shield.lefthalf.filled",
        "cctv": "video", "camera": "camera", "doorbell-video": "video.doorbell",
        "speaker": "hifispeaker", "speaker-wireless": "hifispeaker", "television": "tv", "music": "music.note", "music-note": "music.note",
        "volume-high": "speaker.wave.3", "power": "power", "power-plug": "powerplug", "flash": "bolt", "lightning-bolt": "bolt",
        "solar-power": "sun.max", "solar-panel": "sun.max", "battery": "battery.100", "battery-alert": "battery.25",
        "battery-low": "battery.25", "car-battery": "minus.plus.batteryblock", "transmission-tower": "bolt.horizontal",
        "weather-partly-cloudy": "cloud.sun", "weather-sunny": "sun.max", "weather-night": "moon", "weather-rainy": "cloud.rain",
        "cellphone": "iphone", "cellphone-marker": "iphone.radiowaves.left.and.right", "account": "person", "account-group": "person.2",
        "calendar-clock": "calendar.badge.clock", "clock": "clock", "timer": "timer", "timer-outline": "timer",
        "chart-line": "chart.xyaxis.line", "chart-bell-curve": "chart.xyaxis.line", "gauge": "gauge.with.dots.needle.50percent",
        "cog": "gearshape", "tune": "slider.horizontal.3", "tune-variant": "slider.horizontal.3", "alert": "exclamationmark.triangle",
        "alert-circle": "exclamationmark.circle", "check": "checkmark", "check-circle": "checkmark.circle",
        "sprinkler": "sprinkler.and.droplets", "sprinkler-variant": "sprinkler.and.droplets", "pool": "figure.pool.swim",
        "printer-3d": "printer", "robot-vacuum": "robotic.vacuum", "washing-machine": "washer", "tumble-dryer": "dryer",
        "dishwasher": "dishwasher", "fridge": "refrigerator", "stove": "stove", "air-filter": "air.purifier",
        "air-conditioner": "air.conditioner.horizontal", "curtains": "curtains.closed", "blinds": "blinds.vertical.closed",
        "window-shutter": "blinds.horizontal.closed", "wifi": "wifi", "router-wireless": "wifi.router", "access-point": "wifi.router",
        "cellphone-arrow-down": "iphone", "eye": "eye", "map-marker": "mappin", "leaf": "leaf", "tree": "tree",
        "spa": "drop.halffull", "hot-tub": "bathtub", "sun-thermometer": "sun.max", "thermostat": "thermometer.medium",
        "view-dashboard": "square.grid.2x2", "white-balance-sunny": "sun.max", "volume-off": "speaker.slash",
        "circle": "circle", "information": "info.circle", "information-outline": "info.circle", "ups": "minus.plus.batteryblock",
        "autorenew": "arrow.triangle.2.circlepath", "baby-face-outline": "face.smiling", "bag-suitcase": "suitcase",
        "battery-alert-variant": "battery.25", "battery-alert-variant-outline": "battery.25", "boom-gate": "road.lanes",
        "bullseye-arrow": "scope", "calculator": "plus.forwardslash.minus", "car": "car", "car-back": "car.rear",
        "car-coolant-level": "drop.degreesign", "cellphone-sound": "iphone.radiowaves.left.and.right",
        "chart-areaspline": "chart.xyaxis.line", "chart-bell-curve-cumulative": "chart.xyaxis.line", "chart-timeline": "chart.bar.xaxis",
        "clock-outline": "clock", "clock-time-four": "clock", "coolant-temperature": "thermometer.medium",
        "door-sliding-lock": "door.sliding.left.hand.closed", "eye-off-outline": "eye.slash", "garage-variant": "door.garage.closed",
        "history": "clock.arrow.circlepath", "home-alert": "house", "home-circle-outline": "house.circle", "home-switch": "house",
        "home-variant": "house", "hospital-building": "cross.case", "layers-edit": "square.3.layers.3d",
        "layers-triple": "square.3.layers.3d", "lock-open-variant": "lock.open.fill", "map-marker-radius": "mappin.and.ellipse",
        "monitor": "display", "play": "play.fill", "pause": "pause.fill", "stop": "stop.fill", "percent": "percent",
        "pine-tree": "tree", "pipe-valve": "spigot", "printer-3d-nozzle": "printer", "printer-3d-nozzle-heat": "flame",
        "pump": "drop.triangle", "road-variant": "road.lanes", "shower-head": "shower", "solar-power-variant": "sun.max",
        "solar-power-variant-outline": "sun.max", "speaker-off": "speaker.slash", "speedometer": "gauge.with.dots.needle.67percent",
        "stairs": "stairs", "storage-tank": "cylinder", "tape-measure": "ruler", "thermometer-lines": "thermometer.medium",
        "timer-cancel-outline": "timer", "timer-off-outline": "timer", "volume-minus": "speaker.wave.1", "volume-plus": "speaker.wave.3",
        "wall": "square.stack.3d.up", "wall-sconce-flat": "light.panel", "water-alert": "drop.triangle", "water-outline": "drop",
        "water-percent": "humidity", "water-sync": "drop.circle", "watering-can": "drop.fill", "wave-arrow-down": "arrow.down.to.line",
        "wave-arrow-up": "arrow.up.to.line", "map": "map", "shield": "shield",
        "account-circle": "person.crop.circle", "bell": "bell", "magnify": "magnifyingglass", "delete": "trash",
    ]

    private static let fuzzy: [(String, String)] = [
        ("light", "lightbulb"), ("lamp", "lamp.table"), ("thermo", "thermometer.medium"), ("water", "drop"),
        ("heat", "heat.waves"), ("radiator", "heater.vertical"), ("fan", "fan"), ("door", "door.left.hand.closed"),
        ("gate", "door.sliding.left.hand.closed"), ("garage", "door.garage.closed"), ("clock", "clock"), ("lock", "lock"), ("camera", "camera"),
        ("speaker", "hifispeaker"), ("tv", "tv"), ("music", "music.note"), ("solar", "sun.max"), ("power", "bolt"), ("battery", "battery.75"),
        ("weather", "cloud.sun"), ("home", "house"), ("calendar", "calendar"), ("clock", "clock"),
        ("chart", "chart.xyaxis.line"), ("account", "person"), ("cellphone", "iphone"), ("alert", "exclamationmark.triangle"),
        ("pump", "drop.triangle"), ("pipe", "spigot"), ("snow", "snowflake"), ("bed", "bed.double"), ("sofa", "sofa"),
    ]
}
