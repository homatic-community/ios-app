#if DEBUG
import SwiftUI

/// Catalog cases for the more-info sheet: the camera picture (and the sideways full screen) and the domain controls.
@MainActor
enum MoreInfoStories {
    static var all: [Story] { camera + controls }

    private static func story(_ title: String, _ entity: String, _ variants: [(String, JSON)], height: CGFloat = 760,
                              landscape: Bool = false) -> Story {
        var s = Story("Részletek", title, ["entity": .string(entity)], variants: variants.map { ($0.0, [entity: $0.1]) })
        s.kind = .moreInfo(height: height, landscape: landscape)
        return s
    }

    static func humidifier(_ state: String, mode: String = "auto") -> JSON {
        var a: [String: JSON] = ["friendly_name": "Gyerekszoba párásító", "min_humidity": 30, "max_humidity": 80,
                                 "available_modes": ["auto", "normal"], "device_class": "humidifier", "supported_features": 1]
        if state != "unavailable" {
            a["humidity"] = 55
            a["current_humidity"] = 47
            a["mode"] = .string(mode)
            a["action"] = .string(state == "on" ? "humidifying" : "off")
        }
        return st(state, a)
    }

    static let camera: [Story] = [
        story("Kamera", "camera.bejarat", [("álló", Stories.camera),
                                            ("nem elérhető", st("unavailable", ["friendly_name": "Bejárat kamera"]))]),
        story("Kamera – elfordítva", "camera.bejarat", [("alap", Stories.camera)], height: 680, landscape: true),
        live(story("Kamera – élő", "camera.bejarat", [("alap", Stories.camera)])),
        live(story("Kamera – élő, elfordítva", "camera.bejarat", [("alap", Stories.camera)], height: 680, landscape: true)),
    ]

    /// The camera streams (the shared `CameraStreams` feed reaches the sheet).
    private static func live(_ s: Story) -> Story {
        var s = s
        s.liveCameras = [s.config["entity"]?.string ?? ""]
        return s
    }

    static let weather = st("partlycloudy", ["friendly_name": "Kismaros", "temperature": -1.6, "apparent_temperature": -4.2,
                                             "dew_point": -3.6, "humidity": 87, "pressure": 1028, "wind_speed": 6.2,
                                             "wind_gust_speed": 11.1, "wind_bearing": 45, "visibility": 24.1, "uv_index": 1,
                                             "cloud_coverage": 22, "temperature_unit": "°C", "pressure_unit": "hPa",
                                             "wind_speed_unit": "km/h", "visibility_unit": "km",
                                             "attribution": "Data provided by AccuWeather", "supported_features": 3])

    static func light(_ state: String, modes: [JSON], mode: String? = nil) -> JSON {
        var a: [String: JSON] = ["friendly_name": "Nappali lámpa", "supported_color_modes": .array(modes),
                                 "min_color_temp_kelvin": 2202, "max_color_temp_kelvin": 6535]
        if state == "on" {
            a["brightness"] = 180
            a["color_mode"] = mode.map { .string($0) } ?? modes.first ?? "onoff"
            if mode == "color_temp" {
                a["color_temp_kelvin"] = 3000
                a["hs_color"] = [27.8, 56.9]
                a["rgb_color"] = [255, 177, 110]
            } else if mode != nil {
                a["hs_color"] = [210, 70]
                a["rgb_color"] = [77, 153, 255]
            }
        }
        return st(state, a)
    }

    static let controls: [Story] = [
        story("Lámpa", "light.nappali", [
            ("szín + színhő, színes", light("on", modes: ["color_temp", "hs"], mode: "hs")),
            ("szín + színhő, meleg fehér", light("on", modes: ["color_temp", "hs"], mode: "color_temp")),
            ("csak színhő", light("on", modes: ["color_temp"], mode: "color_temp")),
            ("csak fényerő", light("on", modes: ["brightness"])),
            ("ki", light("off", modes: ["color_temp", "hs"])),
        ], height: 1100),
        story("Időjárás", "weather.kismaros", [("napi", weather),
                                               ("nem elérhető", st("unavailable", ["friendly_name": "Kismaros"]))], height: 1700),
        story("Párásító", "humidifier.gyerekszoba", [("be", humidifier("on")), ("ki", humidifier("off", mode: "normal")),
                                                     ("nem elérhető", humidifier("unavailable"))]),
        story("Ventilátor", "fan.halo", [
            ("be", st("on", ["friendly_name": "Hálószoba ventilátor", "percentage": 66, "percentage_step": 33.33,
                             "oscillating": true, "preset_modes": ["normal", "sleep"], "preset_mode": "sleep"])),
            ("ki/be csak", st("off", ["friendly_name": "Hálószoba ventilátor"])),
        ]),
        story("Klíma ventilátor mód", "climate.nappali", [
            ("hűt", st("cool", ["friendly_name": "Nappali klíma", "temperature": 24, "current_temperature": 26.1,
                                "hvac_modes": ["off", "cool", "heat"], "fan_modes": ["auto", "low", "high"], "fan_mode": "auto"])),
        ]),
        story("Vízmelegítő", "water_heater.boiler", [
            ("eco", st("eco", ["friendly_name": "HMV", "temperature": 50, "current_temperature": 46, "min_temp": 30, "max_temp": 60,
                               "operation_list": ["eco", "performance", "off"], "operation_mode": "eco"])),
        ]),
        story("Redőny pozíció", "cover.nappali", [("félig", Stories.cover("open", 45))]),
        story("Szelep", "valve.locsolo", [
            ("nyitva", st("open", ["friendly_name": "Locsoló szelep", "current_position": 100, "supported_features": 15])),
        ]),
        story("Porszívó", "vacuum.robi", [("dokkolva", st("docked", ["friendly_name": "Robi", "supported_features": 13340]))]),
        story("Riasztó", "alarm_control_panel.otthon", [
            ("hatástalanítva", st("disarmed", ["friendly_name": "Riasztó", "supported_features": 7, "code_arm_required": false])),
            ("élesítve, kóddal", st("armed_away", ["friendly_name": "Riasztó", "supported_features": 7, "code_format": "number"])),
        ]),
        story("Szöveg", "text.program_nev", [
            ("szöveg", st("Watering", ["friendly_name": "Program neve", "mode": "text", "min": 1, "max": 32])),
            ("jelszó", st("********", ["friendly_name": "Ecodan jelszó", "mode": "password", "min": 0, "max": 32])),
        ]),
        story("Dátum", "date.locsolas_kezdete", [("alap", st("2026-01-01", ["friendly_name": "Locsolás kezdete"]))]),
        story("Idő", "time.locsolas_inditas", [("alap", st("08:25:00", ["friendly_name": "Locsolás indítása"]))]),
        story("Input datetime", "input_datetime.ebresztes", [
            ("dátum + idő", st("2026-12-02 06:30:00", ["friendly_name": "Ébresztés", "has_date": true, "has_time": true])),
        ]),
        story("Időzítő", "timer.lampak", [
            ("fut", st("active", ["friendly_name": "Lámpák lekapcsolása", "duration": "0:10:00", "remaining": "0:04:12"])),
            ("áll", st("idle", ["friendly_name": "Lámpák lekapcsolása", "duration": "0:10:00"])),
        ]),
        story("Számláló", "counter.mosas", [("alap", st("12", ["friendly_name": "Mosások", "step": 1]))]),
        story("Frissítés", "update.hikvision", [
            ("elérhető", st("on", ["friendly_name": "Hikvision Doorbell Update", "installed_version": "3.0.35",
                                   "latest_version": "3.0.36", "in_progress": false, "supported_features": 29])),
            ("telepít", st("on", ["friendly_name": "Hikvision Doorbell Update", "installed_version": "3.0.35",
                                  "latest_version": "3.0.36", "in_progress": true, "supported_features": 29])),
        ]),
    ]
}
#endif
