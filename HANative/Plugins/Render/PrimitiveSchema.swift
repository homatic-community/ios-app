import Foundation

/// `primitives.schema.json` from the SDK (copied by `scripts/sync-runtime.mjs`): which node types exist, their props
/// and the protocol limits. Every op is validated against it before the tree changes.
struct PrimitiveSchema: Sendable {
    enum Children: String, Sendable { case none, text, nodes }

    /// An anchored, ASCII-only pattern from the SDK (JS regex syntax subset), compiled once.
    struct Pattern: @unchecked Sendable {
        let source: String
        private let re: NSRegularExpression?

        init(_ source: String) {
            self.source = source
            // JS `$` (no `m` flag) only matches at the very end; ICU's also before a final newline.
            var p = source
            if p.hasSuffix("$"), !p.hasSuffix("\\$") { p = String(p.dropLast()) + "\\z" }
            re = try? NSRegularExpression(pattern: p)
        }

        /// Whether the pattern matches somewhere in `s` (the SDK's patterns are anchored, like `RegExp.test`).
        func matches(_ s: String) -> Bool {
            guard let re else { return false }
            return re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }
    }

    /// The shape of a `data` prop (a JSON-Schema subset; see `DataShape` in the SDK's primitives.spec.ts).
    indirect enum Shape: Sendable {
        case number(min: Double?, max: Double?, nullable: Bool)
        case string(maxLength: Int, pattern: Pattern?)
        case boolean
        case color
        case enumeration(Set<String>)
        case array(Shape, maxItems: Int)
        case object([String: Shape], required: [String])
    }

    enum Prop: Sendable {
        case number(min: Double, max: Double)
        case string(maxLength: Int, pattern: Pattern?)
        case enumeration(Set<String>)
        case bool
        case callback
        /// A colour token, `#rrggbb[aa]`, or one of `extra` (e.g. "none").
        case color(extra: Set<String>)
        /// Structured JSON: at most `maxBytes` of JSON, then `shape`, then `total` (summed array lengths under a key).
        case data(maxBytes: Int, shape: Shape, total: (key: String, max: Int)?)

        var isData: Bool { if case .data = self { return true }; return false }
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
        var maxHistoryDays = 31
        var maxHistoryEntities = 16
        var maxHistoryPoints = 1000
        var maxStatisticsRows = 1000
        var maxLogbookEntries = 500
        var maxCalendarDays = 62
        var maxCalendarEvents = 500
        var maxTemplateLength = 4096
        var maxTemplateResult = 4096
        var maxChartPoints = 2000
        var maxChartSeries = 8
        var maxChartBytes = 98_304
        var maxPathBytes = 8192
        var maxPickerOptions = 50
        var maxImageBytes = 2_097_152
        var minNowIntervalMs = 1000
        var watchdogMs = 250
    }

    let protocolVersion: Int
    let primitives: [String: Primitive]
    let limits: Limits
    let colorTokens: Set<String>

    static let textType = "#text"
    static let hexColor = Pattern("^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$")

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
        colorTokens = Set((j["colorTokens"]?.array ?? []).compactMap(\.string))
        var out: [String: Primitive] = [:]
        for (name, def) in prims {
            var props: [String: Prop] = [:]
            for (k, d) in def["properties"]?.object ?? [:] {
                props[k] = try Self.prop(d, at: "\(name).\(k)")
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
        l.maxHistoryDays = v("maxHistoryDays", l.maxHistoryDays); l.maxHistoryEntities = v("maxHistoryEntities", l.maxHistoryEntities)
        l.maxHistoryPoints = v("maxHistoryPoints", l.maxHistoryPoints); l.maxStatisticsRows = v("maxStatisticsRows", l.maxStatisticsRows)
        l.maxLogbookEntries = v("maxLogbookEntries", l.maxLogbookEntries); l.maxCalendarDays = v("maxCalendarDays", l.maxCalendarDays)
        l.maxCalendarEvents = v("maxCalendarEvents", l.maxCalendarEvents); l.maxChartPoints = v("maxChartPoints", l.maxChartPoints)
        l.maxChartSeries = v("maxChartSeries", l.maxChartSeries); l.maxChartBytes = v("maxChartBytes", l.maxChartBytes)
        l.maxPathBytes = v("maxPathBytes", l.maxPathBytes); l.maxPickerOptions = v("maxPickerOptions", l.maxPickerOptions)
        l.maxImageBytes = v("maxImageBytes", l.maxImageBytes); l.minNowIntervalMs = v("minNowIntervalMs", l.minNowIntervalMs)
        l.watchdogMs = v("watchdogMs", l.watchdogMs)
        l.maxTemplateLength = v("maxTemplateLength", l.maxTemplateLength); l.maxTemplateResult = v("maxTemplateResult", l.maxTemplateResult)
        limits = l
    }

    private static let colorRef = "#/$defs/color"

    private static func prop(_ d: JSON, at: String) throws -> Prop {
        if d["$ref"]?.string == "#/$defs/callback" { return .callback }
        switch d["x-kind"]?.string {
        case "color":
            let extra = (d["anyOf"]?.array ?? []).flatMap { ($0["enum"]?.array ?? []).compactMap(\.string) }
            return .color(extra: Set(extra))
        case "data":
            guard let max = d["x-maxBytes"]?.int else { throw PluginError.invalid("data prop \(at) without x-maxBytes") }
            var total: (key: String, max: Int)?
            if let t = d["x-total"], let k = t["key"]?.string, let m = t["max"]?.int { total = (k, m) }
            return .data(maxBytes: max, shape: try shape(d, at: at), total: total)
        default: break
        }
        switch d["type"]?.string {
        case "number": return .number(min: d["minimum"]?.double ?? -.infinity, max: d["maximum"]?.double ?? .infinity)
        case "boolean": return .bool
        case "string":
            if let e = d["enum"]?.array { return .enumeration(Set(e.compactMap(\.string))) }
            return .string(maxLength: d["maxLength"]?.int ?? 200, pattern: d["pattern"]?.string.map(Pattern.init))
        default: throw PluginError.invalid("unsupported prop \(at)")
        }
    }

    private static func shape(_ d: JSON, at: String) throws -> Shape {
        if d["$ref"]?.string == colorRef { return .color }
        var type = d["type"]?.string
        var nullable = false
        if let types = d["type"]?.array?.compactMap(\.string) {
            nullable = types.contains("null")
            type = types.first { $0 != "null" }
        }
        switch type {
        case "number", "integer":
            return .number(min: d["minimum"]?.double, max: d["maximum"]?.double, nullable: nullable)
        case "boolean": return .boolean
        case "string":
            if let e = d["enum"]?.array { return .enumeration(Set(e.compactMap(\.string))) }
            guard let max = d["maxLength"]?.int else { throw PluginError.invalid("unbounded string in \(at)") }
            return .string(maxLength: max, pattern: d["pattern"]?.string.map(Pattern.init))
        case "array":
            guard let max = d["maxItems"]?.int, let items = d["items"] else { throw PluginError.invalid("unbounded array in \(at)") }
            return .array(try shape(items, at: at + "[]"), maxItems: max)
        case "object":
            var props: [String: Shape] = [:]
            for (k, v) in d["properties"]?.object ?? [:] { props[k] = try shape(v, at: "\(at).\(k)") }
            return .object(props, required: (d["required"]?.array ?? []).compactMap(\.string))
        default: throw PluginError.invalid("unsupported shape in \(at)")
        }
    }

    /// Nil when `props` fit `type`; otherwise why not. Same rules as `checkProps` in @homatic/testing (tree.ts).
    func check(type: String, props: [String: JSON]) -> String? {
        guard let p = primitives[type] else { return "unknown primitive \(type)" }
        var sized: [String: JSON] = [:]
        for (k, v) in props {
            guard let spec = p.props[k] else { return "\(type): unknown prop \(k)" }
            if let e = check(spec, v, at: "\(type).\(k)") { return e }
            if !spec.isData { sized[k] = v }
        }
        if Self.jsonBytes(.object(sized)) > limits.maxPropBytes { return "\(type): props over \(limits.maxPropBytes) bytes" }
        return nil
    }

    func isColor(_ v: JSON, extra: Set<String> = []) -> Bool {
        guard case .string(let s) = v else { return false }
        return colorTokens.contains(s) || extra.contains(s) || Self.hexColor.matches(s)
    }

    private func check(_ spec: Prop, _ v: JSON, at: String) -> String? {
        switch (spec, v) {
        case (.number(let lo, let hi), .number(let n)):
            return !n.isFinite || n < lo || n > hi ? "\(at): \(n) out of range" : nil
        case (.string(let max, let pattern), .string(let s)):
            if s.utf16.count > max { return "\(at): longer than \(max)" }
            if let pattern, !pattern.matches(s) { return "\(at): doesn't match the pattern" }
            return nil
        case (.enumeration(let allowed), .string(let s)):
            return allowed.contains(s) ? nil : "\(at): \(s) not allowed"
        case (.bool, .bool): return nil
        case (.callback, .object(let o)):
            guard o.count == 1, let cb = o["$cb"]?.double, cb >= 1, cb.rounded() == cb else { return "\(at): bad callback" }
            return nil
        case (.color(let extra), .string(let s)):
            return isColor(v, extra: extra) ? nil : "\(at): \(s) is not a colour"
        case (.data(let maxBytes, let shape, let total), _):
            let bytes = Self.jsonBytes(v)
            if bytes > maxBytes { return "\(at): \(bytes) bytes, over \(maxBytes)" }
            if let e = check(shape, v, at: at) { return e }
            if let total {
                let n = Self.count(v, under: total.key)
                if n > total.max { return "\(at): \(n) \(total.key) values in total, over \(total.max)" }
            }
            return nil
        default: return "\(at): wrong type"
        }
    }

    private func check(_ shape: Shape, _ v: JSON, at: String) -> String? {
        switch (shape, v) {
        case (.number(_, _, true), .null): return nil
        case (.number(let lo, let hi, _), .number(let n)):
            guard n.isFinite else { return "\(at): wrong type" }
            if let lo, n < lo { return "\(at): \(n) out of range" }
            if let hi, n > hi { return "\(at): \(n) out of range" }
            return nil
        case (.string(let max, let pattern), .string(let s)):
            if s.utf16.count > max { return "\(at): longer than \(max)" }
            if let pattern, !pattern.matches(s) { return "\(at): doesn't match the pattern" }
            return nil
        case (.boolean, .bool): return nil
        case (.color, _): return isColor(v) ? nil : "\(at): not a colour"
        case (.enumeration(let values), _): return v.string.map(values.contains) == true && v.isString ? nil : "\(at): not allowed"
        case (.array(let item, let max), .array(let a)):
            if a.count > max { return "\(at): more than \(max) items" }
            for (i, x) in a.enumerated() { if let e = check(item, x, at: "\(at)[\(i)]") { return e } }
            return nil
        case (.object(let fields, let required), .object(let o)):
            for (k, x) in o {
                guard let f = fields[k] else { return "\(at): unknown key \(k)" }
                if let e = check(f, x, at: "\(at).\(k)") { return e }
            }
            if let k = required.first(where: { o[$0] == nil }) { return "\(at): missing \(k)" }
            return nil
        default: return "\(at): wrong type"
        }
    }

    /// Summed length of every array found under `key`, at any depth (Chart: all `y` values).
    static func count(_ v: JSON, under key: String) -> Int {
        switch v {
        case .array(let a): return a.reduce(0) { $0 + count($1, under: key) }
        case .object(let o): return o.reduce(0) { n, kv in n + (kv.key == key && kv.value.array != nil ? kv.value.array!.count : count(kv.value, under: key)) }
        default: return 0
        }
    }

    /// UTF-8 bytes of `v` as JSON, written like `JSON.stringify` (no `\/` escapes).
    static func jsonBytes(_ v: JSON) -> Int {
        let e = JSONEncoder()
        e.outputFormatting = .withoutEscapingSlashes
        return (try? e.encode(v).count) ?? .max
    }
}

extension JSON {
    /// A JSON string (not a number or bool that `string` would also convert).
    var isString: Bool { if case .string = self { return true }; return false }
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
