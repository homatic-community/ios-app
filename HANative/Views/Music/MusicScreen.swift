import SwiftUI

/// Native Music Assistant screen: library home, search, mini player, settings (gear). Lives in the caller's NavigationStack.
struct MusicScreen: View {
    @Environment(HAStore.self) private var store
    @State private var query: String
    @State private var showSettings = false
    @State private var searchShown = true
    @State private var lastOffset: CGFloat = 0
    @FocusState private var searchFocused: Bool
    /// Search mode: on with focus, off only via Cancel – the keyboard can go away (scrolling) without leaving it.
    @State private var searchActive = false
    #if DEBUG
    @State private var debugItem: MAItem?
    #endif

    /// `query`: a search already typed in (catalog).
    init(query: String = "") {
        _query = State(initialValue: query)
    }

    var body: some View {
        MusicContent(query: $query, searching: searchActive)
            .environment(\.musicScroll) { scrolled($0) }
            .overlay(alignment: .top) {
                if searchShown || searchActive {
                    searchBar.transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: searchShown)
            .onChange(of: query) { _, _ in searchShown = true }
            .onChange(of: searchFocused) { _, f in if f { searchActive = true } }
            .navigationTitle(store.music.player.map(store.music.displayName) ?? String(localized: "Music"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { MusicPlayerTitle() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Music settings")
                }
            }
            .sheet(isPresented: $showSettings) { MusicSettingsSheet() }
            .onAppear { Telemetry.once("Feature.music") }
            .onChange(of: searchActive) { _, a in if a { Telemetry.once("Feature.musicSearch") } }
            .background(AppBackground())
            .modifier(MusicChrome())
            #if DEBUG
            .onAppear {
                let env = ProcessInfo.processInfo.environment
                if let q = env["HA_MUSIC_QUERY"], query.isEmpty { query = q }
                // "type|uri|name" → opens that item's page.
                if let s = env["HA_MUSIC_ITEM"], debugItem == nil {
                    let p = s.split(separator: "|", maxSplits: 2).map(String.init)
                    if p.count == 3 { debugItem = MAItem(uri: p[1], type: p[0], name: p[2], subtitle: nil, imageURL: nil) }
                }
            }
            .navigationDestination(item: $debugItem) { MusicDetail(item: $0) }
            #endif
    }

    /// Own search bar (like Safari's): hides while scrolling down, back on any scroll up or at the top.
    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Artists, albums, tracks", text: $query)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { store.music.rememberSearch(query) }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .glassBackground(Capsule(), interactive: true)
            if searchActive || !query.isEmpty {
                Button("Cancel") {
                    query = ""
                    searchFocused = false
                    searchActive = false
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: searchActive || !query.isEmpty)
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func scrolled(_ y: CGFloat) {
        let delta = y - lastOffset
        lastOffset = y
        if y <= 4 { if !searchShown { searchShown = true } }
        else if delta > 6 { if searchShown { searchShown = false } }
        else if delta < -6 { if !searchShown { searchShown = true } }
    }
}

extension EnvironmentValues {
    /// Vertical offset reports of the music screen's main scroll view (drives the search bar).
    @Entry var musicScroll: ((CGFloat) -> Void)? = nil
}

extension View {
    /// Main vertical scroll view of the music screen: room for the search bar + scroll reports.
    func musicSearchScroll() -> some View { modifier(MusicSearchScroll()) }
}

private struct MusicSearchScroll: ViewModifier {
    @Environment(\.musicScroll) private var report

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.top, report == nil ? 0 : 52)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                report?(y)
            }
    }
}

private struct MusicContent: View {
    @Binding var query: String
    let searching: Bool
    @Environment(HAStore.self) private var store

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        // All three stay mounted: swapping or inserting views while the search field gains focus / is typed in
        // made SwiftUI drop the focus (keyboard closed; with the content tied to the focus it looped until the watchdog killed the app).
        ZStack {
            MusicLibraryHome().shown(!searching && q.isEmpty)
            recent.background(AppBackground()).shown(searching && q.isEmpty)
            MusicSearchResults(query: q).background(AppBackground()).shown(!q.isEmpty)
        }
    }

    private var recent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if store.music.recentSearches.isEmpty {
                    ContentUnavailableView("Search music", systemImage: "magnifyingglass",
                                           description: Text("Artists, albums, tracks, playlists and radio – in the library and from providers."))
                        .padding(.top, 40)
                } else {
                    MusicSectionHeader(title: String(localized: "Recent searches")) {
                        Button("Clear") { store.music.clearRecentSearches() }
                    }
                    ForEach(store.music.recentSearches, id: \.self) { s in
                        Button { query = s } label: {
                            HStack {
                                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                                Text(s).font(Typo.rowName)
                                Spacer()
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollDismissesKeyboard(.interactively)
        .musicSearchScroll()
    }
}

// MARK: - Library home

private struct MusicLibraryHome: View {
    @Environment(HAStore.self) private var store
    @State private var shelves: [(title: String, items: [MAItem], isRecent: Bool)] = []
    /// Recently played albums / playlists on top; the recent shelves go on with the rest of them.
    @State private var quickPicks: [MAItem] = []
    @State private var loaded = false
    /// Sources the shelves were loaded for – switching one off in the settings reloads.
    @State private var loadedSources: Set<String>?
    @State private var error: String?

    private static let categories: [MAMediaType] = [.artist, .album, .track, .playlist, .radio, .podcast]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !quickPicks.isEmpty { MAQuickPicks(items: quickPicks).padding(.horizontal, 16).padding(.top, 6) }
                let styles = MAShelfStyle.styles(for: shelves.map(\.items))
                ForEach(Array(shelves.enumerated()), id: \.offset) { i, shelf in
                    MAItemShelf(title: shelf.title, items: shelf.items, style: styles[i])
                }
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                } else if let error, shelves.isEmpty {
                    Text(error).font(Typo.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
                VStack(alignment: .leading, spacing: 0) {
                    MusicSectionHeader(title: String(localized: "Library")).padding(.bottom, 4)
                    ForEach(Self.categories) { t in
                        NavigationLink(value: MusicCategory(type: t)) {
                            HStack(spacing: 14) {
                                Image(systemName: t.symbol).font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
                                Text(t.title).font(.body)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if t != Self.categories.last { Divider().padding(.leading, 42) }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 8)
        }
        .musicSearchScroll()
        .refreshable { await load() }
        .task(id: "\(store.epoch)|\(store.music.hiddenSources.sorted())") {
            if !loaded || shelves.isEmpty || loadedSources != store.music.hiddenSources { await load() }
        }
    }

    private func load() async {
        guard store.epoch > 0 else { return }
        let m = store.music!
        loadedSources = m.hiddenSources
        async let recent = try? m.library(.album, orderBy: "last_played_desc", limit: 15)
        async let recentPlaylists = try? m.library(.playlist, orderBy: "last_played_desc", limit: 10)
        async let favPlaylists = try? m.library(.playlist, favorite: true, limit: 20)
        async let favAlbums = try? m.library(.album, favorite: true, limit: 20)
        async let favRadio = try? m.library(.radio, favorite: true, limit: 20)
        async let favArtists = try? m.library(.artist, favorite: true, limit: 20)
        let r = await [(String(localized: "Recently played albums"), recent, true),
                       (String(localized: "Recent playlists"), recentPlaylists, true),
                       (String(localized: "Favorite playlists"), favPlaylists, false),
                       (String(localized: "Favorite albums"), favAlbums, false),
                       (String(localized: "Favorite radio"), favRadio, false),
                       (String(localized: "Favorite artists"), favArtists, false)]
        // Albums and playlists in turns, an even count so the grid has no hole.
        let recentAlbums = r[0].1 ?? [], recentLists = r[1].1 ?? []
        var picks: [MAItem] = []
        for i in 0..<max(recentAlbums.count, recentLists.count) {
            for list in [recentAlbums, recentLists] where i < list.count && !picks.contains(where: { $0.id == list[i].id }) {
                picks.append(list[i])
            }
        }
        picks = Array(picks.prefix(6))
        if picks.count < 4 { picks = [] } else if picks.count % 2 == 1 { picks.removeLast() }
        quickPicks = picks
        let picked = Set(picks.map(\.id))
        let own = r.compactMap { t, items, isRecent -> (title: String, items: [MAItem], isRecent: Bool)? in
            let rest = (items ?? []).filter { !isRecent || !picked.contains($0.id) }
            return rest.isEmpty ? nil : (title: t, items: rest, isRecent: isRecent)
        }
        shelves = own
        error = r.allSatisfy({ $0.1 == nil }) ? String(localized: "The Music Assistant library is unavailable.") : nil
        loaded = true
        // Streaming recommendations (Tidal mixes etc.) and MA's library shelves – slower; mixes take the hero spot
        // under the quick picks, MA's shelves go last.
        async let recsLoad = m.recommendations()
        async let maLoad = m.libraryShelves()
        let (recs, ma) = await (recsLoad, maLoad)
        guard !recs.isEmpty || !ma.isEmpty else { return }
        let recShelves = recs.map { (title: $0.title, items: $0.items, isRecent: false) }
        let mixes = recShelves.filter { $0.title.localizedCaseInsensitiveContains("mix") }
        let rest = recShelves.filter { !$0.title.localizedCaseInsensitiveContains("mix") }
        shelves = mixes + own + rest
            + ma.map { (title: $0.title, items: $0.items, isRecent: false) }
    }
}

// MARK: - Search

private extension View {
    /// Shown / hidden without leaving the hierarchy (see `MusicContent`).
    func shown(_ on: Bool) -> some View {
        opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on)
    }
}

private struct MusicSearchResults: View {
    let query: String
    @Environment(HAStore.self) private var store
    @State private var filter: MAMediaType?
    @State private var results: [MAMediaType: [MAItem]] = [:]
    @State private var loading = false
    @State private var error: String?

    private static let types: [MAMediaType] = [.artist, .album, .track, .playlist, .radio]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                chips
                if let error {
                    Text(error).font(Typo.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
                if loading && results.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
                } else if !loading && results.values.allSatisfy(\.isEmpty) && error == nil {
                    ContentUnavailableView.search(text: query).padding(.top, 20)
                }
                if let filter {
                    LazyVStack(spacing: 0) {
                        ForEach(results[filter] ?? []) { MAItemRow(item: $0, showSource: true).padding(.horizontal, 16) }
                    }
                } else {
                    ForEach(Self.types) { t in
                        if let items = results[t], !items.isEmpty { section(t, items) }
                    }
                }
            }
            .padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .musicSearchScroll()
        .task(id: "\(query)|\(filter?.rawValue ?? "")") { await search() }
        // Opening a result (or leaving the search) keeps the query among the recent ones.
        .onDisappear { store.music.rememberSearch(query) }
        .onChange(of: query) { old, new in if new.isEmpty { store.music.rememberSearch(old) } }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(String(localized: "All"), selected: filter == nil) { filter = nil }
                ForEach(Self.types) { t in chip(t.chip, selected: filter == t) { filter = t } }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Typo.header)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(Capsule().fill(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary.opacity(0.15))))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func section(_ t: MAMediaType, _ items: [MAItem]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MusicSectionHeader(title: t.title) {
                if items.count > 5 { Button("See all") { filter = t } }
            }
            .padding(.horizontal, 16)
            if t == .artist || t == .album || t == .playlist {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items) { MAItemTile(item: $0, size: 120, showSource: true) }
                    }
                    .padding(.horizontal, 16)
                }
            } else {
                ForEach(items.prefix(5)) { MAItemRow(item: $0, showSource: true).padding(.horizontal, 16) }
            }
        }
    }

    private func search() async {
        guard !query.isEmpty else { results = [:]; error = nil; return }
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        let types = filter.map { [$0] } ?? Self.types
        do {
            let r = try await store.music.search(query, types: types, libraryOnly: false, limit: filter == nil ? 10 : 50)
            guard !Task.isCancelled else { return }
            results = r
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Library category (paged)

struct MusicLibraryList: View {
    let type: MAMediaType
    @Environment(HAStore.self) private var store
    @State private var items: [MAItem] = []
    @State private var order = "name"
    @State private var favoritesOnly = false
    @State private var done = false
    @State private var loading = false
    @State private var filterText = ""
    @State private var generation = 0

    private static let pageSize = 50
    private static var orders: [(String, String)] {
        [("name", String(localized: "Name")), ("timestamp_added_desc", String(localized: "Recently added")),
         ("last_played_desc", String(localized: "Recently played")), ("play_count_desc", String(localized: "Most played"))]
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                    TextField("Filter", text: $filterText).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.secondary.opacity(0.12)))
                .padding(.bottom, 6)
                if type == .artist || type == .album || type == .playlist {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], spacing: 16) {
                        ForEach(items) { item in
                            MAItemTile(item: item, size: nil).onAppear { more(after: item) }
                        }
                    }
                } else {
                    ForEach(items) { item in
                        MAItemRow(item: item).onAppear { more(after: item) }
                    }
                }
                if loading { ProgressView().frame(maxWidth: .infinity).padding() }
                else if done && items.isEmpty { ContentUnavailableView("No results", systemImage: type.symbol).padding(.top, 30) }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(AppBackground())
        .musicMiniPlayer()
        .navigationTitle(type.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort by", selection: $order) {
                        ForEach(Self.orders, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Toggle(isOn: $favoritesOnly) { Label("Favorites only", systemImage: "heart") }
                } label: { Image(systemName: "arrow.up.arrow.down") }
            }
        }
        .task(id: "\(order)|\(favoritesOnly)|\(filterText)|\(store.music.hiddenSources.sorted())") {
            if !filterText.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000) }
            guard !Task.isCancelled else { return }
            generation += 1
            items = []; done = false; loading = false
            await page()
        }
    }

    private func more(after item: MAItem) {
        guard !done, !loading, item.id == items.last?.id else { return }
        Task { await page() }
    }

    private func page() async {
        guard !loading else { return }
        let gen = generation
        loading = true
        let r = (try? await store.music.library(type, favorite: favoritesOnly ? true : nil, orderBy: order, search: filterText,
                                                limit: Self.pageSize, offset: items.count)) ?? []
        guard gen == generation else { return }
        loading = false
        let known = Set(items.map(\.id))
        items += r.filter { !known.contains($0.id) }
        if r.count < Self.pageSize { done = true }
    }
}
