import SwiftUI

/// "Most szól": cover, progress + seek, transport, volume (per speaker in a group), favourite, player choice, queue.
/// Half height (`expanded` false): no big cover – a small one next to the title, the controls are what matters.
/// Grouping lives in the music settings.
struct NowPlayingSheet: View {
    var expanded = true
    /// Group volume opened up per speaker (catalog shots).
    var volumeExpanded = false
    /// Tapping the artist: the host closes the sheet and opens the artist page.
    var openArtist: ((MAItem) -> Void)? = nil
    @Environment(HAStore.self) private var store
    @State private var queue = MAQueue()

    var body: some View {
        NavigationStack {
            ScrollView {
                if let p = store.music.player {
                    VStack(spacing: expanded ? 20 : 16) {
                        if expanded {
                            cover(p, size: nil)
                                .frame(maxWidth: 340)
                                .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                                .padding(.top, 8)
                                .transition(.scale(scale: 0.6, anchor: .topLeading).combined(with: .opacity))
                        }
                        titles(p)
                        progress(p)
                        transport(p)
                        PlayerVolume(player: p, expanded: volumeExpanded)
                        queueSection
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                    .animation(.snappy(duration: 0.3), value: expanded)
                } else {
                    ContentUnavailableView("No player", systemImage: "hifispeaker.slash")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            // The stack paints an opaque background of its own; let the sheet's blur through.
            .containerBackground(.clear, for: .navigation)
            .toolbar {
                ToolbarItem(placement: .principal) { MusicPlayerTitle() }
            }
        }
        .task(id: "\(store.music.player?.id ?? "")|\(store.music.player?.attributes["media_content_id"]?.string ?? "")") {
            queue = (try? await store.music.queue()) ?? MAQueue()
            store.music.settleFavorites(queue)
        }
    }

    private func cover(_ p: EntityModel, size: CGFloat?) -> some View {
        Artwork(url: p.mediaPictureURL.flatMap { store.connection.absolute($0) }, symbol: "music.note", size: size,
                corner: size == nil ? 18 : 10)
    }

    private func titles(_ p: EntityModel) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if !expanded {
                cover(p, size: 64).transition(.opacity)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(p.attributes["media_title"]?.string ?? String(localized: "Nothing playing")).font(.title3.weight(.bold)).lineLimit(2)
                if let a = p.attributes["media_artist"]?.string { artistLine(a) }
                if let al = p.attributes["media_album_name"]?.string { Text(al).font(Typo.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let q = queue.streamQuality, p.hasMedia { QualityBadge(quality: q).padding(.top, 2) }
            }
            Spacer()
            if store.music.canFavorite(p), p.hasMedia { favoriteButton }
        }
    }

    /// The track that's on, from the queue (nil until it has loaded).
    private var currentItem: MAItem? {
        queue.currentIndex.flatMap { queue.items.indices.contains($0) ? queue.items[$0].item : nil }
    }

    /// Filled when the track is a favourite; tap adds / removes it. Without MA's own API it can only add.
    private var favoriteButton: some View {
        let m = store.music!
        let item = currentItem
        let on = m.isFavorite(item)
        return Button { m.setFavorite(!on, item: item) } label: {
            Image(systemName: on ? "heart.fill" : "heart").font(.title2).foregroundStyle(.pink)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(on && !m.canUnfavorite)
        .animation(.snappy(duration: 0.2), value: on)
        .accessibilityLabel(on ? String(localized: "Remove from favorites") : String(localized: "Add to favorites"))
    }

    /// The playing track's artist(s) from the queue; one opens straight away, several from a menu.
    @ViewBuilder private func artistLine(_ name: String) -> some View {
        let artists = currentItem?.artists ?? []
        let label = Text(name).font(.body).foregroundStyle(Theme.accent).lineLimit(1)
        if let open = openArtist, artists.count == 1 {
            Button { open(artists[0]) } label: { label }.buttonStyle(.plain)
        } else if let open = openArtist, artists.count > 1 {
            Menu { ForEach(artists) { a in Button(a.name) { open(a) } } } label: { label }
        } else {
            label
        }
    }

    @ViewBuilder private func progress(_ p: EntityModel) -> some View {
        if let duration = p.attributes["media_duration"]?.double, duration > 0 {
            SeekBar(player: p, duration: duration).id(p.id)
        }
    }

    /// While Music Assistant is slow to answer any control (seek, volume, skip…): the circle stays, a spinner instead
    /// of the glyph – the one place that shows it.
    private func playPause(_ p: EntityModel) -> some View {
        let pending = store.music.pending(in: store.slow)
        return Image(systemName: pending ? "circle.fill" : p.state == "playing" ? "pause.circle.fill" : "play.circle.fill")
            .font(.system(size: 64)).contentTransition(.symbolEffect(.replace))
            .overlay {
                if pending { PendingSpinner(size: .large).tint(Color(.systemBackground)).foregroundStyle(Color(.systemBackground)) }
            }
            .animation(.easeInOut(duration: 0.2), value: pending)
    }

    private func transport(_ p: EntityModel) -> some View {
        let shuffle = p.attributes["shuffle"]?.bool ?? false
        let repeatMode = p.attributes["repeat"]?.string ?? "off"
        return HStack {
            Button { store.music.control("shuffle_set", data: ["shuffle": .bool(!shuffle)], on: p.id) } label: {
                Image(systemName: "shuffle").font(.title3).foregroundStyle(shuffle ? Theme.accent : .secondary)
            }
            Spacer()
            Button { store.music.control("media_previous_track", on: p.id) } label: {
                Image(systemName: "backward.fill").font(.title)
            }
            Spacer()
            Button { Actions.haptic(); store.music.control("media_play_pause", on: p.id) } label: { playPause(p) }
            Spacer()
            Button { store.music.control("media_next_track", on: p.id) } label: {
                Image(systemName: "forward.fill").font(.title)
            }
            Spacer()
            Button {
                let next = ["off": "all", "all": "one"][repeatMode] ?? "off"
                store.music.control("repeat_set", data: ["repeat": .string(next)], on: p.id)
            } label: {
                Image(systemName: repeatMode == "one" ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(repeatMode == "off" ? .secondary : Theme.accent)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .disabled(p.isUnavailable)
    }

    @ViewBuilder private var queueSection: some View {
        let upcoming = Array(queue.items.dropFirst((queue.currentIndex ?? 0) + 1))
        if !upcoming.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                MusicSectionHeader(title: String(localized: "Up next")) {
                    if queue.total > 0 { Text("\(queue.total) tracks in queue").foregroundStyle(.secondary) }
                }
                .padding(.bottom, 4)
                ForEach(upcoming.prefix(30)) { q in
                    HStack(spacing: 12) {
                        Artwork(url: q.imageURL, size: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(q.item?.name ?? q.name).font(Typo.tileName).lineLimit(1)
                            if let s = q.item?.subtitle { Text(s).font(Typo.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer()
                        if let d = q.duration { Text(MediaClock.format(d)).font(Typo.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    }
                    .padding(.vertical, 5)
                }
            }
        }
    }
}

/// Progress + seek, a view of its own: dragging re-renders only the bar, not the whole sheet. The value it shows and
/// the one it stores are the same clamped number: a getter clamping what the setter stored could let the Slider write a
/// different value back on every update – the likely cause of the sheet locking up in layout (watchdog kill, build 26).
/// After letting go the dragged position stays until HA reports the new one (or 3 s); a new drag cancels that.
struct SeekBar: View {
    let player: EntityModel
    let duration: Double
    @Environment(HAStore.self) private var store
    @State private var held: Double?
    @State private var editing = false
    @State private var release: Task<Void, Never>?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let pos = Self.clamp(held ?? MediaClock.position(player, at: ctx.date) ?? 0, duration)
            VStack(spacing: 2) {
                Slider(value: Binding(get: { pos }, set: { v in
                    let v = Self.clamp(v, duration)
                    if held.map({ abs($0 - v) >= 0.01 }) ?? true { held = v }
                }), in: 0...duration) { isEditing in
                    editing = isEditing
                    release?.cancel()
                    if !isEditing, let v = held {
                        store.music.control("media_seek", data: ["seek_position": .number(v.rounded())], on: player.id)
                        release = Task {
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                            if !Task.isCancelled { held = nil }
                        }
                    }
                }
                .tint(.primary.opacity(0.8))
                HStack {
                    Text(MediaClock.format(pos))
                    Spacer()
                    Text(verbatim: "-" + MediaClock.format(duration - pos))
                }
                .font(Typo.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .onChange(of: player.attributes["media_position_updated_at"]?.string) {
            guard !editing, held != nil else { return }
            release?.cancel(); held = nil
        }
        .onDisappear { release?.cancel() }
    }

    static func clamp(_ v: Double, _ duration: Double) -> Double {
        v.isFinite ? min(max(v, 0), duration) : 0
    }
}

/// Volume: the dashboard's slider (drag, tap → +/-) + mute.
struct VolumeRow: View {
    let entity: EntityModel
    @Environment(HAStore.self) private var store
    @State private var model = SliderModel()

    /// The dashboard's volume slider, sent as a music control (spinner while slow).
    private static let spec = SliderSpec(read: { $0.attributes["volume_level"]?.double ?? 0 }, step: 0.02) { store, e, v in
        store.music.control("volume_set", data: ["volume_level": .number((v * 100).rounded() / 100)], on: e.id)
    }

    var body: some View {
        if entity.attributes["volume_level"]?.double != nil {
            let muted = entity.attributes["is_volume_muted"]?.bool ?? false
            HStack(spacing: 10) {
                Button {
                    store.music.control("volume_mute", data: ["is_volume_muted": .bool(!muted)], on: entity.id)
                } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(muted ? .orange : .secondary)
                        .frame(width: 28, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(muted ? String(localized: "Unmute") : String(localized: "Mute"))
                FeatureSlider(entity: entity, spec: Self.spec, color: Theme.accent, model: model)
            }
        }
    }
}

/// The player's volume; for a group one slider for all of them (keeps their balance), opened up → one per speaker.
struct PlayerVolume: View {
    let player: EntityModel
    @Environment(HAStore.self) private var store
    @State private var expanded: Bool
    @State private var model = SliderModel()

    init(player: EntityModel, expanded: Bool = false) {
        self.player = player
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        let members = store.music.groupMembers(of: player)
        if members.count < 2 {
            VolumeRow(entity: player)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    muteAll(members)
                    FeatureSlider(entity: player, spec: Self.groupSpec(members), color: Theme.accent, model: model)
                    Button { withAnimation(.snappy(duration: 0.25)) { expanded.toggle() } } label: {
                        Image(systemName: "chevron.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .frame(width: 28, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? String(localized: "Hide speakers") : String(localized: "Show speakers"))
                }
                if expanded {
                    ForEach(members) { m in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(m.name).font(Typo.caption).foregroundStyle(.secondary).padding(.leading, 38)
                            VolumeRow(entity: m)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    /// Mutes all when any of them plays out loud, else unmutes all.
    private func muteAll(_ members: [EntityModel]) -> some View {
        let muted = members.allSatisfy { $0.attributes["is_volume_muted"]?.bool ?? false }
        return Button {
            for m in members {
                store.music.control("volume_mute", data: ["is_volume_muted": .bool(!muted)], on: m.id)
            }
        } label: {
            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .foregroundStyle(muted ? .orange : .secondary)
                .frame(width: 28, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(muted ? String(localized: "Unmute") : String(localized: "Mute"))
    }

    /// Shows the average; moving it scales every speaker by the same factor (all at the average when it was 0).
    private static func groupSpec(_ members: [EntityModel]) -> SliderSpec {
        let volumes = { members.map { $0.attributes["volume_level"]?.double ?? 0 } }
        let average = { let v = volumes(); return v.reduce(0, +) / Double(max(v.count, 1)) }
        return SliderSpec(read: { _ in average() }, step: 0.02) { store, _, value in
            let avg = average()
            for (m, old) in zip(members, volumes()) {
                let v = avg > 0.005 ? min(1, old * value / avg) : value
                store.music.control("volume_set", data: ["volume_level": .number((v * 100).rounded() / 100)], on: m.id)
            }
        }
    }
}

extension SliderSpec {
    init(read: @escaping (EntityModel) -> Double, step: Double, write: @escaping @MainActor (HAStore, EntityModel, Double) -> Void) {
        self.read = read
        self.write = write
        self.step = step
    }
}
