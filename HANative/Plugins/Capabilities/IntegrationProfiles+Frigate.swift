import Foundation

/// SDK 0.2.2: Frigate NVR events (blakeblackshear/frigate-hass-integration). Documented in homatic-sdk
/// `schemas/profiles.json`. A card reaches only the Frigate cameras behind its readable `camera.*` entities (their
/// `client_id` / `camera_name` attributes); event ids it was given become `Image frigateEvent` sources and favourites.
/// The integration's commands strictly validate their fields and answer with Frigate's JSON as a string.
extension IntegrationProfiles {
    static let frigateInstance = PayloadShape.pattern("[A-Za-z0-9_-]{1,64}", max: 64)
    static let frigateName = PayloadShape.pattern("[A-Za-z0-9_-]{1,64}", max: 64)
    static let frigateEventID = "[A-Za-z0-9._-]{1,80}"

    /// "instance/camera" of every readable Frigate camera entity.
    @MainActor
    static func frigateCameras(_ store: HAStore, readable: Set<String>) -> Set<String> {
        var out = Set<String>()
        for id in readable where PluginCapabilities.domain(id) == "camera" {
            let a = store.entity(id).attributes
            guard let name = a["camera_name"]?.string, !name.isEmpty else { continue }
            out.insert("\(a["client_id"]?.string ?? "frigate")/\(name)")
        }
        return out
    }

    /// Instances of the readable Frigate cameras.
    @MainActor
    static func frigateInstances(_ store: HAStore, readable: Set<String>) -> Set<String> {
        Set(frigateCameras(store, readable: readable).compactMap { $0.split(separator: "/").first.map(String.init) })
    }

    /// One event as the card sees it: no thumbnail (images are loaded by the app), no other camera's events.
    static func frigateEvent(_ j: JSON, cameras: Set<String>) -> JSON? {
        guard let id = j["id"]?.string, id.range(of: "^\(frigateEventID)$", options: .regularExpression) != nil,
              let camera = j["camera"]?.string, cameras.contains(camera), let start = j["start_time"]?.double else { return nil }
        var o: [String: JSON] = ["id": .string(id), "camera": .string(camera), "start_time": .number(start)]
        o["label"] = .string(PluginText.sanitize(j["label"]?.string ?? "", max: 64, keepNewlines: false))
        switch j["sub_label"] {
        case .string(let s)?: o["sub_label"] = .string(PluginText.sanitize(s, max: 64, keepNewlines: false))
        case .array(let a)?: if let s = a.first?.string { o["sub_label"] = [.string(PluginText.sanitize(s, max: 64, keepNewlines: false)), numberOnly(a.dropFirst().first) ?? .null] }
        default: o["sub_label"] = .null
        }
        o["zones"] = .array((j["zones"]?.array ?? []).compactMap(\.string).prefix(16).map { .string(PluginText.sanitize($0, max: 64, keepNewlines: false)) })
        o["end_time"] = numberOnly(j["end_time"]) ?? .null
        for k in ["has_clip", "has_snapshot", "retain_indefinitely"] { o[k] = .bool(j[k]?.bool ?? false) }
        o["top_score"] = numberOnly(j["top_score"]) ?? .null
        if let d = j["data"], d.object != nil { o["data"] = pick(d, ["top_score": { numberOnly($0) }, "score": { numberOnly($0) }]) }
        return .object(o)
    }

    static let frigate = IntegrationProfile(
        name: "frigate",
        version: 1,
        debugOnly: false,
        consent: String(localized: "Read Frigate events (detections, snapshots and clips) of the cameras on this card, and mark them as favourites."),
        ws: [
            "frigate/events/get": .init(
                request: .object(["instance_id": frigateInstance, "cameras": .array(frigateName, max: 16),
                                  "labels": .array(.string(max: 64), max: 32), "zones": .array(.string(max: 64), max: 32),
                                  "after": .int(0...4_102_444_800), "before": .int(0...4_102_444_800), "limit": .int(1...100),
                                  "has_clip": .bool, "has_snapshot": .bool, "favorites": .bool],
                         required: ["instance_id", "cameras"]),
                filter: { j, _ in j },
                grants: { out in .init(ids: Set((out.array ?? []).compactMap { $0["id"]?.string })) },
                virtual: { body, ctx in
                    let instance = body["instance_id"]?.string ?? ""
                    let names = (body["cameras"]?.array ?? []).compactMap(\.string)
                    let mine = frigateCameras(ctx.store, readable: ctx.allowed)
                    guard !names.isEmpty, names.allSatisfy({ mine.contains("\(instance)/\($0)") }) else { throw PluginError.denied("frigate camera") }
                    var msg = body.object ?? [:]
                    msg["type"] = "frigate/events/get"
                    let r = try await ctx.store.connection.command(.object(msg), timeout: 15)
                    let raw: JSON = r.string.flatMap { try? JSON.from(data: Data($0.utf8)) } ?? r
                    let cams = Set(names)
                    return .array((raw.array ?? []).prefix(100).compactMap { frigateEvent($0, cameras: cams) })
                }),
            "frigate/event/retain": .init(
                request: .object(["instance_id": frigateInstance, "event_id": .grantedID, "retain": .bool],
                                 required: ["instance_id", "event_id", "retain"]),
                filter: { _, _ in .null },
                virtual: { body, ctx in
                    guard let instance = body["instance_id"]?.string, frigateInstances(ctx.store, readable: ctx.allowed).contains(instance)
                    else { throw PluginError.denied("frigate instance") }
                    var msg = body.object ?? [:]
                    msg["type"] = "frigate/event/retain"
                    return try await ctx.store.connection.command(.object(msg), timeout: 10)
                }),
            "frigate/ptz/info": .init(
                request: .object(["instance_id": frigateInstance, "camera": frigateName], required: ["instance_id", "camera"]),
                filter: { j, _ in
                    let raw: JSON = j.string.flatMap { try? JSON.from(data: Data($0.utf8)) } ?? j
                    let list = { (k: String) -> JSON in .array((raw[k]?.array ?? []).compactMap(\.string).prefix(32).map { .string(PluginText.sanitize($0, max: 64, keepNewlines: false)) }) }
                    return ["features": list("features"), "presets": list("presets")]
                },
                virtual: { body, ctx in
                    guard let instance = body["instance_id"]?.string, let camera = body["camera"]?.string,
                          frigateCameras(ctx.store, readable: ctx.allowed).contains("\(instance)/\(camera)") else { throw PluginError.denied("frigate camera") }
                    return try await ctx.store.connection.command(["type": "frigate/ptz/info", "instance_id": .string(instance), "camera": .string(camera)], timeout: 10)
                }),
        ],
        events: [:],
        rest: []
    )
}
