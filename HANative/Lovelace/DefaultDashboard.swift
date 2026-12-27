import Foundation

/// The frontend's `original-states` strategy (`generate-lovelace-config.ts`): the auto-generated default dashboard of a
/// server where nobody took control of it. Pure, so iOS and Android generate the same config (`fixtures/parity/strategy.json`).
///
/// Input is what the server answers, gathered by `HAStore.defaultDashboardInput()`:
/// - `states`: id → `{s, a}`; `entities`: `config/entity_registry/list_for_display` rows; `devices` / `areas`: the
///   device / area registry lists (areas in registry order); `titles`: domain → integration title (`component.<d>.title`);
/// - `energy`: `energy/get_prefs` or null; `strings`: `helpers`, `energy`, `device` (unnamed device) in the app's language.
///
/// Differences from the frontend: entity names in device sections are the friendly name without the device name (the
/// frontend's `{type: "entity"}` name), no `geo_location` map card and no empty-state card.
enum DefaultDashboard {
    static let hiddenDomains: Set<String> = [
        "ai_task", "automation", "configurator", "device_tracker", "event", "geo_location", "notify", "persistent_notification",
        "script", "sun", "tag", "todo", "zone", "assist_satellite", "conversation", "stt", "tts",
    ]
    static let hiddenPlatforms: Set<String> = ["backup", "mobile_app"]
    /// Rows of these domains go after the controllable ones.
    static let sensorDomains: Set<String> = ["sensor", "binary_sensor", "calendar", "camera", "device_tracker", "image", "weather"]
    /// Merged into one "Helpers" section, in this order.
    static let helperDomains = ["input_boolean", "input_button", "input_text", "input_number", "input_datetime", "input_select",
                                "counter", "timer", "schedule"]

    static func generate(_ input: JSON) -> JSON {
        let g = Generator(input)
        return ["views": [g.view()]]
    }

    /// The frontend's `stringCompare` (Intl.Collator, numeric) as both apps can do it the same way: case and accents
    /// folded, digit runs compared as numbers.
    static func compare(_ a: String, _ b: String) -> Int {
        let x = Array(fold(a)), y = Array(fold(b))
        var i = 0, j = 0
        while i < x.count, j < y.count {
            if x[i].isASCII, x[i].isNumber, y[j].isASCII, y[j].isNumber {
                var ei = i, ej = j
                while ei < x.count, x[ei].isASCII, x[ei].isNumber { ei += 1 }
                while ej < y.count, y[ej].isASCII, y[ej].isNumber { ej += 1 }
                let n = String(x[i..<ei]).drop { $0 == "0" }, m = String(y[j..<ej]).drop { $0 == "0" }
                if n.count != m.count { return n.count < m.count ? -1 : 1 }
                if n != m { return n < m ? -1 : 1 }
                i = ei; j = ej
            } else {
                if x[i] != y[j] { return x[i] < y[j] ? -1 : 1 }
                i += 1; j += 1
            }
        }
        return x.count - i == y.count - j ? 0 : (x.count - i < y.count - j ? -1 : 1)
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }

    /// Stable sort by `compare` of the key.
    static func sorted<T>(_ items: [T], by key: (T) -> String) -> [T] {
        items.enumerated().sorted { a, b in
            let c = compare(key(a.element), key(b.element))
            return c != 0 ? c < 0 : a.offset < b.offset
        }.map(\.element)
    }

    private struct Generator {
        let states: [String: JSON]
        let rows: [JSON]
        let devices: [String: JSON]
        let deviceOrder: [String]
        let areas: [JSON]
        let titles: [String: JSON]
        let strings: JSON
        let energy: JSON?

        init(_ input: JSON) {
            states = input["states"]?.object ?? [:]
            rows = input["entities"]?.array ?? []
            let devs = input["devices"]?.array ?? []
            devices = Dictionary(devs.compactMap { d in d["id"]?.string.map { ($0, d) } }) { a, _ in a }
            deviceOrder = devs.compactMap { $0["id"]?.string }
            areas = input["areas"]?.array ?? []
            titles = input["titles"]?.object ?? [:]
            strings = input["strings"] ?? [:]
            energy = input["energy"].flatMap { $0.isNull ? nil : $0 }
        }

        func domain(_ id: String) -> String { String(id.split(separator: ".").first ?? "") }
        func name(_ id: String) -> String { states[id]?["a"]?["friendly_name"]?.string ?? id }

        func view() -> JSON {
            // Registry rows of hidden (or diagnostic / config, or backup / mobile app) entities: not shown.
            var hidden: Set<String> = []
            for r in rows {
                guard let id = r["ei"]?.string else { continue }
                if set(r["ec"]) || set(r["hb"]) || hiddenPlatforms.contains(r["pl"]?.string ?? "") { hidden.insert(id) }
            }
            let visible = states.keys.sorted().filter { !hiddenDomains.contains(domain($0)) && !hidden.contains($0) }
            let visibleSet = Set(visible)

            // Into its area (its own, else its device's), else its device; a device of one entity stays in the rest.
            let areaIDs = Set(areas.compactMap { $0["area_id"]?.string })
            var byArea: [String: [String]] = [:], byDevice: [String: [String]] = [:]
            var placed: Set<String> = []
            for r in rows {
                guard let id = r["ei"]?.string, visibleSet.contains(id), !placed.contains(id) else { continue }
                let device = r["di"]?.string.flatMap { devices[$0] != nil ? $0 : nil }
                if let a = r["ai"]?.string ?? device.flatMap({ devices[$0]?["area_id"]?.string }), areaIDs.contains(a) {
                    byArea[a, default: []].append(id); placed.insert(id)
                } else if let d = device {
                    byDevice[d, default: []].append(id); placed.insert(id)
                }
            }
            for (d, ids) in byDevice where ids.count == 1 { byDevice[d] = nil; placed.remove(ids[0]) }
            let others = visible.filter { !placed.contains($0) }

            // Old-style groups get their own card; their members leave the rest.
            let groups = others.filter { domain($0) == "group" }
            let members = Set(groups.flatMap { g in (states[g]?["a"]?["entity_id"]?.array ?? []).compactMap(\.string) })
            let ungrouped = others.filter { domain($0) != "group" && !members.contains($0) }
            let orderedGroups = groups.enumerated().sorted { a, b in
                let x = order(a.element), y = order(b.element)
                return x != y ? x < y : a.offset < b.offset
            }.map(\.element)
            let groupCards = orderedGroups.flatMap { g in
                let ids = (states[g]?["a"]?["entity_id"]?.array ?? []).compactMap(\.string).filter { states[$0] != nil }
                return cards(ids, options: ["title": .string(name(g)),
                                            "show_header_toggle": .bool(states[g]?["a"]?["control"]?.string != "hidden")])
            }

            let areaCards = areas.flatMap { a -> [JSON] in
                guard let id = a["area_id"]?.string, let ids = byArea[id], !ids.isEmpty else { return [] }
                return cards(ids, options: ["title": .string(a["name"]?.string ?? id)])
            }

            let deviceCards = sorted(deviceOrder.filter { byDevice[$0] != nil }, by: deviceName).flatMap { d in
                let title = deviceName(d)
                return cards(byDevice[d] ?? [], options: ["title": .string(title.isEmpty ? strings["device"]?.string ?? "" : title)],
                             strip: title)
            }

            var energyCards: [JSON] = []
            if let prefs = energy, (prefs["energy_sources"]?.array ?? []).contains(where: isGrid) {
                energyCards = [["title": .string(strings["energy"]?.string ?? ""), "type": "energy-distribution", "link_dashboard": true]]
            }

            let all = areaCards + groupCards + energyCards + domainCards(ungrouped) + deviceCards
            return ["path": "default_view", "title": "Home", "cards": .array(all)]
        }

        func set(_ j: JSON?) -> Bool {
            guard let j, !j.isNull else { return false }
            return j.bool != false
        }

        func order(_ id: String) -> Double { states[id]?["a"]?["order"]?.double ?? .infinity }

        func deviceName(_ id: String) -> String {
            let d = devices[id]
            return d?["name_by_user"]?.string ?? d?["name"]?.string ?? ""
        }

        func isGrid(_ s: JSON) -> Bool {
            guard s["type"]?.string == "grid" else { return false }
            return s["stat_energy_from"]?.string != nil || !(s["flow_from"]?.array ?? []).isEmpty
        }

        /// The rest by domain: people first, then the domains (helpers merged) by title.
        func domainCards(_ ids: [String]) -> [JSON] {
            var byDomain: [String: [String]] = [:]
            for id in ids { byDomain[helperDomains.contains(domain(id)) ? "_helpers" : domain(id), default: []].append(id) }
            var out: [JSON] = []
            if let people = byDomain.removeValue(forKey: "person") {
                let sortedPeople = sorted(people, by: name)
                if sortedPeople.count == 1 {
                    out.append(["type": "entities", "entities": [.string(sortedPeople[0])]])
                } else {
                    out.append(["type": "grid", "square": true, "columns": 3, "cards": .array(sortedPeople.map { p in
                        var c: [String: JSON] = ["type": "picture-entity", "entity": .string(p), "aspect_ratio": "1", "show_name": false]
                        if let pic = states[p]?["a"]?["entity_picture"]?.string { c["image"] = .string(pic) }
                        return .object(c)
                    })])
                }
            }
            func title(_ d: String) -> String {
                d == "_helpers" ? strings["helpers"]?.string ?? "Helpers" : titles[d]?.string ?? d
            }
            for d in sorted(byDomain.keys.sorted(), by: title) {
                let members = d == "_helpers"
                    ? helperDomains.flatMap { h in sorted((byDomain[d] ?? []).filter { domain($0) == h }, by: name) }
                    : sorted(byDomain[d] ?? [], by: name)
                out += cards(members, options: ["title": .string(title(d))])
            }
            return out
        }

        /// `computeCards`: special domains get their own card, the rest are rows of one entities card (scenes in its
        /// footer); more than one card is wrapped in a one-column grid. `strip` (a device's name) is cut from row names.
        func cards(_ ids: [String], options: [String: JSON], strip: String? = nil, footers: Bool = true) -> [JSON] {
            var cards: [JSON] = [], rows: [(id: String, row: JSON, name: String)] = [], footer: [JSON] = []
            for id in ids {
                let e: JSON = .string(id)
                switch domain(id) {
                case "alarm_control_panel": cards.append(["type": "alarm-panel", "entity": e])
                case "camera": cards.append(["type": "picture-entity", "entity": e])
                case "image": cards.append(["type": "picture", "image_entity": e])
                case "climate":
                    var c: [String: JSON] = ["type": "thermostat", "entity": e]
                    if let modes = states[id]?["a"]?["hvac_modes"]?.array, modes.count > 1 {
                        c["features"] = [["type": "climate-hvac-modes", "hvac_modes": .array(modes)]]
                    }
                    cards.append(.object(c))
                case "humidifier": cards.append(["type": "humidifier", "entity": e, "features": [["type": "humidifier-toggle"]]])
                case "media_player": cards.append(["type": "media-control", "entity": e])
                case "plant": cards.append(["type": "plant-status", "entity": e])
                case "weather": cards.append(["type": "weather-forecast", "entity": e, "show_forecast": false])
                case "scene" where footers, "script" where footers:
                    footer.append(["entity": e, "show_icon": true, "show_name": true])
                default:
                    let full = name(id)
                    if let strip, !strip.isEmpty, full.count > strip.count, full.hasPrefix(strip) {
                        let short = full.dropFirst(strip.count).trimmingCharacters(in: .whitespaces)
                        rows.append((id, short.isEmpty ? e : ["entity": e, "name": .string(short)], short.isEmpty ? full : short))
                    } else {
                        rows.append((id, e, full))
                    }
                }
            }
            if rows.isEmpty, !footer.isEmpty { return self.cards(ids, options: options, strip: strip, footers: false) }
            let ordered = rows.enumerated().sorted { a, b in
                let sa = sensorDomains.contains(domain(a.element.id)), sb = sensorDomains.contains(domain(b.element.id))
                if sa != sb { return !sa }
                let c = compare(a.element.name, b.element.name)
                return c != 0 ? c < 0 : a.offset < b.offset
            }.map(\.element.row)
            if !ordered.isEmpty || !footer.isEmpty {
                var card: [String: JSON] = ["type": "entities", "entities": .array(ordered)]
                card.merge(options) { $1 }
                if !footer.isEmpty { card["footer"] = ["type": "buttons", "entities": .array(footer)] }
                cards.insert(.object(card), at: 0)
            }
            return cards.count < 2 ? cards : [["type": "grid", "square": false, "columns": 1, "cards": .array(cards)]]
        }
    }
}
