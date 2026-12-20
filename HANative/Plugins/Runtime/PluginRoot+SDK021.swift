import Foundation

/// SDK 0.2.1 requests: `template` (useTemplate), `user.match` (useUserMatch) and service calls with `returnResponse`
/// (useServiceResponse). Same rules as the `@homatic/testing` mock host; the session's `allowRequest()` rate limit has
/// already been applied to each request.
extension PluginRoot {
    // MARK: - Template

    /// `{configPath, variables?}` → `{subscription}`; events `{result}` or `{error}`. The template text comes only from
    /// this card's own config (the plugin points at it, like `ChildCard`), never from the plugin.
    func template(_ p: JSON) throws -> JSON {
        guard caps.templates else { throw PluginError.denied("permissions.templates") }
        guard case .string(let path)? = p["configPath"], case .string(let text)? = PluginConfigPath.resolve(config, path: path),
              text.utf16.count <= limits.maxTemplateLength else { throw PluginError.invalid("template") }
        let variables = p["variables"] ?? [:]
        guard case .object = variables else { throw PluginError.invalid("variables") }
        guard subscriptions.count < limits.maxSubscriptions else { throw PluginError.limit("subscriptions") }
        let sid = nextSub
        nextSub += 1
        subscriptions[sid] = Subscription(profile: "template", eventType: path, template: (text, variables))
        // After the response reaches JS (it only listens for the id once it has it); HA renders right away.
        DispatchQueue.main.async { [weak self] in Task { @MainActor in await self?.connect(sid) } }
        return ["subscription": .number(Double(sid))]
    }

    func connectTemplate(_ sid: Int) async {
        guard let s = subscriptions[sid], let t = s.template, let store else { return }
        let emit: (JSON) -> Void = { [weak self] ev in
            guard let self, self.subscriptions[sid] != nil, self.isMounted else { return }
            self.sessionRef?.call("event", [self.id, sid, Self.string(ev)], root: self.id)
        }
        // Plain text comes back as it is, without a round trip (HA would do the same).
        guard Self.hasJinja(t.text) else {
            emit(["result": .string(Self.cut(t.text, limits.maxTemplateResult))])
            return
        }
        let max = limits.maxTemplateResult
        let msg: JSON = ["type": "render_template", "template": .string(t.text), "variables": t.variables,
                         "report_errors": true, "strict": false, "timeout": 3]
        do {
            let cid = try await store.connection.subscribe(msg) { ev in
                if let r = ev["result"] {
                    emit(["result": .string(Self.cut(Self.templateText(r), max))])
                } else if ev["error"] != nil, ev["level"]?.string != "WARNING" {
                    // HA's message may quote entity states the plugin can't read: only that it failed.
                    emit(["error": "EFAILED"])
                }
            }
            if subscriptions[sid] == nil { store.connection.unsubscribe(cid); return }
            subscriptions[sid]?.connectionID = cid
        } catch {
            emit(["error": "EFAILED"])
        }
    }

    /// The user edited the card: live templates follow their config path to the new text (or fail if it's gone).
    func refreshTemplates() {
        for (sid, s) in subscriptions {
            guard let t = s.template else { continue }
            let text: String? = if case .string(let x)? = PluginConfigPath.resolve(config, path: s.eventType),
                                   x.utf16.count <= limits.maxTemplateLength { x } else { nil }
            guard text != t.text else { continue }
            if let c = s.connectionID { store?.connection.unsubscribe(c) }
            if let text {
                subscriptions[sid] = Subscription(profile: s.profile, eventType: s.eventType, template: (text, t.variables))
                Task { await connect(sid) }
            } else {
                subscriptions[sid]?.connectionID = nil
                sessionRef?.call("event", [id, sid, Self.string(["error": "EINVALID"])], root: id)
            }
        }
    }

    static func hasJinja(_ s: String) -> Bool { s.contains("{{") || s.contains("{%") || s.contains("{#") }

    /// A rendered result as text, like JS `String(value)` on what HA sends (HA may parse results into numbers or lists).
    static func templateText(_ j: JSON) -> String {
        switch j {
        case .string(let s): return s
        case .null: return ""
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return n.isFinite && n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        default: return (try? String(data: j.data(), encoding: .utf8)) ?? ""
        }
    }

    /// At most `max` UTF-16 units (JS string length), never splitting a character.
    static func cut(_ s: String, _ max: Int) -> String {
        guard s.utf16.count > max else { return s }
        var out = "", n = 0
        for ch in s {
            let c = ch.utf16.count
            if n + c > max { break }
            out.append(ch)
            n += c
        }
        return out
    }

    // MARK: - User match

    /// `{configPath}` → `{match, isAdmin}`: which entry the user wrote in this card's config (a map's keys, a list of
    /// strings or one string) names the signed-in user by display name or user id. Only that entry goes back, never
    /// the user's name or id.
    func userMatch(_ p: JSON, store: HAStore) async throws -> JSON {
        guard case .string(let path)? = p["configPath"] else { throw PluginError.invalid("configPath") }
        let entries: [String]
        switch PluginConfigPath.resolve(config, path: path) {
        case .string(let s)?: entries = [s]
        case .array(let a)?: entries = a.compactMap { if case .string(let s) = $0 { return s }; return nil }
        case .object(let o)?: entries = o.keys.sorted()
        default: throw PluginError.invalid("configPath")
        }
        let u: JSON
        do { u = try await store.connection.command(["type": "auth/current_user"], timeout: 10) } catch { throw PluginError.failed("user") }
        let name = u["name"]?.string, id = u["id"]?.string
        let match = entries.first { ($0 == name && name?.isEmpty == false) || ($0 == id && id?.isEmpty == false) }
        return ["match": match.map { .string($0) } ?? .null, "isAdmin": .bool(u["is_admin"]?.bool == true)]
    }

    // MARK: - Service response

    /// `useServiceResponse`: an already checked call (granted service, every target readable) with `return_response`;
    /// resolves `{response}`. A service without response data is `EINVALID`.
    func performWithResponse(_ domain: String, _ service: String, _ data: [String: JSON], store: HAStore) async -> Result<JSON, PluginError> {
        let msg: JSON = ["type": "call_service", "domain": .string(domain), "service": .string(service),
                         "service_data": .object(data), "return_response": true]
        do {
            let r = try await store.connection.command(msg, timeout: 10)
            guard let response = r["response"], !response.isNull else { return .failure(.invalid("no response")) }
            guard PrimitiveSchema.jsonBytes(response) <= limits.maxBatchBytes else { return .failure(.limit("response")) }
            return .success(["response": response])
        } catch HAError.server(let m) where m.localizedCaseInsensitiveContains("response") {
            // "Service … does not support responses" / "… requires responses"
            return .failure(.invalid("no response"))
        } catch {
            return .failure(.failed("service"))
        }
    }
}
