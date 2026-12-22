import SwiftUI

/// Cover art with a placeholder symbol; artists are round.
struct Artwork: View {
    let url: URL?
    var symbol = "music.note"
    var size: CGFloat? = 48
    var round = false
    var corner: CGFloat = 8

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: round ? 1000 : corner, style: .continuous)
        ZStack {
            shape.fill(.secondary.opacity(0.15))
            Image(systemName: symbol)
                .font(.system(size: (size ?? 120) * 0.36))
                .foregroundStyle(.secondary)
            if let url {
                AsyncImage(url: url, transaction: .init(animation: .easeInOut(duration: 0.2))) { phase in
                    if let img = phase.image { img.resizable().scaledToFill() }
                }
            }
        }
        .frame(width: size, height: size)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(shape)
    }
}

extension MAItem {
    var symbol: String { mediaType?.symbol ?? (canExpand ? "folder" : "music.note") }
    var isArtist: Bool { type == "artist" }
}

/// List row: tap plays tracks / radio, opens everything that expands.
struct MAItemRow: View {
    let item: MAItem
    var index: Int?
    /// Search results: show where the item comes from.
    var showSource = false
    /// Tap action instead of the default (e.g. play the album from this track).
    var onPlay: (() -> Void)?
    @Environment(HAStore.self) private var store

    var body: some View {
        Group {
            if item.canExpand {
                NavigationLink(value: item) { content }
            } else {
                Button { if let onPlay { onPlay() } else { store.music.play(item) } } label: { content }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { MAItemActions(item: item) }
    }

    private var content: some View {
        HStack(spacing: 12) {
            if let index {
                Text(verbatim: "\(index)").font(Typo.rowValue).foregroundStyle(.secondary).frame(minWidth: 22)
            } else {
                Artwork(url: item.imageURL, symbol: item.symbol, size: 48, round: item.isArtist)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(Typo.tileName).lineLimit(1)
                HStack(spacing: 5) {
                    if let s = item.subtitle, !s.isEmpty {
                        Text(s).font(Typo.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let q = item.quality { QualityBadge(quality: q) }
                    if showSource, let src = store.music.sourceLabel(item) { SourceLabel(text: src) }
                }
            }
            Spacer(minLength: 4)
            if let d = item.duration, item.type == "track" {
                Text(MediaClock.format(d)).font(Typo.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if item.favorite { Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink) }
            Menu { MAItemActions(item: item) } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: 32, height: 40).contentShape(Rectangle())
            }
            if item.canExpand { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// "FLAC 24/96" – hi-res and 24-bit lossless in the accent colour, CD quality plain, lossy dimmed.
struct QualityBadge: View {
    let quality: MAQuality

    var body: some View {
        let color: Color = quality.isHiRes || (quality.isLossless && quality.bitDepth > 16) ? Theme.accent
            : quality.isLossless ? .secondary : Color.secondary.opacity(0.6)
        HStack(spacing: 2) {
            if quality.isHiRes { Image(systemName: "waveform") }
            Text(quality.label)
        }
        .font(.system(size: 9.5, weight: .bold, design: .rounded))
        .foregroundStyle(color)
        .padding(.horizontal, 4).padding(.vertical, 1.5)
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(color.opacity(0.7), lineWidth: 0.8))
        .fixedSize()
        .accessibilityLabel("Quality: \(quality.label)")
    }
}

/// Provider name ("Anna Spotify") next to search results.
/// Gives way first when the row is short of room ("Könyvtár · Bence Ti…") – account names can be long.
struct SourceLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .layoutPriority(-1)
    }
}

/// Cover tile for horizontal rows and grids.
struct MAItemTile: View {
    let item: MAItem
    var size: CGFloat? = 140
    var showSource = false
    @Environment(HAStore.self) private var store

    var body: some View {
        Group {
            if item.canExpand {
                NavigationLink(value: item) { content }
            } else {
                Button { store.music.play(item) } label: { content }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { MAItemActions(item: item) }
    }

    private var content: some View {
        VStack(alignment: item.isArtist ? .center : .leading, spacing: 4) {
            Artwork(url: item.imageURL, symbol: item.symbol, size: size, round: item.isArtist, corner: 12)
            Text(item.name).font(Typo.tileName).lineLimit(1)
            if let s = item.subtitle, !s.isEmpty {
                Text(s).font(Typo.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            let src = showSource ? store.music.sourceLabel(item) : nil
            if src != nil || (showSource && item.quality != nil) {
                HStack(spacing: 4) {
                    if let src { SourceLabel(text: src) }
                    if let q = item.quality, !item.isArtist { QualityBadge(quality: q) }
                }
            }
        }
        .frame(width: size, alignment: item.isArtist ? .center : .leading)
        .frame(maxWidth: size == nil ? .infinity : nil, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Play now / Play next / Add to queue / Radio – on the selected player.
struct MAItemActions: View {
    let item: MAItem
    @Environment(HAStore.self) private var store

    var body: some View {
        let m = store.music!
        if let p = m.player { Text("Player: \(p.name)") }
        Button { m.play(item) } label: { Label("Play now", systemImage: "play.fill") }
        if item.mediaType != .radio {
            Button { m.play(item, enqueue: .next) } label: { Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { m.play(item, enqueue: .add) } label: { Label("Add to queue", systemImage: "text.line.last.and.arrowtriangle.forward") }
            if item.canExpand {
                Button { m.play(item, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }
            }
            Button { m.play(item, radio: true) } label: { Label("Radio mode", systemImage: "dot.radiowaves.left.and.right") }
        }
    }
}

/// Section title with an optional trailing link.
struct MusicSectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Typo.sectionTitle)
            Spacer()
            trailing.font(Typo.header)
        }
        .padding(.top, 8)
    }
}

extension MusicSectionHeader where Trailing == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// Horizontal cover row.
struct MAItemShelf: View {
    let title: String
    let items: [MAItem]

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                MusicSectionHeader(title: title).padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items) { MAItemTile(item: $0) }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }
}

/// Shared navigation targets + the mini player, for every screen in the music stack.
struct MusicChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .navigationDestination(for: MAItem.self) { MusicDetail(item: $0) }
            .navigationDestination(for: MusicCategory.self) { MusicLibraryList(type: $0.type) }
            .musicMiniPlayer()
    }
}

extension View {
    func musicMiniPlayer() -> some View { safeAreaInset(edge: .bottom) { MiniPlayer() } }
}

struct MusicCategory: Hashable { let type: MAMediaType }

/// Live position: `media_position` at `media_position_updated_at`, running while playing.
enum MediaClock {
    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func position(_ e: EntityModel, at now: Date) -> Double? {
        guard let pos = e.attributes["media_position"]?.double else { return nil }
        guard e.state == "playing", let s = e.attributes["media_position_updated_at"]?.string,
              let t = iso.date(from: s) ?? ISO8601DateFormatter().date(from: s) else { return pos }
        let p = pos + now.timeIntervalSince(t)
        return min(p, e.attributes["media_duration"]?.double ?? p)
    }

    static func format(_ s: Double) -> String {
        let s = max(0, Int(s))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension EntityModel {
    /// Cover of what's playing (HA proxy path, token included).
    var mediaPictureURL: String? { attributes["entity_picture"]?.string ?? attributes["entity_picture_local"]?.string }
    var hasMedia: Bool { attributes["media_title"]?.string != nil && !isUnavailable && state != "off" }
}

/// Bottom bar: what's on, play/pause, next; tap → Most szól.
struct MiniPlayer: View {
    /// As wide as the tab bar: iOS 26's floating bar sits ~21 pt in from the edges.
    private static var sideInset: CGFloat { if #available(iOS 26.0, *) { 21 } else { 12 } }
    @Environment(HAStore.self) private var store
    @State private var showNowPlaying = false
    @State private var detent = PresentationDetent.medium
    /// Artist picked in the sheet: opened in the music stack once the sheet is gone.
    @State private var pendingArtist: MAItem?
    @State private var openArtist: MAItem?

    var body: some View {
        if let p = store.music.player {
            HStack(spacing: 12) {
                Artwork(url: p.mediaPictureURL.flatMap { store.connection.absolute($0) }, symbol: "music.note", size: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.attributes["media_title"]?.string ?? String(localized: "Nothing playing")).font(Typo.tileName).lineLimit(1)
                    Text([p.attributes["media_artist"]?.string, store.music.displayName(p)].compactMap { $0 }.joined(separator: " · "))
                        .font(Typo.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if p.hasMedia {
                    Button { store.music.control("media_play_pause", on: p.id) } label: {
                        Image(systemName: p.state == "playing" ? "pause.fill" : "play.fill").font(.title3)
                            .frame(width: 40, height: 40).contentShape(Rectangle())
                    }
                    Button { store.music.control("media_next_track", on: p.id) } label: {
                        Image(systemName: "forward.fill").font(.title3).frame(width: 40, height: 40).contentShape(Rectangle())
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassBackground(RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
            .contentShape(Rectangle())
            .onTapGesture { detent = .medium; showNowPlaying = true }
            .padding(.horizontal, Self.sideInset)
            .padding(.bottom, 6)
            #if DEBUG
            .onAppear { if ProcessInfo.processInfo.environment["HA_MUSIC_NOWPLAYING"] != nil { showNowPlaying = true } }
            #endif
            .sheet(isPresented: $showNowPlaying, onDismiss: {
                if let a = pendingArtist { pendingArtist = nil; openArtist = a }
            }) {
                // Like the other sheets (more-info, pop-ups): system glass, half height first.
                NowPlayingSheet(expanded: detent == .large) { pendingArtist = $0; showNowPlaying = false }
                    .presentationDetents([.medium, .large], selection: $detent)
                    .presentationDragIndicator(.visible)
            }
            .navigationDestination(item: $openArtist) { MusicDetail(item: $0) }
        }
    }
}

/// Player picker ("Lejátszás itt").
struct MusicPlayerMenu<Label: View>: View {
    @ViewBuilder var label: Label
    @Environment(HAStore.self) private var store

    var body: some View {
        let m = store.music!
        Menu {
            Picker("Play on", selection: Binding(get: { m.player?.id ?? "" }, set: { m.selectedID = $0 })) {
                ForEach(m.players) { p in
                    SwiftUI.Label(m.displayName(p), systemImage: m.groupMembers(of: p).count > 1 ? "hifispeaker.2"
                                  : p.state == "playing" ? "speaker.wave.2.fill" : "hifispeaker")
                        .tag(p.id)
                }
            }
        } label: { label }
    }
}

/// Navigation-bar title: the selected speaker, tap to pick another.
struct MusicPlayerTitle: View {
    @Environment(HAStore.self) private var store

    var body: some View {
        MusicPlayerMenu {
            HStack(spacing: 6) {
                Image(systemName: store.music.player?.state == "playing" ? "hifispeaker.fill" : "hifispeaker")
                    .foregroundStyle(Theme.accent)
                Text(store.music.player.map(store.music.displayName) ?? String(localized: "Choose a speaker")).font(.headline).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
        .task(id: "\(store.epoch)|\(store.musicPlayers)") { await store.music.refreshPlayers() }
    }
}
