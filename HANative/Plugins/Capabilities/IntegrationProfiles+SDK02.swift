import Foundation

/// SDK 0.2 profiles: Alarmo, the Zigbee2MQTT network map and vacuum maps (Xiaomi Cloud Map Extractor,
/// Dreame). Documented in homatic-sdk `schemas/profiles.json`. Virtual WS types (`z2m_networkmap/get`,
/// `xiaomi_map/calibration`, `dreame_map/calibration`) don't exist in HA: the app answers them with
/// its own fixed calls.
extension IntegrationProfiles {
    // MARK: - Shared shapes

    /// One readable entity of `domain`, as a string or a one-element list (targets merge into lists).
    static func entityOf(_ domain: String) -> PayloadShape {
        .custom(.entities(max: 1), { j, _ in
            let ids = PluginCapabilities.entityList(j) ?? []
            return ids.count == 1 && PluginCapabilities.domain(ids[0]) == domain ? nil : .invalid("not a \(domain)")
        })
    }

    static let coordinate = PayloadShape.int(-1_000_000...1_000_000)
    static let repeats = PayloadShape.int(1...3)
    static let segments = PayloadShape.array(.int(0...100_000), max: 32)
    static let zones = PayloadShape.array(.array(coordinate, max: 4), max: 5)

    static func numberOnly(_ j: JSON?) -> JSON? {
        guard case .number(let n)? = j, n.isFinite else { return nil }
        return .number(n)
    }

    // MARK: - Alarmo (nielsfaber/alarmo)

    static let alarmModes: Set<String> = ["armed_away", "armed_home", "armed_night", "armed_custom_bypass", "armed_vacation"]

    static let alarmo = IntegrationProfile(
        name: "alarmo",
        version: 1,
        debugOnly: false,
        consent: String(localized: "Read the alarm's arm modes and code settings, and arm or disarm it with the code you type."),
        ws: [
            "alarmo/config": .init(request: .object([:]), filter: { j, _ in
                pick(j, ["code_arm_required": { $0.bool.map(JSON.bool) }, "code_disarm_required": { $0.bool.map(JSON.bool) },
                         "code_mode_change_required": { $0.bool.map(JSON.bool) }, "code_format": shortString(16)])
            }),
            // alarmo/areas has no entity ids; alarmo/entities maps them. Only areas of readable panels are returned.
            "alarmo/areas": .init(request: .object([:]), filter: { j, _ in j }, virtual: { _, ctx in
                let areas = try await ctx.store.connection.command(["type": "alarmo/areas"], timeout: 10)
                let ents = try await ctx.store.connection.command(["type": "alarmo/entities"], timeout: 10)
                var out: [JSON] = []
                for e in ents.array ?? [] {
                    guard let id = e["entity_id"]?.string, ctx.allowed.contains(id), let areaID = e["area_id"]?.string,
                          let a = areas[areaID] else { continue }
                    var modes: [String: JSON] = [:]
                    for (m, v) in a["modes"]?.object ?? [:] where alarmModes.contains(m) {
                        modes[m] = pick(v, ["enabled": { $0.bool.map(JSON.bool) }, "exit_time": int, "entry_time": int])
                    }
                    out.append(["area_id": .string(PluginText.sanitize(areaID, max: 64, keepNewlines: false)), "entity_id": .string(id),
                                "name": .string(PluginText.sanitize(a["name"]?.string ?? areaID, max: 100, keepNewlines: false)),
                                "modes": .object(modes)])
                }
                return .array(out)
            }),
            "alarmo/countdown": .init(request: .object(["entity_id": entityOf("alarm_control_panel")], required: ["entity_id"]),
                                      filter: { j, _ in pick(j, ["delay": int, "remaining": { numberOnly($0) }]) }),
            "alarmo/ready_to_arm_modes": .init(request: .object(["entity_id": entityOf("alarm_control_panel")], required: ["entity_id"]),
                                               filter: { j, _ in
                ["modes": j["modes"]?.array.map { .array($0.compactMap(\.string).filter(alarmModes.contains).map(JSON.string)) } ?? .null]
            }),
        ],
        events: [:],
        rest: [],
        services: [
            "alarmo.arm": .object(["entity_id": entityOf("alarm_control_panel"),
                                   "mode": .enumeration(["away", "home", "night", "custom", "vacation"]),
                                   "code": .string(max: 32), "skip_delay": .bool, "force": .bool], required: ["entity_id"]),
            "alarmo.disarm": .object(["entity_id": entityOf("alarm_control_panel"), "code": .string(max: 32)], required: ["entity_id"]),
        ]
    )

    // MARK: - Zigbee2MQTT network map

    static let z2mBase = "[A-Za-z0-9_-]{1,64}"

    static let z2mNetworkmap = IntegrationProfile(
        name: "z2m_networkmap",
        version: 1,
        debugOnly: false,
        consent: String(localized: "Ask Zigbee2MQTT for the Zigbee network map (devices, links and signal quality)."),
        ws: ["z2m_networkmap/get": .init(request: .object(["base_topic": .pattern(z2mBase, max: 64), "routes": .bool]),
                                         filter: { j, _ in networkmap(j) }, virtual: { body, ctx in
            let fromConfig = ctx.config["base_topic"]?.string
            let base = body["base_topic"]?.string ?? fromConfig ?? "zigbee2mqtt"
            guard base.range(of: "^\(z2mBase)$", options: .regularExpression) != nil else { throw PluginError.invalid("base_topic") }
            return try await z2mRequest(ctx.store, base: base, routes: body["routes"]?.bool ?? false)
        })],
        events: [:],
        rest: []
    )

    /// Publishes the networkmap request and waits (≤ 60 s) for the response topic.
    @MainActor
    static func z2mRequest(_ store: HAStore, base: String, routes: Bool) async throws -> JSON {
        let conn = store.connection
        let box = ResponseBox()
        let sub = try await conn.subscribe(["type": "mqtt/subscribe", "topic": .string("\(base)/bridge/response/networkmap")]) { ev in
            guard let p = ev["payload"]?.string, let j = try? JSON.from(data: Data(p.utf8)) else { return }
            box.deliver(j)
        }
        defer { conn.unsubscribe(sub) }
        let payload = "{\"type\":\"raw\",\"routes\":\(routes)}"
        try await conn.performService("mqtt", "publish", data: ["topic": .string("\(base)/bridge/request/networkmap"), "payload": .string(payload)])
        guard let r = await box.wait(seconds: 60) else { throw PluginError.failed("timeout") }
        guard r["status"]?.string == "ok" else { throw PluginError.failed("networkmap") }
        return r["data"]?["value"] ?? .null
    }

    @MainActor
    final class ResponseBox {
        private var value: JSON?
        private var waiter: CheckedContinuation<JSON?, Never>?

        func deliver(_ j: JSON) {
            guard value == nil else { return }
            value = j
            waiter?.resume(returning: j)
            waiter = nil
        }

        func wait(seconds: Double) async -> JSON? {
            if let value { return value }
            return await withCheckedContinuation { c in
                waiter = c
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    if let w = self.waiter { self.waiter = nil; w.resume(returning: nil) }
                }
            }
        }
    }

    /// The raw networkmap, reduced to known fields and capped.
    static func networkmap(_ j: JSON) -> JSON {
        let s = shortString(100)
        let addr: (JSON) -> JSON? = { a in pick(a, ["ieeeAddr": s, "networkAddress": int]) }
        let nodes: [JSON] = (j["nodes"]?.array ?? []).prefix(500).map { n in
            pick(n, ["ieeeAddr": s, "friendlyName": s, "type": s, "networkAddress": int, "manufacturerName": s, "modelID": s,
                     "failed": { $0.array.map { .array($0.compactMap { $0.string.map { .string(PluginText.sanitize($0, max: 64, keepNewlines: false)) } }.prefix(20).map { $0 }) } },
                     "lastSeen": { numberOnly($0) }])
        }
        let links: [JSON] = (j["links"]?.array ?? []).prefix(2000).map { l in
            pick(l, ["source": addr, "target": addr, "linkquality": int, "lqi": int, "depth": int, "relationship": int,
                     "sourceIeeeAddr": s, "targetIeeeAddr": s,
                     "routes": { $0.array.map { .array($0.prefix(16).map { r in pick(r, ["destinationAddress": int, "status": s, "nextHop": int]) }) } }])
        }
        return ["nodes": .array(nodes), "links": .array(links)]
    }

    // MARK: - Vacuum maps

    /// A camera the card's config names (any string value): its map calibration, rooms and image size – not the camera
    /// itself (the map image needs the camera granted).
    @MainActor static func calibration(_ body: JSON, _ ctx: IntegrationProfile.VirtualContext, roomsFrom vacuumKey: String?) throws -> JSON {
        guard let id = body["entity_id"]?.string, PluginCapabilities.domain(id) == "camera", configNames(ctx.config, id) else {
            throw PluginError.denied("camera not in the card config")
        }
        let a = ctx.store.entity(id).attributes
        var out: [String: JSON] = [:]
        let pt: (JSON) -> JSON? = { p in pick(p, ["x": { numberOnly($0) }, "y": { numberOnly($0) }]) }
        out["calibration_points"] = .array((a["calibration_points"]?.array ?? []).prefix(8).map { c in pick(c, ["vacuum": pt, "map": pt]) })
        var rooms = a["rooms"]
        if rooms == nil, let k = vacuumKey, let v = ctx.config[k]?.string, ctx.allowed.contains(v) { rooms = ctx.store.entity(v).attributes["rooms"] }
        if let r = rooms { out["rooms"] = roomList(r) }
        for candidate in [a["image"]?["dimensions"], a["image"]?["size"], a["image"]] {
            if let w = candidate?["width"]?.double, let h = candidate?["height"]?.double {
                out["image"] = ["width": .number(w), "height": .number(h)]
                break
            }
        }
        return .object(out)
    }

    /// Rooms as `[{id, name?, x0?, y0?, x1?, y1?, x?, y?}]` from an object keyed by id or a list.
    static func roomList(_ j: JSON) -> JSON {
        var entries: [(String, JSON)] = []
        if let o = j.object { entries = o.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }
        else if let a = j.array { entries = a.map { ($0["id"]?.string ?? $0["room_id"]?.string ?? "", $0) } }
        var out: [JSON] = []
        for (key, r) in entries.prefix(64) {
            if r.object == nil, let list = r.array { // Dreame: map name → rooms
                if case .array(let inner) = roomList(.array(list)) { out.append(contentsOf: inner) }
                continue
            }
            let id = r["id"]?.string ?? r["room_id"]?.string ?? key
            var o: [String: JSON] = ["id": .string(PluginText.sanitize(id, max: 32, keepNewlines: false))]
            if let n = r["name"]?.string ?? r.string { o["name"] = .string(PluginText.sanitize(n, max: 64, keepNewlines: false)) }
            for k in ["x0", "y0", "x1", "y1", "x", "y"] { if let v = numberOnly(r[k]) { o[k] = v } }
            out.append(.object(o))
        }
        return .array(Array(out.prefix(64)))
    }

    /// Whether `id` appears as a string anywhere in the card config.
    static func configNames(_ j: JSON, _ id: String) -> Bool {
        switch j {
        case .string(let s): return s == id
        case .array(let a): return a.contains { configNames($0, id) }
        case .object(let o): return o.values.contains { configNames($0, id) }
        default: return false
        }
    }

    static let cameraRequest = PayloadShape.object(["entity_id": .pattern("camera\\.[a-z0-9_]{1,128}", max: 140)], required: ["entity_id"])

    static let xiaomiMap = IntegrationProfile(
        name: "xiaomi_map",
        version: 1,
        debugOnly: false,
        consent: String(localized: "Read the vacuum map's calibration and rooms, and start room, zone or spot cleaning."),
        ws: ["xiaomi_map/calibration": .init(request: cameraRequest, filter: { j, _ in j }, virtual: { body, ctx in
            try calibration(body, ctx, roomsFrom: nil)
        })],
        events: [:],
        rest: [],
        services: [
            "xiaomi_miio.vacuum_clean_segment": .object(["entity_id": entityOf("vacuum"), "segments": segments], required: ["entity_id", "segments"]),
            "xiaomi_miio.vacuum_clean_zone": .object(["entity_id": entityOf("vacuum"), "zone": zones, "repeats": repeats],
                                                     required: ["entity_id", "zone", "repeats"]),
            "xiaomi_miio.vacuum_goto": .object(["entity_id": entityOf("vacuum"), "x_coord": coordinate, "y_coord": coordinate],
                                               required: ["entity_id", "x_coord", "y_coord"]),
            "roborock.vacuum_clean_segment": .object(["entity_id": entityOf("vacuum"), "segments": segments, "repeats": repeats],
                                                     required: ["entity_id", "segments"]),
        ]
    )

    static let dreameMap = IntegrationProfile(
        name: "dreame_map",
        version: 1,
        debugOnly: false,
        consent: String(localized: "Read the vacuum map's calibration and rooms, and start room, zone or spot cleaning."),
        ws: ["dreame_map/calibration": .init(request: cameraRequest, filter: { j, _ in j }, virtual: { body, ctx in
            try calibration(body, ctx, roomsFrom: "entity")
        })],
        events: [:],
        rest: [],
        services: [
            "dreame_vacuum.vacuum_clean_segment": .object(["entity_id": entityOf("vacuum"), "segments": segments, "repeats": repeats,
                                                           "suction_level": .int(0...3), "water_volume": .int(1...3)],
                                                          required: ["entity_id", "segments"]),
            "dreame_vacuum.vacuum_clean_zone": .object(["entity_id": entityOf("vacuum"), "zone": zones, "repeats": repeats],
                                                       required: ["entity_id", "zone"]),
            "dreame_vacuum.vacuum_goto": .object(["entity_id": entityOf("vacuum"), "x": coordinate, "y": coordinate],
                                                 required: ["entity_id", "x", "y"]),
        ]
    )
}
