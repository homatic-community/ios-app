import Foundation

/// SDK 0.2 data requests: history, statistics, logbook, forecast, calendar, action, areas (0.2.1: template, user.match
/// in `PluginRoot+SDK021.swift`). Payloads and errors as in
/// homatic-sdk `bridge.ts` / docs/hooks.md, and the same rules as the `@homatic/testing` mock host: every entity must
/// be readable by this card, windows are capped, results are downsampled / cut on the host. The session's
/// `allowRequest()` rate limit has already been applied to each request.
extension PluginRoot {
    var limits: PrimitiveSchema.Limits { PrimitiveSchema.bundled.limits }

    static let statisticsPeriods: [String: Double] = ["5minute": 300, "hour": 3600, "day": 86400, "week": 604_800, "month": 2_592_000]
    static let statisticsTypes = ["mean", "min", "max", "sum", "state", "change"]
    static let forecastTypes: Set<String> = ["daily", "hourly", "twice_daily"]

    func handleData(kind: String, payload p: JSON, store: HAStore, session: PluginSession) async -> Result<JSON, PluginError> {
        do {
            switch kind {
            case "history": return .success(try await history(p, store: store))
            case "statistics": return .success(try await statistics(p, store: store))
            case "logbook": return .success(try await logbook(p, store: store))
            case "forecast": return .success(try forecast(p))
            case "calendar": return .success(try await calendar(p, store: store, session: session))
            case "action": return .success(try action(p, store: store, session: session))
            case "areas": return .success(try await areas(store: store))
            case "template": return .success(try template(p))
            case "user.match": return .success(try await userMatch(p, store: store))
            case "device": return .success(try await device(p, store: store))
            default: return .failure(.invalid("kind \(kind)"))
            }
        } catch let e as PluginError {
            return .failure(e)
        } catch {
            return .failure(.failed(kind))
        }
    }

    // MARK: - Payload helpers

    /// Only a JSON number (not a numeric string).
    private static func number(_ j: JSON?) -> Double? {
        if case .number(let n)? = j, n.isFinite { return n }
        return nil
    }

    /// A non-empty list of entity ids, at most `max`, all readable by this card.
    private func readableIDs(_ j: JSON?, max: Int) throws -> [String] {
        guard case .array(let a)? = j, !a.isEmpty else { throw PluginError.invalid("entity_ids") }
        let ids = a.compactMap { v -> String? in if case .string(let s) = v { return s }; return nil }
        guard ids.count == a.count else { throw PluginError.invalid("entity_ids") }
        if ids.count > max { throw PluginError.limit("over \(max) entities") }
        if let bad = ids.first(where: { !caps.canRead($0) }) { throw PluginError.denied("entity \(bad) not readable") }
        return ids
    }

    /// `{hours}` (rolling, ends now), `{start, end?}` (epoch ms) or `{days}` (from the start of today), at most `maxDays`.
    private func window(_ p: JSON, maxDays: Int) throws -> (Date, Date) {
        let now = Date.current
        var start: Date, end: Date
        if p["start"] != nil {
            guard let s = Self.number(p["start"]) else { throw PluginError.invalid("start") }
            if p["end"] != nil, Self.number(p["end"]) == nil { throw PluginError.invalid("end") }
            start = Date(timeIntervalSince1970: s / 1000)
            end = Self.number(p["end"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? now
        } else if let h = Self.number(p["hours"]), h > 0 {
            end = now
            start = now.addingTimeInterval(-h * 3600)
        } else if let d = Self.number(p["days"]), d > 0 {
            start = Calendar.current.startOfDay(for: now)
            end = start.addingTimeInterval(d * 86400)
        } else {
            throw PluginError.invalid("window")
        }
        guard start < end else { throw PluginError.invalid("window") }
        if end.timeIntervalSince(start) > Double(maxDays) * 86400 { throw PluginError.limit("window over \(maxDays) days") }
        return (start, end)
    }

    /// At most `max` points, first and last kept, evenly picked (same as `downsample` in @homatic/testing).
    static func downsample<T>(_ points: [T], max: Int) -> [T] {
        guard points.count > max, max >= 2 else { return points }
        return (0..<max).map { i in points[Int((Double(i) * Double(points.count - 1) / Double(max - 1)).rounded())] }
    }

    private static func ms(_ d: Date) -> JSON { .number((d.timeIntervalSince1970 * 1000).rounded()) }

    private static func numeric(_ j: JSON?) -> Double? {
        switch j {
        case .number(let n)?: return n.isFinite ? n : nil
        case .string(let s)?:
            let t = s.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, let n = Double(t), n.isFinite else { return nil }
            return n
        default: return nil
        }
    }

    // MARK: - History / statistics / logbook

    private func history(_ p: JSON, store: HAStore) async throws -> JSON {
        guard caps.history else { throw PluginError.denied("permissions.history") }
        let ids = try readableIDs(p["entity_ids"], max: limits.maxHistoryEntities)
        let (start, end) = try window(p, maxDays: limits.maxHistoryDays)
        var attribute: String?
        if let a = p["attribute"] {
            guard case .string(let s) = a, s.count <= 64 else { throw PluginError.invalid("attribute") }
            attribute = s
        }
        var maxPoints = 200
        if p["maxPoints"] != nil {
            guard let m = Self.number(p["maxPoints"]), m >= 2 else { throw PluginError.invalid("maxPoints") }
            maxPoints = Int(min(m, Double(limits.maxHistoryPoints)))
        }
        maxPoints = min(maxPoints, limits.maxHistoryPoints)
        var out: [String: JSON] = [:]
        if let attribute {
            for id in ids {
                let rows = try await store.historyWithAttributes(entityID: id, start: start, end: end)
                let pts: [JSON] = rows.map { t, s, attrs in
                    let raw = attrs[attribute]
                    var o: [String: JSON] = ["t": Self.ms(t), "s": .string(PluginText.sanitize(s, max: 255, keepNewlines: false))]
                    if let v = Self.numeric(raw) { o["v"] = .number(v) }
                    o["a"] = Self.capped(raw ?? .null)
                    return .object(o)
                }
                out[id] = .array(Self.downsample(pts, max: maxPoints))
            }
        } else {
            let r = try await store.history(entityIDs: ids, start: start, end: end)
            for id in ids {
                let pts: [JSON] = (r[id] ?? []).map { t, s in
                    var o: [String: JSON] = ["t": Self.ms(t), "s": .string(PluginText.sanitize(s, max: 255, keepNewlines: false))]
                    if let v = Self.numeric(.string(s)) { o["v"] = .number(v) }
                    return .object(o)
                }
                out[id] = .array(Self.downsample(pts, max: maxPoints))
            }
        }
        return .object(out)
    }

    /// An attribute value for JS: scalars as they are, structures only while small (no unbounded payloads).
    private static func capped(_ j: JSON) -> JSON {
        switch j {
        case .string(let s): return .string(PluginText.sanitize(s, max: 255, keepNewlines: false))
        case .array, .object: return PrimitiveSchema.jsonBytes(j) <= 2048 ? j : .null
        default: return j
        }
    }

    private func statistics(_ p: JSON, store: HAStore) async throws -> JSON {
        guard caps.history else { throw PluginError.denied("permissions.history") }
        let ids = try readableIDs(p["statistic_ids"], max: limits.maxHistoryEntities)
        let period: String
        if let v = p["period"] {
            guard case .string(let s) = v else { throw PluginError.invalid("period") }
            period = s
        } else { period = "hour" }
        guard let step = Self.statisticsPeriods[period] else { throw PluginError.invalid("period") }
        var types: [String]?
        if let t = p["types"] {
            guard let a = t.array, a.allSatisfy({ $0.isString && Self.statisticsTypes.contains($0.string!) }) else { throw PluginError.invalid("types") }
            types = a.compactMap(\.string)
        }
        let (start, end) = try window(p, maxDays: limits.maxHistoryDays)
        if end.timeIntervalSince(start) / step > Double(limits.maxStatisticsRows) { throw PluginError.limit("too many buckets") }
        let r = try await store.statistics(ids: ids, start: start, end: end, period: period, types: types ?? Self.statisticsTypes)
        var out: [String: JSON] = [:]
        for id in ids {
            let rows: [JSON] = (r[id] ?? []).filter { $0.end > start && $0.start < end }.prefix(limits.maxStatisticsRows).map { row in
                var o: [String: JSON] = ["start": Self.ms(row.start), "end": Self.ms(row.end)]
                for (k, v) in row.values where types?.contains(k) ?? true { o[k] = .number(v) }
                return .object(o)
            }
            out[id] = .array(rows)
        }
        return .object(out)
    }

    private func logbook(_ p: JSON, store: HAStore) async throws -> JSON {
        guard caps.history else { throw PluginError.denied("permissions.history") }
        let ids = try readableIDs(p["entity_ids"], max: limits.maxHistoryEntities)
        let (start, end) = try window(p, maxDays: limits.maxHistoryDays)
        let entries = try await store.logbook(entityIDs: ids, start: start, end: end)
        let allowed = Set(ids)
        let rows: [(Date, JSON)] = entries.compactMap { e in
            guard let id = e.entityID, allowed.contains(id), let state = e.state, e.when >= start, e.when <= end else { return nil }
            var o: [String: JSON] = ["when": Self.ms(e.when), "entity_id": .string(id),
                                     "state": .string(PluginText.sanitize(state, max: 255, keepNewlines: false))]
            if let cause = Self.cause(e) { o["cause"] = cause }
            return (e.when, .object(o))
        }
        return .array(rows.sorted { $0.0 < $1.0 }.suffix(limits.maxLogbookEntries).map(\.1))
    }

    /// Who or what caused a change. People are never named; automations and scripts are.
    private static func cause(_ e: LogbookEntry) -> JSON? {
        let name = e.contextName.map { JSON.string(PluginText.sanitize($0, max: 100, keepNewlines: false)) }
        switch e.contextEventType {
        case "automation_triggered":
            var o: [String: JSON] = ["kind": "automation"]
            o["name"] = name
            return .object(o)
        case "script_started":
            var o: [String: JSON] = ["kind": "script"]
            o["name"] = name
            return .object(o)
        default: break
        }
        if e.contextUserID != nil { return ["kind": "user"] }
        if e.contextDomain != nil || e.contextService != nil { return ["kind": "service"] }
        return nil
    }

    // MARK: - Forecast

    private func forecast(_ p: JSON) throws -> JSON {
        guard let id = p["entity_id"]?.string, p["entity_id"]?.isString == true, id.hasPrefix("weather."),
              let type = p["type"]?.string, p["type"]?.isString == true, Self.forecastTypes.contains(type) else {
            throw PluginError.invalid("forecast")
        }
        guard caps.canRead(id) else { throw PluginError.denied("entity \(id) not readable") }
        guard subscriptions.count < limits.maxSubscriptions else { throw PluginError.limit("subscriptions") }
        let sid = nextSub
        nextSub += 1
        subscriptions[sid] = Subscription(profile: "forecast", eventType: "\(id)|\(type)", forecast: (id, type))
        // After the response reaches JS: HA sends the current forecast right after subscribing, and JS only listens
        // for the subscription id once it has it.
        DispatchQueue.main.async { [weak self] in Task { @MainActor in await self?.connect(sid) } }
        return ["subscription": .number(Double(sid))]
    }

    func connectForecast(_ sid: Int) async {
        guard let s = subscriptions[sid], let f = s.forecast, let store else { return }
        let msg: JSON = ["type": "weather/subscribe_forecast", "entity_id": .string(f.entity), "forecast_type": .string(f.type)]
        let cid = try? await store.connection.subscribe(msg) { [weak self] ev in
            guard let self, self.subscriptions[sid] != nil, self.isMounted, self.caps.canRead(f.entity) else { return }
            let items = (ev["forecast"]?.array ?? []).prefix(100).map(Self.forecastItem)
            self.sessionRef?.call("event", [self.id, sid, Self.string(.array(Array(items)))], root: self.id)
        }
        if subscriptions[sid] == nil { if let cid { store.connection.unsubscribe(cid) }; return }
        subscriptions[sid]?.connectionID = cid
    }

    static let forecastNumbers: Set<String> = ["temperature", "templow", "precipitation", "precipitation_probability", "humidity",
                                               "wind_speed", "wind_bearing", "cloud_coverage", "uv_index", "apparent_temperature",
                                               "dew_point", "pressure", "wind_gust_speed", "ozone"]

    /// One forecast entry: the known keys typed (numbers as numbers), and up to 16 other scalar fields the weather
    /// integration adds passed through (SDK 0.2.1), strings sanitized and short.
    static func forecastItem(_ j: JSON) -> JSON {
        var o: [String: JSON] = [:]
        if let d = j["datetime"]?.string { o["datetime"] = .string(PluginText.sanitize(d, max: 40, keepNewlines: false)) }
        if let c = j["condition"]?.string { o["condition"] = .string(PluginText.sanitize(c, max: 40, keepNewlines: false)) }
        for k in forecastNumbers {
            if let v = numeric(j[k]) { o[k] = .number(v) }
        }
        if let b = j["is_daytime"]?.bool, case .bool = j["is_daytime"] { o["is_daytime"] = .bool(b) }
        var extra = 0
        for (k, v) in (j.object ?? [:]).sorted(by: { $0.key < $1.key }) where extra < 16 {
            guard o[k] == nil, !forecastNumbers.contains(k), !["datetime", "condition", "is_daytime"].contains(k),
                  k.range(of: "^[a-z_][a-z0-9_]{0,39}$", options: .regularExpression) != nil else { continue }
            switch v {
            case .number(let n) where n.isFinite: o[k] = v
            case .bool: o[k] = v
            case .string(let s): o[k] = .string(PluginText.sanitize(s, max: 100, keepNewlines: false))
            default: continue
            }
            extra += 1
        }
        return .object(o)
    }

    // MARK: - Calendar

    private func calendar(_ p: JSON, store: HAStore, session: PluginSession) async throws -> JSON {
        let allowedSensitive = Set((session.manifest.permissions["entities"]?["sensitiveDomains"]?.array ?? []).compactMap(\.string))
        guard allowedSensitive.contains("calendar") else { throw PluginError.denied("calendar is a sensitive domain") }
        let ids = try readableIDs(p["entity_ids"], max: limits.maxHistoryEntities)
        guard ids.allSatisfy({ $0.hasPrefix("calendar.") }) else { throw PluginError.invalid("not a calendar") }
        let (start, end) = try window(p, maxDays: limits.maxCalendarDays)
        let f = ISO8601DateFormatter()
        var events: [(Date, JSON)] = []
        for id in ids {
            let r = try await store.connection.callServiceResponse("calendar", "get_events", entityID: id, data: [
                "start_date_time": .string(f.string(from: start)), "end_date_time": .string(f.string(from: end)),
            ])
            for ev in r[id]?["events"]?.array ?? [] {
                guard let s = ev["start"]?.string, let e = ev["end"]?.string,
                      let (sd, allDay) = CalendarCard.parse(s), let (ed, _) = CalendarCard.parse(e), ed > start, sd < end else { continue }
                var o: [String: JSON] = ["calendar": .string(id), "start": .string(s), "end": .string(e), "allDay": .bool(allDay),
                                         "summary": .string(PluginText.sanitize(ev["summary"]?.string ?? "", max: 200, keepNewlines: false))]
                if let l = ev["location"]?.string { o["location"] = .string(PluginText.sanitize(l, max: 200, keepNewlines: false)) }
                if let d = ev["description"]?.string { o["description"] = .string(PluginText.sanitize(d, max: 1000)) }
                events.append((sd, .object(o)))
            }
        }
        return .array(events.sorted { $0.0 < $1.0 }.prefix(limits.maxCalendarEvents).map(\.1))
    }

    // MARK: - Action

    /// A Lovelace action config, checked like `useService` and the app's own tap actions, then run by `Actions.perform`
    /// (spinner, toast, confirmation, more-info sheet, navigation).
    private func action(_ p: JSON, store: HAStore, session: PluginSession) throws -> JSON {
        guard let a = p["action"]?.object, let kind = a["action"]?.string, a["action"]?.isString == true else {
            throw PluginError.invalid("action")
        }
        let entity = a["entity"]?.isString == true ? a["entity"]?.string : (p["entity_id"]?.isString == true ? p["entity_id"]?.string : nil)
        var safe: [String: JSON] = ["action": .string(kind)]
        if let c = a["confirmation"] {
            if case .bool(let b) = c { safe["confirmation"] = .bool(b) }
            else if let t = c["text"]?.string { safe["confirmation"] = ["text": .string(PluginText.sanitize(t, max: 200))] }
            else if c.object != nil { safe["confirmation"] = true }
        }
        switch kind {
        case "none":
            return .null
        case "url":
            throw PluginError.denied("url actions")
        case "toggle", "more-info":
            guard let entity else { throw PluginError.invalid("entity") }
            guard caps.canRead(entity) else { throw PluginError.denied("entity \(entity) not readable") }
            if kind == "toggle", !caps.canToggle(entity) { throw PluginError.denied("toggle not granted") }
            guard let ctx = dashboard else { throw PluginError.unavailable("no dashboard") }
            safe["entity"] = .string(entity)
            Actions.perform(.object(safe), defaultAction: kind, entityID: entity, store: store, ctx: ctx, source: "plugin:\(pluginID):\(entity)")
            return .null
        case "navigate":
            guard let path = a["navigation_path"]?.string, a["navigation_path"]?.isString == true, path.hasPrefix("/") || path.hasPrefix("#"),
                  path.utf16.count <= 256, !path.contains("://") else { throw PluginError.invalid("navigation_path") }
            guard let ctx = dashboard else { throw PluginError.unavailable("no dashboard") }
            safe["navigation_path"] = .string(PluginText.sanitize(path, max: 256, keepNewlines: false))
            Actions.perform(.object(safe), defaultAction: kind, entityID: nil, store: store, ctx: ctx)
            return .null
        case "perform-action", "call-service":
            let nameJSON = kind == "perform-action" ? a["perform_action"] : (a["service"] ?? a["perform_action"])
            guard let name = nameJSON?.string, nameJSON?.isString == true else { throw PluginError.invalid("service") }
            let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw PluginError.invalid("service") }
            var req: [String: JSON] = ["domain": .string(parts[0]), "service": .string(parts[1])]
            req["data"] = a["data"] ?? a["service_data"] ?? [:]
            if let t = a["target"] { req["target"] = t }
            switch caps.checkService(.object(req)) {
            case .failure(let e): throw e
            case .success(let call):
                if let e = IntegrationProfiles.checkService("\(call.domain).\(call.service)", data: call.data, allowed: caps.readable) { throw e }
                guard let ctx = dashboard else { throw PluginError.unavailable("no dashboard") }
                safe["action"] = "perform-action"
                safe["perform_action"] = .string("\(call.domain).\(call.service)")
                safe["data"] = .object(call.data)
                let target = PluginCapabilities.entityList(call.data["entity_id"])?.first
                Actions.perform(.object(safe), defaultAction: "perform-action", entityID: nil, store: store, ctx: ctx,
                                source: "plugin:\(pluginID):\(target ?? name)")
                return .null
            }
        default:
            throw PluginError.invalid("action \(kind)")
        }
    }

    // MARK: - Device (SDK 0.2.4)

    /// `{configPath}` → the device whose id the config holds there, with its readable entities. Only devices granted by
    /// `entities.devices` (the id must be at one of its keys); names come from the user's own registry, sanitized.
    private func device(_ p: JSON, store: HAStore) async throws -> JSON {
        guard case .string(let path)? = p["configPath"] else { throw PluginError.invalid("configPath") }
        guard case .string(let id)? = PluginConfigPath.resolve(config, path: path), caps.grantedDevices.contains(id) else {
            throw PluginError.denied("device")
        }
        let devices = try await store.connection.command(["type": "config/device_registry/list"]).array ?? []
        guard let d = devices.first(where: { $0["id"]?.string == id }) else { throw PluginError.failed("device") }
        let text = { (j: JSON?) -> JSON in j?.string.map { .string(PluginText.sanitize($0, max: 100, keepNewlines: false)) } ?? .null }
        let ents: [JSON] = store.registry.filter { $0.value.deviceID == id && caps.canRead($0.key) }.keys.sorted().map { eid in
            let r = store.registry[eid]
            return ["entity_id": .string(eid),
                    "translation_key": r?.translationKey.map { .string(PluginText.sanitize($0, max: 64, keepNewlines: false)) } ?? .null,
                    "platform": .string(PluginText.sanitize(r?.platform ?? "unknown", max: 64, keepNewlines: false))]
        }
        let name = d["name_by_user"]?.string ?? d["name"]?.string ?? ""
        return ["id": .string(id), "name": .string(PluginText.sanitize(name, max: 100, keepNewlines: false)),
                "manufacturer": text(d["manufacturer"]), "model": text(d["model"]), "entities": .array(ents)]
    }

    // MARK: - Areas

    /// Areas (and their floors) holding at least one readable entity; each lists only its readable entities.
    private func areas(store: HAStore) async throws -> JSON {
        let readable = caps.readable
        guard !readable.isEmpty else { return ["areas": [], "floors": []] }
        let areas = try await store.connection.command(["type": "config/area_registry/list"]).array ?? []
        let reg = (try? await store.connection.command(["type": "config/entity_registry/list_for_display"]))?["entities"]?.array ?? []
        let devices = (try? await store.connection.command(["type": "config/device_registry/list"]))?.array ?? []
        let floors = (try? await store.connection.command(["type": "config/floor_registry/list"]))?.array ?? []
        var deviceArea: [String: String] = [:]
        for d in devices { if let id = d["id"]?.string, let a = d["area_id"]?.string { deviceArea[id] = a } }
        var members: [String: [String]] = [:]
        for r in reg {
            guard let id = r["ei"]?.string, readable.contains(id) else { continue }
            if let a = r["ai"]?.string ?? r["di"]?.string.flatMap({ deviceArea[$0] }) { members[a, default: []].append(id) }
        }
        var outAreas: [JSON] = []
        var usedFloors = Set<String>()
        for a in areas {
            guard let id = a["area_id"]?.string, let ents = members[id], !ents.isEmpty else { continue }
            let floor = a["floor_id"]?.string
            if let floor { usedFloors.insert(floor) }
            outAreas.append(["area_id": .string(id), "name": .string(PluginText.sanitize(a["name"]?.string ?? id, max: 100, keepNewlines: false)),
                             "floor_id": floor.map { .string($0) } ?? .null,
                             "icon": a["icon"]?.string.map { .string(PluginText.sanitize($0, max: 64, keepNewlines: false)) } ?? .null,
                             "entities": .array(ents.sorted().map { .string($0) })])
        }
        let outFloors: [JSON] = floors.compactMap { f in
            guard let id = f["floor_id"]?.string, usedFloors.contains(id) else { return nil }
            return ["floor_id": .string(id), "name": .string(PluginText.sanitize(f["name"]?.string ?? id, max: 100, keepNewlines: false)),
                    "level": f["level"]?.double.map { .number($0.rounded()) } ?? .null,
                    "icon": f["icon"]?.string.map { .string(PluginText.sanitize($0, max: 64, keepNewlines: false)) } ?? .null]
        }
        return ["areas": .array(outAreas), "floors": .array(outFloors)]
    }
}
