import Foundation

/// custom:button-card `template:` – merges the dashboard's `button_card_templates` into every button card, like
/// button-card's own `configFromTemplates`: templates (a name or a list, applied in order) may use templates
/// themselves, objects merge deeply, lists are concatenated, the card's own keys win, and `state:` entries with the
/// same `id` merge while the rest are appended after the templates' ones.
enum ButtonCardTemplates {
    /// The whole dashboard config with its button cards expanded (unchanged without `button_card_templates`).
    static func expand(_ dashboard: JSON) -> JSON {
        guard let templates = dashboard["button_card_templates"]?.object, !templates.isEmpty else { return dashboard }
        return walk(dashboard, templates)
    }

    /// One card config against a template map (also nested button cards inside it).
    static func apply(_ card: JSON, templates: [String: JSON]) -> JSON {
        walk(card, templates)
    }

    private static func walk(_ j: JSON, _ templates: [String: JSON]) -> JSON {
        switch j {
        case .object(var o):
            if o["type"]?.string == "custom:button-card", o["template"] != nil {
                o = resolve(.object(o), templates, depth: 0).object ?? o
            }
            for (k, v) in o where k != "button_card_templates" { o[k] = walk(v, templates) }
            return .object(o)
        case .array(let a):
            return .array(a.map { walk($0, templates) })
        default:
            return j
        }
    }

    /// A missing template is skipped (button-card shows an error card instead); a cycle stops at the depth limit.
    private static func resolve(_ config: JSON, _ templates: [String: JSON], depth: Int) -> JSON {
        let names: [String] = switch config["template"] {
        case .string(let s)?: [s]
        case .array(let a)?: a.compactMap(\.string)
        default: []
        }
        guard !names.isEmpty, depth < 10 else { return config }
        var result: JSON = .object([:])
        var states: [JSON]?
        for name in names {
            guard let t = templates[name] else { continue }
            let resolved = resolve(t, templates, depth: depth + 1)
            result = merge(result, resolved)
            states = mergeStates(states, resolved["state"]?.array)
        }
        result = merge(result, config)
        guard case .object(var o) = result else { return config }
        o["template"] = nil
        let merged = mergeStates(states, config["state"]?.array)
        o["state"] = merged.isEmpty ? nil : .array(merged)
        return .object(o)
    }

    /// button-card's `mergeDeep`: lists concatenate, objects merge, anything else is replaced.
    static func merge(_ into: JSON, _ from: JSON) -> JSON {
        guard case .object(var a) = into, case .object(let b) = from else { return from }
        for (k, v) in b {
            switch (a[k], v) {
            case (.array(let x)?, .array(let y)): a[k] = .array(x + y)
            case (.object?, .object): a[k] = merge(a[k]!, v)
            default: a[k] = v
            }
        }
        return .object(a)
    }

    /// button-card's `mergeStatesById`: entries with a matching `id` merge in place, new ones are appended.
    static func mergeStates(_ into: [JSON]?, _ from: [JSON]?) -> [JSON] {
        let into = into ?? [], from = from ?? []
        let result = into.map { s in
            guard let id = s["id"]?.string else { return s }
            return from.filter { $0["id"]?.string == id }.reduce(s, merge)
        }
        let ids = Set(into.compactMap { $0["id"]?.string })
        return result + from.filter { s in s["id"]?.string.map { !ids.contains($0) } ?? true }
    }
}
