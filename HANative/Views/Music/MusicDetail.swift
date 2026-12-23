import SwiftUI

/// Artist / album / playlist / folder page – children from the MA API (or `browse_media`).
struct MusicDetail: View {
    let item: MAItem
    @Environment(HAStore.self) private var store
    @State private var children: [MAItem] = []
    @State private var topTracks: [MAItem] = []
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 20)
                } else if let error, children.isEmpty, topTracks.isEmpty {
                    ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if item.isArtist {
                    artistBody
                } else {
                    trackList
                }
            }
            .padding(.bottom, 16)
        }
        .background(AppBackground())
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu { MAItemActions(item: item) } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .musicMiniPlayer()
        .task(id: item.uri) { if !loaded { await load() } }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Artwork(url: item.imageURL ?? (item.isArtist ? nil : children.first?.imageURL), symbol: item.symbol, size: 220, round: item.isArtist, corner: 16)
                .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
            Text(item.name).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            if let s = item.subtitle, !s.isEmpty {
                Text(s).font(Typo.sectionSubtitle).foregroundStyle(Theme.accent).multilineTextAlignment(.center)
            }
            if let q = children.compactMap(\.quality).max(), item.type != "artist" {
                QualityBadge(quality: q)
            }
            if item.canPlay {
                HStack(spacing: 12) {
                    actionButton(item.isArtist ? String(localized: "Radio") : String(localized: "Play"), item.isArtist ? "dot.radiowaves.left.and.right" : "play.fill") {
                        store.music.play(item, radio: item.isArtist)
                    }
                    actionButton(String(localized: "Shuffle"), "shuffle") { store.music.play(item, shuffle: true) }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func actionButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(Typo.tileName)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .foregroundStyle(Theme.accent)
                .glassBackground(RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true)
        }
        .buttonStyle(.plain)
    }

    /// Albums / playlists: numbered tracks; tap plays the list from that track.
    private var trackList: some View {
        LazyVStack(spacing: 0) {
            let tracks = children.filter { !$0.canExpand }
            let folders = children.filter(\.canExpand)
            if !folders.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], spacing: 16) {
                    ForEach(folders) { MAItemTile(item: $0, size: nil) }
                }
                .padding(.bottom, 8)
            }
            let numbered = item.type == "album"
            let current = store.music.current(in: tracks)
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                MAItemRow(item: t, index: numbered ? i + 1 : nil, onPlay: {
                    if item.mediaType != nil, item.canPlay { store.music.play(item, startItem: t.uri) } else { store.music.play(t) }
                }, current: current?.id == t.id ? current?.playing : nil, sourceIcons: true, playingFrom: current?.source)
                Divider().padding(.leading, numbered ? 34 : 60)
            }
            if tracks.isEmpty && folders.isEmpty {
                Text("Empty").font(Typo.caption).foregroundStyle(.secondary).padding(.top, 20)
            }
        }
        .padding(.horizontal, 16)
    }

    private var artistBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !topTracks.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    MusicSectionHeader(title: String(localized: "Tracks"))
                    let current = store.music.current(in: Array(topTracks.prefix(10)))
                    ForEach(topTracks.prefix(10)) { MAItemRow(item: $0, current: current?.id == $0.id ? current?.playing : nil,
                                                                sourceIcons: true, playingFrom: current?.source) }
                }
                .padding(.horizontal, 16)
            }
            let albums = children.filter(\.canExpand)
            if !albums.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    MusicSectionHeader(title: String(localized: "Albums"))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], spacing: 16) {
                        ForEach(albums) { MAItemTile(item: $0, size: nil) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func load() async {
        let m = store.music!
        if item.isArtist {
            let r = await m.artist(item)
            topTracks = r.tracks
            children = r.albums
            if r.tracks.isEmpty && r.albums.isEmpty { error = String(localized: "No results") }
        } else {
            do { children = try await m.children(of: item) } catch { self.error = error.localizedDescription }
        }
        loaded = true
    }
}
