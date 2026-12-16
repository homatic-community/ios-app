import Foundation
import Observation

/// One rendered primitive. Views observe nodes individually, so a commit re-renders only the nodes it touched.
@Observable
final class PluginNode: Identifiable {
    let id: Int
    let type: String
    var props: [String: JSON]
    var children: [Int]

    init(id: Int, type: String, props: [String: JSON], children: [Int]) {
        self.id = id
        self.type = type
        self.props = props
        self.children = children
    }

    /// `#text` nodes: their string.
    var text: String { props["value"]?.string ?? "" }
}

/// A card root's node tree, mirrored from the plugin's op batches. A batch is validated in full against the
/// primitive schema and the limits before anything changes; an invalid batch leaves the tree as it was.
@Observable
@MainActor
final class PluginTree {
    struct Failure: Error, Equatable, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }

    /// Top-level nodes (children of the root container, id 0).
    private(set) var root: [Int] = []
    /// Bumped per applied batch (cache writes, tests).
    private(set) var revision = 0
    @ObservationIgnored private(set) var nodes: [Int: PluginNode] = [:]
    @ObservationIgnored private var state = State()
    @ObservationIgnored let schema: PrimitiveSchema

    /// Value copy of the tree used to validate a batch before it is applied.
    struct State: Equatable {
        struct Node: Equatable { var type: String; var props: [String: JSON]; var children: [Int]; var parent: Int? }
        var nodes: [Int: Node] = [:]
        var root: [Int] = []
    }

    init(schema: PrimitiveSchema = .bundled) { self.schema = schema }

    func node(_ id: Int) -> PluginNode? { nodes[id] }
    var isEmpty: Bool { root.isEmpty }

    /// Applies one batch atomically. Throws (and changes nothing) when any op is invalid.
    func apply(_ ops: [JSON]) throws {
        let limits = schema.limits
        guard ops.count <= limits.maxOpsPerBatch else { throw Failure(reason: "batch of \(ops.count) ops") }
        var s = state
        var touched = Set<Int>()
        var rootTouched = false
        func fail(_ r: String) -> Failure { Failure(reason: r) }
        func int(_ j: JSON?) throws -> Int {
            guard let d = j?.double, d.rounded() == d, d >= 0, d < 1e9 else { throw fail("bad id") }
            return Int(d)
        }
        func attach(_ child: Int, to parent: Int, before: Int?) throws {
            guard child != 0, s.nodes[child] != nil else { throw fail("unknown child \(child)") }
            if parent != 0 {
                guard let p = s.nodes[parent] else { throw fail("unknown parent \(parent)") }
                // no cycles: the parent must not sit inside the child
                var up: Int? = parent
                var depth = 0
                while let u = up, u != 0 {
                    if u == child { throw fail("cycle") }
                    up = s.nodes[u]?.parent
                    depth += 1
                    if depth > limits.maxDepth { throw fail("too deep") }
                }
                let kind = schema.primitives[p.type]?.children ?? .none
                let isText = s.nodes[child]!.type == PrimitiveSchema.textType
                switch kind {
                case .none: throw fail("\(p.type) takes no children")
                case .text where !isText: throw fail("\(p.type) takes only text")
                case .nodes where isText: throw fail("text outside Text/Button")
                default: break
                }
            } else if s.nodes[child]!.type == PrimitiveSchema.textType {
                throw fail("text at the root")
            }
            detach(child)
            var list = parent == 0 ? s.root : s.nodes[parent]!.children
            if let before {
                guard let i = list.firstIndex(of: before) else { throw fail("insert before a non-child") }
                list.insert(child, at: i)
            } else {
                list.append(child)
            }
            if parent == 0 { s.root = list; rootTouched = true } else { s.nodes[parent]!.children = list; touched.insert(parent) }
            s.nodes[child]!.parent = parent
        }
        func detach(_ child: Int) {
            guard let p = s.nodes[child]?.parent else { return }
            if p == 0 { s.root.removeAll { $0 == child }; rootTouched = true }
            else { s.nodes[p]?.children.removeAll { $0 == child }; touched.insert(p) }
            s.nodes[child]?.parent = nil
        }
        func drop(_ id: Int) {
            guard let n = s.nodes.removeValue(forKey: id) else { return }
            touched.insert(id)
            n.children.forEach(drop)
        }

        for op in ops {
            switch op["op"]?.string {
            case "root":
                s = State()
                rootTouched = true
                touched.formUnion(nodes.keys)
            case "create":
                let id = try int(op["id"])
                guard id > 0, s.nodes[id] == nil else { throw fail("duplicate or bad id \(id)") }
                guard let type = op["type"]?.string else { throw fail("create without type") }
                var props = op["props"]?.object ?? [:]
                if type == PrimitiveSchema.textType {
                    guard props.count == 1, let v = props["value"]?.string else { throw fail("bad text node") }
                    props["value"] = .string(PluginText.sanitize(v, max: limits.maxTextLength))
                } else {
                    if let e = schema.check(type: type, props: props) { throw fail(e) }
                    props = sanitized(props)
                }
                try checkSize(props)
                guard s.nodes.count < limits.maxNodes else { throw fail("more than \(limits.maxNodes) nodes") }
                s.nodes[id] = State.Node(type: type, props: props, children: [], parent: nil)
                touched.insert(id)
            case "append":
                try attach(try int(op["child"]), to: try int(op["parent"]), before: nil)
            case "insert":
                try attach(try int(op["child"]), to: try int(op["parent"]), before: try int(op["before"]))
            case "remove":
                let parent = try int(op["parent"]), child = try int(op["child"])
                guard s.nodes[child]?.parent == parent else { throw fail("remove of a non-child") }
                detach(child)
                drop(child)
            case "update":
                let id = try int(op["id"])
                guard var n = s.nodes[id], n.type != PrimitiveSchema.textType else { throw fail("update of unknown node \(id)") }
                for (k, v) in op["props"]?.object ?? [:] { n.props[k] = v }
                for k in op["unset"]?.array?.compactMap(\.string) ?? [] { n.props[k] = nil }
                if let e = schema.check(type: n.type, props: n.props) { throw fail(e) }
                n.props = sanitized(n.props)
                try checkSize(n.props)
                s.nodes[id] = n
                touched.insert(id)
            case "text":
                let id = try int(op["id"])
                guard var n = s.nodes[id], n.type == PrimitiveSchema.textType, let v = op["value"]?.string else { throw fail("bad text op") }
                n.props = ["value": .string(PluginText.sanitize(v, max: limits.maxTextLength))]
                s.nodes[id] = n
                touched.insert(id)
            default:
                throw fail("unknown op \(op["op"]?.string ?? "?")")
            }
        }
        commit(s, touched: touched, rootTouched: rootTouched)
    }

    private func checkSize(_ props: [String: JSON]) throws {
        let bytes = (try? JSON.object(props).data().count) ?? .max
        if bytes > schema.limits.maxPropBytes { throw Failure(reason: "props over \(schema.limits.maxPropBytes) bytes") }
    }

    /// String props are plain text too (accessibility labels, icon names).
    private func sanitized(_ props: [String: JSON]) -> [String: JSON] {
        props.mapValues { v in
            if case .string(let s) = v { return .string(PluginText.sanitize(s, max: schema.limits.maxTextLength, keepNewlines: false)) }
            return v
        }
    }

    /// Moves the validated state into the observable nodes, touching only what changed.
    private func commit(_ s: State, touched: Set<Int>, rootTouched: Bool) {
        for id in touched {
            guard let n = s.nodes[id] else { nodes[id] = nil; continue }
            if let existing = nodes[id], existing.type == n.type {
                if existing.props != n.props { existing.props = n.props }
                if existing.children != n.children { existing.children = n.children }
            } else {
                nodes[id] = PluginNode(id: id, type: n.type, props: n.props, children: n.children)
            }
        }
        state = s
        if rootTouched || root != s.root { root = s.root }
        revision += 1
    }

    // MARK: - Snapshot (cached first paint)

    /// The whole tree as JSON: {root: [ids], nodes: {id: {t, p, c}}}.
    func snapshot() -> JSON {
        var n: [String: JSON] = [:]
        for (id, x) in state.nodes {
            n[String(id)] = ["t": .string(x.type), "p": .object(x.props), "c": .array(x.children.map { .number(Double($0)) })]
        }
        return ["root": .array(state.root.map { .number(Double($0)) }), "nodes": .object(n)]
    }

    /// Restores a snapshot by replaying it as ops, so it goes through the same validation.
    func restore(_ snap: JSON) throws {
        var ops: [JSON] = [["op": "root"]]
        let nodes = snap["nodes"]?.object ?? [:]
        for (id, n) in nodes {
            ops.append(["op": "create", "id": .number(Double(id) ?? -1), "type": n["t"] ?? .null, "props": n["p"] ?? [:]])
        }
        for (id, n) in nodes {
            for c in n["c"]?.array ?? [] { ops.append(["op": "append", "parent": .number(Double(id) ?? -1), "child": c]) }
        }
        for c in snap["root"]?.array ?? [] { ops.append(["op": "append", "parent": 0, "child": c]) }
        try apply(ops)
    }
}
