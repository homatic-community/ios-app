import Foundation
@testable import HANative

/// Shared iOS ↔ Android test vectors (`fixtures/parity/*.json`, see its README). The Android `:core` tests run the
/// same files; an area's `Parity<Area>Tests` evaluates each case's `fn` with the Swift implementation.
struct ParityVectors {
    struct Case {
        let name: String
        let fn: String
        let input: JSON
        let expected: JSON
        let context: JSON
        let tolerance: Double
    }

    let area: String
    let cases: [Case]

    static func load(_ area: String) throws -> ParityVectors {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("fixtures/parity/\(area).json")
        let root = try JSON.from(data: Data(contentsOf: url))
        let base = root["context"] ?? [:]
        let tol = root["tolerance"]?.double ?? 1e-9
        let cases = (root["cases"]?.array ?? []).map { c in
            Case(name: c["name"]?.string ?? "?", fn: c["fn"]?.string ?? "", input: c["input"] ?? .null,
                 expected: c["expected"] ?? .null, context: merge(base, c["context"] ?? [:]),
                 tolerance: c["tolerance"]?.double ?? tol)
        }
        return ParityVectors(area: root["area"]?.string ?? area, cases: cases)
    }

    /// Case context over file context; `entities` merge per id.
    static func merge(_ a: JSON, _ b: JSON) -> JSON {
        var out = a.object ?? [:]
        for (k, v) in b.object ?? [:] {
            if k == "entities", case .object(let mine) = out[k] ?? [:], case .object(let theirs) = v {
                out[k] = .object(mine.merging(theirs) { $1 })
            } else { out[k] = v }
        }
        return .object(out)
    }

    /// The context's entities as live-looking models.
    static func entities(_ context: JSON) -> [String: EntityModel] {
        var out: [String: EntityModel] = [:]
        for (id, s) in context["entities"]?.object ?? [:] {
            let e = entity(id, s["s"]?.string ?? "unknown", s["a"]?.object ?? [:], precision: s["dp"]?.int)
            if let lc = s["lc"]?.string { e.lastChanged = date(lc) }
            e.lastUpdated = s["lu"]?.string.map(date) ?? e.lastChanged
            out[id] = e
        }
        return out
    }

    /// Deep equality with a numeric tolerance.
    static func equal(_ a: JSON, _ b: JSON, tolerance: Double) -> Bool {
        switch (a, b) {
        case (.number(let x), .number(let y)): return abs(x - y) <= tolerance
        case (.array(let x), .array(let y)): return x.count == y.count && zip(x, y).allSatisfy { equal($0, $1, tolerance: tolerance) }
        case (.object(let x), .object(let y)):
            return x.keys.sorted() == y.keys.sorted() && x.allSatisfy { k, v in equal(v, y[k]!, tolerance: tolerance) }
        default: return a == b
        }
    }
}
