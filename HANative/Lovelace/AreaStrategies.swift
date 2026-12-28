import Foundation

/// The frontend's `areas` and `home` dashboard strategies (`strategies/areas`, `strategies/home`) with their view
/// strategies expanded right away. Pure like `DefaultDashboard`, from the same input plus:
/// - `floors`: the floor registry list; `predicted`: `usage_prediction/common_control` entities, null when not loaded;
/// - `config`: the dashboard's `strategy` object (display options, favourites, hidden entities);
/// - `strings`: headings in the app's language (`stringKeys`).
/// Entities go in id order (the frontend: the order the states arrived in). Shared vectors: `fixtures/parity/strategy.json`.
///
/// Differences from the frontend: no links to its own panels (/light, /climate, /security, /config…) and no admin
/// buttons; the home overview has no summary, alert, repairs, updates or shortcut cards and no sidebar – the weather
/// tile is its only summary, shown on every width; empty states are markdown cards; device names are cut from tile and
/// row names instead of `name: {type: entity}`; the home area view has no spacer section before the device sections.
enum AreaStrategies {
    static let stringKeys = [
        "areas", "other_areas", "lights", "covers", "climate", "media_players", "security", "actions", "others",
        "devices", "favorites", "summaries", "weather", "welcome", "welcome_title", "welcome_content", "scenes",
        "automations", "unnamed_device", "on", "off", "other_media_players", "no_devices_title", "no_devices_content",
        "all_organized_title", "all_organized_content",
    ]

    /// `areas`: an overview of area cards by floor, and a subview per area with its entities in groups.
    static func areas(_ input: JSON) -> JSON {
        let h = Home(input), config = input["config"] ?? [:]
        let shown = h.areas(hidden: strings(config["areas_display"]?["hidden"]), order: strings(config["areas_display"]?["order"]))
        var views: [JSON] = [view(["icon": "mdi:home", "path": "home"], h.areasOverview(config, areas: shown))]
        for a in shown {
            let id = a["area_id"]?.string ?? ""
            views.append(view(["title": a["name"] ?? .string(id), "path": .string("areas-\(id)"), "subview": true],
                              h.areaView(id, groups: config["areas_options"]?[id]?["groups_options"])))
        }
        return ["views": .array(views)]
    }

    /// `home`: an overview (favourites, weather, area cards by floor), a subview per area, media players, other devices.
    static func home(_ input: JSON) -> JSON {
        let h = Home(input), config = input["config"] ?? [:]
        var views: [JSON] = [view(["icon": "mdi:home", "path": "overview"], h.homeOverview(config))]
        for a in h.areaList {
            let id = a["area_id"]?.string ?? ""
            views.append(view(["title": a["name"] ?? .string(id), "path": .string("areas-\(id)"), "subview": true],
                              h.homeArea(id, config: config)))
        }
        views.append(view(["title": .string(h.s("media_players")), "path": "media-players", "subview": true,
                           "icon": "mdi:multimedia"], h.homeMediaPlayers()))
        views.append(view(["title": .string(h.s("devices")), "path": "other-devices", "subview": true, "icon": "mdi:devices"],
                          h.homeOtherDevices()))
        return ["views": .array(views)]
    }

    private static func view(_ base: [String: JSON], _ generated: JSON) -> JSON {
        .object(base.merging(generated.object ?? [:]) { $1 })
    }

    static func strings(_ j: JSON?) -> [String]? { j?.array?.compactMap(\.string) }

    /// The frontend's `orderCompare`: listed ids first in list order, the rest after, in their own order.
    static func ordered(_ ids: [String], by order: [String]) -> [String] {
        ids.enumerated().sorted { a, b in
            let x = order.firstIndex(of: a.element) ?? .max, y = order.firstIndex(of: b.element) ?? .max
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
    }

    static func floorIcon(_ floor: JSON?) -> String {
        if let icon = floor?["icon"]?.string { return icon }
        switch floor?["level"]?.int {
        case 0: return "mdi:home-floor-0"
        case 1: return "mdi:home-floor-1"
        case 2: return "mdi:home-floor-2"
        case 3: return "mdi:home-floor-3"
        case -1: return "mdi:home-floor-negative-1"
        default: return "mdi:home"
        }
    }

    /// `generateEntityFilter`'s options; `area: .some(nil)` matches entities without an area.
    struct Filter {
        var domains: Set<String>?
        var deviceClasses: Set<String>?
        var area: String??
        var categories: Set<String>? = ["none"]
        var hiddenPlatforms: Set<String>?
        var hiddenDomains: Set<String>?

        init(_ domains: String..., deviceClasses: [String]? = nil, area: String?? = nil, category: String? = "none") {
            self.domains = domains.isEmpty ? nil : Set(domains)
            self.deviceClasses = deviceClasses.map(Set.init)
            self.area = area
            categories = category.map { [$0] }
        }
    }

    static let lightFilters = [Filter("light")]
    static let climateFilters = [
        Filter("climate"), Filter("humidifier"), Filter("fan"), Filter("water_heater"),
        Filter("cover", deviceClasses: ["awning", "blind", "curtain", "shade", "shutter", "window", "none"]),
        Filter("binary_sensor", deviceClasses: ["window"]),
    ]
    static let securityFilters = [
        Filter("camera"), Filter("alarm_control_panel"), Filter("lock"),
        Filter("cover", deviceClasses: ["door", "garage", "gate", "window"]),
        Filter("binary_sensor", deviceClasses: ["lock", "door", "window", "garage_door", "opening", "carbon_monoxide", "gas",
                                                "glass_break", "moisture", "safety", "smoke", "tamper"]),
        Filter("binary_sensor", deviceClasses: ["tamper"], category: "diagnostic"),
    ]
    static let mediaPlayerFilters = [Filter("media_player")]
    static var otherDevicesFilter: Filter {
        var f = Filter(area: .some(nil), category: nil)
        f.hiddenPlatforms = ["automation", "script", "hassio", "backup", "mobile_app", "zone", "person"]
        f.hiddenDomains = ["ai_task", "automation", "configurator", "device_tracker", "event", "geo_location", "notify",
                           "persistent_notification", "script", "sun", "tag", "todo", "zone", "assist_satellite",
                           "conversation", "stt", "tts"]
        return f
    }

    /// The area-controls buttons of the areas overview (no switches: nobody knows what they switch).
    static let areaControls: [(String, Filter)] = [
        ("light", Filter("light")), ("fan", Filter("fan")),
    ] + ["shutter", "blind", "curtain", "shade", "awning", "garage", "gate", "door", "window", "damper"].map {
        ("cover-\($0)", Filter("cover", deviceClasses: [$0]))
    }

    /// The registries and states the strategies read, with the frontend's entity context.
    struct Home {
        let states: [String: JSON]
        let ids: [String]
        let rows: [String: JSON]
        let devices: [String: JSON]
        let areaList: [JSON]
        let areaByID: [String: JSON]
        let floorList: [JSON]
        let predicted: [String]?
        let stringTable: JSON

        init(_ input: JSON) {
            states = input["states"]?.object ?? [:]
            ids = states.keys.sorted()
            var rows: [String: JSON] = [:]
            for r in input["entities"]?.array ?? [] { if let id = r["ei"]?.string, rows[id] == nil { rows[id] = r } }
            self.rows = rows
            devices = Dictionary((input["devices"]?.array ?? []).compactMap { d in d["id"]?.string.map { ($0, d) } }) { a, _ in a }
            areaList = input["areas"]?.array ?? []
            areaByID = Dictionary(areaList.compactMap { a in a["area_id"]?.string.map { ($0, a) } }) { a, _ in a }
            floorList = input["floors"]?.array ?? []
            predicted = input["predicted"]?.isNull == false ? AreaStrategies.strings(input["predicted"]) ?? [] : nil
            stringTable = input["strings"] ?? [:]
        }

        func s(_ key: String) -> String { stringTable[key]?.string ?? key }
        func domain(_ id: String) -> String { String(id.split(separator: ".").first ?? "") }
        func attr(_ id: String, _ key: String) -> JSON? { states[id]?["a"]?[key] }
        func floor(_ id: String?) -> JSON? { id.flatMap { f in floorList.first { $0["floor_id"]?.string == f } } }

        func deviceID(_ id: String) -> String? {
            rows[id]?["di"]?.string.flatMap { devices[$0] != nil ? $0 : nil }
        }

        /// The entity's own area, else its device's – when that area exists.
        func areaID(_ id: String) -> String? {
            let a = rows[id]?["ai"]?.string ?? deviceID(id).flatMap { devices[$0]?["area_id"]?.string }
            return a.flatMap { areaByID[$0] != nil ? $0 : nil }
        }

        /// `list_for_display` sends the category as an index: 0 config, 1 diagnostic.
        func category(_ id: String) -> String {
            switch rows[id]?["ec"] {
            case .number(0)?: return "config"
            case .number(1)?: return "diagnostic"
            case .string(let s)?: return s
            default: return "none"
            }
        }

        func isHidden(_ id: String) -> Bool {
            guard let h = rows[id]?["hb"], !h.isNull else { return false }
            return h.bool != false
        }

        func matches(_ id: String, _ f: Filter) -> Bool {
            guard states[id] != nil else { return false }
            let d = domain(id)
            if let ds = f.domains, !ds.contains(d) { return false }
            if let ds = f.hiddenDomains, ds.contains(d) { return false }
            if let dc = f.deviceClasses, !dc.contains(attr(id, "device_class")?.string ?? "none") { return false }
            if isHidden(id) { return false }
            if let a = f.area, areaID(id) != a { return false }
            if let c = f.categories, !c.contains(category(id)) { return false }
            if let p = f.hiddenPlatforms {
                guard let r = rows[id] else { return false }
                if let pl = r["pl"]?.string, p.contains(pl) { return false }
            }
            return true
        }

        /// `findEntities`: filter by filter, each match once.
        func find(_ filters: [Filter], in list: [String]? = nil, excluding: [String]? = nil) -> [String] {
            var seen: Set<String> = [], out: [String] = []
            let excluded = Set(excluding ?? [])
            for f in filters {
                for id in list ?? ids where !seen.contains(id) && !excluded.contains(id) && matches(id, f) {
                    seen.insert(id); out.append(id)
                }
            }
            return out
        }

        func areas(hidden: [String]?, order: [String]?) -> [JSON] {
            let shown = areaList.filter { !(hidden ?? []).contains($0["area_id"]?.string ?? "") }
            guard let order else { return shown }
            let byID = Dictionary(shown.compactMap { a in a["area_id"]?.string.map { ($0, a) } }) { a, _ in a }
            return AreaStrategies.ordered(shown.compactMap { $0["area_id"]?.string }, by: order).compactMap { byID[$0] }
        }

        /// The device's name, else "Unnamed device".
        func deviceName(_ id: String) -> String {
            let d = devices[id]
            let n = d?["name_by_user"]?.string ?? d?["name"]?.string ?? ""
            return n.isEmpty ? s("unnamed_device") : n
        }

        /// Friendly name without its device's name in front, nil when nothing is left to cut.
        func shortName(_ id: String) -> String? {
            guard let d = deviceID(id), let full = attr(id, "friendly_name")?.string else { return nil }
            let dev = devices[d]?["name_by_user"]?.string ?? devices[d]?["name"]?.string ?? ""
            guard !dev.isEmpty, full.count > dev.count, full.hasPrefix(dev) else { return nil }
            let short = full.dropFirst(dev.count).trimmingCharacters(in: .whitespaces)
            return short.isEmpty ? nil : short
        }

        func heading(_ text: String, icon: String? = nil, style: String? = nil) -> [String: JSON] {
            var h: [String: JSON] = ["type": "heading", "heading": .string(text)]
            if let icon { h["icon"] = .string(icon) }
            if let style { h["heading_style"] = .string(style) }
            return h
        }

        /// `computeAreaTileCardConfig(hass, true)`: cameras as pictures, the rest as tiles with their main control.
        func tile(_ id: String) -> JSON {
            if domain(id) == "camera" {
                return ["type": "picture-entity", "entity": .string(id), "show_state": false, "show_name": false,
                        "grid_options": ["columns": 6, "rows": 2]]
            }
            var c: [String: JSON] = ["type": "tile", "entity": .string(id)]
            if let f = feature(id) { c["features"] = [["type": .string(f)]] }
            return .object(c)
        }

        func feature(_ id: String) -> String? {
            let sf = Int(attr(id, "supported_features")?.double ?? 0)
            switch domain(id) {
            case "light":
                let modes = Set(AreaStrategies.strings(attr(id, "supported_color_modes")) ?? [])
                return modes.isDisjoint(with: ["hs", "xy", "rgb", "rgbw", "rgbww", "color_temp", "brightness", "white"])
                    ? nil : "light-brightness"
            case "cover": return sf & 3 != 0 ? "cover-open-close" : nil
            case "climate": return sf & 3 != 0 ? "target-temperature" : nil
            case "water_heater": return sf & 1 != 0 ? "target-temperature" : nil
            case "fan": return sf & 1 != 0 ? "fan-speed" : nil
            case "alarm_control_panel": return "alarm-modes"
            case "lock": return "lock-commands"
            default: return nil
            }
        }

        func sensorBadges(_ area: JSON) -> [JSON] {
            var badges: [JSON] = []
            if let t = area["temperature_entity_id"]?.string { badges.append(["entity": .string(t), "type": "entity", "color": "red"]) }
            if let h = area["humidity_entity_id"]?.string { badges.append(["entity": .string(h), "type": "entity", "color": "indigo"]) }
            return badges
        }

        /// 2–3 columns by the number of sections; a single section spans two.
        func sectionsView(_ sections: [[String: JSON]], badges: [JSON]? = nil) -> JSON {
            var sections = sections
            if sections.count == 1 { sections[0]["column_span"] = 2 }
            var v: [String: JSON] = ["type": "sections", "header": ["badges_position": "bottom"],
                                     "max_columns": .number(Double(min(max(sections.count, 2), 3))),
                                     "sections": .array(sections.map(JSON.object))]
            if let badges { v["badges"] = .array(badges) }
            return .object(v)
        }

        func emptyState(_ title: String, _ content: String) -> JSON {
            ["type": "panel", "cards": [["type": "markdown", "content": .string("## \(title)\n\n\(content)")]]]
        }

        // MARK: areas

        func areasOverview(_ config: JSON, areas shown: [JSON]) -> JSON {
            let floors = AreaStrategies.strings(config["floors_display"]?["order"]).map { order in
                let byID = Dictionary(floorList.compactMap { f in f["floor_id"]?.string.map { ($0, f) } }) { a, _ in a }
                return AreaStrategies.ordered(floorList.compactMap { $0["floor_id"]?.string }, by: order).compactMap { byID[$0] }
            } ?? floorList
            let unassigned = "__unassigned__"
            let groups = (floors + [["floor_id": .string(unassigned), "name": .string(s("other_areas"))]]).compactMap { f -> (JSON, [JSON])? in
                let id = f["floor_id"]?.string
                let inFloor = shown.filter { a in
                    let fid = a["floor_id"]?.string ?? ""
                    return fid.isEmpty ? id == unassigned : fid == id
                }
                return inFloor.isEmpty ? nil : (f, inFloor)
            }
            let sections: [JSON] = groups.map { floor, areas in
                let noFloors = groups.count == 1 && floor["floor_id"]?.string == unassigned
                let title = noFloors ? s("areas") : floor["name"]?.string ?? ""
                let cards = areas.map { areaCard($0, options: config["areas_options"]?[$0["area_id"]?.string ?? ""]) }
                return ["max_columns": 3, "type": "grid",
                        "cards": .array([.object(heading(title, icon: AreaStrategies.floorIcon(floor["floor_id"]?.string == unassigned ? nil : floor),
                                                         style: "title"))] + cards)]
            }
            return ["type": "sections", "max_columns": 3, "sections": .array(sections)]
        }

        func areaCard(_ area: JSON, options: JSON?) -> JSON {
            let id = area["area_id"]?.string ?? ""
            let hidden = (options?["groups_options"]?.object ?? [:]).keys.sorted()
                .flatMap { AreaStrategies.strings(options?["groups_options"]?[$0]?["hidden"]) ?? [] }
            let inArea = ids.filter { rows[$0] != nil && areaID($0) == id && !hidden.contains($0) }
            let controls = AreaStrategies.areaControls.filter { _, f in inArea.contains { matches($0, f) } }.map { JSON.string($0.0) }
            var sensors: [JSON] = []
            if area["temperature_entity_id"]?.string != nil { sensors.append("temperature") }
            if area["humidity_entity_id"]?.string != nil { sensors.append("humidity") }
            let large = options?["card_size"]?.string == "large"
            return ["type": "area", "area": .string(id), "display_type": large ? "camera" : "compact",
                    "sensor_classes": .array(sensors), "exclude_entities": .array(hidden.map(JSON.string)),
                    "features": controls.isEmpty ? [] : [["type": "area-controls", "controls": .array(controls)]],
                    "grid_options": ["rows": large ? 4 : 1, "columns": 12], "features_position": "inline",
                    "navigation_path": .string("areas-\(id)")]
        }

        func areaView(_ id: String, groups: JSON?) -> JSON {
            guard let area = areaByID[id] else { return ["type": "sections", "sections": []] }
            let a: String?? = .some(id)
            func f(_ d: String..., deviceClasses: [String]? = nil) -> Filter {
                var x = Filter(deviceClasses: deviceClasses, area: a)
                x.domains = Set(d)
                return x
            }
            let all: [(key: String, icon: String, filters: [Filter])] = [
                ("lights", "mdi:lamps", [f("light")]),
                ("covers", "mdi:blinds-horizontal", [f("cover"), f("binary_sensor", deviceClasses: ["door", "garage_door", "window"])]),
                ("climate", "mdi:home-thermometer", [f("climate"), f("humidifier"), f("water_heater"), f("fan")]),
                ("media_players", "mdi:multimedia", [f("media_player")]),
                ("security", "mdi:security", [f("alarm_control_panel"), f("lock"), f("camera")]),
                ("actions", "mdi:robot", [f("script", "scene"), f("automation")]),
                ("others", "mdi:shape", [f("vacuum"), f("lawn_mower"), f("valve"), f("switch", "button", "input_boolean", "input_button"),
                                         f("select", "number", "input_select", "input_number", "counter", "timer", "timer_list")]),
            ]
            let sections: [[String: JSON]] = all.compactMap { g in
                var list = find(g.filters).filter { !(AreaStrategies.strings(groups?[g.key]?["hidden"]) ?? []).contains($0) }
                if let order = AreaStrategies.strings(groups?[g.key]?["order"]) { list = AreaStrategies.ordered(list, by: order) }
                guard !list.isEmpty else { return nil }
                return ["type": "grid", "cards": .array([.object(heading(s(g.key), icon: g.icon))] + list.map(tile))]
            }
            return sectionsView(sections, badges: sensorBadges(area))
        }

        // MARK: home

        /// Floors in registry order with their areas, then the areas without a floor.
        func hierarchy() -> (floors: [(floor: JSON, areas: [String])], rest: [String]) {
            let floors = floorList.map { f in
                (f, areaList.filter { $0["floor_id"]?.string == f["floor_id"]?.string && $0["floor_id"]?.string != nil }
                    .compactMap { $0["area_id"]?.string })
            }
            let rest = areaList.filter { ($0["floor_id"]?.string ?? "").isEmpty }.compactMap { $0["area_id"]?.string }
            return (floors, rest)
        }

        func homeAreaCard(_ id: String) -> JSON {
            ["type": "area", "area": .string(id), "display_type": "compact",
             "sensor_classes": areaByID[id]?["temperature_entity_id"]?.string != nil ? ["temperature"] : [],
             "tap_action": ["action": "navigate", "navigation_path": .string("areas-\(id)")], "vertical": true,
             "grid_options": ["rows": 2, "columns": 4]]
        }

        func homeOverview(_ config: JSON) -> JSON {
            let home = hierarchy()
            let floorCount = home.floors.count + (home.rest.isEmpty ? 0 : 1)
            let hasOtherDevices = ids.contains { matches($0, AreaStrategies.otherDevicesFilter) && category($0) == "none" && deviceID($0) != nil }

            var floorSections: [JSON] = []
            for (floor, areas) in home.floors where !areas.isEmpty {
                let title = floorCount > 1 ? floor["name"]?.string ?? "" : s("areas")
                floorSections.append(["type": "grid", "column_span": 3,
                                      "cards": .array([.object(heading(title, icon: AreaStrategies.floorIcon(floor), style: "title"))]
                                                      + areas.map(homeAreaCard))])
            }
            if !home.rest.isEmpty || hasOtherDevices {
                var cards = home.rest.map(homeAreaCard)
                if hasOtherDevices {
                    cards.append(["type": "tile", "entity": "zone.home", "vertical": true, "name": .string(s("devices")),
                                  "icon": "mdi:devices", "hide_state": true,
                                  "tap_action": ["action": "navigate", "navigation_path": "other-devices"],
                                  "grid_options": ["rows": 2, "columns": 4]])
                }
                let title: String? = home.floors.isEmpty && home.rest.isEmpty ? nil
                    : home.floors.isEmpty ? s("areas") : home.rest.isEmpty ? s("devices") : s("other_areas")
                floorSections.append(["type": "grid", "column_span": 3,
                                      "cards": .array((title.map { [.object(heading($0, style: "title"))] } ?? []) + cards)])
            }

            let favourites = (AreaStrategies.strings(config["favorite_entities"]) ?? []).filter { states[$0] != nil }
            let favouritesSection = favouritesSection(favourites, config: config)

            let weather = ids.first { matches($0, Filter("weather")) }
            let summary: JSON? = weather.map { w in
                ["type": "grid", "column_span": 3,
                 "cards": [.object(heading(s("summaries"), style: "title")),
                           ["type": "tile", "entity": .string(w), "name": .string(s("weather")),
                            "state_content": ["temperature", "state"], "grid_options": ["columns": 6]]]]
            }

            if floorSections.isEmpty, favouritesSection == nil, summary == nil {
                return emptyState(s("welcome_title"), s("welcome_content"))
            }
            var view: [String: JSON] = ["type": "sections", "max_columns": 3,
                                        "sections": .array([favouritesSection, summary].compactMap { $0 } + floorSections)]
            if config["hide_welcome_message"]?.bool != true {
                view["header"] = ["layout": "responsive",
                                  "card": ["type": "markdown", "text_only": true, "content": .string("## \(s("welcome"))")]]
            }
            return .object(view)
        }

        /// The `common-controls` section: pinned favourites, the usage predictions in the free slots (a camera takes
        /// two); none when there is nothing to show.
        func favouritesSection(_ pinned: [String], config: JSON) -> JSON? {
            func size(_ id: String) -> Int { domain(id) == "camera" ? 2 : 1 }
            var list: [String]
            if config["hide_suggested_entities"]?.bool == true {
                list = pinned
            } else {
                let limit = max(8, pinned.map(size).reduce(0, +))
                let free = limit - pinned.map(size).reduce(0, +)
                if let predicted, free > 0 {
                    let excluded = Set(AreaStrategies.strings(config["exclude_entities"]) ?? [])
                    var extra: [String] = [], used = 0
                    for id in predicted where states[id] != nil && !isHidden(id) && !excluded.contains(id) && !pinned.contains(id) {
                        if used + size(id) > free { continue }
                        extra.append(id); used += size(id)
                    }
                    list = pinned + extra
                } else {
                    list = pinned
                }
            }
            guard !list.isEmpty else { return nil }
            var head = heading(s("favorites"), style: "title")
            head["visibility"] = [["condition": "view_columns", "min": 2]]
            head["grid_options"] = ["rows": "auto"]
            return ["type": "grid", "column_span": 3, "cards": .array([.object(head)] + list.map(favouriteCard))]
        }

        func favouriteCard(_ id: String) -> JSON {
            domain(id) == "camera"
                ? ["type": "picture-entity", "entity": .string(id), "show_name": false, "show_state": false,
                   "grid_options": ["columns": 6, "rows": 2]]
                : ["type": "tile", "entity": .string(id), "state_content": ["state", "area_name"], "show_entity_picture": true]
        }

        func homeArea(_ id: String, config: JSON) -> JSON {
            guard let area = areaByID[id] else { return ["type": "sections", "sections": []] }
            let inArea = ids.filter { matches($0, Filter(area: .some(id), category: nil)) }
            let lights = find(AreaStrategies.lightFilters, in: inArea, excluding: AreaStrategies.strings(config["light_hidden_entities"]))
            let climate = find(AreaStrategies.climateFilters, in: inArea, excluding: AreaStrategies.strings(config["climate_hidden_entities"]))
            let security = find(AreaStrategies.securityFilters, in: inArea, excluding: AreaStrategies.strings(config["security_hidden_entities"]))
            let media = find(AreaStrategies.mediaPlayerFilters, in: inArea)
            let persons = find([Filter("person", category: nil)], in: inArea)

            var sections: [[String: JSON]] = []
            if !lights.isEmpty {
                let anyOn: JSON = ["condition": "or", "conditions": .array(lights.map { ["condition": "state", "entity": .string($0), "state": "on"] })]
                let target: JSON = ["entity_id": .array(lights.map(JSON.string))]
                var head = heading(s("lights"), icon: "mdi:lamps")
                head["badges"] = [
                    ["type": "button", "icon": "mdi:power", "text": .string(s("off")),
                     "tap_action": ["action": "perform-action", "perform_action": "light.turn_on", "target": target],
                     "visibility": [["condition": "not", "conditions": [anyOn]]]],
                    ["type": "button", "icon": "mdi:power", "color": "orange", "text": .string(s("on")),
                     "tap_action": ["action": "perform-action", "perform_action": "light.turn_off", "target": target],
                     "visibility": [anyOn]],
                ]
                sections.append(["type": "grid", "cards": .array([.object(head)] + lights.map(tile))])
            }
            if !climate.isEmpty {
                sections.append(["type": "grid", "cards": .array([.object(heading(s("climate"), icon: "mdi:home-thermometer"))] + climate.map(tile))])
            }
            if !security.isEmpty {
                sections.append(["type": "grid", "cards": .array([.object(heading(s("security"), icon: "mdi:security"))] + security.map(tile))])
            }
            if !media.isEmpty {
                var head = heading(s("media_players"), icon: "mdi:multimedia")
                head["tap_action"] = ["action": "navigate", "navigation_path": "media-players"]
                sections.append(["type": "grid", "cards": .array([.object(head)] + media.map(tile))])
            }
            let scenes = inArea.filter { matches($0, Filter("scene")) }
            if !scenes.isEmpty {
                sections.append(["type": "grid", "cards": .array([.object(heading(s("scenes"), icon: "mdi:palette"))] + scenes.map(tile))])
            }
            let automations = inArea.filter { matches($0, Filter("automation")) }

            let taken = Set(lights + climate + security + media + persons + scenes + automations)
            var byDevice: [(String, [String])] = [], unassigned: [String] = []
            for e in inArea where !taken.contains(e) {
                guard let d = deviceID(e) else { unassigned.append(e); continue }
                if let i = byDevice.firstIndex(where: { $0.0 == d }) { byDevice[i].1.append(e) } else { byDevice.append((d, [e])) }
            }
            if !unassigned.isEmpty { byDevice.append(("", unassigned)) }
            for (d, list) in byDevice {
                let batteries = list.filter { matches($0, Filter("sensor", deviceClasses: ["battery"], category: nil)) }
                let shown = list.filter { !batteries.contains($0) && category($0) == "none" }
                guard !shown.isEmpty else { continue }
                var head = heading(d.isEmpty ? s("others") : deviceName(d))
                head["badges"] = .array(batteries.prefix(1).map { ["entity": .string($0), "type": "entity", "tap_action": ["action": "more-info"]] })
                sections.append(["type": "grid", "cards": .array([.object(head)] + shown.map { e in
                    var t = tile(e)
                    if t["type"]?.string == "tile", let n = shortName(e) { t = .object((t.object ?? [:]).merging(["name": .string(n)]) { $1 }) }
                    return t
                })])
            }
            if !automations.isEmpty {
                sections.append(["type": "grid", "cards": .array([.object(heading(s("automations"), icon: "mdi:robot"))] + automations.map(tile))])
            }
            if sections.isEmpty { return emptyState(s("no_devices_title"), s("no_devices_content")) }
            return sectionsView(sections, badges: sensorBadges(area))
        }

        func homeMediaPlayers() -> JSON {
            let home = hierarchy()
            let players = find(AreaStrategies.mediaPlayerFilters)
            let floorCount = home.floors.count + (home.rest.isEmpty ? 0 : 1)
            func areaCards(_ areas: [String]) -> [JSON] {
                areas.flatMap { a -> [JSON] in
                    guard let area = areaByID[a] else { return [] }
                    let here = players.filter { areaID($0) == a }
                    guard !here.isEmpty else { return [] }
                    var head = heading(area["name"]?.string ?? a, style: "subtitle")
                    head["tap_action"] = ["action": "navigate", "navigation_path": .string("areas-\(a)")]
                    return [.object(head)] + here.map { ["type": "media-control", "entity": .string($0)] }
                }
            }
            var sections: [JSON] = []
            for (floor, areas) in home.floors {
                let cards = areaCards(areas)
                guard !cards.isEmpty else { continue }
                let title = floorCount > 1 ? floor["name"]?.string ?? "" : s("areas")
                sections.append(["type": "grid", "column_span": 2,
                                 "cards": .array([.object(heading(title, icon: AreaStrategies.floorIcon(floor)))] + cards)])
            }
            let restCards = areaCards(home.rest)
            if !restCards.isEmpty {
                sections.append(["type": "grid", "column_span": 2,
                                 "cards": .array([.object(heading(floorCount > 1 ? s("other_areas") : s("areas")))] + restCards)])
            }
            let unassigned = players.filter { areaID($0) == nil }
            if !unassigned.isEmpty {
                let title = sections.isEmpty ? s("media_players") : s("other_media_players")
                sections.append(["type": "grid", "column_span": 2,
                                 "cards": .array([.object(heading(title))] + unassigned.map { ["type": "media-control", "entity": .string($0)] })])
            }
            return ["type": "sections", "max_columns": 2, "sections": .array(sections)]
        }

        func homeOtherDevices() -> JSON {
            var byDevice: [(String, [String])] = []
            for e in ids where matches(e, AreaStrategies.otherDevicesFilter) {
                guard let d = deviceID(e) else { continue }
                if let i = byDevice.firstIndex(where: { $0.0 == d }) { byDevice[i].1.append(e) } else { byDevice.append((d, [e])) }
            }
            let sections: [[String: JSON]] = byDevice.compactMap { d, list in
                let shown = list.filter { category($0) == "none" }
                guard !shown.isEmpty else { return nil }
                var head = heading(deviceName(d))
                head["tap_action"] = ["action": "none"]
                head["badges"] = []
                let rows: [JSON] = shown.map { e in shortName(e).map { ["entity": .string(e), "name": .string($0)] } ?? ["entity": .string(e)] }
                return ["type": "grid", "cards": [.object(head), ["type": "entities", "entities": .array(rows)]]]
            }
            if sections.isEmpty { return emptyState(s("all_organized_title"), s("all_organized_content")) }
            return sectionsView(sections)
        }
    }
}
