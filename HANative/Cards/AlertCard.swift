import SwiftUI

/// alert: a tile for an alarm / binary sensor / cover / lock that fills with a colour while it's in an alert state
/// (triggered, on, open, unlocked / jammed), optionally pulsing – like HA's hui-alert-card.
struct AlertCard: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseOn = false
    private let scale = UIScale()

    static let domains = ["alarm_control_panel", "binary_sensor", "cover", "lock"]

    /// The states that count as an alert, per domain.
    static func isActive(_ e: EntityModel) -> Bool {
        switch e.domain {
        case "alarm_control_panel": return e.state == "triggered"
        case "cover": return e.state == "open"
        case "lock": return ["jammed", "unlocked", "open"].contains(e.state)
        default: return e.state == "on"
        }
    }

    /// `state` → the entity's state colour, `none` → no fill, anything else → that HA colour name / hex.
    static func color(_ name: String, entity e: EntityModel) -> Color? {
        switch name {
        case "none": return nil
        case "state": return Format.domainColor(e) ?? HAColor.red
        default: return Format.namedColor(name)
        }
    }

    var body: some View {
        let id = config["entity"]?.string ?? ""
        if !Self.domains.contains(String(id.split(separator: ".").first ?? "")) {
            Text("Specify an entity from within the \(Self.domains.joined(separator: ", ")) domains")
                .font(Typo.caption).foregroundStyle(.secondary)
                .card()
        } else {
            let e = store.entity(id)
            let active = Self.isActive(e)
            let fill = Self.color(config[active ? "alert_color" : "clear_color"]?.string ?? (active ? "state" : "none"), entity: e)
            let pulse = active && config["pulse"]?.bool == true && !reduceMotion
            let vertical = config["vertical"]?.bool == true
            content(e, vertical: vertical, iconColor: active ? fill ?? Format.domainColor(e) : Format.domainColor(e))
                .padding(10 * scale.value)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: vertical ? .center : .leading)
                .background {
                    if let fill {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(fill.opacity(pulse ? (pulseOn ? 0.3 : 0) : 0.3))
                    }
                }
                .lovelaceActions(config, entityID: id, defaultTap: "more-info")
                .card(padding: 0, interactive: true)
                .onChange(of: pulse, initial: true) { _, on in
                    pulseOn = false
                    guard on else { return }
                    withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { pulseOn = true }
                }
        }
    }

    @ViewBuilder private func content(_ e: EntityModel, vertical: Bool, iconColor: Color?) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            EntityIcon(symbol: Icons.symbol(mdi: config["icon"]?.string, entity: e), color: iconColor ?? .secondary,
                       filled: iconColor != nil)
                .opacity(e.isUnavailable ? 0.5 : 1)
            VStack(alignment: vertical ? .center : .leading, spacing: 1) {
                Text(config["name"]?.string ?? e.name)
                    .font(Typo.tileName)
                    .lineLimit(vertical ? 2 : 1)
                    .multilineTextAlignment(vertical ? .center : .leading)
                if config["hide_state"]?.bool != true {
                    // HA: "Open · 5 min ago".
                    Text(verbatim: "\(Format.stateText(e)) · \(Format.relative(e.lastChanged))")
                        .font(Typo.tileValue)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
            }
            if !vertical { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, minHeight: 40 * scale.value)
    }
}
