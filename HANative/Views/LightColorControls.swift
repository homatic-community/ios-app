import SwiftUI

/// Colour temperature and colour (hue + saturation) for a light that is on, each only when its
/// `supported_color_modes` allow it. Like the other sliders, a value is sent once, on release.
struct LightColorControls: View {
    let entity: EntityModel
    @Environment(HAStore.self) private var store

    static let colorModes: Set<String> = ["hs", "xy", "rgb", "rgbw", "rgbww"]

    var body: some View {
        let modes = Set((entity.attributes["supported_color_modes"]?.array ?? []).compactMap(\.string))
        if modes.contains("color_temp") { temperature }
        if !modes.isDisjoint(with: Self.colorModes) { color }
    }

    // MARK: Colour temperature

    private var kelvinRange: ClosedRange<Double> {
        let lo = entity.attributes["min_color_temp_kelvin"]?.double ?? 2000
        let hi = entity.attributes["max_color_temp_kelvin"]?.double ?? 6500
        return lo < hi ? lo...hi : 2000...6500
    }

    private var temperature: some View {
        let range = kelvinRange
        // In colour mode HA reports no temperature: the thumb waits in the middle.
        let k = entity.attributes["color_temp_kelvin"]?.double
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Color temperature")
                Spacer()
                if let k { Text(verbatim: "\(Int(k)) K").monospacedDigit().foregroundStyle(.secondary) }
            }
            GradientSlider(value: k.map { (min(max($0, range.lowerBound), range.upperBound) - range.lowerBound)
                                              / (range.upperBound - range.lowerBound) } ?? 0.5,
                           colors: stride(from: 0.0, through: 1, by: 0.25).map {
                               Self.kelvinColor(range.lowerBound + $0 * (range.upperBound - range.lowerBound))
                           },
                           label: Text("Color temperature"),
                           thumb: { Self.kelvinColor(range.lowerBound + $0 * (range.upperBound - range.lowerBound)) }) { f in
                let kelvin = (range.lowerBound + f * (range.upperBound - range.lowerBound)).rounded()
                store.perform("light", "turn_on", entityID: entity.id, data: ["color_temp_kelvin": .number(kelvin)])
            }
        }
        .padding(.vertical, 4)
    }

    /// Black-body colour of a temperature (Tanner Helland's fit), for the track and thumb.
    static func kelvinColor(_ kelvin: Double) -> Color {
        let (r, g, b) = kelvinRGB(kelvin)
        return Color(red: r / 255, green: g / 255, blue: b / 255)
    }

    /// The same as 0…255 channels (the mock backend's `rgb_color`).
    static func kelvinRGB(_ kelvin: Double) -> (Double, Double, Double) {
        let t = kelvin / 100
        let r = t <= 66 ? 255 : 329.698727446 * pow(t - 60, -0.1332047592)
        let g = t <= 66 ? 99.4708025861 * log(t) - 161.1195681661 : 288.1221695283 * pow(t - 60, -0.0755148492)
        let b = t >= 66 ? 255 : t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307
        func c(_ v: Double) -> Double { min(max(v, 0), 255).rounded() }
        return (c(r), c(g), c(b))
    }

    // MARK: Colour

    /// `hs_color` = [hue 0…360, saturation 0…100]; also reported in colour-temperature mode.
    private var hs: (Double, Double) {
        let a = entity.attributes["hs_color"]?.array?.compactMap(\.double) ?? []
        return a.count == 2 ? (a[0], a[1]) : (30, 0)
    }

    private var color: some View {
        let (h, s) = hs
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Color")
                Spacer()
                Circle().fill(Color(hue: h / 360, saturation: s / 100, brightness: 1))
                    .overlay(Circle().strokeBorder(.secondary.opacity(0.3)))
                    .frame(width: 22, height: 22)
            }
            GradientSlider(value: h / 360,
                           colors: stride(from: 0.0, through: 1, by: 1.0 / 6).map { Color(hue: $0, saturation: 1, brightness: 1) },
                           label: Text("Hue"),
                           thumb: { Color(hue: $0, saturation: 1, brightness: 1) }) { f in
                send(hue: f * 360, saturation: s < 5 ? 100 : s)
            }
            GradientSlider(value: s / 100,
                           colors: [.white, Color(hue: h / 360, saturation: 1, brightness: 1)],
                           label: Text("Saturation"),
                           thumb: { Color(hue: h / 360, saturation: $0, brightness: 1) }) { f in
                send(hue: h, saturation: f * 100)
            }
        }
        .padding(.vertical, 4)
    }

    private func send(hue: Double, saturation: Double) {
        store.perform("light", "turn_on", entityID: entity.id,
                      data: ["hs_color": [.number(hue.rounded()), .number(saturation.rounded())]])
    }
}

/// A 0…1 slider over a gradient track (colour temperature, hue, saturation). The thumb shows the colour under it;
/// `commit` runs once, when the finger lifts. VoiceOver adjusts it in 5 % steps.
struct GradientSlider: View {
    let value: Double
    let colors: [Color]
    let label: Text
    let thumb: (Double) -> Color
    let commit: (Double) -> Void
    @State private var local: Double?

    private let height: CGFloat = 30

    var body: some View {
        let v = local ?? value
        GeometryReader { geo in
            let travel = max(geo.size.width - height, 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .overlay(Capsule().strokeBorder(.secondary.opacity(0.25)))
                Circle()
                    .fill(thumb(v))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: height, height: height)
                    .offset(x: v * travel)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in local = min(max((g.location.x - height / 2) / travel, 0), 1) }
                .onEnded { _ in
                    if let local { commit(local) }
                    // Hold the dropped value until HA's new state arrives (the `value` change below).
                })
        }
        .frame(height: height)
        .onChange(of: value) { _, _ in local = nil }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: "\(Int((v * 100).rounded())) %"))
        .accessibilityAdjustableAction { dir in
            let next = min(max(v + (dir == .increment ? 0.05 : -0.05), 0), 1)
            local = next
            commit(next)
        }
    }
}
