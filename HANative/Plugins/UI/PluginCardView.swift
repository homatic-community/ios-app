import SwiftUI

/// A card rendered by a community plugin: cached first paint at once, then the live tree; the error state when the
/// plugin fails, hangs, is revoked or switched off. Output is clipped to the card – plugins can't draw outside it.
struct PluginCardView: View {
    let config: JSON
    let plugin: InstalledPlugin
    /// Rows and tile features draw inside their host card: no card background of their own.
    var placement: PluginMount = .card
    /// Tile features: the tile's entity.
    var entity: String?
    @Environment(HAStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(DashboardContext.self) private var dashboard: DashboardContext?
    @State private var handle = RootHandle()

    var body: some View {
        Group {
            if let root = handle.root {
                PluginRootView(root: root, name: plugin.name, chrome: placement == .card && !plugin.bare)
            } else if let reason = handle.failure {
                PluginErrorCard(name: plugin.name, message: reason)
            } else {
                if placement == .card && !plugin.bare { Color.clear.frame(height: 72).card() } else { Color.clear.frame(height: placement == .card ? 72 : 32) }
            }
        }
        .task(id: config) { mount() }
        .onAppear { handle.root?.setVisible(true) }
        .onDisappear { handle.root?.setVisible(false) }
        .onChange(of: scheme) { handle.root?.setTheme(scheme) }
    }

    private func mount() {
        if let r = handle.root, r.error == nil {
            r.dashboard = dashboard
            r.update(config: config)
            return
        }
        handle.root?.unmount()
        let r = store.plugins.mount(config: config, plugin: plugin, as: placement, entity: entity)
        r?.dashboard = dashboard
        r?.setTheme(scheme)
        r?.setVisible(true)
        handle.root = r
        handle.failure = r == nil ? (store.plugins.lastInstallError[plugin.id] ?? String(localized: "This card couldn't be started.")) : nil
    }
}

/// Owns the root for the view's lifetime; unmounts when SwiftUI drops the view. Observable: the card re-renders
/// when the root (or a start failure) arrives after `mount()`.
@Observable
@MainActor
final class RootHandle {
    var root: PluginRoot? { didSet { owned = root } }
    var failure: String?
    /// Untracked copy for `deinit` (which can't go through the observation registrar).
    @ObservationIgnored private nonisolated(unsafe) var owned: PluginRoot?
    deinit {
        let r = owned
        DispatchQueue.main.async { MainActor.assumeIsolated { r?.unmount() } }
    }
}

struct PluginRootView: View {
    let root: PluginRoot
    let name: String
    var chrome = true

    var body: some View {
        if let e = root.error {
            PluginErrorCard(name: name, message: e)
        } else {
            PluginTreeView(tree: root.tree)
                .environment(\.pluginDispatch, root.showingCache ? nil : PluginDispatch { cb, payload in root.dispatch(cb, payload) })
                .environment(\.pluginContext, PluginContext(caps: root.caps, config: root.config, recentInteraction: { [weak root] in root?.hadRecentInteraction ?? false }))
                // minWidth 0: content that can't shrink (a row of compact date pickers) is clipped to the card instead
                // of widening the card – and with it the whole dashboard column.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: root.tree.isEmpty ? root.reservedHeight - 24 : nil, alignment: .topLeading)
                .clipped()
                // useLayout: the card's content width and the window it's in.
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { root.setLayout(width: $0) }
                .background(WindowSizeReader { root.setLayout(viewport: $0) })
                .modifier(PluginChrome(on: chrome))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if !root.tree.isEmpty { root.reservedHeight = h }
                }
                .transaction { $0.animation = nil } // cached → live without a visible change
        }
    }
}

/// Reports the window's size when the view lands in a window and whenever the window scene's geometry changes
/// (rotation, split view, Stage Manager resizing), even if the card's own width stays the same.
private struct WindowSizeReader: UIViewRepresentable {
    let onChange: (CGSize) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let v = ReaderView()
        v.isUserInteractionEnabled = false
        v.onChange = onChange
        return v
    }

    func updateUIView(_ v: ReaderView, context: Context) { v.onChange = onChange }

    final class ReaderView: UIView {
        var onChange: ((CGSize) -> Void)?
        private var observation: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            observation = nil
            guard let scene = window?.windowScene else { return }
            report()
            observation = scene.observe(\.effectiveGeometry, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.report() } }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        private func report() {
            if let size = window?.bounds.size { onChange?(size) }
        }
    }
}

private struct PluginChrome: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.card() } else { content }
    }
}

struct PluginErrorCard: View {
    let name: String
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).font(.subheadline.weight(.medium))
                Text(verbatim: PluginText.sanitize(message, max: 300)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }
        .card()
    }
}

/// The placeholder for a card type without a native view: with an Install button when a community plugin offers it.
struct PluginPlaceholderCard: View {
    let type: String
    let config: JSON
    @Environment(HAStore.self) private var store

    var body: some View {
        switch store.plugins.status(forCardType: type) {
        case .available(let entry):
            HStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.name).font(.subheadline.weight(.medium))
                    if store.plugins.lastInstallError[entry.id] != nil {
                        // Details (verification, download) are in the log; the user only needs to know it didn't happen.
                        Text("Couldn't install this plugin. Try again later.").font(.caption).foregroundStyle(.red)
                    } else {
                        Text("A community plugin can show this card").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if store.plugins.installing.contains(entry.id) {
                    ProgressView()
                } else {
                    Button("Install") { store.plugins.requestConsent(for: entry, cards: [config]) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
            .card()
        case .blocked(let p, let reason):
            PluginErrorCard(name: p.name, message: reason)
        case .incompatible:
            FallbackCard(type: type, config: config, needsUpdate: true)
        default:
            FallbackCard(type: type, config: config)
        }
    }
}
