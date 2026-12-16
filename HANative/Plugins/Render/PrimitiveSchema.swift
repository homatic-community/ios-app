import Foundation

/// `primitives.schema.json` from the SDK (copied by `scripts/sync-runtime.mjs`): which node types exist, their props
/// and the protocol limits. Every op is validated against it before the tree changes.
struct PrimitiveSchema: Sendable {
    enum Children: String, Sendable { case none, text, nodes }

    enum Prop: Sendable {
        case number(min: Double, max: Double)
        case string(maxLength: Int)
        case enumeration(Set<String>)
        case bool
        case callback
    }

    struct Primitive: Sendable {
        let children: Children
        let props: [String: Prop]
    }

    struct Limits: Sendable {
        var maxNodes = 500
        var maxOpsPerBatch = 2000
        var maxPropBytes = 2048
        var maxTextLength = 1000
        var maxDepth = 32
        var maxBatchBytes = 262_144
        var maxTimers = 256
        var maxRequestsPerSecond = 10
        var maxSubscriptions = 8
        var maxRequestBytes = 16_384
        var maxBundleBytes = 262_144
        var maxPackageBytes = 1_048_576
        var watchdogMs = 250
    }

    let protocolVersion: Int
    let primitives: [String: Primitive]
    let limits: Limits

    static let textType = "#text"

    /// The bundled schema; a broken bundle is a build error, so this traps.
    static let bundled: PrimitiveSchema = {
        guard let url = Bundle.main.url(forResource: "primitives.schema", withExtension: "json"),
              let data = try? Data(contentsOf: url), let s = try? PrimitiveSchema(data: data) else {
            fatalError("primitives.schema.json missing from the app bundle (run scripts/sync-runtime.mjs)")
        }
        return s
    }()

    init(data: Data) throws {
        let j = try JSON.from(data: data)
        guard let p = j["protocol"]?.int, let prims = j["primitives"]?.object else { throw PluginError.invalid("bad primitives schema") }
        protocolVersion = p
        var out: [String: Primitive] = [:]
        for (name, def) in prims {
            var props: [String: Prop] = [:]
            for (k, d) in def["properties"]?.object ?? [:] {
                if d["$ref"]?.string == "#/$defs/callback" { props[k] = .callback; continue }
                switch d["type"]?.string {
                case "number": props[k] = .number(min: d["minimum"]?.double ?? -.infinity, max: d["maximum"]?.double ?? .infinity)
                case "boolean": props[k] = .bool
                case "string":
                    if let e = d["enum"]?.array { props[k] = .enumeration(Set(e.compactMap(\.string))) }
                    else { props[k] = .string(maxLength: d["maxLength"]?.int ?? 200) }
                default: throw PluginError.invalid("unsupported prop \(name).\(k)")
                }
            }
            out[name] = Primitive(children: Children(rawValue: def["x-children"]?.string ?? "none") ?? .none, props: props)
        }
        primitives = out
        var l = Limits()
        let lj = j["limits"]
        func v(_ k: String, _ d: Int) -> Int { lj?[k]?.int ?? d }
        l.maxNodes = v("maxNodes", l.maxNodes); l.maxOpsPerBatch = v("maxOpsPerBatch", l.maxOpsPerBatch)
        l.maxPropBytes = v("maxPropBytes", l.maxPropBytes); l.maxTextLength = v("maxTextLength", l.maxTextLength)
        l.maxDepth = v("maxDepth", l.maxDepth); l.maxBatchBytes = v("maxBatchBytes", l.maxBatchBytes)
        l.maxTimers = v("maxTimers", l.maxTimers); l.maxRequestsPerSecond = v("maxRequestsPerSecond", l.maxRequestsPerSecond)
        l.maxSubscriptions = v("maxSubscriptions", l.maxSubscriptions); l.maxRequestBytes = v("maxRequestBytes", l.maxRequestBytes)
        l.maxBundleBytes = v("maxBundleBytes", l.maxBundleBytes); l.maxPackageBytes = v("maxPackageBytes", l.maxPackageBytes)
        l.watchdogMs = v("watchdogMs", l.watchdogMs)
        limits = l
    }

    /// Nil when `props` fit `type`; otherwise why not.
    func check(type: String, props: [String: JSON]) -> String? {
        guard let p = primitives[type] else { return "unknown primitive \(type)" }
        for (k, v) in props {
            guard let spec = p.props[k] else { return "\(type): unknown prop \(k)" }
            switch (spec, v) {
            case (.number(let lo, let hi), .number(let n)):
                if !n.isFinite || n < lo || n > hi { return "\(type).\(k): \(n) out of range" }
            case (.string(let max), .string(let s)):
                if s.count > max { return "\(type).\(k): longer than \(max)" }
            case (.enumeration(let allowed), .string(let s)):
                if !allowed.contains(s) { return "\(type).\(k): \(s) not allowed" }
            case (.bool, .bool): break
            case (.callback, .object(let o)):
                guard o.count == 1, let cb = o["$cb"]?.double, cb >= 1, cb.rounded() == cb else { return "\(type).\(k): bad callback" }
            default: return "\(type).\(k): wrong type"
            }
        }
        return nil
    }
}

/// Untrusted text from a plugin or a manifest: bidi overrides and control characters out (newlines and tabs stay
/// in body text), cut to `max` characters. Rendered verbatim, never as markdown.
enum PluginText {
    static func sanitize(_ s: String, max: Int, keepNewlines: Bool = true) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.value {
            case 0x0A, 0x09: if keepNewlines { out.append(u) } else { out.append(" ") }
            case 0x00...0x1F, 0x7F...0x9F, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0x061C: continue
            default: out.append(u)
            }
        }
        let str = String(out)
        return str.count > max ? String(str.prefix(max)) : str
    }
}
