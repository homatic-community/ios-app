import Foundation
import Testing
@testable import HANative

@MainActor
@Suite struct PluginTreeTests {
    func create(_ id: Int, _ type: String, _ props: [String: JSON] = [:]) -> JSON {
        ["op": "create", "id": .number(Double(id)), "type": .string(type), "props": .object(props)]
    }
    func append(_ parent: Int, _ child: Int) -> JSON { ["op": "append", "parent": .number(Double(parent)), "child": .number(Double(child))] }
    func text(_ id: Int, _ v: String) -> JSON { create(id, "#text", ["value": .string(v)]) }

    @Test func appliesAValidBatch() throws {
        let t = PluginTree()
        try t.apply([["op": "root"], text(1, "Hello"), create(2, "Text", ["style": "title"]), append(2, 1),
                     create(3, "Icon", ["name": "mdi:x"]), create(4, "VStack", ["spacing": 8]), append(4, 2), append(4, 3), append(0, 4)])
        #expect(t.root == [4])
        #expect(t.node(4)?.children == [2, 3])
        #expect(t.node(1)?.text == "Hello")
        try t.apply([["op": "update", "id": 2, "props": ["color": "accent"]]])
        #expect(t.node(2)?.props["color"] == "accent")
        try t.apply([["op": "text", "id": 1, "value": "Bye"]])
        #expect(t.node(1)?.text == "Bye")
        try t.apply([["op": "remove", "parent": 4, "child": 2]])
        #expect(t.node(4)?.children == [3])
        #expect(t.node(1) == nil && t.node(2) == nil) // subtree dropped
    }

    @Test(arguments: [
        ("unknown type", [["op": "create", "id": 1, "type": "WebView", "props": [:]]] as [JSON]),
        ("unknown prop", [["op": "create", "id": 1, "type": "Text", "props": ["onClick": ["$cb": 1]]]]),
        ("out of range", [["op": "create", "id": 1, "type": "VStack", "props": ["spacing": 1000]]]),
        ("bad enum", [["op": "create", "id": 1, "type": "Text", "props": ["style": "huge"]]]),
        ("bad colour", [["op": "create", "id": 1, "type": "Text", "props": ["color": "#ff00"]]]),
        ("colour extra elsewhere", [["op": "create", "id": 1, "type": "Text", "props": ["color": "none"]]]),
        ("bad data shape", [["op": "create", "id": 1, "type": "Picker", "props": ["options": [["value": "a"]]]]]),
        ("too many chart points", [["op": "create", "id": 1, "type": "Chart",
                                    "props": ["series": .array((0..<3).map { _ in ["y": .array((0..<700).map { .number(Double($0)) })] })]]]),
        ("path command outside the subset", [["op": "create", "id": 1, "type": "Path", "props": ["d": "M0 0 S 1 1"]]]),
        ("config path escape", [["op": "create", "id": 1, "type": "ChildCard", "props": ["configPath": "../secrets"]]]),
        ("image outside /local", [["op": "create", "id": 1, "type": "Image", "props": ["path": "/local/../x"]]]),
        ("frigate event path escape", [["op": "create", "id": 1, "type": "Image", "props": ["frigateEvent": "frigate/../../x"]]]),
        ("radar latitude out of range", [["op": "create", "id": 1, "type": "RadarMap", "props": ["latitude": 91]]]),
        ("radar marker without longitude", [["op": "create", "id": 1, "type": "RadarMap", "props": ["markers": [["latitude": 1]]]]]),
        ("children of Slider", [["op": "create", "id": 1, "type": "Slider", "props": [:]],
                                ["op": "create", "id": 2, "type": "Icon", "props": [:]],
                                ["op": "append", "parent": 1, "child": 2]]),
        ("wrong type", [["op": "create", "id": 1, "type": "Toggle", "props": ["value": "yes"]]]),
        ("too many pages visible", [["op": "create", "id": 1, "type": "Pager", "props": ["pagesVisible": 7]]]),
        ("bad callback", [["op": "create", "id": 1, "type": "Button", "props": ["onPress": ["$cb": "x"]]]]),
        ("text outside Text", [["op": "create", "id": 1, "type": "VStack", "props": [:]],
                               ["op": "create", "id": 2, "type": "#text", "props": ["value": "x"]],
                               ["op": "append", "parent": 1, "child": 2]]),
        ("children of Icon", [["op": "create", "id": 1, "type": "Icon", "props": [:]],
                              ["op": "create", "id": 2, "type": "Icon", "props": [:]],
                              ["op": "append", "parent": 1, "child": 2]]),
        ("unknown parent", [["op": "create", "id": 1, "type": "Icon", "props": [:]], ["op": "append", "parent": 9, "child": 1]]),
        ("duplicate id", [["op": "create", "id": 1, "type": "Icon", "props": [:]], ["op": "create", "id": 1, "type": "Icon", "props": [:]]]),
        ("cycle", [["op": "create", "id": 1, "type": "VStack", "props": [:]], ["op": "create", "id": 2, "type": "VStack", "props": [:]],
                   ["op": "append", "parent": 1, "child": 2], ["op": "append", "parent": 2, "child": 1]]),
        ("unknown op", [["op": "eval", "code": "x"]]),
    ] as [(String, [JSON])])
    func rejectsInvalidOps(_ name: String, _ ops: [JSON]) throws {
        let t = PluginTree()
        try t.apply([["op": "root"], create(50, "Spacer"), append(0, 50)])
        let before = t.snapshot()
        #expect(throws: PluginTree.Failure.self, "\(name)") { try t.apply(ops) }
        #expect(t.snapshot() == before, "\(name): an invalid batch changes nothing")
    }

    @Test func limits() {
        let t = PluginTree()
        let many = (1...501).map { create($0, "Spacer") }
        #expect(throws: PluginTree.Failure.self) { try t.apply(many) }
        let big = String(repeating: "x", count: 3000)
        #expect(throws: PluginTree.Failure.self) { try t.apply([create(1, "Button", ["accessibilityLabel": .string(big)])]) }
    }

    @Test func untrustedTextIsSanitized() throws {
        let t = PluginTree()
        try t.apply([text(1, "a\u{202E}b\u{0007}c\nd" + String(repeating: "z", count: 2000)), create(2, "Text"), append(2, 1), append(0, 2)])
        let s = t.node(1)!.text
        #expect(s.hasPrefix("abc\nd"))
        #expect(s.count == 1000)
    }

    @Test func snapshotRoundTrips() throws {
        let t = PluginTree()
        try t.apply([text(1, "Hi"), create(2, "Text"), append(2, 1), create(3, "HStack", ["spacing": 4]), append(3, 2), append(0, 3)])
        let u = PluginTree()
        try u.restore(t.snapshot())
        #expect(u.snapshot() == t.snapshot())
        #expect(u.root == [3])
    }

    @Test func schemaMatchesTheSDK() {
        let s = PrimitiveSchema.bundled
        #expect(s.protocolVersion == 1)
        #expect(Set(s.primitives.keys) == ["VStack", "HStack", "Text", "Icon", "Button", "Toggle", "Spacer", "ZStack", "ScrollView",
                                           "Pressable", "Swipe", "Pager", "Slider", "Picker", "DatePicker", "TextField", "Progress", "Path",
                                           "Chart", "Image", "RadarMap", "Modal", "ChildCard"])
        #expect(s.limits.watchdogMs == 250)
        #expect(s.limits.maxChartPoints == 2000 && s.limits.maxPathBytes == 8192 && s.limits.maxImageBytes == 2_097_152)
        #expect(s.colorTokens.contains("accent"))
    }

    /// `fixtures/schema-parity.json` (scripts/gen-schema-parity.mjs) holds props run through @homatic/testing's
    /// `checkProps`; the app must accept and reject exactly the same.
    @Test func schemaParityWithTheSDK() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/schema-parity.json")
        let j = try JSON.from(data: Data(contentsOf: url))
        let vectors = try #require(j["vectors"]?.array)
        #expect(vectors.count > 50)
        for v in vectors {
            let type = v["type"]?.string ?? "", props = v["props"]?.object ?? [:]
            let why = PrimitiveSchema.bundled.check(type: type, props: props)
            #expect((why == nil) == (v["ok"]?.bool == true), "\(type): app says \(why ?? "ok"), SDK says \(v["why"]?.string ?? "ok")")
        }
    }

    @Test func dataPropsSkipTheSizeLimitAndKeepTheirText() throws {
        let t = PluginTree()
        let d = "M0 0" + String(repeating: "L1 1", count: 1500)
        try t.apply([create(1, "Path", ["d": .string(d)]), append(0, 1)])
        #expect(t.node(1)?.props["d"]?.string == d) // not cut to maxTextLength
    }

    @Test func svgPathSubset() {
        let p = SVGPath.parse("M10 10 h 20 v20 H10 Z m 40 0 a10 10 0 1 0 20 0 a10 10 0 1 0 -20 0 C1 2 3 4 5 6 q 1 1 2 2 L-1.5e1,.5")
        let b = p.boundingRect
        #expect(b.minX < 0 && b.maxX >= 70 && b.minY < 10, "\(b)")
        #expect(SVGPath.parse("M0 0 L 10").boundingRect.width == 0) // stops at the malformed token
        #expect(SVGPath.parse("").isEmpty)
    }

    @Test func childCardConfigPath() {
        let cfg: JSON = ["type": "custom:x", "cards": [["type": "tile", "entity": "light.a"], ["no": "type"]],
                         "card": ["type": "entities"], "__proto__": ["type": "tile"]]
        #expect(PluginConfigPath.card(cfg, path: "cards[0]")?["entity"] == "light.a")
        #expect(PluginConfigPath.card(cfg, path: "card")?["type"] == "entities")
        #expect(PluginConfigPath.card(cfg, path: "cards[1]") == nil) // no type: not a card
        #expect(PluginConfigPath.card(cfg, path: "cards[5]") == nil)
        #expect(PluginConfigPath.card(cfg, path: "__proto__") == nil)
        #expect(PluginConfigPath.card(cfg, path: "cards.0") == nil)
    }

    @Test func runtimeIsThePinnedOne() throws {
        let url = Bundle.main.url(forResource: "homatic-runtime", withExtension: "js")!
        let lock = try JSON.from(data: Data(contentsOf: Bundle.main.url(forResource: "runtime.lock", withExtension: "json")!))
        #expect(PluginSignature.sha256Hex(try Data(contentsOf: url)) == lock["runtimeSha256"]?.string)
        #expect(lock["version"]?.string == "v\(PluginHost.runtimeVersion)")
    }
}
