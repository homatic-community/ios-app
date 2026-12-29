import Foundation
import SwiftUI
import UIKit
import Testing
@testable import HANative

/// Runs `fixtures/parity/{format,icons,markdown,picture}.json`, the same vectors the Android `:core` tests run (`ParityFormatTest`).
/// The scheme runs in one language (hu_HU): cases whose `context.locale` names another language are skipped here (the
/// app's strings and number formats follow the process locale); the Android side runs both.
@MainActor
@Suite struct ParityFormatTests {
    static let language = Locale.current.language.languageCode?.identifier ?? "en"

    /// Evaluates every case of the area with its context entities and clock; `eval` returns the actual value as JSON.
    func run(_ area: String, _ eval: (ParityVectors.Case, [String: EntityModel], Date) throws -> JSON) throws {
        let vectors = try ParityVectors.load(area)
        var ran = 0
        for c in vectors.cases {
            if let locale = c.context["locale"]?.string, locale != Self.language { continue }
            let now = c.context["now"]?.string.map(date) ?? pinnedNow
            let saved = Date.pinnedNow
            Date.pinnedNow = now
            defer { Date.pinnedNow = saved }
            let actual = try eval(c, ParityVectors.entities(c.context), now)
            #expect(ParityVectors.equal(actual, c.expected, tolerance: c.tolerance), "\(area): \(c.name): expected \(c.expected), got \(actual)")
            ran += 1
        }
        #expect(ran > 0)
    }

    private func hex(_ color: Color?) -> JSON {
        guard let color else { return .null }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return .string(String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())))
    }

    private func call(_ c: EntityService.Call?) -> JSON {
        c.map { .string("\($0.domain).\($0.service)") } ?? .null
    }

    @Test func format() throws {
        try run("format") { c, entities, now in
            let i = c.input
            func e() -> EntityModel { entities[i["entity"]?.string ?? ""]! }
            switch c.fn {
            case "stateText": return .string(Format.stateText(e(), state: i["state"]?.string))
            case "numberText": return .string(Format.numberText(i["n"]!.double!, raw: i["raw"]!.string!, precision: i["precision"]?.int))
            case "stateWord": return .string(Format.stateWord(i["s"]!.string!))
            case "humanize": return .string(Format.humanize(i["s"]!.string!))
            case "attributeText": return Format.attributeText(e(), i["key"]!.string!).map { .string($0) } ?? .null
            case "tileSecondary": return .string(Format.tileSecondary(e()))
            case "isActive": return .bool(Format.isActive(e()))
            case "tintsCard": return .bool(Format.tintsCard(e()))
            case "domainColor": return hex(Format.domainColor(e()))
            case "stateColor": return hex(Format.stateColor(e(), config: i["config"]?.string))
            case "badgeColor": return hex(Format.badgeColor(e(), config: i["config"]?.string))
            case "domainColorWhenOn": return hex(Format.domainColorWhenOn(e()))
            case "namedColor": return hex(Format.namedColor(i["name"]!.string!))
            case "relative": return .string(Format.relative(date(i["iso"]!.string!)))
            case "relativeOffset": return .string(Format.relative(now.addingTimeInterval(i["seconds"]!.double!)))
            case "isoEpoch": return ISO8601DateFormatter().date(from: i["s"]!.string!).map { .number($0.timeIntervalSince1970) } ?? .null
            case "deepLinkURL": return DeepLink.entity(i["id"]!.string!).map { .string($0.absoluteString) } ?? .null
            case "deepLinkEntityID":
                return URL(string: i["url"]!.string!).flatMap { DeepLink.entityID($0) }.map { .string($0) } ?? .null
            case "serviceToggle": return call(EntityService.toggle(domain: i["domain"]!.string!, state: i["state"]!.string!))
            case "serviceTurnOn": return call(EntityService.turnOn(domain: i["domain"]!.string!))
            case "serviceTurnOff": return call(EntityService.turnOff(domain: i["domain"]!.string!))
            case "serviceSensitive":
                return .bool(EntityService.isSensitive((i["domain"]!.string!, i["service"]!.string!), state: i["state"]?.string))
            case "activityState":
                // the icon symbol is platform specific (SF Symbol here, MDI on Android): not compared
                let s = EntityActivityAttributes.ContentState(e(), now: now)
                return .object([
                    "stateText": .string(s.stateText),
                    "detail": s.detail.map { .string($0) } ?? .null,
                    "progress": s.progress.map { .number($0) } ?? .null,
                    "endDate": s.endDate.map { .string(ISO8601DateFormatter().string(from: $0)) } ?? .null,
                    "active": .bool(s.active),
                ])
            default: Issue.record("unknown fn \(c.fn)"); return .null
            }
        }
    }

    @Test func icons() throws {
        try run("icons") { c, _, _ in
            switch c.fn {
            case "mdiCodepoint": return .number(Double(MDIIcons.glyph(c.input["name"]?.string).unicodeScalars.first?.value ?? 0))
            default: Issue.record("unknown fn \(c.fn)"); return .null
            }
        }
    }

    /// A compact, comparable form of the blocks (same as `MarkdownParseTests.shape`).
    private func shape(_ blocks: [MarkdownBlock]) -> [JSON] {
        blocks.map {
            switch $0 {
            case .paragraph(let l): return .string("p:" + l.joined(separator: "|"))
            case .heading(let n, let t): return .string("h\(n):\(t)")
            case .quote(let l): return .string("q:" + l.joined(separator: "|"))
            case .rule: return .string("hr")
            case .table(let h, _, let rows):
                return .string("t:" + h.joined(separator: ",") + "/" + rows.map { $0.joined(separator: ",") }.joined(separator: ";"))
            }
        }
    }

    @Test func markdown() throws {
        try run("markdown") { c, _, _ in
            let i = c.input
            let lines = i["lines"]?.array?.compactMap { $0.string } ?? []
            switch c.fn {
            case "parse": return .array(shape(MarkdownBlock.parse(i["source"]!.string!)))
            case "tableAlign":
                for b in MarkdownBlock.parse(i["source"]!.string!) {
                    if case .table(_, let align, _) = b {
                        return .array(align.map { .string($0 == .leading ? "leading" : $0 == .trailing ? "trailing" : "center") })
                    }
                }
                return .null
            case "inlineText": return .string(String(MarkdownBlock.inline(lines).characters))
            case "inlineRuns":
                let s = MarkdownBlock.inline(lines)
                var out: [(text: String, flags: String, link: String?)] = []
                for r in s.runs {
                    var f = ""
                    if let intent = r.inlinePresentationIntent {
                        if intent.contains(.stronglyEmphasized) { f += "b" }
                        if intent.contains(.emphasized) { f += "i" }
                        if intent.contains(.code) { f += "c" }
                        if intent.contains(.strikethrough) { f += "s" }
                    }
                    if r.swiftUI.foregroundColor == .secondary { f += "m" }
                    let text = String(s[r.range].characters), link = r.link?.absoluteString
                    if let last = out.last, last.flags == f, last.link == link {
                        out[out.count - 1].text += text
                    } else {
                        out.append((text, f, link))
                    }
                }
                return .array(out.map { run in
                    var o: [String: JSON] = ["t": .string(run.text), "f": .string(run.flags)]
                    if let l = run.link { o["l"] = .string(l) }
                    return .object(o)
                })
            default: Issue.record("unknown fn \(c.fn)"); return .null
            }
        }
    }

    @Test func picture() throws {
        try run("picture") { c, _, _ in
            switch c.fn {
            case "transform":
                let t = PictureElementTransform(style: c.input["style"])
                return .object(["sx": .number(t.sx), "sy": .number(t.sy), "tx": .number(t.tx), "ty": .number(t.ty), "dx": .number(t.dx), "dy": .number(t.dy)])
            default: Issue.record("unknown fn \(c.fn)"); return .null
            }
        }
    }
}
