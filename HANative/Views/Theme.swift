import SwiftUI

struct AppBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            LinearGradient(colors: scheme == .dark
                           ? [Color(red: 0.06, green: 0.10, blue: 0.21), Color(red: 0.03, green: 0.05, blue: 0.12)]
                           : [Color(red: 0.93, green: 0.95, blue: 1.0), Color(red: 0.97, green: 0.96, blue: 1.0)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Theme.violet.opacity(scheme == .dark ? 0.22 : 0.10), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Theme.cyan.opacity(scheme == .dark ? 0.14 : 0.08), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 460)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// Tab bar in the app's colours; on iOS 26+ it can also shrink while scrolling down (`TabBarSettings.minimizeKey`).
    @ViewBuilder func themedTabBar(minimize: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            self.tint(Theme.accent).tabBarMinimizeBehavior(minimize ? .onScrollDown : .never)
        } else {
            self.tint(Theme.accent)
                .toolbarBackground(.ultraThinMaterial, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
        }
    }
}

/// Icon / padding factor for smaller text sizes: 1 at the iOS default and above (bigger text keeps today's
/// icons, so a row doesn't get tighter), down to 0.8 at extra small.
struct UIScale: DynamicProperty {
    @ScaledMetric(relativeTo: .subheadline) private var raw: CGFloat = 1
    var value: CGFloat { min(max(raw, 0.8), 1) }
}

/// Type scale – SF Pro Rounded on Dynamic Type styles, tabular digits for values.
enum Typo {
    static let sectionTitle = Font.system(.title3, design: .rounded, weight: .bold)
    static let sectionSubtitle = Font.system(.subheadline, design: .rounded, weight: .medium)
    static let cardTitle = Font.system(.callout, design: .rounded, weight: .semibold)
    static let header = Font.system(.subheadline, design: .rounded, weight: .medium)
    static let tileName = Font.system(.subheadline, design: .rounded, weight: .semibold)
    static let tileValue = Font.system(.footnote, design: .rounded, weight: .medium).monospacedDigit()
    static let rowName = Font.system(.subheadline, design: .rounded)
    static let rowValue = Font.system(.subheadline, design: .rounded, weight: .medium).monospacedDigit()
    static let badgeLabel = Font.system(.caption2, design: .rounded, weight: .semibold)
    static let badgeValue = Font.system(.footnote, design: .rounded, weight: .semibold).monospacedDigit()
    static let caption = Font.system(.caption, design: .rounded, weight: .medium)
    static let bigValue = Font.system(.title2, design: .rounded, weight: .semibold).monospacedDigit()
}
