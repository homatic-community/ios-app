import Charts
import SwiftUI
import UIKit

private extension PluginNode {
    func d(_ k: String) -> Double? { props[k]?.double }
    func cg(_ k: String) -> CGFloat? { props[k]?.double.map { CGFloat($0) } }
    var a11y: String? { props["accessibilityLabel"]?.string }
}

// MARK: - Progress

struct PluginProgress: View {
    let node: PluginNode

    var body: some View {
        let value = min(1, max(0, node.d("value") ?? 0))
        let color = PluginColors.color(node.props["color"]) ?? Theme.accent
        let track = PluginColors.color(node.props["trackColor"]) ?? Color.primary.opacity(0.12)
        let t = node.cg("thickness") ?? 6
        let segments: [(Double, Double, Color)] = (node.props["segments"]?.array ?? []).compactMap { s in
            guard let a = s["from"]?.double, let b = s["to"]?.double, let c = PluginColors.color(s["color"]) else { return nil }
            return (min(a, b), max(a, b), c)
        }
        Group {
            if node.props["kind"]?.string == "circular" {
                ZStack {
                    Circle().stroke(track, lineWidth: t)
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, s in
                        Circle().trim(from: s.0, to: s.1).stroke(s.2.opacity(0.35), lineWidth: t).rotationEffect(.degrees(-90))
                    }
                    Circle().trim(from: 0, to: value).stroke(color, style: StrokeStyle(lineWidth: t, lineCap: .round)).rotationEffect(.degrees(-90))
                }
                .padding(t / 2)
                .frame(minWidth: 24, idealWidth: 44, minHeight: 24, idealHeight: 44)
                .aspectRatio(1, contentMode: .fit)
            } else {
                Canvas { ctx, size in
                    let r = size.height / 2
                    ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: r), with: .color(track))
                    for s in segments {
                        let rect = CGRect(x: size.width * s.0, y: 0, width: size.width * (s.1 - s.0), height: size.height)
                        ctx.fill(Path(rect), with: .color(s.2.opacity(0.35)))
                    }
                    if value > 0 {
                        let w = max(size.height, size.width * value)
                        ctx.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: size.height), cornerRadius: r), with: .color(color))
                    }
                }
                .frame(height: t)
                .frame(maxWidth: .infinity)
                .clipShape(Capsule())
            }
        }
        .accessibilityElement()
        .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        .accessibilityValue(Text(verbatim: "\(Int((value * 100).rounded())) %"))
    }
}

// MARK: - Path

struct PluginPathView: View {
    let node: PluginNode

    var body: some View {
        let vb = Self.viewBox(node.props["viewBox"]?.string)
        let base = SVGPath.parse(node.props["d"]?.string ?? "")
        let speed = node.d("flowSpeed") ?? 0
        let draw = { (time: Double) in
            Canvas { ctx, size in self.draw(base, vb: vb, in: &ctx, size: size, time: time, speed: speed) }
        }
        let content = Group {
            if speed != 0 {
                TimelineView(.animation) { tl in draw(tl.date.timeIntervalSinceReferenceDate) }
            } else {
                draw(0)
            }
        }
        // Width and height given: that frame (`aspectRatio(nil)` would take the Canvas's square ideal size and shrink a
        // wide viewBox into a square). Otherwise the viewBox's aspect ratio, like an SVG.
        Group {
            if node.props["width"] == nil || node.props["height"] == nil {
                content.aspectRatio(vb.width / max(vb.height, 0.0001), contentMode: .fit)
            } else {
                content
            }
        }
        .accessibilityElement()
        .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        .accessibilityHidden(node.a11y == nil)
    }

    private func draw(_ base: Path, vb: CGRect, in ctx: inout GraphicsContext, size: CGSize, time: Double, speed: Double) {
        guard vb.width > 0, vb.height > 0 else { return }
        let s = min(size.width / vb.width, size.height / vb.height)
        let tx = (size.width - vb.width * s) / 2 - vb.minX * s, ty = (size.height - vb.height * s) / 2 - vb.minY * s
        let t = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: s, y: s)
        var path = base
        let ts = node.d("trimStart") ?? 0, te = node.d("trimEnd") ?? 1
        if ts > 0 || te < 1 { path = path.trimmedPath(from: ts, to: max(ts, te)) }
        if let fill = PluginColors.color(node.props["fill"]) { ctx.fill(path.applying(t), with: .color(fill)) }
        guard let stroke = PluginColors.color(node.props["stroke"]) else { return }
        let w = node.cg("strokeWidth") ?? 1
        guard w > 0 else { return }
        var dash = (node.props["dash"]?.array ?? []).compactMap { $0.double.map { CGFloat($0) } }
        if speed != 0, dash.allSatisfy({ $0 == 0 }) { dash = [w * 2, w * 2] }
        let total = dash.reduce(0, +)
        let phase = total > 0 ? CGFloat((-time * speed).truncatingRemainder(dividingBy: Double(total))) : 0
        let style = StrokeStyle(lineWidth: w, lineCap: Self.cap(node.props["lineCap"]?.string), lineJoin: Self.join(node.props["lineJoin"]?.string),
                                dash: total > 0 ? dash : [], dashPhase: phase)
        ctx.fill(path.strokedPath(style).applying(t), with: .color(stroke))
    }

    static func viewBox(_ s: String?) -> CGRect {
        let n = (s ?? "").split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
        guard n.count == 4, n[2] > 0, n[3] > 0 else { return CGRect(x: 0, y: 0, width: 100, height: 100) }
        return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
    }

    static func cap(_ s: String?) -> CGLineCap { s == "round" ? .round : s == "square" ? .square : .butt }
    static func join(_ s: String?) -> CGLineJoin { s == "round" ? .round : s == "bevel" ? .bevel : .miter }
}

/// The SVG path-data subset `Path.d` allows: M/L/H/V/C/Q/A/Z, absolute and relative, implicit repeats. Parsing stops at
/// the first malformed token (what came before is kept, like browsers do).
enum SVGPath {
    static func parse(_ d: String) -> Path {
        var p = Path()
        var sc = Scanner(Array(d.utf8))
        var cur = CGPoint.zero, start = CGPoint.zero
        var cmd: UInt8?
        while true {
            let before = sc.i
            if let l = sc.letter() { cmd = l } else if cmd == nil || !sc.atNumber() { break }
            guard let c = cmd else { break }
            let rel = c >= 97
            func pt() -> CGPoint? {
                guard let x = sc.number(), let y = sc.number() else { return nil }
                return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
            }
            switch c | 0x20 {
            case UInt8(ascii: "m"):
                guard let q = pt() else { return p }
                p.move(to: q); cur = q; start = q
                cmd = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "l"):
                guard let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                p.addLine(to: q); cur = q
            case UInt8(ascii: "h"):
                guard let x = sc.number() else { return p }
                if p.isEmpty { p.move(to: cur) }
                cur = CGPoint(x: rel ? cur.x + x : x, y: cur.y); p.addLine(to: cur)
            case UInt8(ascii: "v"):
                guard let y = sc.number() else { return p }
                if p.isEmpty { p.move(to: cur) }
                cur = CGPoint(x: cur.x, y: rel ? cur.y + y : y); p.addLine(to: cur)
            case UInt8(ascii: "c"):
                guard let c1 = pt(), let c2 = pt(), let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                p.addCurve(to: q, control1: c1, control2: c2); cur = q
            case UInt8(ascii: "q"):
                guard let c1 = pt(), let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                p.addQuadCurve(to: q, control: c1); cur = q
            case UInt8(ascii: "a"):
                guard let rx = sc.number(), let ry = sc.number(), let rot = sc.number(), let large = sc.flag(), let sweep = sc.flag(),
                      let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                arc(&p, from: cur, rx: rx, ry: ry, rotation: rot, large: large, sweep: sweep, to: q); cur = q
            case UInt8(ascii: "z"):
                p.closeSubpath(); cur = start
                cmd = nil
            default:
                return p
            }
            if sc.i == before { break }
        }
        return p
    }

    /// SVG elliptical arc (endpoint parameterization, spec F.6.5) as cubic Béziers of ≤ 90° each.
    static func arc(_ p: inout Path, from: CGPoint, rx rx0: Double, ry ry0: Double, rotation: Double, large: Bool, sweep: Bool, to: CGPoint) {
        if from == to { return }
        var rx = abs(rx0), ry = abs(ry0)
        if rx == 0 || ry == 0 { p.addLine(to: to); return }
        let phi = rotation * .pi / 180, cosP = cos(phi), sinP = sin(phi)
        let dx2 = (from.x - to.x) / 2, dy2 = (from.y - to.y) / 2
        let x1p = cosP * dx2 + sinP * dy2, y1p = -sinP * dx2 + cosP * dy2
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 { rx *= lambda.squareRoot(); ry *= lambda.squareRoot() }
        let num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
        let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
        let coef = (large != sweep ? 1.0 : -1.0) * (den == 0 ? 0 : max(0, num / den).squareRoot())
        let cxp = coef * rx * y1p / ry, cyp = coef * -ry * x1p / rx
        let cx = cosP * cxp - sinP * cyp + (from.x + to.x) / 2, cy = sinP * cxp + cosP * cyp + (from.y + to.y) / 2
        func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double { atan2(ux * vy - uy * vx, ux * vx + uy * vy) }
        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep, delta > 0 { delta -= 2 * .pi } else if sweep, delta < 0 { delta += 2 * .pi }
        let n = max(1, Int((abs(delta) / (.pi / 2)).rounded(.up)))
        let step = delta / Double(n), k = 4.0 / 3 * tan(step / 4)
        func map(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: cx + rx * x * cosP - ry * y * sinP, y: cy + rx * x * sinP + ry * y * cosP)
        }
        for i in 0..<n {
            let a1 = theta1 + Double(i) * step, a2 = a1 + step
            let (c1, s1, c2, s2) = (cos(a1), sin(a1), cos(a2), sin(a2))
            p.addCurve(to: i == n - 1 ? to : map(c2, s2), control1: map(c1 - k * s1, s1 + k * c1), control2: map(c2 + k * s2, s2 - k * c2))
        }
    }

    struct Scanner {
        let c: [UInt8]
        var i = 0
        init(_ c: [UInt8]) { self.c = c }

        mutating func skip() { while i < c.count, [32, 44, 10, 9, 13].contains(c[i]) { i += 1 } }

        mutating func letter() -> UInt8? {
            skip()
            guard i < c.count else { return nil }
            let ch = c[i] | 0x20
            guard ch >= 97, ch <= 122, ch != UInt8(ascii: "e") else { return nil }
            i += 1
            return c[i - 1]
        }

        mutating func atNumber() -> Bool {
            skip()
            guard i < c.count else { return false }
            let ch = c[i]
            return (48...57).contains(ch) || ch == 46 || ch == 45 || ch == 43
        }

        mutating func flag() -> Bool? {
            skip()
            guard i < c.count, c[i] == 48 || c[i] == 49 else { return nil }
            i += 1
            return c[i - 1] == 49
        }

        mutating func number() -> Double? {
            skip()
            let s = i
            if i < c.count, c[i] == 45 || c[i] == 43 { i += 1 }
            var digits = 0
            while i < c.count, (48...57).contains(c[i]) { i += 1; digits += 1 }
            if i < c.count, c[i] == 46 {
                i += 1
                while i < c.count, (48...57).contains(c[i]) { i += 1; digits += 1 }
            }
            guard digits > 0 else { i = s; return nil }
            if i < c.count, c[i] == 101 || c[i] == 69 {
                var j = i + 1
                if j < c.count, c[j] == 45 || c[j] == 43 { j += 1 }
                if j < c.count, (48...57).contains(c[j]) {
                    i = j
                    while i < c.count, (48...57).contains(c[i]) { i += 1 }
                }
            }
            guard let v = Double(String(decoding: c[s..<i], as: UTF8.self)), v.isFinite else { i = s; return nil }
            return v
        }
    }
}

// MARK: - Chart

struct PluginChart: View {
    let node: PluginNode
    let dispatch: PluginDispatch?
    @State private var selection: Double?
    @State private var lastSent: [Int]?

    struct Pt: Identifiable {
        let id: Int
        let series: Int
        let index: Int
        let x: Double
        let y: Double
        /// Points of one series between gaps share a run (lines break at `null`).
        let run: Int
        let kind: String
        let color: Color
    }

    private var data: (points: [Pt], kinds: Set<String>, colors: [Color]) {
        var out: [Pt] = []
        var kinds = Set<String>()
        var colors: [Color] = []
        let defaultKind = node.props["kind"]?.string ?? "line"
        for (s, series) in (node.props["series"]?.array ?? []).enumerated() {
            let ys = series["y"]?.array ?? []
            let xs = series["x"]?.array
            let kind = series["kind"]?.string ?? defaultKind
            let color = PluginColors.color(series["color"]) ?? PluginColors.palette[s % PluginColors.palette.count]
            kinds.insert(kind)
            colors.append(color)
            var run = 0
            for (i, y) in ys.enumerated() {
                guard case .number(let v) = y else { run += 1; continue }
                let x = xs.flatMap { $0.indices.contains(i) ? $0[i].double : nil } ?? Double(i)
                out.append(Pt(id: out.count, series: s, index: i, x: x, y: v, run: run, kind: kind, color: color))
            }
        }
        return (out, kinds, colors)
    }

    private var thresholds: [(Double, Color, String?)] {
        (node.props["thresholds"]?.array ?? []).compactMap { t in
            guard let v = t["value"]?.double else { return nil }
            return (v, PluginColors.color(t["color"]) ?? .secondary, t["label"]?.string.map { PluginText.sanitize($0, max: 32, keepNewlines: false) })
        }.sorted { $0.0 < $1.0 }
    }

    var body: some View {
        let d = data
        let pts = d.points
        let th = thresholds
        let time = node.props["xKind"]?.string == "time"
        let smooth = node.props["smooth"]?.bool == true
        let lw = node.cg("lineWidth") ?? 2
        let axes = node.props["axes"]?.string ?? "both"
        let ys = pts.map(\.y)
        let bars = d.kinds.contains("bar")
        // Bars grow from 0, so a data-driven domain must include it (else the smallest bar has no height).
        let lo = node.d("yMin") ?? min(ys.min() ?? 0, th.filter { _ in !d.kinds.contains("heatStrip") }.map(\.0).min() ?? .infinity,
                                      bars ? 0 : .infinity)
        let hi = node.d("yMax") ?? max(ys.max() ?? 1, th.filter { _ in !d.kinds.contains("heatStrip") }.map(\.0).max() ?? -.infinity)
        let heatOnly = d.kinds == ["heatStrip"]
        let xs = pts.map(\.x), xLo = xs.min() ?? 0, xHi = xs.max() ?? 1
        // Bars are centred on their x: half a step of room at both ends keeps the first and last whole.
        let barXs = Array(Set(pts.filter { $0.kind == "bar" }.map(\.x))).sorted()
        let xPad = barXs.count > 1 ? (zip(barXs, barXs.dropFirst()).map { $1 - $0 }.min() ?? 0) / 2 : 0
        // A heat cell spans to the next x; the last one ends a step later, which the domain must include.
        let xEnd = max(xHi, pts.filter { $0.kind == "heatStrip" }.map { heatEnd($0, pts) }.max() ?? xHi)
        let chart = Chart {
            ForEach(pts) { p in
                if p.kind == "heatStrip" {
                    let next = heatEnd(p, pts)
                    RectangleMark(xStart: .value("x", p.x), xEnd: .value("x", next),
                                  yStart: .value("y", Double(p.series)), yEnd: .value("y", Double(p.series) + 0.9))
                        .foregroundStyle(heatColor(p.y, th, fallback: p.color))
                } else if p.kind == "bar" {
                    BarMark(x: .value("x", p.x), y: .value("y", p.y)).foregroundStyle(p.color)
                } else if p.kind == "scatter" {
                    PointMark(x: .value("x", p.x), y: .value("y", p.y)).foregroundStyle(p.color).symbolSize(lw * 12)
                } else if p.kind == "area" {
                    AreaMark(x: .value("x", p.x), y: .value("y", p.y), series: .value("s", "\(p.series)-\(p.run)"), stacking: .unstacked)
                        .foregroundStyle(p.color.opacity(0.3))
                        .interpolationMethod(smooth ? .catmullRom : .linear)
                    LineMark(x: .value("x", p.x), y: .value("y", p.y), series: .value("s", "\(p.series)-\(p.run)"))
                        .foregroundStyle(p.color)
                        .lineStyle(StrokeStyle(lineWidth: lw))
                        .interpolationMethod(smooth ? .catmullRom : .linear)
                } else {
                    LineMark(x: .value("x", p.x), y: .value("y", p.y), series: .value("s", "\(p.series)-\(p.run)"))
                        .foregroundStyle(p.color)
                        .lineStyle(StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(p.kind == "step" ? .stepEnd : smooth ? .catmullRom : .linear)
                }
            }
            if !heatOnly {
                ForEach(Array(th.enumerated()), id: \.offset) { _, t in
                    RuleMark(y: .value("t", t.0))
                        .foregroundStyle(t.1.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            if let l = t.2 { Text(verbatim: l).font(.caption2).foregroundStyle(.secondary) }
                        }
                }
            }
            if let selection {
                RuleMark(x: .value("sel", selection)).foregroundStyle(.secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartXAxis {
            if axes == "x" || axes == "both" {
                AxisMarks(values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine()
                    AxisValueLabel {
                        if let x = v.as(Double.self) {
                            Text(verbatim: time ? Date(timeIntervalSince1970: x / 1000).formatted(date: .omitted, time: .shortened)
                                 : Format.numberText(x, raw: ""))
                        }
                    }
                }
            }
        }
        .chartYAxis(heatOnly || !(axes == "y" || axes == "both") ? .hidden : .automatic)
        // Areas fill down to 0, which may lie below a data-driven y domain.
        .chartPlotStyle { $0.clipped() }
        .chartXScale(domain: (xLo - xPad)...max(xHi + xPad, xEnd, xLo + 1e-9))
        .frame(minHeight: heatOnly ? 24 : 80, idealHeight: heatOnly ? 32 : 140)
        .accessibilityElement()
        .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        Group {
            if heatOnly {
                chart.chartYScale(domain: 0...Double(max(1, d.colors.count)))
            } else if lo < hi {
                chart.chartYScale(domain: lo...hi)
            } else {
                chart
            }
        }
        .modifier(SelectionModifier(enabled: node.props["onSelect"] != nil && dispatch != nil, selection: $selection))
        .onChange(of: selection) { select(selection, pts) }
    }

    private func select(_ x: Double?, _ pts: [Pt]) {
        guard let x, let cb = node.props["onSelect"]?["$cb"]?.int, let p = pts.min(by: { abs($0.x - x) < abs($1.x - x) }) else { return }
        let key = [p.series, p.index]
        guard key != lastSent else { return }
        lastSent = key
        Actions.selection()
        dispatch?.send(cb, ["series": .number(Double(p.series)), "index": .number(Double(p.index))])
    }

    /// heatStrip: where `p`'s cell ends – the next point's x, or for the last one the previous step again (1 if alone).
    private func heatEnd(_ p: Pt, _ pts: [Pt]) -> Double {
        if let next = pts.first(where: { $0.series == p.series && $0.index == p.index + 1 }) { return next.x }
        let prev = pts.last { $0.series == p.series && $0.index < p.index }
        return p.x + (prev.map { p.x - $0.x } ?? 1)
    }

    /// heatStrip: the colour of the highest threshold at or below `v`.
    private func heatColor(_ v: Double, _ th: [(Double, Color, String?)], fallback: Color) -> Color {
        th.last { $0.0 <= v }?.1 ?? (th.isEmpty ? fallback.opacity(0.3 + 0.7 * min(1, max(0, v))) : th[0].1.opacity(0.5))
    }

    private struct SelectionModifier: ViewModifier {
        let enabled: Bool
        @Binding var selection: Double?
        func body(content: Content) -> some View {
            if enabled { content.chartXSelection(value: $selection) } else { content }
        }
    }
}

// MARK: - Image

/// An image the host loads: a readable entity's picture (camera snapshots only for granted cameras), or a `/local/` file.
/// Bigger than `maxImageBytes` → the fallback.
struct PluginImage: View {
    let node: PluginNode
    @Environment(HAStore.self) private var store
    @Environment(\.pluginContext) private var ctx
    @State private var image: UIImage?
    @State private var failed = false
    @State private var playing = false

    /// A Frigate event the `frigate` profile returned to this card: `instance/event`, on a readable camera's instance.
    private var frigate: (instance: String, id: String, media: String)? {
        guard let ev = node.props["frigateEvent"]?.string, let caps = ctx.caps else { return nil }
        let parts = ev.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, caps.grantedIDs["frigate"]?.contains(parts[1]) == true,
              IntegrationProfiles.frigateInstances(store, readable: caps.readable).contains(parts[0]) else { return nil }
        return (parts[0], parts[1], node.props["frigateMedia"]?.string ?? "thumbnail")
    }

    /// `live`: a readable camera's stream over the still (the app's shared camera player).
    private var liveCamera: String? {
        guard node.props["live"]?.bool == true, frigate == nil, let id = node.props["entity"]?.string, id.hasPrefix("camera."),
              ctx.caps?.canRead(id) == true else { return nil }
        return id
    }

    private var source: (path: String, refresh: Double, signed: Bool)? {
        if node.props["frigateEvent"] != nil {
            guard let f = frigate, f.media != "clip" else { return nil }
            // The integration's authenticated proxies (the notifications proxy can be turned off in its options).
            return ("/api/frigate/\(f.instance)/\(f.media == "snapshot" ? "snapshot" : "thumbnail")/\(f.id)", 0, true)
        }
        if let id = node.props["entity"]?.string {
            guard ctx.caps?.canRead(id) == true else { return nil }
            let e = store.entity(id)
            guard let pic = e.attributes["entity_picture"]?.string ?? e.attributes["entity_picture_local"]?.string else { return nil }
            // A live camera's still refreshes every 10 s until the stream shows.
            let r = liveCamera != nil ? 10 : node.d("refreshSeconds") ?? 0
            return (pic, id.hasPrefix("camera.") && r > 0 ? max(5, r) : 0, false)
        }
        if let p = node.props["path"]?.string, p.hasPrefix("/local/"), !p.contains(".."), !p.contains("%") { return (p, 0, false) }
        return nil
    }

    var body: some View {
        let src = source
        let fill = node.props["contentMode"]?.string == "fill"
        let sized = node.props["width"] != nil || node.props["height"] != nil
        let clip = frigate.flatMap { $0.media == "clip" ? $0 : nil }
        Group {
            if let clip {
                FrigateClipPlayer(instance: clip.instance, eventID: clip.id)
            } else if let image, sized {
                // A fixed frame: the image fills or fits inside it (never past it).
                Color.clear.overlay { Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
            } else if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(.quaternary)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay { if (failed || src == nil) && liveCamera == nil { Image(systemName: "photo").foregroundStyle(.secondary) } }
            }
        }
        .overlay { if let cam = liveCamera { LiveCameraView(entityID: cam, contain: !fill, playing: $playing) } }
        .frame(width: node.cg("width"), height: node.cg("height"))
        .clipShape(RoundedRectangle(cornerRadius: node.cg("cornerRadius") ?? 0, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        .accessibilityAddTraits(.isImage)
        .accessibilityHidden(node.a11y == nil)
        .task(id: src.map { "\($0.path)|\($0.refresh)" } ?? "") {
            guard let src else { image = nil; return }
            var tick = 0
            repeat {
                if !(playing && liveCamera != nil) {
                    let path = src.refresh > 0 ? src.path + (src.path.contains("?") ? "&" : "?") + "t=\(tick)" : src.path
                    await load(src.signed ? await signed(path) : path)
                }
                tick += 1
                if src.refresh <= 0 { break }
                try? await Task.sleep(nanoseconds: UInt64(src.refresh * 1_000_000_000))
            } while !Task.isCancelled
        }
    }

    /// `auth/sign_path`: Frigate's proxy views need the user's session; the signature is short-lived and path-bound.
    private func signed(_ path: String) async -> String {
        await Self.sign(path, store: store, expires: 30) ?? path
    }

    static func sign(_ path: String, store: HAStore, expires: Int) async -> String? {
        #if DEBUG
        if store.connection.mock != nil { return path }
        #endif
        let r = try? await store.connection.command(["type": "auth/sign_path", "path": .string(path), "expires": .number(Double(expires))], timeout: 10)
        return r?["path"]?.string
    }

    private func load(_ path: String) async {
        guard let url = store.connection.absolute(path) else { failed = true; return }
        let max = PrimitiveSchema.bundled.limits.maxImageBytes
        do {
            let (data, resp) = try await store.connection.session(for: url).data(from: url)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { failed = true; return }
            guard resp.expectedContentLength <= max, data.count <= max, let img = UIImage(data: data) else { failed = true; return }
            image = img
            failed = false
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
