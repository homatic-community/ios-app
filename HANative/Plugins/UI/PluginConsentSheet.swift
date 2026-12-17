import SwiftUI

/// Host-only consent UI (plugins can't draw into it): what the plugin is, who made it, where its source is, and in
/// plain language what it may do with the user's home. Install / Skip; Skip is remembered for this version.
struct PluginConsentSheet: View {
    let request: PluginHost.ConsentRequest
    var preview = false
    @Environment(HAStore.self) private var store
    @Environment(\.openURL) private var openURL

    var body: some View {
        let e = request.entry
        let previous = store.plugins.installed[e.id]?.granted
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            Image(systemName: "puzzlepiece.extension.fill").font(.title2).foregroundStyle(Theme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: e.name).font(.title3.weight(.semibold))
                                Text("by \(e.author)").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        Text(verbatim: e.description).font(.subheadline)
                        if case .update(let from) = request.kind {
                            Label("Update \(from.description) → \(e.version.description) asks for more access", systemImage: "arrow.up.circle")
                                .font(.footnote.weight(.medium)).foregroundStyle(.orange)
                        } else if !request.cards.isEmpty {
                            Text("Shows \(request.cards.count) card(s) on this dashboard").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section("It can") {
                    ForEach(PluginPermissionText.lines(e.permissions, cards: request.cards, store: store,
                                                       previous: request.kind == .install ? nil : previous)) { l in
                        PermissionRow(line: l)
                    }
                }
                Section {
                    LabeledContent("Version", value: e.version.description)
                    LabeledContent("License", value: e.license)
                    LabeledContent("Source", value: e.sourceHost)
                    if let c = e.catalog.flatMap(URL.init(string:)), c.scheme == "https" {
                        Button("Details and source") { openURL(c) }
                    }
                } footer: {
                    Text("Community plugins are reviewed and signed by Homatic. They run in a sandbox and can only do what is listed above.")
                }
            }
            .navigationTitle(request.kind == .install ? "Install plugin?" : "Update plugin?")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        guard !preview else { return }
                        Task { await store.plugins.accept(request) }
                    } label: {
                        Text(request.kind == .install ? "Install" : "Update").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    Button(request.kind == .install ? "Skip" : "Not now") { if !preview { store.plugins.skip(request) } }
                        .controlSize(.large)
                }
                .padding()
                .background(.bar)
            }
        }
    }
}

struct PermissionRow: View {
    let line: PermissionLine

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: line.symbol).foregroundStyle(line.kind == .sensitive ? .orange : Theme.accent).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: line.title).font(.subheadline)
                    if line.isNew {
                        Text("New").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(.orange.opacity(0.2)))
                    }
                }
                if let d = line.detail { Text(verbatim: d).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Presents the host's pending consent request over the dashboard, or over a pop-up sheet: SwiftUI can't present
/// from a view that already presents something, so only the topmost presenter may be `isActive`.
struct PluginConsentPresenter: ViewModifier {
    var isActive = true
    @Environment(HAStore.self) private var store

    func body(content: Content) -> some View {
        let host = store.plugins
        content.sheet(item: Binding(get: { isActive ? host.consent : nil }, set: { if isActive { host.consent = $0 } })) { r in
            PluginConsentSheet(request: r).presentationDetents([.large])
        }
    }
}
