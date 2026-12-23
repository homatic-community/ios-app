import SwiftUI
import UIKit

/// A provider's logo from MA (`providers/icon`, monochrome variant): its SVG shapes in a unit box, or an embedded bitmap.
/// Drawn in the foreground style, so it tints like a symbol.
enum MAProviderIcon {
    case shapes([(path: Path, evenOdd: Bool)])
    case image(UIImage)

    /// `data:image/svg+xml;base64,…` (or utf8 / percent-encoded), PNG / JPEG data URIs as bitmaps.
    init?(dataURI s: String) {
        guard s.hasPrefix("data:"), let comma = s.firstIndex(of: ",") else { return nil }
        let head = s[s.index(s.startIndex, offsetBy: 5)..<comma], body = String(s[s.index(after: comma)...])
        let data = head.hasSuffix(";base64") ? Data(base64Encoded: body, options: .ignoreUnknownCharacters)
            : (body.removingPercentEncoding ?? body).data(using: .utf8)
        guard let data else { return nil }
        if head.hasPrefix("image/svg") {
            guard let icon = MonoSVG.parse(data) else { return nil }
            self = icon
        } else {
            guard let img = UIImage(data: data) else { return nil }
            self = .image(img.withRenderingMode(.alwaysTemplate))
        }
    }
}

struct ProviderIconView: View {
    let icon: MAProviderIcon
    var size: CGFloat = 12

    var body: some View {
        switch icon {
        case .image(let img):
            Image(uiImage: img).resizable().scaledToFit().frame(width: size, height: size)
        case .shapes(let shapes):
            Canvas { ctx, sz in
                let t = CGAffineTransform(scaleX: sz.width, y: sz.height)
                for s in shapes { ctx.fill(s.path.applying(t), with: .foreground, style: FillStyle(eoFill: s.evenOdd)) }
            }
            .frame(width: size, height: size)
        }
    }
}

/// Minimal SVG reader for single-colour logos: path / rect / circle / ellipse / polygon and embedded images, with group
/// transforms; definitions (clip paths, masks, styles) and editor metadata are skipped, colours ignored.
private final class MonoSVG: NSObject, XMLParserDelegate {
    private var viewBox: CGRect?
    private var transforms: [CGAffineTransform] = [.identity]
    private var skipDepth = 0
    private var evenOddDefault = false
    private var shapes: [(path: Path, evenOdd: Bool)] = []
    private var image: UIImage?

    static func parse(_ data: Data) -> MAProviderIcon? {
        let r = MonoSVG()
        let p = XMLParser(data: data)
        p.delegate = r
        p.shouldProcessNamespaces = false
        guard p.parse() || !r.shapes.isEmpty || r.image != nil else { return nil }
        if let img = r.image { return .image(img.withRenderingMode(.alwaysTemplate)) }
        guard !r.shapes.isEmpty else { return nil }
        // viewBox → unit box, aspect kept, centred.
        let box = r.viewBox ?? r.shapes.reduce(CGRect.null) { $0.union($1.path.boundingRect) }
        let side = max(box.width, box.height)
        guard side > 0 else { return nil }
        let t = CGAffineTransform(translationX: -box.minX + (side - box.width) / 2, y: -box.minY + (side - box.height) / 2)
            .concatenating(CGAffineTransform(scaleX: 1 / side, y: 1 / side))
        return .shapes(r.shapes.map { ($0.path.applying(t), $0.evenOdd) })
    }

    private static let skipped: Set<String> = ["defs", "clipPath", "mask", "style", "metadata", "title", "desc", "linearGradient",
                                               "radialGradient", "pattern", "symbol", "sodipodi:namedview"]

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes a: [String: String] = [:]) {
        if skipDepth > 0 || Self.skipped.contains(name) { skipDepth += 1; return }
        let own = a["transform"].map(Self.transform) ?? .identity
        let t = own.concatenating(transforms.last ?? .identity)
        transforms.append(t)
        let style = Self.style(a["style"])
        let fill = style["fill"] ?? a["fill"]
        let evenOdd = (style["fill-rule"] ?? a["fill-rule"]).map { $0 == "evenodd" } ?? evenOddDefault
        if name == "svg" {
            if let vb = a["viewBox"].map(Self.numbers), vb.count == 4 { viewBox = CGRect(x: vb[0], y: vb[1], width: vb[2], height: vb[3]) }
            else if let w = a["width"].flatMap(Self.number), let h = a["height"].flatMap(Self.number) { viewBox = CGRect(x: 0, y: 0, width: w, height: h) }
            evenOddDefault = evenOdd
            return
        }
        if name == "image", let href = a["xlink:href"] ?? a["href"], let comma = href.firstIndex(of: ","), href.hasPrefix("data:image/"),
           let data = Data(base64Encoded: String(href[href.index(after: comma)...]), options: .ignoreUnknownCharacters) {
            image = UIImage(data: data)
            return
        }
        guard fill != "none" else { return }
        var p: Path?
        let n = { (k: String) in a[k].flatMap(Self.number) ?? 0 }
        switch name {
        case "path": p = a["d"].map { SVGPath.parse($0) }
        case "rect":
            let r = CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
            p = Path(roundedRect: r, cornerSize: CGSize(width: n("rx"), height: a["ry"] == nil ? n("rx") : n("ry")))
        case "circle": p = Path(ellipseIn: CGRect(x: n("cx") - n("r"), y: n("cy") - n("r"), width: 2 * n("r"), height: 2 * n("r")))
        case "ellipse": p = Path(ellipseIn: CGRect(x: n("cx") - n("rx"), y: n("cy") - n("ry"), width: 2 * n("rx"), height: 2 * n("ry")))
        case "polygon":
            let v = Self.numbers(a["points"] ?? "")
            let pts = stride(from: 0, to: v.count - 1, by: 2).map { CGPoint(x: v[$0], y: v[$0 + 1]) }
            if pts.count > 2 { var q = Path(); q.addLines(pts); q.closeSubpath(); p = q }
        default: break
        }
        if let p { shapes.append((p.applying(t), evenOdd)) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if skipDepth > 0 { skipDepth -= 1; return }
        if transforms.count > 1 { transforms.removeLast() }
    }

    private static func style(_ s: String?) -> [String: String] {
        var out: [String: String] = [:]
        for part in (s ?? "").split(separator: ";") {
            let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    private static func number(_ s: String) -> Double? { numbers(s).first }

    private static func numbers(_ s: String) -> [Double] {
        s.split(whereSeparator: { " ,\t\n\r".contains($0) }).compactMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "px"))) }
    }

    /// `matrix(…) translate(…) scale(…) rotate(…)` – applied right to left, as SVG does.
    private static func transform(_ s: String) -> CGAffineTransform {
        var t = CGAffineTransform.identity
        let scanner = s.replacingOccurrences(of: ")", with: ")\n").split(separator: "\n")
        for part in scanner {
            guard let open = part.firstIndex(of: "(") else { continue }
            let fn = part[..<open].trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
            let v = numbers(String(part[part.index(after: open)...].dropLast()))
            let m: CGAffineTransform
            switch fn {
            case "matrix" where v.count == 6: m = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            case "translate" where !v.isEmpty: m = CGAffineTransform(translationX: v[0], y: v.count > 1 ? v[1] : 0)
            case "scale" where !v.isEmpty: m = CGAffineTransform(scaleX: v[0], y: v.count > 1 ? v[1] : v[0])
            case "rotate" where !v.isEmpty:
                let r = CGAffineTransform(rotationAngle: v[0] * .pi / 180)
                m = v.count == 3 ? CGAffineTransform(translationX: -v[1], y: -v[2]).concatenating(r)
                    .concatenating(CGAffineTransform(translationX: v[1], y: v[2])) : r
            default: continue
            }
            t = m.concatenating(t)
        }
        return t
    }
}

/// Where a track can come from, as provider logos (library items: every provider they map to); while it plays only the one
/// it streams from, in the accent colour.
struct SourceIcons: View {
    let item: MAItem
    /// Provider domain the speaker plays this track from.
    var playingFrom: String?
    @Environment(HAStore.self) private var store

    var body: some View {
        let m = store.music!
        let domains = playingFrom.map { [$0] } ?? m.sourceDomains(item)
        HStack(spacing: 3) {
            ForEach(domains, id: \.self) { d in
                if let icon = m.providerIcons[d] { ProviderIconView(icon: icon).accessibilityLabel(MAItem.providerName(d)) }
            }
        }
        .foregroundStyle(playingFrom != nil ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
        .task(id: domains) { await m.loadProviderIcons(domains) }
    }
}
