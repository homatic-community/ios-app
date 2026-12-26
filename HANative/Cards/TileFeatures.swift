import SwiftUI
import UIKit

/// Tile `features` that can be rendered natively (others are skipped).
enum TileFeatures {
    static let supported: Set<String> = ["light-brightness", "media-player-volume-slider", "cover-position", "trend-graph"]

    /// Features of a tile config; mushroom light cards' `show_brightness_control` maps to light-brightness.
    /// With an entity: the volume slider is left out while the player is off.
    /// `pluginFeature`: whether an installed community plugin renders a `custom:` feature type (SDK 0.2 `featureTypes`).
    static func list(_ config: JSON, entity: EntityModel? = nil, pluginFeature: (String) -> Bool = { _ in false }) -> [JSON] {
        var list = (config["features"]?.array ?? []).filter { f in
            let t = f["type"]?.string ?? ""
            return supported.contains(t) || (t.hasPrefix("custom:") && pluginFeature(t))
        }
        if config["show_brightness_control"]?.bool == true, config["entity"]?.string?.hasPrefix("light.") == true {
            list.append(["type": "light-brightness"])
        }
        if config["show_volume_control"]?.bool == true {
            list.append(["type": "media-player-volume-slider"])
        }
        if let entity, entity.domain == "media_player", ["off", "standby", "unavailable", "unknown"].contains(entity.state) {
            list.removeAll { $0["type"]?.string == "media-player-volume-slider" }
        }
        // HA draws the trend graph only for numeric sensors.
        if let entity, entity.domain != "sensor" || entity.attributes["unit_of_measurement"] == nil {
            list.removeAll { $0["type"]?.string == "trend-graph" }
        }
        return list
    }
}

/// How a slider feature reads / writes its entity (value 0…1).
@MainActor
struct SliderSpec {
    let read: (EntityModel) -> Double
    let write: @MainActor (HAStore, EntityModel, Double) -> Void
    /// +/- step.
    let step: Double
    /// Also sends while dragging (throttled); off for covers so the motor doesn't stop-start.
    var live = true

    init?(_ feature: JSON) {
        switch feature["type"]?.string {
        case "light-brightness":
            read = { e in e.state == "on" ? (e.attributes["brightness"]?.double ?? 255) / 255 : 0 }
            write = { store, e, v in
                if v < 0.01 { store.callService("light", "turn_off", entityID: e.id) }
                else { store.callService("light", "turn_on", entityID: e.id, data: ["brightness_pct": .number(max(1, (v * 100).rounded()))]) }
            }
            step = 0.05
        case "media-player-volume-slider":
            read = { e in e.attributes["volume_level"]?.double ?? 0 }
            write = { store, e, v in
                store.callService("media_player", "volume_set", entityID: e.id, data: ["volume_level": .number((v * 100).rounded() / 100)])
            }
            step = 0.02
        case "cover-position":
            read = { e in (e.attributes["current_position"]?.double ?? 0) / 100 }
            write = { store, e, v in
                store.callService("cover", "set_cover_position", entityID: e.id, data: ["position": .number((v * 100).rounded())])
            }
            step = 0.1
            live = false
        default:
            return nil
        }
    }
}

/// The user's value while adjusting: shown instead of the entity's until HA confirms it (max 4 s after sending).
@Observable
@MainActor
final class SliderModel {
    var local: Double?
    var adjusting = false
    var steppers = false
    @ObservationIgnored private var unsent = false
    @ObservationIgnored private var commitTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var liveSent: Double?

    func value(_ current: Double) -> Double { local ?? current }

    func set(_ v: Double) {
        local = min(max(v, 0), 1)
        unsent = true
    }

    /// While dragging: sends the latest value at most every `interval` s.
    func sendLive(every interval: Double = 0.3, _ send: @escaping (Double) -> Void) {
        guard liveTask == nil else { return }
        liveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(interval * 1e9))
            guard !Task.isCancelled, let self else { return }
            self.liveTask = nil
            guard self.adjusting, let v = self.local, v != self.liveSent else { return }
            self.liveSent = v
            send(v)
        }
    }

    /// Sends after `delay` (debounces +/- taps).
    func commit(after delay: Double = 0, _ send: @escaping (Double) -> Void) {
        liveTask?.cancel()
        liveTask = nil
        liveSent = nil
        commitTask?.cancel()
        commitTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
            guard !Task.isCancelled, let self, let v = self.local else { return }
            self.unsent = false
            send(v)
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, !self.adjusting, !self.unsent else { return }
            self.local = nil
        }
    }

    /// HA reported a new value.
    func entityChanged() {
        if !adjusting, !unsent { local = nil }
    }

    func showSteppers() {
        steppers = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.steppers = false
        }
    }

    func hideSteppers() {
        hideTask?.cancel()
        steppers = false
    }
}

/// One tile feature. The first one's model is owned by the tile, so a hold-and-drag anywhere on the card can drive it.
struct TileFeatureView: View {
    let feature: JSON
    let entity: EntityModel
    let color: Color
    var model: SliderModel?
    @State private var ownModel = SliderModel()

    @Environment(HAStore.self) private var store

    var body: some View {
        if let spec = SliderSpec(feature) {
            FeatureSlider(entity: entity, spec: spec, color: color, model: model ?? ownModel)
        } else if feature["type"]?.string == "trend-graph" {
            // Last `hours_to_show` of the tile's own sensor: just the curve (no axes), like HA's trend graph feature.
            SparkChart(series: [(entity.id, color)], hours: feature["hours_to_show"]?.double ?? 24, height: 36)
                .allowsHitTesting(false)
        } else if let t = feature["type"]?.string, case .installed(let plugin) = store.plugins.status(forType: t, mount: .feature) {
            PluginCardView(config: Self.pluginConfig(feature, entity: entity.id), plugin: plugin, placement: .feature, entity: entity.id)
        }
    }

    /// A plugin feature's config: the feature's own keys plus the tile's `entity`.
    static func pluginConfig(_ feature: JSON, entity: String) -> JSON {
        var o = feature.object ?? [:]
        if o["entity"] == nil { o["entity"] = .string(entity) }
        return .object(o)
    }
}

/// Chunky slider: drag along it (relative), tap → +/- buttons.
struct FeatureSlider: View {
    let entity: EntityModel
    let spec: SliderSpec
    let color: Color
    let model: SliderModel
    @Environment(HAStore.self) private var store
    @State private var width: CGFloat = 1
    @State private var dragStart: Double?

    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        let current = spec.read(entity)
        let v = Self.unit(model.value(current))
        ZStack(alignment: .leading) {
            Self.shape.fill(.primary.opacity(0.08))
            // Scaled, not sized from the measured width: a frame of `width * v` fed the measured width back into the
            // layout, and HA reporting a volume above 1 (Arcam via MA: 1.4) grew it every pass – the Now Playing sheet
            // locked up in layout (build 26 watchdog kill, build 27 frozen at 90 % CPU).
            Rectangle().fill(color.opacity(model.steppers ? 0.45 : 0.85))
                .scaleEffect(x: v, y: 1, anchor: .leading)
            if model.steppers {
                HStack {
                    stepButton("minus", -1)
                    Spacer()
                    Text(verbatim: "\(Int((v * 100).rounded())) %")
                        .font(Typo.tileValue)
                        .contentTransition(.numericText())
                    Spacer()
                    stepButton("plus", 1)
                }
                .padding(.horizontal, 3)
                .transition(.opacity)
            }
        }
        .frame(height: 36)
        .clipShape(Self.shape)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .contentShape(Self.shape)
        .onTapGesture {
            if model.steppers { model.hideSteppers() } else { model.showSteppers() }
            Actions.selection()
        }
        .gesture(HorizontalPanGesture { phase, dx in
            switch phase {
            case .began:
                dragStart = model.value(spec.read(entity))
                model.adjusting = true
            case .changed:
                if let s = dragStart {
                    model.set(s + dx / width)
                    if spec.live { model.sendLive { spec.write(store, entity, $0) } }
                }
            case .ended, .cancelled:
                model.adjusting = false
                dragStart = nil
                model.commit { spec.write(store, entity, $0) }
            }
        })
        .animation(.snappy(duration: 0.18), value: model.steppers)
        .animation(.interactiveSpring(duration: 0.15), value: v)
        .opacity(entity.isUnavailable ? 0.4 : 1)
        .allowsHitTesting(!entity.isUnavailable)
        .onChange(of: current) { _, _ in model.entityChanged() }
    }

    /// 0…1 whatever HA reports (out-of-range or NaN volumes, brightness).
    static func unit(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }

    private func stepButton(_ symbol: String, _ dir: Double) -> some View {
        Button {
            let v = model.value(spec.read(entity))
            model.set(((v / spec.step).rounded() + dir) * spec.step)
            model.showSteppers()
            model.commit(after: 0.5) { spec.write(store, entity, $0) }
            Actions.selection()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 30, height: 30)
                .background(.thinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dir < 0 ? String(localized: "Decrease") : String(localized: "Increase"))
    }
}

enum GesturePhase { case began, changed, ended, cancelled }

/// Horizontal pan that only starts on a mostly horizontal movement, so vertical scrolling keeps working.
struct HorizontalPanGesture: UIGestureRecognizerRepresentable {
    let action: (GesturePhase, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.delegate = context.coordinator
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let dx = g.translation(in: g.view).x
        switch g.state {
        case .began: action(.began, dx)
        case .changed: action(.changed, dx)
        case .ended: action(.ended, dx)
        case .cancelled, .failed: action(.cancelled, dx)
        default: break
        }
    }
}

/// Long press, then keep the finger down and move: reports the horizontal offset from where the hold started.
struct HoldDragGesture: UIGestureRecognizerRepresentable {
    var minimumDuration = 0.35
    let action: (GesturePhase, CGFloat) -> Void

    final class Coordinator { var startX: CGFloat = 0 }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = minimumDuration
        g.allowableMovement = 12
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UILongPressGestureRecognizer, context: Context) {
        let x = g.location(in: g.view).x
        switch g.state {
        case .began:
            context.coordinator.startX = x
            action(.began, 0)
        case .changed: action(.changed, x - context.coordinator.startX)
        case .ended: action(.ended, x - context.coordinator.startX)
        case .cancelled, .failed: action(.cancelled, x - context.coordinator.startX)
        default: break
        }
    }
}
