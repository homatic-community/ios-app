#if DEBUG
import SwiftUI

/// Catalog cases for the built-in cards beyond the basics (light, thermostat, alarm, lists, pictures, energy…) and the
/// custom cards button-card / mini-graph-card / layout-card.
@MainActor
enum CardStories {
    static var all: [Story] { dials + panels + lists + pictures + info + alerts + energy + powerCards + fallbacks + custom + filters }

    static func humidifier(_ state: String) -> JSON {
        st(state, ["friendly_name": "Hálószoba párásító", "humidity": 50, "current_humidity": 44, "min_humidity": 30,
                   "max_humidity": 70, "action": .string(state == "on" ? "humidifying" : "off")])
    }

    static func alarm(_ state: String, code: Bool = false) -> JSON {
        var a: [String: JSON] = ["friendly_name": "Riasztó", "supported_features": 63]
        if code { a["code_format"] = "number" }
        return st(state, a)
    }

    static func power(_ name: String, _ w: String) -> JSON {
        st(w, ["friendly_name": .string(name), "unit_of_measurement": "W", "device_class": "power", "state_class": "measurement"])
    }

    static let distributionStates: [String: JSON] = [
        "sensor.halozat_teljesitmeny": power("Hálózat", "820"), "sensor.napelem_teljesitmeny": power("Napelem", "2340"),
        "sensor.akku_teljesitmeny": power("Akkumulátor", "610"),
    ]

    static let consumers: [(String, String, String)] = [
        ("sensor.huto_teljesitmeny", "Hűtő", "120"), ("sensor.mosogep_teljesitmeny", "Mosógép", "1850"),
        ("sensor.suto_teljesitmeny", "Sütő", "2200"), ("sensor.tv_teljesitmeny", "TV", "95"),
        ("sensor.boiler_teljesitmeny", "Bojler", "1500"), ("sensor.router_teljesitmeny", "Router", "12"),
    ]
    static var consumerStates: [String: JSON] { Dictionary(uniqueKeysWithValues: consumers.map { ($0.0, power($0.1, $0.2)) }) }

    static let dials: [Story] = [
        Story("Light kártya", "Fényerő gyűrű", ["type": "light", "entity": "light.nappali"], variants: [
            ("be", ["light.nappali": Stories.lightOn]), ("ki", ["light.nappali": Stories.lightOff]),
            ("nem elérhető", ["light.nappali": Stories.unavailable]),
            ("csak ki/be", ["light.nappali": st("on", ["friendly_name": "Nappali lámpa", "supported_color_modes": ["onoff"]])]),
        ]),
        Story("Termosztát kártya", "Fűtés", ["type": "thermostat", "entity": "climate.nappali"], variants: [
            ("fűt", ["climate.nappali": Stories.climate("heat", action: "heating")]),
            ("tétlen", ["climate.nappali": Stories.climate("heat", action: "idle", current: 22.4)]),
            ("ki", ["climate.nappali": Stories.climate("off", action: "off")]),
            ("nem elérhető", ["climate.nappali": st("unavailable", ["friendly_name": "Nappali termosztát"])]),
        ]),
        Story("Termosztát kártya", "Párásító", ["type": "humidifier", "entity": "humidifier.halo"], variants: [
            ("be", ["humidifier.halo": humidifier("on")]), ("ki", ["humidifier.halo": humidifier("off")]),
        ]),
    ]

    static let panels: [Story] = [
        Story("Riasztó", "Alarm panel", ["type": "alarm-panel", "entity": "alarm_control_panel.otthon"], variants: [
            ("hatástalanítva", ["alarm_control_panel.otthon": alarm("disarmed")]),
            ("élesítve", ["alarm_control_panel.otthon": alarm("armed_away")]),
            ("riaszt", ["alarm_control_panel.otthon": alarm("triggered")]),
        ]),
        Story("Riasztó", "Alarm panel kóddal", ["type": "alarm-panel", "entity": "alarm_control_panel.otthon",
                                                "states": ["arm_home", "arm_away", "arm_night"]],
              states: ["alarm_control_panel.otthon": alarm("disarmed", code: true)]),
    ]

    static let lists: [Story] = [
        Story("Listák", "Teendőlista", ["type": "todo-list", "entity": "todo.bevasarlas"],
              states: ["todo.bevasarlas": st("3", ["friendly_name": "Bevásárlólista"])]),
        Story("Listák", "Naptár", ["type": "calendar", "entities": ["calendar.csalad"]],
              states: ["calendar.csalad": st("off", ["friendly_name": "Család"])]),
        Story("Listák", "Napló", ["type": "logbook", "entities": ["lock.bejarat", "binary_sensor.bejarati_ajto"], "hours_to_show": 24],
              states: Stories.home),
    ]

    static let pictures: [Story] = [
        Story("Képek", "Picture", ["type": "picture", "image": "/local/demo.jpg"], states: [:]),
        Story("Képek", "Picture elements", ["type": "picture-elements", "image": "/local/alaprajz.png", "title": "Földszint",
                                            "elements": [
                                                ["type": "state-icon", "entity": "light.nappali", "style": ["top": "35%", "left": "25%"]],
                                                ["type": "state-label", "entity": "sensor.nappali_homerseklet", "style": ["top": "60%", "left": "25%"]],
                                                ["type": "state-badge", "entity": "sensor.nappali_paratartalom", "style": ["top": "45%", "left": "70%"]],
                                                ["type": "conditional", "conditions": [["entity": "binary_sensor.bejarati_ajto", "state": "on"]],
                                                 "elements": [["type": "icon", "icon": "mdi:door-open", "style": ["top": "80%", "left": "85%"]]]],
                                            ]],
              states: Stories.home),
        Story("Képek", "Picture elements képréteg", ["type": "picture-elements", "image": "/local/alaprajz.png",
                                                     "elements": [
                                                         ["type": "conditional",
                                                          "conditions": [["condition": "numeric_state", "entity": "sensor.nappali_homerseklet", "above": 25]],
                                                          "elements": [["type": "image", "image": "/local/goz.png",
                                                                        "style": ["top": "35%", "left": "25%", "width": "30%"]]]],
                                                         ["type": "image", "image": "/local/kep.png", "style": ["top": "70%", "left": "75%", "width": "120px"]],
                                                         ["type": "state-label", "entity": "sensor.nappali_homerseklet", "prefix": "fent ",
                                                          "style": ["top": "60%", "left": "25%"]],
                                                     ]],
              variants: [
                  ("meleg", ["sensor.nappali_homerseklet": Stories.temp("38.2")]),
                  ("hideg", ["sensor.nappali_homerseklet": Stories.temp("4.8")]),
              ]),
        // A full-card state_image layer, and the same spot with no transform (centred), scale(0.7) alone (HA drops the
        // centring: top-left corner on the spot) and translate(-50%,-50%) scale(0.7) (centred, smaller).
        Story("Képek", "Picture elements transform", ["type": "picture-elements", "image": "/local/alaprajz.png",
                                                      "elements": [
                                                          ["type": "image", "entity": "light.nappali", "tap_action": "none",
                                                           "state_image": ["on": "/local/goz.png", "off": "/local/kep.png"],
                                                           "style": ["top": "50%", "left": "50%", "width": "100%"]],
                                                          ["type": "state-icon", "entity": "light.nappali", "style": ["top": "30%", "left": "20%"]],
                                                          ["type": "state-icon", "entity": "light.nappali",
                                                           "style": ["top": "30%", "left": "20%", "transform": "scale(0.7)"]],
                                                          ["type": "state-icon", "entity": "light.nappali",
                                                           "style": ["top": "30%", "left": "60%", "transform": "translate(-50%,-50%) scale(0.7)"]],
                                                          ["type": "state-label", "entity": "sensor.nappali_homerseklet",
                                                           "style": ["top": "95%", "font-size": "10px"]],
                                                      ]],
              states: Stories.home),
    ]

    static let info: [Story] = [
        Story("Info kártyák", "Óra", ["type": "clock", "clock_size": "medium", "show_seconds": true], states: [:]),
        Story("Info kártyák", "Óra nagy", ["type": "clock", "clock_size": "large", "title": "Budapest"], states: [:]),
        Story("Info kártyák", "Sensor grafikonnal", ["type": "sensor", "entity": "sensor.nappali_homerseklet", "graph": "line"],
              states: Stories.home),
        Story("Info kártyák", "Sensor grafikon nélkül", ["type": "sensor", "entity": "sensor.haz_fogyasztas"], states: Stories.home),
        Story("Info kártyák", "Statistic (hónap)", ["type": "statistic", "entity": "sensor.napi_energia", "stat_type": "change",
                                                    "period": ["calendar": ["period": "month"]]], states: Stories.home),
        Story("Info kártyák", "Statistic (átlag ma)", ["type": "statistic", "entity": "sensor.nappali_homerseklet", "stat_type": "mean"],
              states: Stories.home),
        Story("Info kártyák", "Növény", ["type": "plant-status", "entity": "plant.monstera"], variants: [
            ("rendben", ["plant.monstera": st("ok", ["friendly_name": "Monstera", "moisture": 42, "temperature": 21.5, "conductivity": 640,
                                                    "brightness": 1800, "battery": 88])]),
            ("száraz", ["plant.monstera": st("problem", ["friendly_name": "Monstera", "moisture": 8, "temperature": 21.5,
                                                         "conductivity": 640, "brightness": 1800, "battery": 88,
                                                         "problem": "moisture low"])]),
        ]),
        {
            var s = Story("Info kártyák", "Terület", ["type": "area", "area": "nappali"],
                          states: Stories.home.merging(["binary_sensor.nappali_mozgas":
                                                            st("on", ["friendly_name": "Nappali mozgás", "device_class": "motion"])]) { $1 })
            s.areas = [["area_id": "nappali", "name": "Nappali"]]
            s.registry = ["light.nappali", "light.konyha", "switch.kavefozo", "sensor.nappali_homerseklet", "sensor.nappali_paratartalom",
                          "binary_sensor.nappali_mozgas"].map { ["ei": .string($0), "ai": "nappali"] }
            return s
        }(),
        Story("Info kártyák", "Térkép", ["type": "map", "entities": ["person.istvan", "zone.home"]],
              states: ["person.istvan": st("not_home", ["friendly_name": "István", "latitude": 47.4979, "longitude": 19.0402]),
                       "zone.home": st("0", ["friendly_name": "Otthon", "latitude": 47.52, "longitude": 19.08, "radius": 300])]),
        Story("Info kártyák", "Térkép hely nélkül", ["type": "map", "entities": ["person.istvan"]],
              states: ["person.istvan": st("home", ["friendly_name": "István"])]),
        Story("Info kártyák", "Iframe érvénytelen cím", ["type": "iframe", "url": "javascript:alert(1)", "title": "Weboldal"], states: [:]),
        Story("Info kártyák", "Eloszlás", ["type": "distribution", "entities": ["sensor.halozat_teljesitmeny", "sensor.napelem_teljesitmeny",
                                                                               "sensor.akku_teljesitmeny"]],
              states: distributionStates),
        Story("Info kártyák", "Eloszlás egyedi színekkel", ["type": "distribution", "title": "Teljesítmény", "entities": [
            ["entity": "sensor.halozat_teljesitmeny", "name": "Hálózat", "color": "purple"],
            ["entity": "sensor.napelem_teljesitmeny", "name": "Nap", "color": "#ffb300"],
            ["entity": "sensor.akku_teljesitmeny", "color": "green"],
        ]], states: distributionStates),
        Story("Info kártyák", "Eloszlás sok elemmel", ["type": "distribution", "title": "Fogyasztók", "entities": .array(consumers.map { .string($0.0) })],
              states: consumerStates),
        Story("Info kártyák", "Eloszlás sok elemmel kinyitva", ["type": "distribution", "title": "Fogyasztók", "expand_legend": true,
                                                               "entities": .array(consumers.map { .string($0.0) })],
              states: consumerStates),
        Story("Info kártyák", "Eloszlás nem numerikus", ["type": "distribution", "entities": ["sensor.halozat_teljesitmeny",
                                                                                            "sensor.napelem_teljesitmeny", "sensor.akku_teljesitmeny"]],
              states: distributionStates.merging([
                  "sensor.napelem_teljesitmeny": st("unavailable", ["friendly_name": "Napelem"]),
                  "sensor.akku_teljesitmeny": st("-450", ["friendly_name": "Akkumulátor", "unit_of_measurement": "W", "device_class": "power"]),
              ]) { $1 }),
    ]

    static let energy: [Story] = [
        Story("Energia", "Időszak választó", ["type": "energy-date-selection"], states: [:]),
        Story("Energia", "Fogyasztás grafikon", ["type": "energy-usage-graph"], states: [:]),
        Story("Energia", "Napelem grafikon", ["type": "energy-solar-graph"], states: [:]),
        Story("Energia", "Gáz grafikon", ["type": "energy-gas-graph"], states: [:]),
        Story("Energia", "Víz grafikon", ["type": "energy-water-graph"], states: [:]),
        Story("Energia", "Források táblázat", ["type": "energy-sources-table"], states: [:]),
        Story("Energia", "Energiaáramlás", ["type": "energy-distribution"], states: [:]),
        Story("Energia", "Saját napelem-felhasználás", ["type": "energy-solar-consumed-gauge"], states: [:]),
        Story("Energia", "Önellátás", ["type": "energy-self-sufficiency-gauge"], states: [:]),
        Story("Energia", "Alacsony szén-dioxid", ["type": "energy-carbon-consumed-gauge"], variants: [
            ("van CO2 adat", ["sensor.co2_signal_grid_fossil_fuel_percentage": st("38", ["friendly_name": "Fosszilis arány",
                                                                                            "unit_of_measurement": "%"])]),
            ("nincs CO2 adat", [:]),
        ]),
        Story("Energia", "Eszközök", ["type": "energy-devices-graph"], states: [:]),
        Story("Energia", "Eszközök részletes", ["type": "energy-devices-detail-graph"], states: [:]),
        Story("Energia", "Hálózati egyenleg", ["type": "energy-grid-balance"], states: [:]),
        Story("Energia", "Hálózati egyenleg címmel", ["type": "energy-grid-balance", "title": "Mai egyenleg"], states: [:]),
    ]

    static func door(_ state: String) -> JSON {
        st(state, ["friendly_name": "Bejárati ajtó", "device_class": "door"], ago: 300)
    }

    static let alerts: [Story] = [
        Story("Riasztás kártya", "Ajtó", ["type": "alert", "entity": "binary_sensor.bejarati_ajto"], variants: [
            ("nyitva", ["binary_sensor.bejarati_ajto": door("on")]), ("zárva", ["binary_sensor.bejarati_ajto": door("off")]),
            ("nem elérhető", ["binary_sensor.bejarati_ajto": st("unavailable", ["friendly_name": "Bejárati ajtó"])]),
        ]),
        Story("Riasztás kártya", "Saját színek", ["type": "alert", "entity": "binary_sensor.bejarati_ajto", "alert_color": "orange",
                                                  "clear_color": "green", "name": "Ajtó"], variants: [
            ("nyitva", ["binary_sensor.bejarati_ajto": door("on")]), ("zárva", ["binary_sensor.bejarati_ajto": door("off")]),
        ]),
        Story("Riasztás kártya", "Zár", ["type": "alert", "entity": "lock.bejarat", "pulse": true], variants: [
            ("nyitva", ["lock.bejarat": st("unlocked", ["friendly_name": "Bejárati zár"], ago: 120)]),
            ("zárva", ["lock.bejarat": st("locked", ["friendly_name": "Bejárati zár"], ago: 120)]),
        ]),
        Story("Riasztás kártya", "Riasztó függőleges", ["type": "alert", "entity": "alarm_control_panel.haz", "vertical": true],
              variants: [
            ("riaszt", ["alarm_control_panel.haz": st("triggered", ["friendly_name": "Riasztó"], ago: 60)]),
            ("élesítve", ["alarm_control_panel.haz": st("armed_away", ["friendly_name": "Riasztó"], ago: 60)]),
        ]),
        Story("Riasztás kártya", "Állapot nélkül", ["type": "alert", "entity": "cover.garazs", "hide_state": true],
              states: ["cover.garazs": st("open", ["friendly_name": "Garázskapu", "device_class": "garage"])]),
        Story("Riasztás kártya", "Rossz domain", ["type": "alert", "entity": "light.nappali"], states: ["light.nappali": Stories.lightOn]),
        Story("Riasztás kártya", "Régi entity-button", ["type": "entity-button", "entity": "light.nappali"],
              states: ["light.nappali": Stories.lightOn]),
    ]

    /// Cards nothing can draw (no native view, no plugin): the stand-in by what their config holds.
    static let fallbacks: [Story] = [
        Story("Helyettesítő kártya", "Termosztát", ["type": "custom:simple-thermostat", "entity": "climate.nappali",
                                                    "sensors": [["entity": "sensor.nappali_paratartalom"]],
                                                    "control": ["hvac": ["heat": true]]], states: Stories.home),
        Story("Helyettesítő kártya", "Időjárás", ["type": "custom:weather-card", "entity": "weather.otthon", "details": true],
              states: Stories.home),
        Story("Helyettesítő kártya", "Százalék sáv", ["type": "custom:bar-card", "entity": "sensor.nappali_paratartalom",
                                                      "name": "Páratartalom"], states: Stories.home),
        Story("Helyettesítő kártya", "Nagy szám", ["type": "custom:bignumber-card", "entity": "sensor.haz_fogyasztas"],
              states: Stories.home),
        Story("Helyettesítő kártya", "Lámpa", ["type": "custom:compact-light-card", "entity": "light.nappali"], states: Stories.home),
        Story("Helyettesítő kártya", "Több entitás", ["type": "custom:room-card-minimalist", "title": "Nappali",
                                                      "entities": [["entity": "light.nappali", "name": "Mennyezeti"],
                                                                   "climate.nappali",
                                                                   ["entity": "media_player.nappali",
                                                                    "tap_action": ["action": "perform-action",
                                                                                   "target": ["entity_id": "switch.kavefozo"]]]],
                                                      "sensor": "sensor.nappali_homerseklet"], states: Stories.home),
        Story("Helyettesítő kártya", "Entitás nélkül", ["type": "custom:navbar-card",
                                                        "routes": [["url": "/lovelace/0", "icon": "mdi:home"]]], states: Stories.home),
        Story("Helyettesítő kártya", "Nem létező entitás", ["type": "custom:simple-thermostat", "entity": "climate.nincs_ilyen"],
              states: Stories.home),
    ]

    /// The mock Energy settings' power sensors: grid (+ import / − export), solar and the three devices.
    static func powerStates(grid: String, solar: String, washer: String = "1850", fridge: String = "120", tv: String = "95")
        -> [String: JSON] {
        [MockBackend.gridPower: power("Hálózat", grid), MockBackend.solarPower: power("Napelem", solar),
         "sensor.mock_device_washer_power": power("Mosógép", washer), "sensor.mock_device_fridge_power": power("Hűtő", fridge),
         "sensor.mock_device_tv_power": power("TV", tv)]
    }

    static let powerCards: [Story] = [
        Story("Teljesítmény", "Források grafikon", ["type": "power-sources-graph"], variants: [
            ("vételezés", powerStates(grid: "1240", solar: "860")), ("betáplálás", powerStates(grid: "-1500", solar: "3600")),
        ]),
        Story("Teljesítmény", "Források grafikon jelmagyarázat nélkül", ["type": "power-sources-graph", "show_legend": false,
                                                                         "title": "Teljesítmény ma"],
              states: powerStates(grid: "1240", solar: "860")),
        Story("Teljesítmény", "Sankey", ["type": "power-sankey"], variants: [
            ("vételezés", powerStates(grid: "1240", solar: "860")),
            ("betáplálás", powerStates(grid: "-1500", solar: "3600")),
            ("csak hálózat", powerStates(grid: "2065", solar: "0")),
            ("nincs fogyasztás", powerStates(grid: "0", solar: "0", washer: "0", fridge: "0", tv: "0")),
        ]),
        Story("Teljesítmény", "Sankey címmel, 2 eszköz", ["type": "power-sankey", "title": "Most", "max_devices": 2],
              states: powerStates(grid: "1240", solar: "860")),
    ]

    /// A room row like a real dashboard's: no entity of its own, a nested room button (icon, name, a JS temperature
    /// field) and a nested graph button holding a mini-graph-card, placed by `grid-template-areas`.
    static let buttonCardRoom: JSON = [
        "type": "custom:button-card", "show_icon": false, "show_name": false, "show_state": false,
        "tap_action": ["action": "none"],
        "styles": ["card": [["height": "72px"], ["padding": "10px 14px"]],
                   "grid": [["grid-template-areas": #""room room graph" "room room graph""#]]],
        "custom_fields": [
            "room": ["do_not_eval": true, "card": [
                "type": "custom:button-card", "entity": "climate.nappali", "name": "Nappali", "icon": "mdi:sofa",
                "show_state": false,
                "styles": ["card": [["background": "transparent"], ["border": "none"]],
                           "grid": [["grid-template-areas": #""i n" "i temperature""#]],
                           "icon": [["color": "[[[ return states['climate.nappali']?.attributes.hvac_action === 'heating' ? '#ff9800' : 'var(--state-icon-color)'; ]]]"]]],
                "custom_fields": ["temperature": """
                [[[ const t = states['climate.nappali']?.attributes.current_temperature;
                    return t == null ? '— °C' : Number(t).toLocaleString('hu-HU', { maximumFractionDigits: 1 }) + ' °C'; ]]]
                """],
            ]],
            "graph": ["card": [
                "type": "custom:button-card", "show_icon": false, "show_name": false, "show_state": false,
                "styles": ["card": [["background": "transparent"]]],
                "custom_fields": ["plot": ["card": [
                    "type": "custom:mini-graph-card", "entities": ["sensor.nappali_homerseklet"], "height": 60,
                    "show": ["name": false, "icon": false, "state": false, "legend": false],
                ]]],
            ]],
        ],
    ]

    static func detectorStates(alarm: Bool, details: String) -> [String: JSON] {
        ["input_boolean.det_iroda_flag_a": st(alarm ? "on" : "off", ["friendly_name": "Iroda füst"]),
         "input_text.det_iroda_details": st(details, ["friendly_name": "Iroda részletek"])]
    }

    static func familyStates(home: Bool) -> [String: JSON] {
        ["binary_sensor.anna_otthon": st(home ? "on" : "off", ["friendly_name": "Anna otthon"]),
         "sensor.anna_ikon": st("mdi:face-woman", ["friendly_name": "Anna ikon"]),
         "sensor.anna_program": st("Úszás", ["friendly_name": "Anna program", "idopont": "17:30"])]
    }

    static let custom: [Story] = [
        Story("Custom kártyák", "button-card", ["type": "custom:button-card", "entity": "light.nappali", "show_state": true,
                                                "show_label": true, "label": "Nappali"], variants: [
            ("be", ["light.nappali": Stories.lightOn]), ("ki", ["light.nappali": Stories.lightOff]),
        ]),
        Story("Custom kártyák", "button-card állapot szerint", ["type": "custom:button-card", "entity": "lock.bejarat", "color_type": "card",
                                                                "state": [["value": "locked", "color": "green", "icon": "mdi:lock", "name": "Zárva"],
                                                                          ["value": "unlocked", "color": "red", "icon": "mdi:lock-open", "name": "Nyitva"]]],
              variants: [("zárva", ["lock.bejarat": Stories.lock("locked")]), ("nyitva", ["lock.bejarat": Stories.lock("unlocked")])]),
        Story("Custom kártyák", "button-card template", ButtonCardTemplates.apply(
            ["type": "custom:button-card", "template": "smoke", "entity": "binary_sensor.iroda_fust",
             "state": [["id": "on", "name": "Füst!"]]],
            templates: [
                "base": ["show_state": true, "color_type": "card",
                         "state": [["id": "on", "value": "on", "color": "red"], ["value": "off", "color": "green"]]],
                "smoke": ["template": "base", "icon": "mdi:smoke-detector",
                          "state": [["id": "on", "icon": "mdi:smoke-detector-alert"]]],
            ]),
              variants: [("nincs füst", ["binary_sensor.iroda_fust": st("off", ["friendly_name": "Iroda", "device_class": "smoke"])]),
                         ("füst", ["binary_sensor.iroda_fust": st("on", ["friendly_name": "Iroda", "device_class": "smoke"])])]),
        Story("Custom kártyák", "button-card custom_fields szoba", buttonCardRoom,
              states: Stories.home),
        Story("Custom kártyák", "button-card JS füstjelző", ButtonCardTemplates.apply(
            ["type": "custom:button-card", "template": "detector", "name": "Iroda", "variables": ["detector": "iroda"]],
            templates: ["detector": [
                "variables": [
                    "detector": "",
                    "health": """
                    [[[ const read = s => states['input_boolean.det_' + variables.detector + '_' + s]?.state;
                        if (read('flag_a') === 'on') return 'red';
                        let p; try { p = JSON.parse(states['input_text.det_' + variables.detector + '_details']?.state || ''); }
                        catch (_) { return 'orange'; }
                        return p.smoke || p.battery_low ? 'orange' : 'green'; ]]]
                    """,
                ],
                "entity": "[[[ return 'input_boolean.det_' + variables.detector + '_flag_a'; ]]]",
                "icon": "mdi:smoke-detector-variant", "show_label": true,
                "label": "[[[ return ({red: 'RIASZTÁS', orange: 'Ellenőrizendő', green: 'Rendben'})[variables.health] || 'Nincs adat'; ]]]",
                "styles": ["grid": [["grid-template-areas": #""i n" "i l""#]],
                           "icon": [["color": "[[[ return ({red:'#ef5350',orange:'#ff9800',green:'#43a047'})[variables.health]; ]]]"]]],
            ]]),
              variants: [("rendben", detectorStates(alarm: false, details: #"{"smoke":false,"battery_low":false}"#)),
                         ("ellenőrizendő", detectorStates(alarm: false, details: "nem json")),
                         ("riasztás", detectorStates(alarm: true, details: #"{"smoke":true}"#))]),
        Story("Custom kártyák", "button-card JS családtag", [
            "type": "custom:button-card", "entity": "binary_sensor.anna_otthon", "name": "Anna",
            "icon": "[[[ const i = states['sensor.anna_ikon']?.state; return i?.startsWith('mdi:') ? i : 'mdi:account'; ]]]",
            "show_label": true,
            "label": """
            [[[ const e = states['sensor.anna_program'];
                const esc = s => String(s).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
                if (!e || ['unknown','unavailable'].includes(e.state)) return 'Nincs megadott program';
                return '<b>' + esc(e.attributes.idopont || '') + '</b><br>' + esc(e.state); ]]]
            """,
            "styles": ["grid": [["grid-template-areas": #""i n l""#]],
                       "card": [["opacity": "[[[ return entity?.state === 'on' ? '1' : '0.65'; ]]]"]],
                       "icon": [["color": "[[[ return entity?.state === 'on' ? '#ab47bc' : '#78909c'; ]]]"]]],
        ], variants: [("otthon", familyStates(home: true)), ("távol", familyStates(home: false))]),
        Story("Custom kártyák", "button-card JS sablon", ["type": "custom:button-card", "entity": "switch.kavefozo",
                                                          "name": "[[[ return entity.state ]]]"],
              states: ["switch.kavefozo": Stories.sw]),
        Story("Custom kártyák", "mini-graph-card", ["type": "custom:mini-graph-card", "entities": ["sensor.nappali_homerseklet"],
                                                    "hours_to_show": 24], states: Stories.home),
        Story("Custom kártyák", "mini-graph-card több vonal", ["type": "custom:mini-graph-card", "name": "Hőmérséklet",
                                                               "entities": [["entity": "sensor.nappali_homerseklet", "name": "Bent"],
                                                                            ["entity": "sensor.kinti", "name": "Kint", "color": "#2196f3"]]],
              states: Stories.home.merging(["sensor.kinti": Stories.temp("4.2", name: "Kinti hőmérséklet")]) { $1 }),
        Story("Custom kártyák", "layout-card rács", ["type": "custom:layout-card", "layout_type": "custom:grid-layout",
                                                     "layout": ["grid-template-columns": "1fr 1fr"],
                                                     "cards": [["type": "tile", "entity": "light.nappali"], ["type": "tile", "entity": "light.konyha"],
                                                               ["type": "tile", "entity": "switch.kavefozo"], ["type": "tile", "entity": "lock.bejarat"]]],
              states: Stories.home),
        Story("Custom kártyák", "layout-card vízszintes", ["type": "custom:layout-card", "layout_type": "custom:horizontal-layout",
                                                          "cards": [["type": "button", "entity": "light.nappali"], ["type": "button", "entity": "switch.kavefozo"]]],
              states: Stories.home),
    ]

    static let filters: [Story] = [
        Story("Szűrők", "Entity filter (state)", ["type": "entity-filter",
                                                  "entities": ["light.nappali", "light.konyha", "switch.kavefozo"],
                                                  "conditions": [["condition": "state", "state": "on"]],
                                                  "card": ["type": "glance", "title": "Bekapcsolva"]],
              states: Stories.home),
        Story("Szűrők", "Entity filter (régi state_filter)", ["type": "entity-filter",
                                                              "entities": ["sensor.zar_akku", "sensor.nappali_paratartalom"],
                                                              "state_filter": [["operator": "<", "value": 30]]],
              states: Stories.home),
        Story("Szűrők", "Entity filter üres", ["type": "entity-filter", "entities": ["light.konyha"],
                                                "conditions": [["condition": "state", "state": "on"]]],
              states: Stories.home),
        Story("Szűrők", "Auto-entities show_empty: false, van találat",
              ["type": "custom:auto-entities", "show_empty": false, "card": ["type": "entities", "title": "Égő lámpák"],
               "filter": ["template": "{{ states.light | selectattr('state','eq','on') | map(attribute='entity_id') | list }}"]],
              states: Stories.home,
              templates: ["{{ states.light | selectattr('state','eq','on') | map(attribute='entity_id') | list }}": ["light.nappali"]]),
        Story("Szűrők", "Statistics graph oszlop", ["type": "statistics-graph", "title": "Energia (7 nap)", "entities": ["sensor.napi_energia"],
                                                    "chart_type": "bar", "period": "day", "days_to_show": 7, "stat_types": ["change"]],
              states: Stories.home),
    ]
}
#endif
