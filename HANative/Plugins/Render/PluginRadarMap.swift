import MapKit
import SwiftUI

/// RainViewer's frame list (`weather-maps.json`), shared by every radar map and refreshed at most every 5 minutes.
/// The app – never the plugin – talks to RainViewer: only tile coordinates of the area shown leave the phone.
@MainActor
final class RainViewer {
    struct Frame: Equatable { let time: Date; let path: String }
    static let shared = RainViewer()
    private(set) var host: String?
    private(set) var frames: [Frame] = []
    private var fetchedAt: Date?
    private var loading: Task<Void, Never>?

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 0)
        c.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: c)
    }()

    /// The newest frames (refreshed when older than 5 minutes).
    func load() async -> (host: String, frames: [Frame])? {
        if let fetchedAt, Date().timeIntervalSince(fetchedAt) < 300, let host { return (host, frames) }
        if let loading { await loading.value } else {
            let t = Task { await fetch() }
            loading = t
            await t.value
            loading = nil
        }
        return host.map { ($0, frames) }
    }

    private func fetch() async {
        guard let url = URL(string: "https://api.rainviewer.com/public/weather-maps.json"),
              let (data, resp) = try? await Self.session.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200, data.count < 200_000,
              let j = try? JSON.from(data: data) else { return }
        // Only RainViewer's own https hosts and plain paths.
        guard let h = j["host"]?.string, let hu = URL(string: h), hu.scheme == "https",
              let hostName = hu.host, hostName == "rainviewer.com" || hostName.hasSuffix(".rainviewer.com") else { return }
        let past = (j["radar"]?["past"]?.array ?? []).compactMap { f -> Frame? in
            guard let t = f["time"]?.double, let p = f["path"]?.string, p.range(of: "^/[A-Za-z0-9/_-]{1,100}$", options: .regularExpression) != nil else { return nil }
            return Frame(time: Date(timeIntervalSince1970: t), path: p)
        }
        guard !past.isEmpty else { return }
        host = h.hasSuffix("/") ? String(h.dropLast()) : h
        frames = past.sorted { $0.time < $1.time }
        fetchedAt = Date()
    }

    static func colorCode(_ scheme: String?) -> Int {
        switch scheme {
        case "original": return 1
        case "titan": return 3
        case "twc": return 4
        case "meteored": return 5
        case "nexrad": return 6
        case "rainbow": return 7
        case "darkSky": return 8
        default: return 2  // universalBlue
        }
    }
}

/// One radar frame as map tiles. RainViewer serves radar up to zoom 7; deeper tiles are cut from their zoom-7 parent.
final class RainViewerTiles: MKTileOverlay {
    static let maxZ = 7
    let base: String

    init(host: String, path: String, color: Int, smooth: Bool, snow: Bool) {
        base = "\(host)\(path)/256/{z}/{x}/{y}/\(color)/\(smooth ? 1 : 0)_\(snow ? 1 : 0).png"
        super.init(urlTemplate: nil)
        canReplaceMapContent = false
        tileSize = CGSize(width: 256, height: 256)
    }

    private func url(_ z: Int, _ x: Int, _ y: Int) -> URL? {
        URL(string: base.replacingOccurrences(of: "{z}", with: "\(z)").replacingOccurrences(of: "{x}", with: "\(x)").replacingOccurrences(of: "{y}", with: "\(y)"))
    }

    override func loadTile(at p: MKTileOverlayPath, result: @escaping (Data?, (any Error)?) -> Void) {
        let dz = max(0, p.z - Self.maxZ)
        guard let u = url(p.z - dz, p.x >> dz, p.y >> dz) else { result(nil, nil); return }
        Task {
            let r = try? await RainViewer.session.data(from: u)
            guard let data = r?.0, data.count < 1_000_000, (r?.1 as? HTTPURLResponse)?.statusCode == 200 else { result(nil, nil); return }
            guard dz > 0, let img = UIImage(data: data) else { result(data, nil); return }
            let n = 1 << dz, side = 256.0 / Double(n)
            let ox = Double(p.x - (p.x >> dz) * n) * side, oy = Double(p.y - (p.y >> dz) * n) * side
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            let out = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256), format: fmt).pngData { _ in
                img.draw(in: CGRect(x: -ox * Double(n), y: -oy * Double(n), width: 256.0 * Double(n), height: 256.0 * Double(n)))
            }
            result(out, nil)
        }
    }
}

/// `RadarMap`: Apple Maps with RainViewer's past frames, animated natively; the centre defaults to HA's home zone,
/// which never reaches the plugin. Needs manifest `permissions.weatherRadar`.
struct PluginRadarMap: View {
    let node: PluginNode
    @Environment(HAStore.self) private var store
    @Environment(\.pluginContext) private var ctx
    @State private var frames: [RainViewer.Frame] = []
    @State private var host: String?
    @State private var index = 0
    @State private var playing = true
    @State private var recenter = 0
    @State private var zoomDelta = 0.0

    private var count: Int { max(1, min(13, Int(node.d("frames") ?? 5))) }
    private var shown: [RainViewer.Frame] { Array(frames.suffix(count)) }

    private var home: CLLocationCoordinate2D? {
        let a = store.entity("zone.home").attributes
        guard let lat = a["latitude"]?.double, let lon = a["longitude"]?.double else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private var center: CLLocationCoordinate2D? {
        if let lat = node.d("latitude"), let lon = node.d("longitude") { return CLLocationCoordinate2D(latitude: lat, longitude: lon) }
        return home
    }

    var body: some View {
        let radius = node.cg("cornerRadius") ?? 0
        Group {
            if ctx.caps?.weatherRadar != true {
                placeholder(String(localized: "Weather radar is not allowed for this extension"))
            } else if let center {
                map(center)
            } else {
                placeholder(String(localized: "Set Home Assistant's home location to show the radar"))
            }
        }
        .frame(minHeight: node.cg("height") == nil ? 300 : nil)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(node.a11y.map { Text(verbatim: $0) } ?? Text("Weather radar"))
        .task(id: ctx.caps?.weatherRadar == true) {
            guard ctx.caps?.weatherRadar == true else { return }
            #if DEBUG
            // Offline catalog: the map and markers only, no RainViewer (HA_RADAR_LIVE=1 loads the real radar for a manual check).
            if store.connection.mock != nil, ProcessInfo.processInfo.environment["HA_RADAR_LIVE"] == nil { return }
            #endif
            while !Task.isCancelled {
                if let r = await RainViewer.shared.load() {
                    let wasLast = index >= shown.count - 1
                    host = r.host
                    frames = r.frames
                    if wasLast || index >= shown.count { index = max(0, shown.count - 1) }
                }
                try? await Task.sleep(for: .seconds(300))
            }
        }
        .task(id: "\(playing)|\(shown.count)") {
            guard playing, shown.count > 1 else { return }
            let frameMs = max(100, node.d("frameMs") ?? 500), restartMs = max(0, node.d("restartMs") ?? 1000)
            while !Task.isCancelled {
                let last = index >= shown.count - 1
                try? await Task.sleep(for: .milliseconds(Int(frameMs + (last ? restartMs : 0))))
                if Task.isCancelled { break }
                index = last ? 0 : index + 1
            }
        }
        .onAppear { if node.props["startPaused"]?.bool == true { playing = false } }
    }

    private func placeholder(_ text: String) -> some View {
        ZStack {
            Rectangle().fill(.quaternary)
            Label { Text(text) } icon: { Image(systemName: "cloud.rain") }
                .font(.footnote).foregroundStyle(.secondary).padding()
        }
    }

    @ViewBuilder private func map(_ center: CLLocationCoordinate2D) -> some View {
        let shown = shown
        let i = min(index, max(0, shown.count - 1))
        ZStack(alignment: .bottom) {
            GeometryReader { geo in
                RadarMapView(node: node, center: center, home: node.props["homeMarker"]?.bool == true ? home : nil, host: host,
                             frames: shown, index: i, width: geo.size.width, recenter: recenter, zoomDelta: zoomDelta)
            }
            VStack(spacing: 6) {
                HStack(alignment: .top) {
                    if node.props["showTimestamp"]?.bool != false, let f = shown[safe: i] { timestamp(f.time) }
                    Spacer()
                    VStack(spacing: 6) {
                        if node.props["showZoom"]?.bool == true {
                            mapButton("plus", String(localized: "Zoom in")) { zoomDelta += 1 }
                            mapButton("minus", String(localized: "Zoom out")) { zoomDelta -= 1 }
                        }
                        if node.props["showRecenter"]?.bool == true {
                            mapButton("location", String(localized: "Back to the start view")) { zoomDelta = 0; recenter += 1 }
                        }
                    }
                }
                Spacer()
                if node.props["showPlayback"]?.bool == true, shown.count > 1 {
                    HStack(spacing: 6) {
                        mapButton("backward.frame", String(localized: "Previous frame")) { playing = false; index = (i - 1 + shown.count) % shown.count }
                        mapButton(playing ? "pause" : "play", playing ? String(localized: "Pause") : String(localized: "Play")) { playing.toggle() }
                        mapButton("forward.frame", String(localized: "Next frame")) { playing = false; index = (i + 1) % shown.count }
                        Spacer()
                    }
                }
                if node.props["showProgress"]?.bool == true, shown.count > 1 {
                    HStack(spacing: 2) {
                        ForEach(shown.indices, id: \.self) { k in
                            Capsule().fill(k == i ? Color.accentColor : Color.white.opacity(0.55)).frame(height: 5)
                                .contentShape(Rectangle().inset(by: -8))
                                .onTapGesture { playing = false; index = k }
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel(Text("Radar timeline"))
                    .accessibilityValue(Text("\(i + 1) / \(shown.count)"))
                }
            }
            .padding(8)
        }
    }

    private func timestamp(_ t: Date) -> some View {
        Text(t, format: .dateTime.hour().minute())
            .font(.caption.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func mapButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.footnote.weight(.semibold)).frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityLabel(Text(label))
    }
}

fileprivate extension PluginNode {
    func d(_ k: String) -> Double? { props[k]?.double }
    func cg(_ k: String) -> CGFloat? { props[k]?.double.map { CGFloat($0) } }
    var a11y: String? { props["accessibilityLabel"]?.string }
}

/// The MKMapView: base style, one tile overlay per frame (only the current one visible, the others keep loading),
/// markers and range rings. Region changes only when the configured centre/zoom, the width or a recenter changes.
private struct RadarMapView: UIViewRepresentable {
    let node: PluginNode
    let center: CLLocationCoordinate2D
    let home: CLLocationCoordinate2D?
    let host: String?
    let frames: [RainViewer.Frame]
    let index: Int
    let width: CGFloat
    let recenter: Int
    let zoomDelta: Double

    final class Marker: MKPointAnnotation {
        var icon: String?
        var tint: UIColor?
        var isHome = false
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var tiles: [String: RainViewerTiles] = [:]
        var renderers: [ObjectIdentifier: MKTileOverlayRenderer] = [:]
        var visible: String?
        var opacity: CGFloat = 1
        var regionKey = ""
        var markersKey = ""
        var ringsKey = ""

        func mapView(_ m: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let t = overlay as? RainViewerTiles {
                let r = MKTileOverlayRenderer(tileOverlay: t)
                r.alpha = tiles[visible ?? ""] === t ? opacity : 0
                renderers[ObjectIdentifier(t)] = r
                return r
            }
            if let c = overlay as? MKCircle {
                let r = MKCircleRenderer(circle: c)
                r.strokeColor = UIColor.label.withAlphaComponent(0.55)
                r.lineWidth = 1
                r.lineDashPattern = [4, 4]
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ m: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            guard let a = annotation as? Marker else { return nil }
            let v = (m.dequeueReusableAnnotationView(withIdentifier: "radar") as? MKMarkerAnnotationView) ?? MKMarkerAnnotationView(annotation: a, reuseIdentifier: "radar")
            v.annotation = a
            v.glyphImage = a.isHome ? UIImage(systemName: "house.fill") : MDIIcons.image(a.icon ?? "mdi:map-marker", size: 18)
            v.markerTintColor = a.tint ?? (a.isHome ? .systemBlue : .systemRed)
            v.titleVisibility = a.title == nil ? .hidden : .adaptive
            v.canShowCallout = false
            // Every configured marker shows (MapKit would hide colliding ones).
            v.displayPriority = .required
            v.clusteringIdentifier = nil
            return v
        }

        /// Shows `key`'s frame, hides the others (they stay as overlays so their tiles are ready).
        func show(_ key: String?, opacity: CGFloat) {
            visible = key
            self.opacity = opacity
            for (k, t) in tiles {
                renderers[ObjectIdentifier(t)]?.alpha = k == key ? opacity : 0
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.pointOfInterestFilter = .excludingAll
        m.showsCompass = false
        m.isPitchEnabled = false
        m.isRotateEnabled = false
        return m
    }

    func updateUIView(_ m: MKMapView, context: Context) {
        let c = context.coordinator
        let p = node.props
        // Base map.
        switch p["mapStyle"]?.string {
        case "satellite": m.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
        case "hybrid": m.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .flat)
        default: if !(m.preferredConfiguration is MKStandardMapConfiguration) { m.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted) }
        }
        m.overrideUserInterfaceStyle = p["mapStyle"]?.string == "light" ? .light : p["mapStyle"]?.string == "dark" ? .dark : .unspecified
        let interactive = p["interactive"]?.bool != false
        m.isZoomEnabled = interactive
        m.isScrollEnabled = interactive && p["scroll"]?.bool != false
        m.showsScale = p["showScale"]?.bool == true

        // Region: web-map zoom → span for this width.
        let zoom = min(18, max(1, (node.d("zoom") ?? 7) + zoomDelta))
        let key = "\(center.latitude),\(center.longitude),\(zoom),\(Int(width)),\(recenter)"
        if width > 0, key != c.regionKey {
            let animated = !c.regionKey.isEmpty
            c.regionKey = key
            let lonDelta = min(360, 360 / pow(2, zoom) * Double(width) / 256)
            m.setRegion(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: min(170, lonDelta * 0.8), longitudeDelta: lonDelta)), animated: animated)
        }

        // Frames: add new ones, drop old ones, show the current.
        let color = RainViewer.colorCode(p["colorScheme"]?.string)
        let smooth = p["smooth"]?.bool != false, snow = p["snow"]?.bool == true
        let style = "\(color)|\(smooth)|\(snow)"
        var wanted: [String: RainViewer.Frame] = [:]
        if let host { for f in frames { wanted["\(host)\(f.path)|\(style)"] = f } }
        for (k, t) in c.tiles where wanted[k] == nil {
            m.removeOverlay(t)
            c.renderers[ObjectIdentifier(t)] = nil
            c.tiles[k] = nil
        }
        if let host {
            for (k, f) in wanted where c.tiles[k] == nil {
                let t = RainViewerTiles(host: host, path: f.path, color: color, smooth: smooth, snow: snow)
                c.tiles[k] = t
                m.addOverlay(t, level: .aboveRoads)
            }
        }
        let current = frames.indices.contains(index) ? host.map { "\($0)\(frames[index].path)|\(style)" } : nil
        c.show(current, opacity: CGFloat(min(1, max(0, node.d("radarOpacity") ?? 1))))

        // Markers.
        let list = (p["markers"]?.array ?? []).prefix(16)
        let mk = "\(home.map { "\($0.latitude),\($0.longitude)" } ?? "")|\(list.map { "\($0)" }.joined())"
        if mk != c.markersKey {
            c.markersKey = mk
            m.removeAnnotations(m.annotations)
            var anns: [Marker] = []
            if let home {
                let a = Marker()
                a.coordinate = home
                a.isHome = true
                anns.append(a)
            }
            for j in list {
                guard let lat = j["latitude"]?.double, let lon = j["longitude"]?.double else { continue }
                let a = Marker()
                a.coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                a.icon = j["icon"]?.string
                a.tint = PluginColors.color(j["color"]?.string).map { UIColor($0) }
                a.title = j["label"]?.string
                anns.append(a)
            }
            m.addAnnotations(anns)
        }

        // Range rings around the first marker (else the centre).
        let ringCenter = list.first.flatMap { j -> CLLocationCoordinate2D? in
            guard let lat = j["latitude"]?.double, let lon = j["longitude"]?.double else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        } ?? home ?? center
        let unit = p["rangeUnit"]?.string == "mi" ? 1609.344 : 1000.0
        let rk = p["showRange"]?.bool == true ? "\(ringCenter.latitude),\(ringCenter.longitude),\(unit)" : ""
        if rk != c.ringsKey {
            c.ringsKey = rk
            m.removeOverlays(m.overlays.filter { $0 is MKCircle })
            if !rk.isEmpty {
                for r in [50.0, 100, 150, 200] { m.addOverlay(MKCircle(center: ringCenter, radius: r * unit), level: .aboveLabels) }
            }
        }
    }
}
