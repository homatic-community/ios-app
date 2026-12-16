import SwiftUI

/// Settings → Community extensions: installed plugins only (no catalog to browse). Enable / disable, permissions,
/// updates, report a problem, remove.
struct CommunityExtensionsView: View {
    @Environment(HAStore.self) private var store
    @State private var checking = false

    var body: some View {
        let host = store.plugins
        List {
            if case .stale(let why) = host.registry.status, !host.installed.isEmpty {
                Section {
                    Label(why == "expired" ? "The plugin list is out of date. Installed plugins keep working; updates wait until it can be refreshed."
                          : "The plugin list can't be reached. Installed plugins keep working.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            if host.installed.isEmpty {
                Section {
                    Text("No community plugins installed. When a dashboard uses a card that a plugin can show, Homatic asks you first.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(host.installed.values.sorted { $0.name < $1.name }) { p in
                        NavigationLink { PluginDetailView(id: p.id) } label: {
                            LabeledContent {
                                if p.revokedReason != nil { Text("Removed").foregroundStyle(.red) }
                                else if host.pendingUpdates[p.id] != nil { Text("Update").foregroundStyle(.orange) }
                                else { Text(p.enabled ? "On" : "Off") }
                            } label: {
                                Label { Text(verbatim: p.name); Text(verbatim: "\(p.version) · \(p.author)") } icon: {
                                    Image(systemName: "puzzlepiece.extension")
                                }
                            }
                        }
                    }
                }
                Section {
                    Button {
                        checking = true
                        Task { await host.refresh(force: true); checking = false }
                    } label: {
                        HStack { Text("Check for updates"); if checking { Spacer(); ProgressView() } }
                    }
                    .disabled(checking)
                }
            }
            #if DEBUG
            if store.connection.mock == nil {
                Section("Debug") {
                    Picker("Registry", selection: Binding(
                        get: { host.channel },
                        set: { UserDefaults.standard.set($0.rawValue, forKey: PluginHost.debugChannelKey) })) {
                        ForEach([RegistryChannel.staging, .prod], id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
            }
            #endif
        }
        .navigationTitle("Community extensions")
    }
}

struct PluginDetailView: View {
    let id: String
    @Environment(HAStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var confirmRemove = false
    @State private var cards: [JSON] = []

    var body: some View {
        let host = store.plugins
        if let p = host.installed[id] {
            List {
                if let r = p.revokedReason {
                    Section { Label("Removed by Homatic: \(r)", systemImage: "xmark.octagon").foregroundStyle(.red) }
                }
                Section {
                    Toggle("Enabled", isOn: Binding(get: { p.enabled }, set: { host.setEnabled(id, $0) }))
                        .disabled(p.revokedReason != nil)
                    LabeledContent("Version", value: p.version.description)
                    LabeledContent("Author", value: p.author)
                    LabeledContent("License", value: p.license)
                    LabeledContent("Source", value: URL(string: p.source)?.host ?? p.source)
                }
                if let u = host.pendingUpdates[id] {
                    Section {
                        Button("Review update to \(u.version.description)") { host.requestConsent(for: u, cards: cards) }
                    } footer: { Text("This update asks for more access. The current version keeps working until you decide.") }
                }
                Section {
                    ForEach(PluginPermissionText.lines(p.granted, cards: cards, store: store)) { PermissionRow(line: $0) }
                } header: {
                    Text("Permissions")
                } footer: {
                    Text("Entities follow each card's configuration: editing a card changes what that card can see.")
                }
                Section {
                    if let c = p.catalog.flatMap(URL.init(string:)), c.scheme == "https" {
                        Button("Details and source") { openURL(c) }
                    }
                    Button("Report a problem") {
                        if let u = URL(string: "https://github.com/homatic-community/plugins/issues/new?template=report.yml&title=\(id)") { openURL(u) }
                    }
                    Button("Remove", role: .destructive) { confirmRemove = true }
                }
            }
            .navigationTitle(Text(verbatim: p.name))
            .confirmationDialog("Remove \(p.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { host.remove(id); dismiss() }
            } message: {
                Text("Its cards go back to the placeholder and its saved data is deleted.")
            }
            .task(id: store.epoch) { cards = await Self.cards(of: p, store: store) }
        }
    }

    /// The plugin's card configs on every dashboard (the resolved entities per card).
    static func cards(of p: InstalledPlugin, store: HAStore) async -> [JSON] {
        var out: [JSON] = []
        for d in store.dashboards where d.kind == .lovelace {
            guard let c = try? await store.dashboardConfig(d.urlPath) else { continue }
            DashboardCompatibility.forEachCard(c) { card in
                if let t = card["type"]?.string, p.cardTypes.contains(t) { out.append(card) }
            }
        }
        return out
    }
}
