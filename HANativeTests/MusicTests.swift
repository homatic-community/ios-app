import Foundation
import Testing
@testable import HANative

@Suite struct MAItemTests {
    let noImage: (String?) -> URL? = { $0.flatMap(URL.init(string:)) }

    @Test func mediaTypes() {
        #expect(MAMediaType.radio.resultKey == "radio" && MAMediaType.radio.apiPlural == "radios")
        #expect(MAMediaType.track.resultKey == "tracks" && MAMediaType.album.apiPlural == "albums")
        #expect(MAMediaType.album.expands && !MAMediaType.track.expands && !MAMediaType.radio.expands)
    }

    @Test func providerNames() {
        #expect(MAItem.providerName("tidal") == "Tidal")
        #expect(MAItem.providerName("ytmusic") == "YouTube Music")
        #expect(MAItem.providerName("filesystem_smb") == String(localized: "File"))
        #expect(MAItem.providerName("some_new_thing") == "Some New Thing")
    }

    @Test func fromMA() {
        let j: JSON = ["uri": "tidal://track/123", "media_type": "track", "name": "Dal", "version": "Remastered",
                       "artists": [["name": "A"], ["name": "B"]], "album": ["name": "Lemez", "image": "https://img/x.jpg"],
                       "favorite": true, "duration": 200,
                       "provider_mappings": [
                           ["provider_instance": "tidal--1", "item_id": "123", "audio_format": ["content_type": "flac", "sample_rate": 44100, "bit_depth": 16]],
                           ["provider_instance": "qobuz--1", "item_id": "9", "audio_format": ["content_type": "flac", "sample_rate": 96000, "bit_depth": 24]],
                           ["provider_instance": "x--1", "item_id": "7", "available": false,
                            "audio_format": ["content_type": "flac", "sample_rate": 192000, "bit_depth": 24]],
                       ]]
        let i = MAItem(ma: j, image: noImage)!
        #expect(i.name == "Dal (Remastered)")
        #expect(i.subtitle == "A, B · Lemez")
        #expect(i.imageURL?.absoluteString == "https://img/x.jpg") // album's picture
        #expect(i.favorite && i.duration == 200 && i.canPlay && !i.canExpand)
        #expect(i.quality?.label == "FLAC 24/96") // best available mapping
        #expect(i.mappings.count == 3)
        #expect(i.ref! == ("tidal", "123"))
        #expect(i.mediaType == .track)
        #expect(MAItem(ma: ["name": "x"], image: noImage) == nil)
    }

    @Test func artistsToOpen() {
        let t = MAItem(ma: ["uri": "tidal://track/1", "media_type": "track", "name": "Looped",
                            "artists": [["uri": "tidal://artist/7", "media_type": "artist", "name": "Kiasmos"], ["name": "No uri"]]],
                       image: noImage)!
        #expect(t.artists.map(\.uri) == ["tidal://artist/7"])
        #expect(t.artists.first?.canExpand == true)
    }

    @Test func foldersAndAlbums() {
        let folder = MAItem(ma: ["uri": "tidal://folder/mixes", "media_type": "folder", "name": "Mixek", "path": "tidal://recommendations/mixes"],
                            image: noImage)!
        #expect(folder.canExpand && !folder.canPlay && folder.path == "tidal://recommendations/mixes")
        let album = MAItem(ma: ["uri": "spotify://album/1", "media_type": "album", "name": "L", "artists": [["name": "Előadó"]]], image: noImage)!
        #expect(album.subtitle == "Előadó" && album.canExpand)
        let playlist = MAItem(ma: ["uri": "spotify://playlist/1", "media_type": "playlist", "name": "P", "owner": "Bence"], image: noImage)!
        #expect(playlist.subtitle == "Bence")
    }

    @Test func fromBrowse() {
        let t = MAItem(browse: ["media_content_id": "library://track/5", "media_class": "track", "title": "Előadó - Cím",
                                "thumbnail": "https://t", "can_play": true], image: noImage)!
        #expect(t.name == "Cím" && t.subtitle == "Előadó" && t.canPlay && !t.canExpand)
        let d = MAItem(browse: ["media_content_id": "x", "title": "A - B"], image: noImage)!
        #expect(d.type == "directory" && d.name == "A - B" && d.subtitle == nil)
        #expect(MAItem(browse: ["title": "x"], image: noImage) == nil)
    }

    @Test func imagePaths() {
        #expect(MAItem.imagePath(["image": "https://a"]) == "https://a")
        #expect(MAItem.imagePath(["image": ["path": "https://b", "remotely_accessible": true]]) == "https://b")
        #expect(MAItem.imagePath(["image": ["path": "/local/c", "remotely_accessible": false]]) == nil)
        #expect(MAItem.imagePath(["metadata": ["images": [["type": "fanart", "path": "f"], ["type": "thumb", "path": "t"]]]]) == "t")
        #expect(MAItem.imagePath(["metadata": ["images": [["type": "fanart", "path": "f"]]]]) == "f")
        #expect(MAItem.imagePath([:]) == nil)
    }

    @Test func refAndEquality() {
        let a = MAItem(uri: "library://album/3", type: "album", name: "X", subtitle: nil, imageURL: nil)
        #expect(a.ref! == ("library", "3"))
        #expect(MAItem(uri: "nope", type: "track", name: "", subtitle: nil, imageURL: nil).ref == nil)
        #expect(a == MAItem(uri: "library://album/3", type: "album", name: "X", subtitle: "más", imageURL: nil))
        #expect(a != MAItem(uri: "library://album/3", type: "album", name: "Y", subtitle: nil, imageURL: nil))
    }
}

@Suite struct MAQualityTests {
    func q(_ c: String, _ rate: Int = 0, _ depth: Int = 0, _ br: Int = 0) -> MAQuality {
        MAQuality(["content_type": .string(c), "sample_rate": .number(Double(rate)), "bit_depth": .number(Double(depth)),
                   "bit_rate": .number(Double(br))])!
    }

    @Test func labels() {
        #expect(q("flac", 96000, 24).label == "FLAC 24/96")
        #expect(q("flac", 44100, 16).label == "FLAC 16/44.1")
        #expect(q("ogg", 44100, 0, 320).label == "OGG 320")
        #expect(q("mp3").label == "MP3")
        #expect(q("pcm_s16le", 48000, 16).isLossless)
    }

    @Test func hiRes() {
        #expect(q("flac", 96000, 24).isHiRes)
        #expect(!q("flac", 48000, 24).isHiRes)
        #expect(!q("aac", 96000, 0, 256).isHiRes)
    }

    @Test func ordering() {
        #expect(q("ogg", 44100, 0, 320) < q("flac", 44100, 16))
        #expect(q("flac", 44100, 16) < q("flac", 96000, 24))
        #expect(q("mp3", 0, 0, 128) < q("mp3", 0, 0, 320))
    }

    @Test func invalid() {
        #expect(MAQuality(nil) == nil)
        #expect(MAQuality(["content_type": "?"]) == nil)
        #expect(MAQuality(["sample_rate": 1]) == nil)
    }
}

/// `MusicModel` on an offline store; `preset` keeps it off the real music settings.
@MainActor
@Suite struct MusicModelTests {
    static let grouping = 524_288

    func store(_ states: [String: JSON], ma: MockBackend.MusicAssistantMock? = nil) async -> (HAStore, MockBackend) {
        let mock = MockBackend(states: states)
        mock.musicAssistant = ma
        let s = await connectedStore(mock)
        s.musicPlayers = states.keys.filter { $0.hasPrefix("media_player.") }.sorted()
        s.music.preset(selected: "", hidden: [])
        return (s, mock)
    }

    func player(_ name: String, _ st: String = "idle", members: [String] = [], grouping: Bool = true) -> JSON {
        var a: [String: JSON] = ["friendly_name": .string(name), "supported_features": .number(Double(grouping ? Self.grouping : 0))]
        if !members.isEmpty { a["group_members"] = .array(members.map { .string($0) }) }
        return state(st, a)
    }

    @Test func groupsLeaderFirst() async {
        let (s, _) = await store([
            "media_player.nappali": player("Nappali", "playing", members: ["media_player.nappali", "media_player.konyha"]),
            "media_player.konyha": player("Konyha", "playing", members: ["media_player.nappali", "media_player.konyha"]),
            "media_player.halo": player("Háló"),
        ])
        let m = s.music!
        let nappali = s.entity("media_player.nappali"), konyha = s.entity("media_player.konyha")
        #expect(m.leader(of: konyha) === nappali)
        #expect(m.leader(of: nappali) === nappali)
        #expect(m.groupMembers(of: nappali).map(\.id) == ["media_player.nappali", "media_player.konyha"])
        #expect(m.groupMembers(of: konyha).map(\.id) == ["media_player.konyha"]) // not a leader
        #expect(m.displayName(nappali) == "Nappali + Konyha")
        #expect(m.displayName(s.entity("media_player.halo")) == "Háló")
        // members are not separate entries in the picker
        #expect(m.players.map(\.id) == ["media_player.halo", "media_player.nappali"])
        #expect(m.player?.id == "media_player.nappali") // the playing one
    }

    @Test func membersListedOnTheLeaderOnly() async {
        let (s, _) = await store([
            "media_player.a": player("A", members: ["media_player.a", "media_player.b", "media_player.c"]),
            "media_player.b": player("B"), "media_player.c": player("C"),
        ])
        #expect(s.music.leader(of: s.entity("media_player.b")).id == "media_player.a")
        #expect(s.music.displayName(s.entity("media_player.a")) == "A + 2")
    }

    @Test func unavailableMembersAreLeftOut() async {
        let (s, _) = await store([
            "media_player.a": player("A", members: ["media_player.a", "media_player.b"]),
            "media_player.b": player("B", "unavailable"),
        ])
        #expect(s.music.displayName(s.entity("media_player.a")) == "A")
        #expect(s.music.players.map(\.id) == ["media_player.a"])
    }

    @Test func selectedPlayerWinsAndFollowsItsGroup() async {
        let (s, _) = await store([
            "media_player.a": player("A", "playing"),
            "media_player.b": player("B", members: ["media_player.c", "media_player.b"]),
            "media_player.c": player("C", members: ["media_player.c", "media_player.b"]),
        ])
        s.music.preset(selected: "media_player.b", hidden: [])
        #expect(s.music.player?.id == "media_player.c")
        s.music.preset(selected: "media_player.gone", hidden: [])
        #expect(s.music.player?.id == "media_player.a")
    }

    @Test func groupingWithoutMAUsesTheHAFeature() async {
        let (s, _) = await store(["media_player.a": player("A"), "media_player.b": player("B"),
                                  "media_player.tv": player("TV", grouping: false)])
        let m = s.music!
        let a = s.entity("media_player.a"), b = s.entity("media_player.b"), tv = s.entity("media_player.tv")
        #expect(m.supportsGrouping(a) && !m.supportsGrouping(tv))
        #expect(m.canGroup(a, with: b))
        #expect(!m.canGroup(a, with: a))
        #expect(!m.canGroup(a, with: tv))
        #expect(m.groupableSpeakers.map(\.id) == ["media_player.a", "media_player.b"])
        withExtendedLifetime(s) {}
    }

    @Test func groupingWithMAFollowsCanGroupWith() async {
        let ma = MockBackend.MusicAssistantMock(
            players: [["player_id": "p-a", "provider": "sonos", "can_group_with": ["p-b"]],
                      ["player_id": "p-b", "provider": "sonos", "can_group_with": ["p-a"]],
                      ["player_id": "p-c", "provider": "cast", "can_group_with": []],
                      ["player_id": "p-g", "provider": "ugp", "type": "group"]],
            entityPlayerIDs: ["media_player.a": "p-a", "media_player.b": "p-b", "media_player.c": "p-c", "media_player.g": "p-g"])
        let (s, _) = await store(["media_player.a": player("A"), "media_player.b": player("B"), "media_player.c": player("C"),
                                  "media_player.g": player("Csoport")], ma: ma)
        await s.music.refreshPlayers()
        let m = s.music!
        #expect(m.canGroup(s.entity("media_player.a"), with: s.entity("media_player.b")))
        #expect(!m.canGroup(s.entity("media_player.a"), with: s.entity("media_player.c")))
        #expect(!m.canGroup(s.entity("media_player.c"), with: s.entity("media_player.a")))
        // group players are no speakers
        #expect(m.speakers.map(\.id) == ["media_player.a", "media_player.b", "media_player.c"])
        withExtendedLifetime(s) {}
    }

    @Test func hiddenMAPlayers() async {
        let ma = MockBackend.MusicAssistantMock(
            players: [["player_id": "p-a"], ["player_id": "p-b", "hide_player_in_ui": ["always"]], ["player_id": "p-c", "enabled": false],
                      ["player_id": "p-d", "hide_player_in_ui": ["when_group_active"], "active_group": "p-g"]],
            entityPlayerIDs: ["media_player.a": "p-a", "media_player.b": "p-b", "media_player.c": "p-c", "media_player.d": "p-d"])
        let (s, _) = await store(["media_player.a": player("A"), "media_player.b": player("B"), "media_player.c": player("C"),
                                  "media_player.d": player("D"), "media_player.x": player("Not MA")], ma: ma)
        await s.music.refreshPlayers()
        #expect(s.music.players.map(\.id) == ["media_player.a"])
    }

    @Test func joinAndUnjoin() async {
        let (s, mock) = await store(["media_player.a": player("A"), "media_player.b": player("B")])
        s.music.join(s.entity("media_player.b"), to: s.entity("media_player.a"))
        #expect(await waitUntil { s.music.leader(of: s.entity("media_player.b")).id == "media_player.a" })
        #expect(mock.calls.first == "media_player.join media_player.a group_members=media_player.b")
        s.music.unjoin(s.entity("media_player.b"))
        #expect(await waitUntil { s.music.leader(of: s.entity("media_player.b")).id == "media_player.b" })
        #expect(mock.calls.last == "media_player.unjoin media_player.b")
        // join / unjoin re-read MA's players 1.5 s later through the (unowned) store: keep it alive until then
        try? await Task.sleep(nanoseconds: 1_700_000_000)
        withExtendedLifetime(s) {}
    }

    @Test func playSendsPlayMedia() async {
        let (s, mock) = await store(["media_player.a": player("A", "playing")])
        let track = MAItem(uri: "tidal://track/1", type: "track", name: "T", subtitle: nil, imageURL: nil)
        s.music.play(track, enqueue: .next, radio: true, shuffle: false, startItem: "x")
        #expect(await waitUntil { !mock.calls.isEmpty })
        #expect(mock.calls == ["music_assistant.play_media media_player.a enqueue=next media_id=tidal://track/1 media_type=track radio_mode=true shuffle=false start_item=x"])
    }

    @Test func playWithoutPlayerDoesNothing() async {
        let (s, mock) = await store([:])
        s.music.play(MAItem(uri: "x://track/1", type: "track", name: "", subtitle: nil, imageURL: nil))
        s.music.control("media_pause")
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(mock.calls.isEmpty)
        #expect(s.music.player == nil)
    }

    @Test func libraryItemPlaysFromAShownSource() async {
        let (s, mock) = await store(["media_player.a": player("A")], ma: MockBackend.MusicAssistantMock(
            providers: [["type": "music", "instance_id": "spotify--bence", "domain": "spotify", "name": "Bence Spotify"],
                        ["type": "music", "instance_id": "spotify--anna", "domain": "spotify", "name": "Anna Spotify"]]))
        await s.music.refreshPlayers()
        s.music.preset(selected: "", hidden: ["spotify--bence"])
        var item = MAItem(uri: "library://album/5", type: "album", name: "A", subtitle: nil, imageURL: nil)
        item.mappings = [("spotify--bence", "i1"), ("spotify--anna", "l1")]
        s.music.play(item)
        #expect(await waitUntil { !mock.calls.isEmpty })
        #expect(mock.calls.first?.contains("media_id=spotify--anna://album/l1") == true)
    }

    @Test func sources() async {
        let (s, _) = await store([:], ma: MockBackend.MusicAssistantMock(
            providers: [["type": "music", "instance_id": "spotify--bence", "domain": "spotify", "name": "Bence Spotify"],
                        ["type": "music", "instance_id": "spotify--anna", "domain": "spotify", "name": ""],
                        ["type": "music", "instance_id": "tidal--x", "domain": "tidal", "name": "Tidal"],
                        ["type": "player", "instance_id": "sonos--1", "domain": "sonos", "name": "Sonos"]]))
        await s.music.refreshPlayers()
        let m = s.music!
        #expect(m.providers.map(\.id) == ["spotify--bence", "spotify--anna", "tidal--x"])
        #expect(m.providerName("spotify--bence") == "Bence Spotify")
        #expect(m.providerName("spotify--anna") == "Spotify") // no name in MA: the domain's
        #expect(m.providerName("deezer--q") == "Deezer")
        var lib = MAItem(uri: "library://track/1", type: "track", name: "", subtitle: nil, imageURL: nil)
        lib.mappings = [("spotify--bence", "1"), ("tidal--x", "2"), ("spotify--bence", "3")]
        #expect(m.sourceLabel(lib) == "\(String(localized: "Library")) · Bence Spotify · Tidal")
        #expect(m.sourceLabel(MAItem(uri: "tidal--x://track/1", type: "track", name: "", subtitle: nil, imageURL: nil)) == "Tidal")
        #expect(m.sourceLabel(MAItem(uri: "plain", type: "track", name: "", subtitle: nil, imageURL: nil)) == nil)

        #expect(m.isShown(provider: "spotify--bence"))
        m.preset(selected: "", hidden: ["spotify--bence"])
        #expect(!m.isShown(provider: "spotify--bence"))
        #expect(m.isShown(provider: "spotify")) // another instance of the domain is on
        m.preset(selected: "", hidden: ["spotify--bence", "spotify--anna"])
        #expect(!m.isShown(provider: "spotify"))
        #expect(m.isShown(provider: "unknown_domain"))
        withExtendedLifetime(s) {}
    }

    @Test func libraryAsksMAOnlyForShownSources() async throws {
        let mapping = { (p: String) -> JSON in ["provider_mappings": [["provider_instance": .string(p), "item_id": "1"]]] }
        func album(_ id: String, _ p: String) -> JSON {
            var o = mapping(p).object!
            o["uri"] = .string("library://album/\(id)"); o["media_type"] = "album"; o["name"] = .string(id)
            return .object(o)
        }
        let (s, _) = await store([:], ma: MockBackend.MusicAssistantMock(
            providers: [["type": "music", "instance_id": "a--1", "domain": "a"], ["type": "music", "instance_id": "b--1", "domain": "b"]],
            library: ["albums": [album("x", "a--1"), album("y", "b--1")]]))
        #expect(try await s.music.library(.album).map(\.name) == ["x", "y"])
        s.music.preset(selected: "", hidden: ["a--1"])
        #expect(try await s.music.library(.album).map(\.name) == ["y"])
    }

    @Test func imageURLs() async {
        let (s, _) = await store([:])
        #expect(s.music.image("https://x/y.jpg")?.absoluteString == "https://x/y.jpg")
        #expect(s.music.image(nil) == nil && s.music.image("") == nil && s.music.image("relative") == nil)
        #expect(s.music.image("/api/media_player_proxy/x") != nil) // via the connection (offline: placeholder)
    }
}

/// `rememberSearch` writes the app's defaults (test simulator only); emptied afterwards.
@MainActor
@Suite(.serialized) struct MusicRecentSearchTests {
    @Test func recentSearches() async {
        let s = await connectedStore(MockBackend())
        let m = s.music!
        m.clearRecentSearches()
        defer { m.clearRecentSearches() }
        m.rememberSearch("  Queen ")
        m.rememberSearch("abba")
        m.rememberSearch("QUEEN")
        m.rememberSearch("   ")
        #expect(m.recentSearches == ["QUEEN", "abba"])
        for i in 0..<12 { m.rememberSearch("q\(i)") }
        #expect(m.recentSearches.count == 10 && m.recentSearches.first == "q11")
        withExtendedLifetime(s) {}
    }
}

@Suite struct SeekBarTests {
    @Test func clampsToTheTrack() {
        #expect(SeekBar.clamp(84, 369) == 84)
        #expect(SeekBar.clamp(400, 369) == 369)
        #expect(SeekBar.clamp(-3, 369) == 0)
        #expect(SeekBar.clamp(.nan, 369) == 0 && SeekBar.clamp(.infinity, 369) == 0)
    }
}

@Suite struct MusicPendingTests {
    @Test func keysPerPlayerAndService() {
        #expect(MusicModel.pendingKey("media_play_pause", "media_player.a") == "music:media_play_pause:media_player.a")
        #expect(MusicModel.pendingKey("volume_mute", "media_player.a") == MusicModel.pendingKey("volume_set", "media_player.a"))
        #expect(MusicModel.pendingKey("media_seek", "media_player.a") != MusicModel.pendingKey("media_seek", "media_player.b"))
    }

    @Test @MainActor func slowControlSpinsUntilItEnds() async {
        let mock = MockBackend(states: ["media_player.a": st("playing", ["friendly_name": "A"])])
        mock.serviceBehavior = .delay(ms: 1000)
        let store = await connectedStore(mock)
        let key = MusicModel.pendingKey("media_play_pause", "media_player.a")
        store.music.control("media_play_pause", on: "media_player.a")
        #expect(!store.slow.contains(key)) // under 300 ms
        #expect(await waitUntil { store.slow.contains(key) })
        #expect(store.music.pending(in: store.slow))
        #expect(await waitUntil { store.slow.isEmpty })
        #expect(store.toast == nil)
    }
}

@Suite struct FeatureSliderTests {
    /// HA reported 1.4 for an Arcam through MA: the fill must never be asked to outgrow the slider (build 27 layout loop).
    @Test func unitRange() {
        #expect(FeatureSlider.unit(0.34) == 0.34)
        #expect(FeatureSlider.unit(1.4) == 1 && FeatureSlider.unit(-0.2) == 0)
        #expect(FeatureSlider.unit(.nan) == 0 && FeatureSlider.unit(.infinity) == 0)
    }
}

@Suite @MainActor struct MusicFavoriteTests {
    private func lucky(favorite: Bool) -> MAItem {
        MAItem(ma: MusicMock.queue(favorite: favorite)[0]["media_item"]!, image: { _ in nil })!
    }

    private func musicStore(api: Bool = true) async -> HAStore {
        let mock = MockBackend(states: MusicMock.states(), registry: MusicMock.registry)
        if api { mock.musicAssistant = MusicMock.api }
        let store = await connectedStore(mock)
        store.music.preset(selected: "media_player.nappali", hidden: [])
        return store
    }

    @Test func heartShowsAtOnceAndSettlesOnTheQueue() async {
        let store = await musicStore()
        let m = store.music!
        let item = lucky(favorite: false)
        #expect(!m.isFavorite(item))
        m.setFavorite(true, item: item)
        #expect(m.isFavorite(item))
        #expect(await waitUntil { store.slow.isEmpty })
        #expect(store.toast == nil)
        // The reloaded queue says the same: what was set here goes, MA's word stays.
        m.settleFavorites(MAQueue(items: [.init(id: "q0", item: lucky(favorite: true), name: "", duration: nil, imageURL: nil)]))
        #expect(m.favoriteOverrides.isEmpty)
        #expect(m.isFavorite(lucky(favorite: true)))
        m.setFavorite(false, item: lucky(favorite: true))
        #expect(!m.isFavorite(lucky(favorite: true)))
    }

    @Test func failureTurnsTheHeartBack() async {
        let store = await musicStore(api: false) // the mock MA answers nothing: every command fails
        let m = store.music!
        let item = lucky(favorite: false)
        m.setFavorite(true, item: item)
        #expect(m.isFavorite(item))
        #expect(await waitUntil { store.toast != nil })
        #expect(!m.isFavorite(item))
    }
}
