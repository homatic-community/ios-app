import SwiftUI

/// The app's own dashboard order (UserDefaults only – HA isn't touched). Empty = the HA sidebar order.
enum DashboardOrder {
    static let key = "dashboard_order"

    static func ids(_ raw: String) -> [String] { raw.split(separator: "\n").map(String.init) }

    /// Saved ids first in their order; new / unknown dashboards after them, in HA order.
    static func apply(_ dashboards: [DashboardInfo], raw: String) -> [DashboardInfo] {
        let saved = ids(raw)
        guard !saved.isEmpty else { return dashboards }
        let rank = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return dashboards.enumerated()
            .sorted { (rank[$0.element.id] ?? Int.max, $0.offset) < (rank[$1.element.id] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    /// Bottom bar: the first few dashboards that are shown in the HA sidebar.
    static func tabs(_ ordered: [DashboardInfo]) -> [DashboardInfo] {
        Array(ordered.filter(\.showInSidebar).prefix(RootView.maxDashboardTabs))
    }
}

enum TabBarSettings {
    /// iOS 26+: the tab bar shrinks while scrolling down (on by default).
    static let minimizeKey = "tab_bar_minimize"
}

/// Profile → Tab bar: shrinking while scrolling, and the dashboard order.
struct DashboardOrderView: View {
    @Environment(HAStore.self) private var store
    @AppStorage(DashboardOrder.key) private var raw = ""
    @AppStorage(TabBarSettings.minimizeKey) private var minimize = true
    @State private var reports: [String: DashboardCompatibility.Report]?

    var body: some View {
        let ordered = DashboardOrder.apply(store.dashboards, raw: raw)
        let tabIDs = Set(DashboardOrder.tabs(ordered).map(\.id))
        List {
            if #available(iOS 26.0, *) {
                Section {
                    Toggle("Shrink while scrolling", isOn: $minimize)
                        .onChange(of: minimize) { _, on in Telemetry.signal("Settings.tabBarMinimize", ["on": on ? "true" : "false"]) }
                }
            }
            Section {
                ForEach(ordered) { d in
                    DashboardOrderRow(dashboard: d, inTabs: tabIDs.contains(d.id), reports: reports)
                }
                .onMove { from, to in
                    var ids = ordered.map(\.id)
                    ids.move(fromOffsets: from, toOffset: to)
                    raw = ids.joined(separator: "\n")
                    Telemetry.signal("Settings.dashboardOrder", ["action": "move"])
                }
            } header: {
                Text("Dashboard order")
            } footer: {
                Text("The first \(RootView.maxDashboardTabs) dashboards (shown in the HA sidebar) go to the tab bar, the rest under Profile. The order is stored only on this device; nothing changes in HA.")
            }
            if !raw.isEmpty {
                Section {
                    Button("Reset to HA order") {
                        raw = ""
                        Telemetry.signal("Settings.dashboardOrder", ["action": "reset"])
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Tab bar")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.epoch) { reports = await DashboardCompatibility.load(store) }
    }
}

/// One dashboard in the order list: icon, title, where it goes (tab bar / under Profile) and how much of it is native.
struct DashboardOrderRow: View {
    let dashboard: DashboardInfo
    let inTabs: Bool
    /// nil while the configs load.
    let reports: [String: DashboardCompatibility.Report]?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: Icons.symbol(mdi: dashboard.icon, entity: nil))
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.accentGradient)
                .frame(width: 28, height: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(dashboard.title).font(Typo.cardTitle).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(place)
                        .font(Typo.badgeLabel)
                        .foregroundStyle(inTabs ? Theme.accent : .secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background((inTabs ? Theme.accent : Color.secondary).opacity(0.14), in: Capsule())
                        .fixedSize()
                }
                compatibility
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var place: String {
        inTabs ? String(localized: "Tab bar")
            : dashboard.showInSidebar ? String(localized: "Under Profile") : String(localized: "Under Profile · hidden")
    }

    @ViewBuilder private var compatibility: some View {
        if dashboard.kind == .music {
            Text("Native screen").font(Typo.caption).foregroundStyle(.secondary)
        } else if let r = reports?[dashboard.id] {
            if r.total == 0 {
                Text("No cards").font(Typo.caption).foregroundStyle(.secondary)
            } else {
                Text("Compatibility: \(r.supported) / \(r.total) cards (\(r.percent)%)")
                    .font(Typo.caption).foregroundStyle(.secondary)
            }
            if !r.viaPlugin.isEmpty {
                Label { Text("With plugin: \(r.viaPluginText)") } icon: { Image(systemName: "puzzlepiece.extension") }
                    .font(Typo.caption)
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
            }
            if !r.unsupported.isEmpty {
                Label { Text("Not supported: \(r.unsupportedText)") } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(Typo.caption)
                    .foregroundStyle(.orange)
                    .labelStyle(.titleAndIcon)
            }
        } else if reports == nil {
            Text("Checking…").font(Typo.caption).foregroundStyle(.tertiary)
        }
    }
}
