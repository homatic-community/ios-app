import SwiftUI

/// Wrapping row layout (badges).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); widest = max(widest, x)
        }
        return CGSize(width: min(widest, maxW), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: .init(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}

struct DashboardScreen: View {
    let dashboard: DashboardInfo
    let onOpenDashboard: (DashboardInfo) -> Void
    /// Bottom-bar tab: no title bar (the tab already names it), unless the dashboard has several views.
    var isRoot = false
    @Environment(HAStore.self) private var store
    @Environment(\.kioskResetEpoch) private var kioskResetEpoch
    @Environment(KioskController.self) private var kiosk: KioskController?
    @State private var ctx = DashboardContext()
    @State private var config: JSON?
    @State private var error: String?
    @State private var viewIndex = 0
    /// Views left for a subview, for its back button.
    @State private var viewHistory: [Int] = []
    #if DEBUG
    @State private var debugStats: IdentifiedString?
    #endif

    /// A sheet is up: the consent sheet then comes from that sheet (pop-ups) or waits until it closes.
    private var presentsSheet: Bool {
        #if DEBUG
        if debugStats != nil { return true }
        #endif
        return ctx.presentedPopup != nil || ctx.moreInfoEntity != nil
    }

    /// More-info as a sheet, or – a camera on an iPad held sideways (`cameraFullScreen`) – full screen.
    private func moreInfoBinding(fullScreen: Bool, size: CGSize) -> Binding<IdentifiedString?> {
        Binding(get: {
            ctx.moreInfoEntity.flatMap { id in
                Self.cameraFullScreen(id, size: size, idiom: UIDevice.current.userInterfaceIdiom) == fullScreen ? IdentifiedString(id: id) : nil
            }
        }, set: { ctx.moreInfoEntity = $0?.id })
    }

    static func cameraFullScreen(_ entityID: String, size: CGSize, idiom: UIUserInterfaceIdiom) -> Bool {
        idiom == .pad && entityID.hasPrefix("camera.") && size.width > size.height
    }

    private static var moreInfoDetents: Set<PresentationDetent> {
        #if DEBUG
        // Debug launch straight into a sheet (screenshots): open it full height.
        if ProcessInfo.processInfo.environment["HA_MORE_INFO"]?.isEmpty == false { return [.large] }
        #endif
        return [.medium, .large]
    }

    var body: some View {
        GeometryReader { geo in
            Group {
                if let views = config?["views"]?.array, !views.isEmpty {
                    let view = views[min(viewIndex, views.count - 1)]
                    if let map = Self.fullScreenMap(view) {
                        // Panel view with a map: the map fills the screen and pans; in a ScrollView it would fight the scroll.
                        CardView(config: map)
                            .environment(\.fillsPanel, true)
                            .padding(.horizontal, 12).padding(.bottom, 12)
                            .environment(\.screenWidth, geo.size.width)
                            .toolbar { viewPicker(views) }
                    } else {
                        ScrollView {
                            ViewRenderer(view: view, width: geo.size.width)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 24)
                        }
                        .refreshable { await store.hardRefresh() }
                        .environment(\.screenWidth, geo.size.width)
                        .toolbar { viewPicker(views) }
                    }
                } else if let error {
                    ScrollView {
                        ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle", description: Text(error))
                            .frame(minHeight: geo.size.height * 0.7)
                    }
                    .refreshable { await store.hardRefresh() }
                } else {
                    // Fill the GeometryReader: on its own the loader sits in the top-left corner.
                    LoadingView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(AppBackground())
            #if DEBUG
            .onAppear {
                let env = ProcessInfo.processInfo.environment
                if let id = env["HA_MORE_INFO"], !id.isEmpty, ctx.moreInfoEntity == nil { ctx.moreInfoEntity = id }
                if let st = env["HA_STATS"], !st.isEmpty, debugStats == nil { debugStats = IdentifiedString(id: st) }
            }
            // "id1,id2|week" → statistics screen for those entities.
            .sheet(item: $debugStats) { item in
                let parts = item.id.split(separator: "|").map(String.init)
                NavigationStack {
                    StatisticsScreen(title: nil, entities: parts[0].split(separator: ",").map { (String($0), nil) },
                                     range: parts.count > 1 ? StatsRange(rawValue: parts[1]) ?? .day : .day)
                }
            }
            #endif
            .sheet(item: moreInfoBinding(fullScreen: false, size: geo.size)) { item in
                MoreInfoSheet(entityID: item.id, icon: ctx.moreInfoIcon)
                    .onAppear { Telemetry.signal("Feature.moreInfo", ["domain": String(item.id.prefix { $0 != "." })]) }
                    .environment(\.screenWidth, geo.size.width)
                    .presentationDetents(Self.moreInfoDetents)
                    .presentationDragIndicator(.visible)
            }
            .fullScreenCover(item: moreInfoBinding(fullScreen: true, size: geo.size)) { item in
                MoreInfoSheet(entityID: item.id, fullScreen: true)
                    .onAppear { Telemetry.signal("Feature.moreInfo", ["domain": "camera", "fullScreen": "true"]) }
            }
            .sheet(item: Binding(get: { ctx.presentedPopup.map(IdentifiedString.init) }, set: { ctx.presentedPopup = $0?.id })) { item in
                PopupSheet(hash: item.id)
                    .environment(\.screenWidth, geo.size.width)
                    .environment(ctx)
                    // iPad: a page-wide sheet instead of the narrow form sheet (a camera and its buttons need the room).
                    .presentationSizing(.page)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .alert(ctx.pendingConfirmation?.text ?? "", isPresented: Binding(
                get: { ctx.pendingConfirmation != nil }, set: { if !$0 { ctx.pendingConfirmation = nil } })) {
                Button("Cancel", role: .cancel) { ctx.pendingConfirmation = nil }
                Button("Yes") { ctx.pendingConfirmation?.run(); ctx.pendingConfirmation = nil }
            }
        }
        .environment(ctx)
        .modifier(PluginConsentPresenter(isActive: !presentsSheet))
        .navigationTitle(hidesBar ? "" : currentTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(hidesBar ? .hidden : .automatic, for: .navigationBar)
        .task(id: "\(store.epoch)|\(dashboard.id)|\(store.configVersions[dashboard.urlPath ?? "lovelace", default: 0])") { await load() }
        .onChange(of: kioskResetEpoch) { resetForKiosk() }
        .onChange(of: ctx.navigateToPath) { _, path in
            guard let path else { return }
            ctx.navigateToPath = nil
            navigate(path)
        }
        .onChange(of: ctx.openURL) { _, url in
            guard let url else { return }
            ctx.openURL = nil
            Task {
                if let kiosk, !(await kiosk.allowLeave()) { return }
                await UIApplication.shared.open(url)
            }
        }
    }

    /// Kiosk idle reset: pop-ups, more-info and confirmations close, the first view comes back.
    private func resetForKiosk() {
        ctx.moreInfoEntity = nil
        ctx.presentedPopup = nil
        ctx.pendingConfirmation = nil
        #if DEBUG
        debugStats = nil
        #endif
        viewHistory = []
        viewIndex = config?["views"]?.array?.firstIndex { $0["subview"]?.bool != true } ?? 0
    }

    private var hidesBar: Bool {
        isRoot && !inSubview && (config?["views"]?.array ?? []).filter { $0["subview"]?.bool != true }.count <= 1
    }

    private var inSubview: Bool {
        guard let views = config?["views"]?.array, !views.isEmpty else { return false }
        return views[min(viewIndex, views.count - 1)]["subview"]?.bool == true
    }

    private var currentTitle: String {
        guard let views = config?["views"]?.array, !views.isEmpty else { return dashboard.title }
        let v = views[min(viewIndex, views.count - 1)]
        return views.count > 1 ? (v["title"]?.string ?? dashboard.title) : dashboard.title
    }


    @ToolbarContentBuilder
    private func viewPicker(_ views: [JSON]) -> some ToolbarContent {
        if inSubview {
            // A subview (an area of a generated dashboard…) isn't in the picker: back to where it was opened from.
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    viewIndex = viewHistory.popLast() ?? views.firstIndex { $0["subview"]?.bool != true } ?? 0
                } label: {
                    Image(systemName: "chevron.backward")
                }
                .accessibilityLabel(Text("Back"))
            }
        }
        if views.filter({ $0["subview"]?.bool != true }).count > 1 || inSubview {
            ToolbarItem(placement: .principal) {
                Menu {
                    ForEach(Array(views.enumerated()).filter { $0.element["subview"]?.bool != true }, id: \.offset) { i, v in
                        Button { viewIndex = i; viewHistory = [] } label: {
                            Label(v["title"]?.string ?? String(localized: "View \(i + 1)"), systemImage: Icons.symbol(mdi: v["icon"]?.string, entity: nil))
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(currentTitle).font(.headline)
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
    }

    /// `retry`: a connection error (socket dropped in the background, network switch) waits for the connection and
    /// loads once more instead of showing an error; a reconnect in the meantime restarts the task anyway.
    private func load(retry: Bool = true) async {
        guard store.epoch > 0 else { return }
        let path = dashboard.urlPath ?? "lovelace"
        let started = Date()
        do {
            let raw = try await store.dashboardConfig(dashboard.urlPath)
            let c = ButtonCardTemplates.expand(try await DashboardStrategy.resolve(raw, store: store))
            config = c
            ctx.indexPopups(c)
            error = nil
            let views = c["views"]?.array ?? []
            let strategy = raw["strategy"]?["type"]?.string.map { ", strategy \($0)" } ?? ""
            AppLog.dashboard.notice("""
                \(path, privacy: .public): \(views.count) view(s)\(strategy, privacy: .public) in \(Int(Date().timeIntervalSince(started) * 1000)) ms
                """)
            // Community plugins: refresh the signed index (at most every 6 h), then offer plugins for this
            // dashboard's unknown card types – matched on the device, never sent anywhere. Off the load path.
            // Usage goes after the refresh, so plugin cards aren't reported as unsupported.
            let plugins = store.plugins, strategyType = raw["strategy"]?["type"]?.string
            Task { await plugins.refresh(); reportUsage(c, strategy: strategyType); plugins.detect(config: c) }
            if views.isEmpty {
                AppLog.dashboard.error("\(path, privacy: .public): no views in the config")
                error = String(localized: "This dashboard has no views.")
            }
        } catch {
            if retry, Self.isConnectionError(error) {
                AppLog.dashboard.notice("\(path, privacy: .public): \(error.localizedDescription, privacy: .public), waiting for the connection")
                if (try? await store.connection.waitUntilConnected()) == true, !Task.isCancelled {
                    await load(retry: false)
                    return
                }
            }
            // Cancelled: a reconnect (new epoch) or another dashboard reloads – not a failure.
            if Task.isCancelled { return }
            AppLog.dashboard.error("\(path, privacy: .public): load failed: \(error.localizedDescription, privacy: .public)")
            var p = ["kind": Telemetry.kind(error)]
            if let u = error as? DashboardStrategy.Unsupported { p["strategy"] = u.type }
            Telemetry.signal("Dashboard.loadFailed", p)
            self.error = error.localizedDescription
        }
    }

    /// No socket, no answer, or the socket failed under the request – worth waiting for the connection.
    static func isConnectionError(_ error: Error) -> Bool {
        switch error {
        case HAError.notConnected, HAError.timeout, is URLError: return true
        default: return [NSPOSIXErrorDomain, NSURLErrorDomain].contains((error as NSError).domain)
        }
    }

    /// Once per dashboard and launch: its shape and native coverage; once per card type: the ones without a native view.
    /// The dashboard's own path / title stays here – the id is a random per-dashboard key.
    private func reportUsage(_ c: JSON, strategy: String?) {
        let views = c["views"]?.array ?? []
        let status = store.plugins.status(forCardType:)
        let r = DashboardCompatibility.report(config: c, plugins: status)
        let layouts = Set(views.map { $0["type"]?.string ?? "masonry" }).sorted().joined(separator: ",")
        Telemetry.once("Dashboard.loaded", key: "dashboard.\(dashboard.id)",
                       ["views": String(views.count), "layouts": layouts, "strategy": strategy ?? "none",
                        "cards": Telemetry.bucket(r.total), "coverage": String(r.percent / 10 * 10),
                        "plugins": String(r.plugins.values.reduce(0, +)), "viaPlugin": String(r.viaPlugin.values.reduce(0, +))],
                       value: Double(r.percent))
        // Only cards nothing can render: no native view, no installed plugin, none to install.
        for (type, n) in r.unsupported {
            Telemetry.once("Dashboard.unsupportedCard", key: "card.\(type)",
                           ["cardType": Telemetry.cardType(type), "status": r.incompatible.contains(type) ? "incompatible" : "none"],
                           value: Double(n))
        }
    }

    /// The map card of a panel view (one card, shown full size), if that card is a map.
    static func fullScreenMap(_ view: JSON) -> JSON? {
        guard view["type"]?.string == "panel", let card = view["cards"]?[0], card["type"]?.string == "map" else { return nil }
        return card
    }

    /// "/dashboard-path/view-path" → switch dashboard and/or view; a relative "view-path" (the area links of generated
    /// dashboards) is a view of this one. The query ("?historyBack=1") doesn't matter here.
    private func navigate(_ path: String) {
        let path = String(path.prefix { $0 != "?" })
        if !path.hasPrefix("/"), config?["views"]?.array?.contains(where: { $0["path"]?.string == path }) == true {
            selectView(path)
            return
        }
        let parts = path.split(separator: "/").map(String.init)
        guard let first = parts.first else { return }
        if first == (dashboard.urlPath ?? "lovelace") {
            selectView(parts.dropFirst().first)
        } else if let d = store.dashboards.first(where: { ($0.urlPath ?? "lovelace") == first }) {
            onOpenDashboard(d)
        }
    }

    private func selectView(_ path: String?) {
        guard let path, let views = config?["views"]?.array else { return }
        let i = views.firstIndex { $0["path"]?.string == path } ?? Int(path).flatMap { $0 >= 0 && $0 < views.count ? $0 : nil }
        guard let i, i != viewIndex else { return }
        if views[i]["subview"]?.bool == true { viewHistory.append(viewIndex) } else { viewHistory = [] }
        viewIndex = i
    }
}

struct IdentifiedString: Identifiable { let id: String }

/// One Lovelace view: header, badges, then sections or masonry cards.
struct ViewRenderer: View {
    let view: JSON
    let width: CGFloat
    @Environment(HAStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if Self.headerInRow(view, width: width), let header = view["header"]?["card"] {
                // HA `header.layout: responsive` on a wide screen: the text left, the badges right, in one row – when they fit.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        CardView(config: header).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 12)
                        badgeRow
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        CardView(config: header)
                        badges
                    }
                }
                .padding(.top, 4)
            } else {
                if let header = view["header"]?["card"] {
                    CardView(config: header).padding(.top, 4)
                }
                badges
            }
            if view["type"]?.string == "sections" {
                sections
            } else {
                masonry
            }
        }
    }

    /// HA's responsive header: the badges beside the text from 768 px up (below that they stay under it).
    static func headerInRow(_ view: JSON, width: CGFloat) -> Bool {
        view["header"]?["layout"]?.string == "responsive" && view["header"]?["card"] != nil
            && !(view["badges"]?.array ?? []).isEmpty && width >= 768
    }

    /// The badges on one line (the responsive header's right side).
    private var badgeRow: some View {
        HStack(spacing: 6) {
            ForEach(Array((view["badges"]?.array ?? []).enumerated()), id: \.offset) { _, b in
                BadgeView(config: b.string.map { ["type": "entity", "entity": .string($0)] } ?? b)
            }
        }
        .fixedSize()
    }

    @ViewBuilder private var badges: some View {
        let list = view["badges"]?.array ?? []
        if !list.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(Array(list.enumerated()), id: \.offset) { _, b in
                    BadgeView(config: b.string.map { ["type": "entity", "entity": .string($0)] } ?? b)
                }
            }
        }
    }

    private var columnCount: Int {
        let maxCols = view["max_columns"]?.int ?? 4
        return max(1, min(maxCols, Int(width / 340)))
    }

    @ViewBuilder private var sections: some View {
        let visible = (view["sections"]?.array ?? []).filter {
            Visibility.isVisible($0["visibility"], store: store, width: width) && hasContent($0)
        }
        let n = columnCount
        let rows = stride(from: 0, to: visible.count, by: n).map { Array(visible[$0..<min($0 + n, visible.count)]) }
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, s in SectionView(section: s) }
                    ForEach(row.count..<n, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
            }
        }
    }

    /// A section holding only a Bubble pop-up renders nothing.
    private func hasContent(_ s: JSON) -> Bool {
        (s["cards"]?.array ?? []).contains { !($0["type"]?.string == "custom:bubble-card" && $0["card_type"]?.string == "pop-up") }
    }

    @ViewBuilder private var masonry: some View {
        let cards = view["cards"]?.array ?? []
        let n = max(1, Int(width / 360))
        HStack(alignment: .top, spacing: 12) {
            ForEach(0..<n, id: \.self) { col in
                VStack(spacing: 12) {
                    ForEach(Array(cards.enumerated()).filter { $0.offset % n == col }, id: \.offset) { _, c in
                        CardView(config: c)
                    }
                }
                // Natural height: otherwise the HStack stretches every column to the tallest one,
                // and flexible cards (weather, grid rows) blow up or get squeezed.
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }
}

/// One row of a 12-column grid: each subview gets `span` columns.
struct GridRowLayout: Layout {
    let spans: [Int]
    var spacing: CGFloat = 8

    private func widths(_ total: CGFloat) -> [CGFloat] {
        let col = (total - spacing * 11) / 12
        return spans.map { col * CGFloat($0) + spacing * CGFloat($0 - 1) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 360
        let ws = widths(total)
        let h = zip(subviews, ws).map { $0.sizeThatFits(.init(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: total, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ws = widths(bounds.width)
        var x = bounds.minX
        for (v, w) in zip(subviews, ws) {
            v.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: w, height: bounds.height))
            x += w + spacing
        }
    }
}

/// Section: cards in a 12-column grid (grid_options.columns).
struct SectionView: View {
    let section: JSON
    @Environment(HAStore.self) private var store
    @Environment(\.screenWidth) private var width

    var body: some View {
        let cards = (section["cards"]?.array ?? []).filter {
            !($0["type"]?.string == "custom:bubble-card" && $0["card_type"]?.string == "pop-up")
                && Visibility.isShown($0, store: store, width: width)
        }
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rows(cards).enumerated()), id: \.offset) { _, row in
                GridRowLayout(spans: row.map(\.cols), spacing: 8) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, item in
                        CardView(config: item.card)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    struct Item { let card: JSON; let cols: Int }

    private func rows(_ cards: [JSON]) -> [[Item]] {
        var rows: [[Item]] = [], current: [Item] = [], used = 0
        for c in cards {
            let cols = columns(c)
            if used + cols > 12, !current.isEmpty { rows.append(current); current = []; used = 0 }
            current.append(Item(card: c, cols: cols)); used += cols
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }

    private func columns(_ c: JSON) -> Int {
        // HA: a tile with inline features is at least 12 columns wide.
        if c["features_position"]?.string == "inline", !TileFeatures.list(c).isEmpty { return 12 }
        if let g = c["grid_options"]?["columns"] {
            if g.string == "full" { return 12 }
            if let n = g.int { return min(12, max(1, n)) }
        }
        if let n = c["layout_options"]?["grid_columns"]?.int { return min(12, n * 3) }
        switch c["type"]?.string {
        case "tile", "button", "entity", "sensor", "gauge", "custom:mushroom-light-card", "custom:mushroom-entity-card",
             "custom:mushroom-template-card", "custom:mushroom-legacy-template-card", "custom:mushroom-climate-card":
            return 6
        default: return 12
        }
    }
}

struct BadgeView: View {
    let config: JSON
    @Environment(HAStore.self) private var store
    @Environment(\.screenWidth) private var width

    var body: some View {
        if Visibility.isVisible(config["visibility"], store: store, width: width), let id = config["entity"]?.string {
            let e = store.entity(id)
            let color = Format.badgeColor(e, config: config["color"]?.string)
            let tint = color ?? .secondary
            let showName = config["show_name"]?.bool == true
            let showState = config["show_state"]?.bool != false
            HStack(spacing: 6) {
                if config["show_entity_picture"]?.bool == true, let pic = e.attributes["entity_picture"]?.string,
                   let url = store.connection.absolute(pic) {
                    HAAsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Circle().fill(tint.opacity(0.15)) }
                        .frame(width: 28, height: 28)
                        .clipShape(Circle())
                } else if config["show_icon"]?.bool != false {
                    let symbol = Icons.symbol(mdi: config["icon"]?.string, entity: e)
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: Icons.weight(symbol, default: .semibold)))
                        .foregroundStyle(tint)
                        .pendingIndicator()
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(tint.opacity(color != nil ? 0.2 : 0.1)))
                }
                VStack(alignment: .leading, spacing: 0) {
                    if showName {
                        Text(config["name"]?.string ?? e.name)
                            .font(showState ? Typo.badgeLabel : Typo.badgeValue)
                            .foregroundStyle(showState ? .secondary : .primary)
                            .lineLimit(1)
                    }
                    if showState {
                        Text(stateText(e)).font(Typo.badgeValue).lineLimit(1)
                    }
                }
            }
            .padding(.leading, 6).padding(.trailing, 10)
            .frame(height: Theme.badgeHeight)
            .glassBackground(Capsule(), interactive: true)
            .lovelaceActions(config, entityID: id)
        }
    }

    private func stateText(_ e: EntityModel) -> String {
        let sc = config["state_content"]
        let keys = sc?.array?.compactMap(\.string) ?? sc?.string.map { [$0] } ?? []
        if keys.isEmpty || e.isUnavailable { return Format.stateText(e) }
        return keys.compactMap { Format.attributeText(e, $0) }.joined(separator: " · ")
    }
}

/// Bubble Card pop-up as a native sheet.
struct PopupSheet: View {
    let hash: String
    @Environment(DashboardContext.self) private var ctx

    var body: some View {
        let popup = ctx.popups[hash]
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    // A section's 12-column grid, like HA: `grid_options.columns` puts cards side by side.
                    SectionView(section: ["cards": .array(popup?["cards"]?.array ?? [])])
                    if popup == nil {
                        ContentUnavailableView("No such pop-up", systemImage: "questionmark.square.dashed", description: Text(hash))
                    }
                }
                .padding(12)
            }
            .navigationTitle(popup?["name"]?.string ?? "")
            .navigationBarTitleDisplayMode(.inline)
        }
        // A plugin card's Install button in here: consent opens over the pop-up, the card goes live in place.
        .modifier(PluginConsentPresenter())
    }
}
