#if DEBUG
import SwiftUI

/// Hand-written catalog cases: every `CardView` branch at least once, plus the states that tend to break.
@MainActor
enum Stories {
    static let all: [Story] = handWritten + MusicMock.stories + SiriMock.stories + ProfileStory.stories + OnboardingStory.stories + WidgetStory.stories
        + MoreInfoStories.all + StrategyStories.all
        + RealDashboards.stories + RealDashboards.requested

    static var groups: [String] {
        var seen: [String] = []
        for s in all where !seen.contains(s.group) { seen.append(s.group) }
        return seen
    }

    /// Shot target ("story@variant") → story + variant.
    static func find(_ shotID: String) -> (Story, Story.Variant)? {
        for s in all { for v in s.variants where s.shotID(v) == shotID { return (s, v) } }
        return nil
    }

    // MARK: - Entities

    static let longName = "Nappali mennyezeti lámpa a kanapé fölött (bal oldali sor)"

    static let lightOn = st("on", ["friendly_name": "Nappali lámpa", "brightness": 180, "color_mode": "hs",
                                   "rgb_color": [255, 180, 90], "supported_color_modes": ["hs", "color_temp"]], ago: 300)
    static let lightOff = st("off", ["friendly_name": "Nappali lámpa", "supported_color_modes": ["hs", "color_temp"]])
    static let unavailable = st("unavailable", ["friendly_name": "Nappali lámpa", "restored": true])
    static let unknown = st("unknown", ["friendly_name": "Nappali lámpa"])

    static func climate(_ state: String, action: String?, current: Double = 21.3, target: Double = 22) -> JSON {
        var a: [String: JSON] = ["friendly_name": "Nappali termosztát", "current_temperature": .number(current),
                                 "temperature": .number(target), "min_temp": 5, "max_temp": 30, "target_temp_step": 0.5,
                                 "hvac_modes": ["off", "heat", "auto"], "preset_mode": "none", "preset_modes": ["none", "eco", "away"]]
        if let action { a["hvac_action"] = .string(action) }
        return st(state, a)
    }

    static func cover(_ state: String, _ pos: Int) -> JSON {
        st(state, ["friendly_name": "Hálószoba redőny", "device_class": "shutter", "current_position": .number(Double(pos)),
                   "supported_features": 15])
    }

    static func lock(_ state: String) -> JSON { st(state, ["friendly_name": "Bejárati ajtó", "supported_features": 1]) }

    static func media(_ state: String) -> JSON {
        st(state, ["friendly_name": "Nappali hangszóró", "volume_level": 0.35, "is_volume_muted": false,
                   "media_title": "Weightless", "media_artist": "Marconi Union", "media_album_name": "Weightless",
                   "supported_features": 152_511])
    }

    static func temp(_ v: String, name: String = "Nappali hőmérséklet") -> JSON {
        st(v, ["friendly_name": .string(name), "unit_of_measurement": "°C", "device_class": "temperature", "state_class": "measurement"])
    }

    static let humidity = st("48.27", ["friendly_name": "Nappali páratartalom", "unit_of_measurement": "%",
                                       "device_class": "humidity", "state_class": "measurement"])
    static let power = st("1234.5678", ["friendly_name": "Ház fogyasztás", "unit_of_measurement": "W",
                                        "device_class": "power", "state_class": "measurement"])
    static let energy = st("5321.4", ["friendly_name": "Napi energia", "unit_of_measurement": "kWh",
                                      "device_class": "energy", "state_class": "total_increasing"])
    static let battery = st("23", ["friendly_name": "Ajtózár akku", "unit_of_measurement": "%", "device_class": "battery"])
    static let door = st("on", ["friendly_name": "Bejárati ajtó nyitva", "device_class": "door"], ago: 120)
    static let motion = st("off", ["friendly_name": "Előszoba mozgás", "device_class": "motion"])
    static let person = st("home", ["friendly_name": "István", "user_id": "u-1", "entity_picture": .string(MockBackend.placeholderImage)])
    static let weather = st("partlycloudy", ["friendly_name": "Otthon", "temperature": 7.4, "humidity": 81,
                                             "temperature_unit": "°C", "wind_speed": 12.2])
    static let camera = st("idle", ["friendly_name": "Bejárat kamera", "entity_picture": .string(MockBackend.placeholderImage)])
    static let sw = st("on", ["friendly_name": "Kávéfőző"])
    static let automation = st("on", ["friendly_name": "Esti világítás", "last_triggered": "2026-12-01T17:00:00+00:00"])
    static let select = st("Komfort", ["friendly_name": "Fűtési mód", "options": ["Komfort", "Eco", "Távol"]])
    static let scene = st("2026-12-01T18:00:00+00:00", ["friendly_name": "Mozi mód"])

    /// Heat pump energy counters, a COP and an outdoor sensor for the apexcharts statistics stories.
    static let apexEnergy: [String: JSON] = [
        "sensor.hp_aram_hmv": st("2318.3", ["friendly_name": "Hőszivattyú áram – melegvíz", "unit_of_measurement": "kWh",
                                            "device_class": "energy", "state_class": "total_increasing"]),
        "sensor.hp_aram_futes": st("5308.6", ["friendly_name": "Hőszivattyú áram – fűtés", "unit_of_measurement": "kWh",
                                              "device_class": "energy", "state_class": "total_increasing"]),
        "sensor.hp_cop": st("2.5", ["friendly_name": "COP", "state_class": "measurement"]),
        "sensor.kinti": temp("13.6", name: "Kinti hőmérséklet"),
        // daily "yesterday" values (measurement, unit only in the card): a big heat, a small electric and a near-zero one
        "sensor.hp_ho_tegnap": st("101.4", ["friendly_name": "Fűtés hő tegnap", "state_class": "measurement"]),
        "sensor.hp_aram_tegnap": st("29.8", ["friendly_name": "Fűtés áram tegnap", "state_class": "measurement"]),
        "sensor.hp_hmv_aram_tegnap": st("0.5", ["friendly_name": "HMV áram tegnap", "state_class": "measurement"]),
    ]

    /// A small "home" used by the multi-card stories.
    static let home: [String: JSON] = [
        "light.nappali": lightOn, "light.konyha": st("off", ["friendly_name": "Konyha lámpa"]),
        "climate.nappali": climate("heat", action: "heating"),
        "cover.haloszoba": cover("open", 60), "lock.bejarat": lock("locked"),
        "media_player.nappali": media("playing"), "sensor.nappali_homerseklet": temp("21.46"),
        "sensor.nappali_paratartalom": humidity, "sensor.haz_fogyasztas": power, "sensor.napi_energia": energy,
        "sensor.zar_akku": battery, "binary_sensor.bejarati_ajto": door, "binary_sensor.eloszoba_mozgas": motion,
        "person.istvan": person, "weather.otthon": weather, "camera.bejarat": camera, "switch.kavefozo": sw,
        "automation.esti_vilagitas": automation, "select.futesi_mod": select, "scene.mozi": scene,
    ]

    // MARK: - Cases

    static var handWritten: [Story] { tiles + mushroom + simpleCards + layout + visibility + templates + graphs + responsiveHeader + feedback + misc + CardStories.all + PluginStories.all }

    static let tiles: [Story] = [
        Story("Tile", "Lámpa", ["type": "tile", "entity": "light.nappali"], variants: [
            ("be", ["light.nappali": lightOn]), ("ki", ["light.nappali": lightOff]),
            ("nem elérhető", ["light.nappali": unavailable]), ("ismeretlen", ["light.nappali": unknown]),
        ]),
        Story("Tile", "Lámpa fényerő csúszkával", ["type": "tile", "entity": "light.nappali",
                                                  "features": [["type": "light-brightness"]], "features_position": "bottom"],
              variants: [("be", ["light.nappali": lightOn]), ("ki", ["light.nappali": lightOff])]),
        Story("Tile", "Inline csúszka", ["type": "tile", "entity": "light.nappali",
                                         "features": [["type": "light-brightness"]], "features_position": "inline"],
              states: ["light.nappali": lightOn]),
        Story("Tile", "Függőleges", ["type": "tile", "entity": "light.nappali", "vertical": true],
              states: ["light.nappali": lightOn]),
        Story("Tile", "Hosszú név", ["type": "tile", "entity": "light.nappali"],
              states: ["light.nappali": st("on", ["friendly_name": .string(longName), "brightness": 255])]),
        Story("Tile", "Termosztát", ["type": "tile", "entity": "climate.nappali"], variants: [
            ("fűt", ["climate.nappali": climate("heat", action: "heating")]),
            ("tétlen", ["climate.nappali": climate("heat", action: "idle", current: 22.4)]),
            ("ki", ["climate.nappali": climate("off", action: "off")]),
        ]),
        Story("Tile", "Redőny", ["type": "tile", "entity": "cover.haloszoba",
                                 "features": [["type": "cover-position"]]], variants: [
            ("nyitva", ["cover.haloszoba": cover("open", 100)]), ("zárva", ["cover.haloszoba": cover("closed", 0)]),
            ("40%", ["cover.haloszoba": cover("open", 40)]),
        ]),
        Story("Tile", "Zár", ["type": "tile", "entity": "lock.bejarat"], variants: [
            ("zárva", ["lock.bejarat": lock("locked")]), ("nyitva", ["lock.bejarat": lock("unlocked")]),
            ("beragadt", ["lock.bejarat": lock("jammed")]),
        ]),
        Story("Tile", "Média hangerővel", ["type": "tile", "entity": "media_player.nappali",
                                           "features": [["type": "media-player-volume-slider"]]], variants: [
            ("szól", ["media_player.nappali": media("playing")]), ("szünet", ["media_player.nappali": media("paused")]),
            ("ki", ["media_player.nappali": st("off", ["friendly_name": "Nappali hangszóró"])]),
        ]),
        Story("Tile", "Szenzor", ["type": "tile", "entity": "sensor.nappali_homerseklet"], variants: [
            ("tizedes", ["sensor.nappali_homerseklet": temp("21.4637")]),
            ("negatív", ["sensor.nappali_homerseklet": temp("-3.5")]),
            ("nem elérhető", ["sensor.nappali_homerseklet": temp("unavailable")]),
        ]),
        Story("Tile", "Szenzor trend görbével", ["type": "tile", "entity": "sensor.nappali_homerseklet", "name": "Kint",
                                                 "features": [["type": "trend-graph", "hours_to_show": 24]], "features_position": "inline"],
              variants: [("inline", ["sensor.nappali_homerseklet": temp("-1.6")])]),
        Story("Tile", "Szenzor trend görbe alul", ["type": "tile", "entity": "sensor.nappali_homerseklet",
                                                   "features": [["type": "trend-graph"]], "features_position": "bottom"],
              states: ["sensor.nappali_homerseklet": temp("21.46")]),
        Story("Tile", "Szenzor state_content", ["type": "tile", "entity": "light.nappali",
                                                "state_content": ["state", "last_changed"]],
              states: ["light.nappali": lightOn]),
        Story("Tile", "Akku (szín állapotból)", ["type": "tile", "entity": "sensor.zar_akku"], states: ["sensor.zar_akku": battery]),
        Story("Tile", "Ajtó (binary_sensor)", ["type": "tile", "entity": "binary_sensor.bejarati_ajto"],
              variants: [("nyitva", ["binary_sensor.bejarati_ajto": door]),
                         ("zárva", ["binary_sensor.bejarati_ajto": st("off", ["friendly_name": "Bejárati ajtó nyitva", "device_class": "door"])])]),
        Story("Tile", "Saját szín és ikon", ["type": "tile", "entity": "switch.kavefozo", "color": "red", "icon": "mdi:coffee"],
              variants: [("be", ["switch.kavefozo": sw]), ("ki", ["switch.kavefozo": st("off", ["friendly_name": "Kávéfőző"])])]),
        Story("Tile", "Hiányzó entitás", ["type": "tile", "entity": "light.nincs_ilyen"], states: [:]),
        Story("Tile", "entity / sensor kártya", ["type": "entity", "entity": "sensor.haz_fogyasztas"],
              states: ["sensor.haz_fogyasztas": power]),
    ]

    static let mushroom: [Story] = [
        Story("Mushroom", "Light csúszkával", ["type": "custom:mushroom-light-card", "entity": "light.nappali",
                                               "show_brightness_control": true],
              variants: [("be", ["light.nappali": lightOn]), ("ki", ["light.nappali": lightOff])]),
        Story("Mushroom", "Climate", ["type": "custom:mushroom-climate-card", "entity": "climate.nappali"],
              states: ["climate.nappali": climate("heat", action: "heating")]),
        Story("Mushroom", "Entity", ["type": "custom:mushroom-entity-card", "entity": "sensor.nappali_paratartalom",
                                     "icon_color": "blue"], states: ["sensor.nappali_paratartalom": humidity]),
        Story("Mushroom", "Person", ["type": "custom:mushroom-person-card", "entity": "person.istvan"],
              variants: [("otthon", ["person.istvan": person]),
                         ("távol", ["person.istvan": st("not_home", ["friendly_name": "István"])])]),
        Story("Mushroom", "Title", ["type": "custom:mushroom-title-card", "title": "Jó estét!", "subtitle": "Minden ajtó zárva"],
              states: [:]),
        Story("Mushroom", "Template", ["type": "custom:mushroom-template-card", "entity": "climate.nappali",
                                       "primary": "Nappali", "secondary": "{{ state_attr('climate.nappali', 'current_temperature') }} °C",
                                       "icon": "mdi:sofa", "icon_color": "orange"],
              states: ["climate.nappali": climate("heat", action: "heating")]),
        Story("Mushroom", "Chips", ["type": "custom:mushroom-chips-card", "chips": [
            ["type": "entity", "entity": "sensor.nappali_homerseklet"],
            ["type": "entity", "entity": "lock.bejarat"],
            ["type": "template", "icon": "mdi:flash", "content": "{{ states('sensor.haz_fogyasztas') }} W"],
            ["type": "conditional", "conditions": [["entity": "binary_sensor.bejarati_ajto", "state": "on"]],
             "chip": ["type": "entity", "entity": "binary_sensor.bejarati_ajto"]],
        ]], variants: [("ajtó nyitva", home), ("ajtó zárva", home.merging(["binary_sensor.bejarati_ajto":
            st("off", ["friendly_name": "Bejárati ajtó nyitva", "device_class": "door"])]) { $1 })]),
        Story("Mushroom", "Bubble gomb + pop-up", ["type": "vertical-stack", "cards": [
            ["type": "custom:bubble-card", "card_type": "button", "entity": "light.nappali", "name": "Nappali",
             "tap_action": ["action": "navigate", "navigation_path": "#nappali"]],
            ["type": "custom:bubble-card", "card_type": "pop-up", "hash": "#nappali", "name": "Nappali", "cards": [
                ["type": "tile", "entity": "light.nappali", "features": [["type": "light-brightness"]]],
                ["type": "tile", "entity": "climate.nappali"]]],
        ]], states: home),
    ]

    static let simpleCards: [Story] = [
        Story("Kártyák", "Button", ["type": "button", "entity": "light.nappali", "show_state": true],
              variants: [("be", ["light.nappali": lightOn]), ("ki", ["light.nappali": lightOff]),
                         ("nem elérhető", ["light.nappali": unavailable])]),
        Story("Kártyák", "Button ikon nélkül, nagy ikonnal", ["type": "vertical-stack", "cards": [
            ["type": "button", "entity": "switch.kavefozo", "show_icon": false],
            ["type": "button", "entity": "switch.kavefozo", "icon_height": "60px", "show_name": false],
        ]], states: ["switch.kavefozo": sw]),
        Story("Kártyák", "Glance", ["type": "glance", "title": "Áttekintés", "entities": [
            "sensor.nappali_homerseklet", "sensor.nappali_paratartalom", "lock.bejarat",
            ["entity": "binary_sensor.eloszoba_mozgas", "name": "Mozgás"], "light.nincs_ilyen",
        ]], states: home),
        Story("Kártyák", "Entities", ["type": "entities", "title": "Nappali", "entities": [
            "light.nappali", "switch.kavefozo",
            ["type": "divider"],
            ["entity": "climate.nappali", "attribute": "current_temperature", "name": "Mért hőmérséklet"],
            ["type": "section", "label": "Szenzorok"],
            "sensor.nappali_paratartalom", "sensor.haz_fogyasztas", "automation.esti_vilagitas",
            ["type": "custom:slider-entity-row", "entity": "light.nappali"],
            "light.nincs_ilyen",
        ]], states: home),
        Story("Kártyák", "Gauge", ["type": "gauge", "entity": "sensor.haz_fogyasztas", "min": 0, "max": 5000,
                                   "severity": ["green": 0, "yellow": 2500, "red": 4000]],
              variants: [("alacsony", ["sensor.haz_fogyasztas": power]),
                         ("közép", ["sensor.haz_fogyasztas": st("3100", ["friendly_name": "Ház fogyasztás", "unit_of_measurement": "W"])]),
                         ("magas", ["sensor.haz_fogyasztas": st("4800", ["friendly_name": "Ház fogyasztás", "unit_of_measurement": "W"])]),
                         ("max felett", ["sensor.haz_fogyasztas": st("7200", ["friendly_name": "Ház fogyasztás", "unit_of_measurement": "W"])]),
                         ("nem elérhető", ["sensor.haz_fogyasztas": st("unavailable", ["friendly_name": "Ház fogyasztás"])])]),
        Story("Kártyák", "Heading", ["type": "vertical-stack", "cards": [
            ["type": "heading", "heading": "Nappali", "icon": "mdi:sofa", "badges": [
                ["type": "entity", "entity": "sensor.nappali_homerseklet"], ["type": "entity", "entity": "light.nappali"]]],
            ["type": "heading", "heading": "Alcím stílus", "heading_style": "subtitle"],
            ["type": "heading", "heading": "Navigál", "tap_action": ["action": "navigate", "navigation_path": "/x"]],
        ]], states: home),
        Story("Kártyák", "Markdown", ["type": "markdown", "title": "Állapot",
                                      "content": "**Bent:** {{ states('sensor.nappali_homerseklet') }} °C\n\nA lámpa: {{ states('light.nappali') }}"],
              variants: [("lámpa be", home), ("lámpa ki", home.merging(["light.nappali": lightOff]) { $1 })]),
        Story("Kártyák", "Markdown ismeretlen sablon", ["type": "markdown",
                                                         "content": "{% for x in states.light %}{{ x.name }}{% endfor %}"],
              states: [:]),
        Story("Kártyák", "Markdown text_only", ["type": "markdown", "text_only": true, "content": "Csak szöveg, keret nélkül."],
              states: [:]),
        // Like the heating dashboard's #komfort pop-up: table with alignments, bold cells, <small> footnote.
        Story("Kártyák", "Markdown táblázat", ["type": "markdown", "content": .string("""
            | Szoba | Cél °C | Most °C | Hiány | % | Súly |
            |:--|--:|--:|--:|--:|--:|
            | Nappali | 21.5 | 21.6 | – | 100 | 30 |
            | Háló | 20 | 19.4 | 0.6 | **40** | 15 |
            | Vendég | – | – | ki | – | 10 |
            **Komfort: 87 %** · súlyozott hiány: 0.12 °C → fűtés: **Low**

            <small>Szobánként 100 %, ha eléri a célt, 0 %, ha ≥ 1 °C-kal elmarad; súly = szobaméret. HMV (`climate.hmv`, súly 20).</small>
            """)], states: [:]),
        Story("Kártyák", "Markdown blokkok", ["type": "markdown", "content": .string("""
            ## Címsor
            Első sor<br>második sor, *dőlt* és <b>félkövér</b>
            - lista elem
            - második elem
            > idézet
            ---
            <small>apró betű
            két sorban</small>
            """)], states: [:]),
        Story("Kártyák", "Weather", ["type": "weather-forecast", "entity": "weather.otthon"],
              variants: [("felhős", ["weather.otthon": weather]),
                         ("eső", ["weather.otthon": st("rainy", ["friendly_name": "Otthon", "temperature": 3])]),
                         ("nem elérhető", ["weather.otthon": st("unavailable", ["friendly_name": "Otthon"])])]),
        Story("Kártyák", "Weather óránként", ["type": "weather-forecast", "entity": "weather.otthon", "forecast_type": "hourly",
                                              "forecast_slots": 6],
              states: ["weather.otthon": weather]),
        // Clear sky after sunset: moon symbols; only daily supported, so twice_daily falls back to daily.
        Story("Kártyák", "Weather éjjel", ["type": "weather-forecast", "entity": "weather.otthon", "forecast_type": "twice_daily"],
              states: ["weather.otthon": st("clear-night", ["friendly_name": "Kismaros", "temperature": -1.6, "temperature_unit": "°C",
                                                            "supported_features": 1]),
                       "sun.sun": st("below_horizon", ["friendly_name": "Sun"])]),
        Story("Kártyák", "Weather csak aktuális", ["type": "weather-forecast", "entity": "weather.otthon", "show_forecast": false,
                                                   "secondary_info_attribute": "humidity"],
              states: ["weather.otthon": weather]),
        Story("Kártyák", "Picture entity", ["type": "picture-entity", "entity": "camera.bejarat"],
              states: ["camera.bejarat": camera]),
        // Offline the live stream can't run: the still stands in (same as before the first frame on a real server).
        Story("Kártyák", "Picture entity – élő kamera", ["type": "picture-entity", "entity": "camera.bejarat", "camera_view": "live"],
              variants: [("élő", ["camera.bejarat": camera]),
                         ("nem elérhető", ["camera.bejarat": st("unavailable", ["friendly_name": "Bejárat kamera"])])]),
        Story("Kártyák", "Media (mini-media-player)", ["type": "custom:mini-media-player", "entity": "media_player.nappali"],
              variants: [("szól", ["media_player.nappali": media("playing")]),
                         ("ki", ["media_player.nappali": st("off", ["friendly_name": "Nappali hangszóró"])])]),
        Story("Kártyák", "Ismeretlen típus", ["type": "custom:valami-uj-kartya", "entity": "light.nappali"], states: [:]),
    ]

    static let layout: [Story] = [
        Story("Elrendezés", "Grid négyzetes", ["type": "grid", "columns": 3, "title": "Rács", "cards": [
            ["type": "button", "entity": "light.nappali"], ["type": "button", "entity": "light.konyha"],
            ["type": "button", "entity": "switch.kavefozo"], ["type": "button", "entity": "lock.bejarat"],
        ]], states: home),
        Story("Elrendezés", "Grid nem négyzetes", ["type": "grid", "columns": 2, "square": false, "cards": [
            ["type": "tile", "entity": "light.nappali"], ["type": "tile", "entity": "light.konyha"],
            ["type": "tile", "entity": "climate.nappali"],
        ]], states: home),
        Story("Elrendezés", "Vertical stack", ["type": "vertical-stack", "cards": [
            ["type": "tile", "entity": "light.nappali"], ["type": "tile", "entity": "cover.haloszoba"],
        ]], states: home),
        Story("Elrendezés", "Horizontal stack", ["type": "horizontal-stack", "cards": [
            ["type": "button", "entity": "light.nappali"], ["type": "button", "entity": "switch.kavefozo"],
            ["type": "gauge", "entity": "sensor.nappali_paratartalom"],
        ]], states: home),
        Story("Elrendezés", "Fél szélességű tile-ok szekcióban", ["type": "vertical-stack", "cards": [
            ["type": "grid", "columns": 2, "square": false, "cards": [
                ["type": "tile", "entity": "light.nappali"], ["type": "tile", "entity": "climate.nappali"],
                ["type": "tile", "entity": "lock.bejarat"], ["type": "tile", "entity": "sensor.nappali_homerseklet"]]],
        ]], states: home),
    ] + TextSize.allCases.filter { [.xSmall, .medium, .xLarge].contains($0) }.map(textSizeStory)

    /// Three tiles a row as on a phone dashboard: the in-app text size decides how much of the names fits.
    static func textSizeStory(_ size: TextSize) -> Story {
        var s = Story("Elrendezés", "Szövegméret – \(size.rawValue)", ["type": "grid", "columns": 3, "square": false, "cards": [
            ["type": "tile", "entity": "light.nappali"], ["type": "tile", "entity": "light.konyha"],
            ["type": "tile", "entity": "climate.nappali"], ["type": "tile", "entity": "lock.bejarat"],
            ["type": "tile", "entity": "sensor.nappali_homerseklet"], ["type": "tile", "entity": "switch.kavefozo"],
        ]], states: home)
        s.textSize = size
        return s
    }

    static let visibility: [Story] = [
        Story("Láthatóság", "Conditional", ["type": "conditional",
                                             "conditions": [["entity": "light.nappali", "state": "on"]],
                                             "card": ["type": "markdown", "content": "A lámpa ég – ez a kártya csak ilyenkor látszik."]],
              variants: [("teljesül", ["light.nappali": lightOn]), ("nem teljesül", ["light.nappali": lightOff])]),
        Story("Láthatóság", "visibility state / numeric", ["type": "vertical-stack", "cards": [
            ["type": "markdown", "content": "Mindig látszik"],
            ["type": "markdown", "content": "Csak ha nyitva az ajtó",
             "visibility": [["condition": "state", "entity": "binary_sensor.bejarati_ajto", "state": "on"]]],
            ["type": "markdown", "content": "Csak ha 1000 W felett",
             "visibility": [["condition": "numeric_state", "entity": "sensor.haz_fogyasztas", "above": 1000]]],
        ]], variants: [("minden látszik", home),
                       ("rejtve", home.merging(["binary_sensor.bejarati_ajto": st("off", ["device_class": "door"]),
                                                "sensor.haz_fogyasztas": st("300", ["unit_of_measurement": "W"])]) { $1 })]),
        Story("Láthatóság", "visibility screen", ["type": "vertical-stack", "cards": [
            ["type": "markdown", "content": "Csak mobilon (max 767px)",
             "visibility": [["condition": "screen", "media_query": "(max-width: 767px)"]]],
            ["type": "markdown", "content": "Csak széles képernyőn (min 768px)",
             "visibility": [["condition": "screen", "media_query": "(min-width: 768px)"]]],
        ]], states: [:], widths: [390, 1024]),
    ]

    static let templates: [Story] = [
        Story("Sablonok", "Auto-entities (entities köré)", ["type": "custom:auto-entities", "card": ["type": "entities", "title": "Égő lámpák"],
                                                            "filter": ["template": "{{ states.light | selectattr('state','eq','on') | map(attribute='entity_id') | list }}"]],
              states: home, templates: ["{{ states.light | selectattr('state','eq','on') | map(attribute='entity_id') | list }}":
                                            ["light.nappali", "switch.kavefozo"]]),
        Story("Sablonok", "Auto-entities üres, show_empty: false", ["type": "custom:auto-entities", "show_empty": false,
                                                                    "card": ["type": "entities"], "filter": ["template": "{{ [] }}"]],
              states: [:], templates: ["{{ [] }}": []]),
        Story("Sablonok", "Template tile függőleges", ["type": "custom:mushroom-template-card", "layout": "vertical",
                                                       "primary": "{{ states('sensor.nappali_homerseklet') }} °C",
                                                       "secondary": "Nappali", "icon": "mdi:thermometer", "icon_color": "red"],
              states: home),
        // TestFlight 2026-12-22: icon and state spilled out of vertical room cards in cells shorter than their content.
        Story("Sablonok", "Függőleges template tile-ok szűk négyzetes gridben", ["type": "grid", "columns": 4, "cards": .array(
            ["Nappali", "Konyha", "Háló", "Fürdő", "Előszoba"].map { room -> JSON in
                ["type": "custom:mushroom-template-card", "layout": "vertical", "primary": .string(room),
                 "secondary": "{{ states('sensor.nappali_homerseklet') }} °C · 66 % · ⚡ 0 W",
                 "icon": "mdi:radiator", "icon_color": "green"]
            })],
              states: home),
    ]

    /// The Otthon fixture's header and badges with `layout: responsive`: one row when wide, stacked on a phone.
    static var responsiveHeader: [Story] {
        guard case .object(var v)? = (try? MockBackend.loadFixture("otthon-uj"))?["dashboards"]?["otthon-uj"]?["views"]?.array?.first,
              case .object(var header)? = v["header"] else { return [] }
        header["layout"] = "responsive"
        header["card"] = ["type": "markdown", "text_only": true, "content": "4 °C kint · kapuk zárva"]
        v["header"] = .object(header)
        v["sections"] = []
        // A short line and one badge: they fit side by side even on the phone-wide canvas the 1024 pt layout is drawn on.
        v["badges"] = .array(Array(v["badges"]?.array?.prefix(1) ?? []))
        var s = Story(group: "Nézet", title: "Fejléc – responsive", config: .object(v),
                      variants: [.init(name: "pillanatkép", states: [:])], kind: .view(fixture: "otthon-uj"))
        s.widths = [390, 1024]
        return [s]
    }

    static let graphs: [Story] = [
        Story("Grafikonok", "History graph (számok)", ["type": "history-graph", "title": "Hőmérséklet", "hours_to_show": 24,
                                                       "entities": ["sensor.nappali_homerseklet", ["entity": "sensor.nappali_paratartalom", "name": "Pára"]]],
              states: home),
        Story("Grafikonok", "History graph (nagy, rows 6)", ["type": "history-graph", "title": "Kinti hőmérséklet", "hours_to_show": 24,
                                                              "entities": [["entity": "sensor.nappali_homerseklet"]],
                                                              "grid_options": ["columns": 12, "rows": 6]],
              states: home),
        Story("Grafikonok", "History graph (idősáv)", ["type": "history-graph", "hours_to_show": 12,
                                                       "entities": ["light.nappali", "binary_sensor.eloszoba_mozgas", "lock.bejarat"]],
              states: home),
        Story("Grafikonok", "Statistics graph", ["type": "statistics-graph", "title": "Fogyasztás (30 nap)",
                                                 "entities": ["sensor.haz_fogyasztas"], "days_to_show": 30, "period": "day"],
              states: home),
        Story("Grafikonok", "ApexCharts", ["type": "custom:apexcharts-card", "graph_span": "2d", "header": ["title": "Bent / kint"],
                                           "series": [["entity": "sensor.nappali_homerseklet", "name": "Bent"],
                                                      ["entity": "sensor.kinti", "name": "Kint"]]],
              states: home.merging(["sensor.kinti": temp("4.2", name: "Kinti hőmérséklet")]) { $1 }),
        Story("Grafikonok", "ApexCharts statisztika évenként", [
            "type": "custom:apexcharts-card", "graph_span": "5y", "span": ["end": "year"], "header": ["title": "Hőszivattyú évente"],
            "yaxis": [["min": 1, "max": 10000, "apex_config": ["logarithmic": true, "tickAmount": 4]]],
            "series": [
                ["entity": "sensor.hp_aram_hmv", "name": "Melegvíz", "type": "column", "color": "#2a78d6",
                 "statistics": ["type": "change", "period": "month"], "group_by": ["func": "sum", "duration": "1y"]],
                ["entity": "sensor.hp_aram_futes", "name": "Fűtés", "type": "column", "color": "#eb6834",
                 "statistics": ["type": "change", "period": "month"], "group_by": ["func": "sum", "duration": "1y"]],
                ["entity": "sensor.hp_cop", "name": "COP", "type": "column", "color": "#1baf7a", "float_precision": 2,
                 "statistics": ["type": "mean", "period": "month"], "group_by": ["func": "avg", "duration": "1y"]],
                ["entity": "sensor.kinti", "name": "Kint °C", "type": "column", "color": "#7a7974", "float_precision": 1,
                 "statistics": ["type": "mean", "period": "month"], "group_by": ["func": "avg", "duration": "1y"]],
            ]],
              states: apexEnergy),
        // 14 daily columns on a log axis: labels thin out, values under the bottom (min 0.5) are not drawn below the axis
        Story("Grafikonok", "ApexCharts napi oszlop, logaritmikus", [
            "type": "custom:apexcharts-card", "graph_span": "14d", "span": ["end": "day"],
            "header": ["show": true, "title": "Napi energia (14 nap)"],
            "yaxis": [["min": 0.5, "max": 200, "decimals": 0, "apex_config": ["logarithmic": true, "tickAmount": 4]]],
            "series": [
                ["entity": "sensor.hp_ho_tegnap", "name": "Fűtés hő", "type": "column", "color": "#eb6834", "unit": "kWh",
                 "statistics": ["type": "mean", "period": "day"]],
                ["entity": "sensor.hp_aram_tegnap", "name": "Fűtés áram", "type": "column", "color": "#eda100", "unit": "kWh",
                 "statistics": ["type": "mean", "period": "day"]],
                ["entity": "sensor.hp_hmv_aram_tegnap", "name": "HMV áram", "type": "column", "color": "#1baf7a", "unit": "kWh",
                 "statistics": ["type": "mean", "period": "day"]],
                ["entity": "sensor.hp_cop", "name": "COP", "type": "column", "color": "#008300", "float_precision": 2,
                 "statistics": ["type": "mean", "period": "day"]],
            ]],
              states: apexEnergy),
        Story("Grafikonok", "ApexCharts havi oszlop, egymásra", [
            "type": "custom:apexcharts-card", "graph_span": "6month", "stacked": true, "header": ["title": "Áram havonta"],
            "series": [
                ["entity": "sensor.hp_aram_hmv", "name": "Melegvíz", "type": "column", "statistics": ["type": "change", "period": "month"]],
                ["entity": "sensor.hp_aram_futes", "name": "Fűtés", "type": "column", "statistics": ["type": "change", "period": "month"]],
            ]],
              states: apexEnergy),
        Story("Grafikonok", "Energy hálózati semlegesség", ["type": "energy-grid-neutrality-gauge"], states: [:]),
    ]

    /// Spinner on slow calls and the failure snackbar. The shots use presets; in the catalog tapping goes through the
    /// mock's service behaviour (1.5 s delay, timeout, HA error).
    static let feedback: [Story] = [
        Story("Visszajelzés", "Tile – folyamatban", ["type": "tile", "entity": "light.nappali"],
              states: ["light.nappali": lightOff])
            .with(behavior: .delay(ms: 1500), slow: ["light.nappali"]),
        Story("Visszajelzés", "Button card – folyamatban", ["type": "button", "entity": "light.nappali", "show_state": true],
              states: ["light.nappali": lightOff])
            .with(behavior: .delay(ms: 1500), slow: ["light.nappali"]),
        Story("Visszajelzés", "Entity row toggle – folyamatban", ["type": "entities", "entities": ["switch.kavefozo", "light.nappali"]],
              states: ["switch.kavefozo": sw, "light.nappali": lightOn])
            .with(behavior: .delay(ms: 1500), slow: ["switch.kavefozo"]),
        Story("Visszajelzés", "Hiba-snackbar", ["type": "tile", "entity": "light.nappali"],
              states: ["light.nappali": lightOn])
            .with(behavior: .serverError("Entity light.nappali is unavailable"),
                  toast: ActionError(title: "Nappali lámpa", message: String(localized: "The server is not responding"),
                                     autoDismiss: false)),
        Story("Visszajelzés", "Hiba-snackbar (timeout)", ["type": "tile", "entity": "light.nappali"],
              states: ["light.nappali": lightOn])
            .with(behavior: .timeout),
        // No card entity: the key comes from the action's target – the same one the confirmed call runs under.
        Story("Visszajelzés", "Megerősítés utáni loader", ["type": "button", "name": "Kapu nyitás", "icon": "mdi:gate",
                                                          "tap_action": ["action": "perform-action", "perform_action": "script.kapu_nyitas",
                                                                         "target": ["entity_id": "script.kapu_nyitas"],
                                                                         "confirmation": ["text": "Kinyitod a kaput?"]]],
              states: ["script.kapu_nyitas": st("off", ["friendly_name": "Kapu nyitás"])])
            .with(behavior: .delay(ms: 1500), slow: ["script.kapu_nyitas"]),
    ]

    static let misc: [Story] = [
        Story("Egyéb", "Ház (több kártya)", ["type": "vertical-stack", "cards": [
            ["type": "custom:mushroom-chips-card", "chips": [["type": "entity", "entity": "person.istvan"],
                                                             ["type": "entity", "entity": "weather.otthon"]]],
            ["type": "grid", "columns": 2, "square": false, "cards": [
                ["type": "tile", "entity": "light.nappali", "features": [["type": "light-brightness"]]],
                ["type": "tile", "entity": "light.konyha"],
                ["type": "tile", "entity": "climate.nappali"], ["type": "tile", "entity": "lock.bejarat"]]],
            ["type": "entities", "entities": ["switch.kavefozo", "select.futesi_mod", "scene.mozi"]],
        ]], states: home),
    ]
}
/// Every view of every dashboard in the fixture snapshots (`ios-app/fixtures/*.json`), one story each.
@MainActor
enum RealDashboards {
    static let stories: [Story] = MockBackend.fixtureNames().flatMap(stories(fixture:))

    /// `HA_FIXTURE_STORIES=<name>`: a fixture outside the top level, or every fixture in a folder but its `all.json`
    /// (`plugin-gallery`: one per plugin). Only on request – they're not in the catalog or the baseline.
    static let requested: [Story] = {
        guard let v = ProcessInfo.processInfo.environment["HA_FIXTURE_STORIES"], !v.isEmpty else { return [] }
        let dir = MockBackend.fixturesDirectory.appendingPathComponent(v)
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return stories(fixture: v) }
        return files.filter { $0.hasSuffix(".json") && $0 != "all.json" }.sorted()
            .flatMap { stories(fixture: "\(v)/\($0.dropLast(5))") }
    }()

    private static func stories(fixture name: String) -> [Story] {
        guard let f = try? MockBackend.loadFixture(name) else { return [] }
        let dashboards = f["dashboards"]?.object ?? [:]
        let titles = Dictionary((f["dashboard_list"]?.array ?? []).compactMap { d in
            d["url_path"]?.string.map { ($0, d["title"]?.string ?? $0) } }, uniquingKeysWith: { a, _ in a })
        return dashboards.keys.sorted().flatMap { path -> [Story] in
            let views = dashboards[path]?["views"]?.array ?? []
            return views.enumerated().map { i, v in
                Story(group: "Dashboard: \(titles[path] ?? path)", title: "\(i + 1). \(v["title"]?.string ?? v["path"]?.string ?? "Nézet")",
                      config: v, variants: [.init(name: "pillanatkép", states: [:])], kind: .view(fixture: name))
            }
        }
    }
}
#endif
