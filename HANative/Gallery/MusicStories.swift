#if DEBUG
import SwiftUI

/// A music screen as a catalog case: what to show, which player is picked, which sources are switched off.
struct MusicStory {
    enum Screen {
        case home(query: String = "")
        case settings
        case sources
        case grouping
        case nowPlaying(volumeExpanded: Bool, expanded: Bool = true)
        /// Album / playlist page.
        case detail(MAItem)
    }

    let screen: Screen
    var selected = "media_player.nappali"
    var hidden: Set<String> = []
    var height: CGFloat = 844
    /// Answer `get_queue` with Get Lucky on; `favorite`: it's a favourite (filled heart).
    var queue: Bool = false
    var favorite = false
}

/// The screen of a music story, as the app shows it.
struct MusicStoryScreen: View {
    let screen: MusicStory.Screen
    @Environment(HAStore.self) private var store

    var body: some View {
        switch screen {
        case .home(let q): NavigationStack { MusicScreen(query: q) }
        case .settings: MusicSettingsSheet()
        // In the app the settings page has loaded the sources by the time this opens.
        case .sources: NavigationStack { MusicSourcesView() }.task { await store.music?.refreshPlayers() }
        case .grouping: NavigationStack { MusicGroupingView() }
        case .nowPlaying(let volumeExpanded, let expanded): NowPlayingSheet(expanded: expanded, volumeExpanded: volumeExpanded)
        case .detail(let item): NavigationStack { MusicDetail(item: item) }
        }
    }
}

/// Speakers, accounts and a small library behind the music stories (HA states + Music Assistant API answers).
@MainActor
enum MusicMock {
    static let speakers: [(entity: String, player: String, name: String)] = [
        ("media_player.nappali", "RINCON_N", "Nappali"), ("media_player.konyha", "RINCON_K", "Konyha"),
        ("media_player.terasz", "RINCON_T", "Terasz"), ("media_player.szauna", "RINCON_S", "Szauna"),
        ("media_player.furdo", "RINCON_F", "Fürdő"),
    ]
    /// Plays with MA but can't sync with the others – in the volume list, not in grouping.
    static let hifi = (entity: "media_player.hifi", player: "up_hifi", name: "Hifi")

    static let registry: [JSON] = (speakers.map(\.entity) + [hifi.entity]).map { ["ei": .string($0), "pl": "music_assistant", "di": .string("dev-" + $0)] }

    // MARK: States

    /// `groups`: leader first; `playing`: the one with music on.
    /// `position`: past the track's end too (a stale state) – the seek bar clamps it.
    /// `volume`: the playing speaker's level, above 1 too (Arcam via MA reported 1.4) – the slider clamps it.
    static func states(groups: [[String]] = [], playing: String = "media_player.nappali", paused: Bool = false,
                       position: Double = 84, volume: Double? = nil) -> [String: JSON] {
        var volumes: [String: Double] = ["media_player.nappali": 0.32, "media_player.konyha": 0.24, "media_player.terasz": 0.45,
                                         "media_player.szauna": 0.18, "media_player.furdo": 0.3, "media_player.hifi": 0.4]
        if let volume { volumes[playing] = volume }
        var out: [String: JSON] = [:]
        for (id, name) in speakers.map({ ($0.entity, $0.name) }) + [(hifi.entity, hifi.name)] {
            let group = groups.first { $0.contains(id) } ?? []
            let on = id == playing || group.first == playing
            var a: [String: JSON] = ["friendly_name": .string(name), "volume_level": .number(volumes[id] ?? 0.3), "is_volume_muted": false,
                                     "supported_features": id == hifi.entity ? 7_796_287 : 8_322_623,
                                     "group_members": .array(group.map { .string($0) })]
            if on {
                a["media_content_id"] = "tidal--bence://track/tidal--bence-lucky"
                a["media_title"] = "Get Lucky"
                a["media_artist"] = "Daft Punk"
                a["media_album_name"] = "Random Access Memories"
                a["media_duration"] = 369
                a["media_position"] = .number(position)
                a["shuffle"] = false
                a["repeat"] = "off"
            }
            out[id] = st(on ? (paused ? "paused" : "playing") : "idle", a)
        }
        return out
    }

    // MARK: Music Assistant API

    static let providers: [JSON] = [
        ["instance_id": "spotify--bence", "domain": "spotify", "name": "Bence Spotify", "type": "music"],
        ["instance_id": "spotify--anna", "domain": "spotify", "name": "Anna Spotify", "type": "music"],
        ["instance_id": "tidal--bence", "domain": "tidal", "name": "Bence Tidal", "type": "music"],
        ["instance_id": "sonos", "domain": "sonos", "name": "Sonos", "type": "player"],
    ]

    static var players: [JSON] {
        let ids = speakers.map(\.player)
        return speakers.map { s in
            ["player_id": .string(s.player), "provider": "sonos", "type": "player", "name": .string(s.name), "enabled": true,
             "hide_player_in_ui": ["when_unavailable", "when_synced"],
             "can_group_with": .array(ids.filter { $0 != s.player }.map { .string($0) })]
        } + [["player_id": .string(hifi.player), "provider": "universal_player", "type": "player", "name": .string(hifi.name),
              "enabled": true, "can_group_with": []]]
    }

    private static func format(_ source: String) -> JSON {
        source.hasPrefix("tidal") ? ["content_type": "flac", "sample_rate": 96000, "bit_depth": 24]
            : ["content_type": "ogg", "sample_rate": 44100, "bit_depth": 16, "bit_rate": 320]
    }

    /// A library item (`library://…`) in the given provider instances.
    static func item(_ type: String, _ id: String, _ name: String, artist: String? = nil, album: String? = nil, owner: String? = nil,
                     favorite: Bool = false, in sources: [String]) -> JSON {
        var o: [String: JSON] = ["uri": .string("library://\(type)/\(id)"), "media_type": .string(type), "name": .string(name),
                                 "favorite": .bool(favorite),
                                 "provider_mappings": .array(sources.map { ["provider_instance": .string($0), "item_id": .string("\($0)-\(id)"),
                                                                            "available": true, "audio_format": format($0)] })]
        if let artist { o["artists"] = [["name": .string(artist)]] }
        if let album { o["album"] = ["name": .string(album)] }
        if let owner { o["owner"] = .string(owner) }
        if type == "track" { o["duration"] = 245 }
        return .object(o)
    }

    /// An item straight from one provider (search results, mixes).
    static func providerItem(_ type: String, _ source: String, _ id: String, _ name: String, artist: String? = nil) -> JSON {
        var o: [String: JSON] = ["uri": .string("\(source)://\(type)/\(id)"), "media_type": .string(type), "name": .string(name),
                                 "provider_mappings": [["provider_instance": .string(source), "item_id": .string(id), "available": true,
                                                        "audio_format": format(source)]]]
        if let artist { o["artists"] = [["name": .string(artist)]] }
        return .object(o)
    }

    static let albums: [JSON] = [
        item("album", "ram", "Random Access Memories", artist: "Daft Punk", favorite: true, in: ["tidal--bence", "spotify--bence"]),
        item("album", "rumours", "Rumours", artist: "Fleetwood Mac", favorite: true, in: ["spotify--anna", "spotify--bence"]),
        item("album", "folklore", "folklore", artist: "Taylor Swift", favorite: true, in: ["spotify--anna"]),
        item("album", "kob", "Kind of Blue", artist: "Miles Davis", favorite: true, in: ["tidal--bence"]),
        item("album", "abbey", "Abbey Road", artist: "The Beatles", in: ["spotify--anna"]),
    ]

    static let playlists: [JSON] = [
        item("playlist", "liked-bence", "Liked Songs Bence", owner: "Bence", favorite: true, in: ["spotify--bence"]),
        item("playlist", "liked-anna", "Liked Songs Anna", owner: "Anna", favorite: true, in: ["spotify--anna"]),
        item("playlist", "esti", "Esti chill", owner: "Bence", favorite: true, in: ["tidal--bence"]),
    ]

    static let artists: [JSON] = [
        item("artist", "daft", "Daft Punk", favorite: true, in: ["tidal--bence", "spotify--bence"]),
        item("artist", "taylor", "Taylor Swift", favorite: true, in: ["spotify--anna"]),
    ]

    static let tracks: [JSON] = [
        item("track", "lucky", "Get Lucky", artist: "Daft Punk", album: "Random Access Memories", in: ["tidal--bence", "spotify--bence"]),
        item("track", "dreams", "Dreams", artist: "Fleetwood Mac", album: "Rumours", in: ["spotify--anna"]),
        item("track", "cardigan", "cardigan", artist: "Taylor Swift", album: "folklore", in: ["spotify--anna"]),
        item("track", "sowhat", "So What", artist: "Miles Davis", album: "Kind of Blue", in: ["tidal--bence"]),
    ]

    /// Random Access Memories, Get Lucky (what's on in the stories) eighth.
    static let ramTracks: [JSON] = ["Give Life Back to Music", "The Game of Love", "Giorgio by Moroder", "Within", "Instant Crush",
                                    "Lose Yourself to Dance", "Touch"].map {
        item("track", $0.lowercased().replacingOccurrences(of: " ", with: "-"), $0, artist: "Daft Punk", album: "Random Access Memories",
             in: ["tidal--bence"])
    } + [tracks[0]] + ["Beyond", "Motherboard"].map {
        item("track", $0.lowercased(), $0, artist: "Daft Punk", album: "Random Access Memories", in: ["tidal--bence"])
    }

    /// The player's queue: Get Lucky (what's on in the stories), then the album's last two tracks.
    static func queue(favorite: Bool) -> [JSON] {
        var lucky = tracks[0].object ?? [:]
        lucky["favorite"] = .bool(favorite)
        return ([.object(lucky)] + ramTracks.suffix(2)).enumerated().map { i, t in
            ["queue_item_id": .string("q\(i)"), "name": t["name"] ?? "", "duration": 245, "media_item": t]
        }
    }

    /// MA's monochrome provider logos (Inkscape SVGs, as `providers/icon` sends them).
    static let tidalIcon = "data:image/svg+xml;base64,PD94bWwgdmVyc2lvbj0iMS4wIiBlbmNvZGluZz0iVVRGLTgiIHN0YW5kYWxvbmU9Im5vIj8+PHN2ZyAgIHZpZXdCb3g9IjAgMCA1MS4yIDUxLjIiICAgZmlsbD0ibm9uZSIgICB2ZXJzaW9uPSIxLjEiICAgaWQ9InN2ZzQiICAgc29kaXBvZGk6ZG9jbmFtZT0iaWNvbl9tb25vY2hyb21lLnN2ZyIgICB3aWR0aD0iNTEyIiAgIGhlaWdodD0iNTEyIiAgIGlua3NjYXBlOnZlcnNpb249IjEuMy4yICgwOTFlMjBlLCAyMDIzLTExLTI1LCBjdXN0b20pIiAgIHhtbG5zOmlua3NjYXBlPSJodHRwOi8vd3d3Lmlua3NjYXBlLm9yZy9uYW1lc3BhY2VzL2lua3NjYXBlIiAgIHhtbG5zOnNvZGlwb2RpPSJodHRwOi8vc29kaXBvZGkuc291cmNlZm9yZ2UubmV0L0RURC9zb2RpcG9kaS0wLmR0ZCIgICB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciICAgeG1sbnM6c3ZnPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyI+ICA8ZGVmcyAgICAgaWQ9ImRlZnM0IiAvPiAgPHNvZGlwb2RpOm5hbWVkdmlldyAgICAgaWQ9Im5hbWVkdmlldzQiICAgICBwYWdlY29sb3I9IiNmZmZmZmYiICAgICBib3JkZXJjb2xvcj0iIzAwMDAwMCIgICAgIGJvcmRlcm9wYWNpdHk9IjAuMjUiICAgICBpbmtzY2FwZTpzaG93cGFnZXNoYWRvdz0iMiIgICAgIGlua3NjYXBlOnBhZ2VvcGFjaXR5PSIwLjAiICAgICBpbmtzY2FwZTpwYWdlY2hlY2tlcmJvYXJkPSIwIiAgICAgaW5rc2NhcGU6ZGVza2NvbG9yPSIjZDFkMWQxIiAgICAgaW5rc2NhcGU6em9vbT0iMS43MzI0MjE5IiAgICAgaW5rc2NhcGU6Y3g9IjI1NiIgICAgIGlua3NjYXBlOmN5PSIyNTYiICAgICBpbmtzY2FwZTp3aW5kb3ctd2lkdGg9IjE5MjAiICAgICBpbmtzY2FwZTp3aW5kb3ctaGVpZ2h0PSIxMTI5IiAgICAgaW5rc2NhcGU6d2luZG93LXg9Ii04IiAgICAgaW5rc2NhcGU6d2luZG93LXk9Ii04IiAgICAgaW5rc2NhcGU6d2luZG93LW1heGltaXplZD0iMSIgICAgIGlua3NjYXBlOmN1cnJlbnQtbGF5ZXI9InN2ZzQiIC8+ICA8ZyAgICAgaWQ9Imc0IiAgICAgdHJhbnNmb3JtPSJtYXRyaXgoMi41NjEzOTgsMCwwLDIuNTYxMzk4LC01LjEyMjc5NTksLTcuNjQ5MDg3KSI+ICAgIDxwYXRoICAgICAgIGQ9Ik0gMiw5Ljc1IDUuMzMzMzMsNi41IDguNjY2NjcsOS43NSA1LjMzMzMzLDEzIFoiICAgICAgIGZpbGw9IiNmZmZmZmYiICAgICAgIGlkPSJwYXRoMSIgLz4gICAgPHBhdGggICAgICAgZD0iTSA4LjY2NjY3LDkuNzUgMTIsNi41IDE1LjMzMzMsOS43NSAxMiwxMyBaIiAgICAgICBmaWxsPSIjZmZmZmZmIiAgICAgICBpZD0icGF0aDIiIC8+ICAgIDxwYXRoICAgICAgIGQ9Ik0gMTUuMzMzMyw5Ljc1IDE4LjY2NjcsNi41IDIyLDkuNzUgMTguNjY2NywxMyBaIiAgICAgICBmaWxsPSIjZmZmZmZmIiAgICAgICBpZD0icGF0aDMiIC8+ICAgIDxwYXRoICAgICAgIGQ9Ik0gOC42NjY2NywxNi4yNSAxMiwxMyAxNS4zMzMzLDE2LjI1IDEyLDE5LjUgWiIgICAgICAgZmlsbD0iI2ZmZmZmZiIgICAgICAgaWQ9InBhdGg0IiAvPiAgPC9nPjwvc3ZnPg=="
    static let spotifyIcon = "data:image/svg+xml;base64,PD94bWwgdmVyc2lvbj0iMS4wIiBlbmNvZGluZz0iVVRGLTgiIHN0YW5kYWxvbmU9Im5vIj8+PHN2ZyAgIHZpZXdCb3g9IjAgMCA1MTIuMDAwMDIgNTExLjk5OTk4IiAgIHNoYXBlLXJlbmRlcmluZz0iZ2VvbWV0cmljUHJlY2lzaW9uIiAgIHRleHQtcmVuZGVyaW5nPSJnZW9tZXRyaWNQcmVjaXNpb24iICAgaW1hZ2UtcmVuZGVyaW5nPSJvcHRpbWl6ZVF1YWxpdHkiICAgZmlsbC1ydWxlPSJldmVub2RkIiAgIGNsaXAtcnVsZT0iZXZlbm9kZCIgICB2ZXJzaW9uPSIxLjEiICAgaWQ9InN2ZzEiICAgc29kaXBvZGk6ZG9jbmFtZT0iaWNvbl9tb25vY2hyb21lLnN2ZyIgICBpbmtzY2FwZTp2ZXJzaW9uPSIxLjMuMiAoMDkxZTIwZSwgMjAyMy0xMS0yNSwgY3VzdG9tKSIgICB3aWR0aD0iNTEyIiAgIGhlaWdodD0iNTEyIiAgIHhtbG5zOmlua3NjYXBlPSJodHRwOi8vd3d3Lmlua3NjYXBlLm9yZy9uYW1lc3BhY2VzL2lua3NjYXBlIiAgIHhtbG5zOnNvZGlwb2RpPSJodHRwOi8vc29kaXBvZGkuc291cmNlZm9yZ2UubmV0L0RURC9zb2RpcG9kaS0wLmR0ZCIgICB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciICAgeG1sbnM6c3ZnPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyI+ICA8ZGVmcyAgICAgaWQ9ImRlZnMxIiAvPiAgPHNvZGlwb2RpOm5hbWVkdmlldyAgICAgaWQ9Im5hbWVkdmlldzEiICAgICBwYWdlY29sb3I9IiNmZmZmZmYiICAgICBib3JkZXJjb2xvcj0iIzAwMDAwMCIgICAgIGJvcmRlcm9wYWNpdHk9IjAuMjUiICAgICBpbmtzY2FwZTpzaG93cGFnZXNoYWRvdz0iMiIgICAgIGlua3NjYXBlOnBhZ2VvcGFjaXR5PSIwLjAiICAgICBpbmtzY2FwZTpwYWdlY2hlY2tlcmJvYXJkPSIwIiAgICAgaW5rc2NhcGU6ZGVza2NvbG9yPSIjZDFkMWQxIiAgICAgaW5rc2NhcGU6em9vbT0iMS43MzI0MjE5IiAgICAgaW5rc2NhcGU6Y3g9IjI1NiIgICAgIGlua3NjYXBlOmN5PSIyNTYiICAgICBpbmtzY2FwZTp3aW5kb3ctd2lkdGg9IjE5MjAiICAgICBpbmtzY2FwZTp3aW5kb3ctaGVpZ2h0PSIxMTI5IiAgICAgaW5rc2NhcGU6d2luZG93LXg9Ii04IiAgICAgaW5rc2NhcGU6d2luZG93LXk9Ii04IiAgICAgaW5rc2NhcGU6d2luZG93LW1heGltaXplZD0iMSIgICAgIGlua3NjYXBlOmN1cnJlbnQtbGF5ZXI9InN2ZzEiIC8+ICA8cGF0aCAgICAgZD0iTSAyNTYuMjMxOTYsLTAuMDA2MTU2NDggQyAxMTQuNzIxMzIsLTAuMDA2MTU2NDggMCwxMTQuNzExMzIgMCwyNTYuMjIxOTYgYyAwLDE0MS41MTQ0OCAxMTQuNzIxMzIsMjU2LjIyODExIDI1Ni4yMzE5NiwyNTYuMjI4MTEgMTQxLjUyNjAxLDAgMjU2LjIzNTc5LC0xMTQuNzA5NzkgMjU2LjIzNTc5LC0yNTYuMjI4MTEgQyA1MTIuNDY3NzUsMTE0LjcxOSAzOTcuNzU3OTcsMC4wMDUzNzQwNyAyNTYuMjI4MTEsMC4wMDUzNzQwNyBMIDI1Ni4yMzE5NiwtMC4wMSBaIE0gMzczLjczOTgyLDM2OS41NTE5MiBjIC00LjU4OTE1LDcuNTI1NjEgLTE0LjQ0MDA5LDkuOTE2MjggLTIxLjk2OTU0LDUuMjkyNTMgLTYwLjE1ODc0LC0zNi43NDc4OCAtMTM1Ljg5NTI2LC00NS4wNjkwOSAtMjI1LjA4Nzk0LC0yNC42OTA3NyAtOC41OTQxLDEuOTU2MzYgLTE3LjE2MTMxLC0zLjQyODQxIC0xOS4xMjE1LC0xMi4wMjYzNiAtMS45Njc4OCwtOC41OTc5NSAzLjM5NzY3LC0xNy4xNjUxNSAxMi4wMTQ4NCwtMTkuMTIxNSA5Ny42MDYxMywtMjIuMzAwMDkgMTgxLjMyOTQ5LC0xMi42OTg5OCAyNDguODcxNjIsMjguNTc2NTUgNy41Mjk0NSw0LjYxOTkxIDkuOTE2MjgsMTQuNDQwMSA1LjI5MjUyLDIxLjk2OTU1IHogbSAzMS4zNjMxMSwtNjkuNzY3NTQgYyAtNS43ODQ1LDkuMzk3NDEgLTE4LjA4Mzc1LDEyLjM2NDYxIC0yNy40NzczMSw2LjU4Mzk1IEMgMzA4Ljc0OTc5LDI2NC4wMzE5OCAyMDMuNzY0MSwyNTEuNzcxMTYgMTIyLjI5NjksMjc2LjUwNDIgYyAtMTAuNTY1ODQsMy4xOTAxMiAtMjEuNzIzNTcsLTIuNzYzNDkgLTI0LjkyOTA2NSwtMTMuMzEwMSAtMy4xODI0MzEsLTEwLjU2NTgzIDIuNzc1MDI1LC0yMS43MDA1IDEzLjMyMTYyNSwtMjQuOTEzNjkgOTMuMDU1NDIsLTI4LjIzNDQ4IDIwOC43NDE0NiwtMTQuNTU5MjQgMjg3LjgzNzIyLDM0LjA0NTg4IDkuMzkzNTUsNS43ODQ1IDEyLjM2MDc1LDE4LjA4Mzc2IDYuNTgwMDksMjcuNDY1NzkgdiAtMC4wMDQgeiBtIDIuNjk0MzEsLTcyLjY1MDE2IGMgLTgyLjU4NTY3LC00OS4wNTA5OCAtMjE4LjgzNDUzLC01My41NTk0MyAtMjk3LjY4MDQ2LC0yOS42Mjk2OCAtMTIuNjYwNTQ0LDMuODM5NjcgLTI2LjA1MTM2LC0zLjMwNTQzIC0yOS44ODcxOSwtMTUuOTY5ODIgLTMuODM1ODMxLC0xMi42NjgyNCAzLjMwNTQyNSwtMjYuMDQ3NTMgMTUuOTczNjYsLTI5Ljg5NDg4IDkwLjUxMSwtMjcuNDc3MzEgMjQwLjk3MzE5LC0yMi4xNjk0MiAzMzYuMDU0MTMsMzQuMjc2NDkgMTEuNDExNDEsNi43NjA3NSAxNS4xNDczMSwyMS40NjYwNSA4LjM4MjcxLDMyLjgzOTAxIC02LjczMzg0LDExLjM4ODM1IC0yMS40ODE0MiwxNS4xNDM0NyAtMzIuODMxMzIsOC4zNzg4OCB6IiAgICAgZmlsbD0iIzFlZDc2MCIgICAgIGZpbGwtcnVsZT0ibm9uemVybyIgICAgIGlkPSJwYXRoMSIgICAgIHN0eWxlPSJmaWxsOiNmZmZmZmY7ZmlsbC1vcGFjaXR5OjE7c3Ryb2tlLXdpZHRoOjAuMzg0MzUyIiAvPjwvc3ZnPg=="

    static var api: MockBackend.MusicAssistantMock {
        var ma = MockBackend.MusicAssistantMock()
        ma.providers = providers
        ma.players = players
        ma.entityPlayerIDs = Dictionary(uniqueKeysWithValues: (speakers.map { ($0.entity, $0.player) }) + [(hifi.entity, hifi.player)])
        ma.library = ["albums": albums, "playlists": playlists, "artists": artists, "tracks": tracks]
        ma.icons = ["tidal": tidalIcon, "spotify": spotifyIcon]
        ma.tracks = ["ram": ramTracks, "esti": [tracks[1], tracks[3], tracks[0], tracks[2]]]
        ma.recommendations = [["provider": "tidal--bence", "name": "Custom mixes", "media_type": "folder"],
                              ["provider": "recommendations", "name": "Random albums", "media_type": "folder"]]
        ma.browse = [
            "tidal--bence://recommendations": [["uri": "tidal--bence://folder/mixes", "media_type": "folder", "name": "Custom mixes",
                                               "path": "tidal--bence://recommendations/mixes"]],
            "tidal--bence://recommendations/mixes": [providerItem("playlist", "tidal--bence", "mix1", "My Mix 1"),
                                                    providerItem("playlist", "tidal--bence", "mix2", "My Daily Discovery"),
                                                    providerItem("playlist", "tidal--bence", "mix3", "My Mix 2"),
                                                    providerItem("playlist", "tidal--bence", "mix4", "My New Arrivals")],
            "recommendations://recent_tracks": tracks + [providerItem("track", "tidal--bence", "otmt", "One More Time", artist: "Daft Punk"),
                                                        providerItem("track", "spotify--anna", "gold", "Gold", artist: "Chet Faker")],
            "recommendations://random_albums": [albums[4], albums[3], albums[1]],
            "recommendations://most_played_tracks": tracks,
        ]
        ma.search = [
            "artists": [artists[0]],
            "albums": [providerItem("album", "tidal--bence", "disc", "Discovery", artist: "Daft Punk"),
                       providerItem("album", "spotify--anna", "disc", "Discovery", artist: "Daft Punk"), albums[0]],
            "tracks": [providerItem("track", "spotify--anna", "otmt", "One More Time", artist: "Daft Punk"),
                       providerItem("track", "tidal--bence", "otmt", "One More Time", artist: "Daft Punk"), tracks[0]],
            "playlists": [], "radio": [],
        ]
        return ma
    }

    // MARK: Stories

    private static func detailItem(_ j: JSON) -> MAItem { MAItem(ma: j, image: { _ in nil })! }

    static let pair = [["media_player.nappali", "media_player.konyha"]]
    static let four = [["media_player.nappali", "media_player.konyha", "media_player.terasz", "media_player.szauna"]]

    static let stories: [Story] = [
        Story(group: "Zene", title: "Főoldal", config: [:],
              variants: [.init(name: "egy hangszóró", states: states()), .init(name: "csoport", states: states(groups: pair))],
              kind: .music(MusicStory(screen: .home(), height: 2300))),
        Story(group: "Zene", title: "Főoldal – csak Anna Spotify", config: [:],
              variants: [.init(name: "alap", states: states())],
              kind: .music(MusicStory(screen: .home(), hidden: ["spotify--bence", "tidal--bence"], height: 1700))),
        Story(group: "Zene", title: "Album – most szól", config: [:],
              variants: [.init(name: "szól", states: states()), .init(name: "szünet", states: states(paused: true))],
              kind: .music(MusicStory(screen: .detail(detailItem(albums[0])), height: 1300))),
        Story(group: "Zene", title: "Lejátszási lista – most szól", config: [:],
              variants: [.init(name: "szól", states: states())],
              kind: .music(MusicStory(screen: .detail(detailItem(playlists[2]))))),
        Story(group: "Zene", title: "Keresés – fióknevek", config: [:],
              variants: [.init(name: "alap", states: states())],
              kind: .music(MusicStory(screen: .home(query: "Daft Punk")))),
        Story(group: "Zene", title: "Beállítások", config: [:],
              variants: [.init(name: "külön", states: states()), .init(name: "csoport", states: states(groups: pair))],
              kind: .music(MusicStory(screen: .settings, hidden: ["tidal--bence"], height: 844))),
        Story(group: "Zene", title: "Beállítások – források", config: [:],
              variants: [.init(name: "alap", states: states())],
              kind: .music(MusicStory(screen: .sources, hidden: ["tidal--bence"]))),
        Story(group: "Zene", title: "Beállítások – csoportosítás", config: [:],
              variants: [.init(name: "külön", states: states()), .init(name: "két hangszóró", states: states(groups: pair)),
                         .init(name: "négy hangszóró", states: states(groups: four))],
              kind: .music(MusicStory(screen: .grouping))),
        Story(group: "Zene", title: "Most szól", config: [:],
              variants: [.init(name: "egy hangszóró", states: states()), .init(name: "két hangszóró", states: states(groups: pair)),
                         .init(name: "négy hangszóró", states: states(groups: four)),
                         .init(name: "pozíció a szám végén túl", states: states(position: 400))],
              kind: .music(MusicStory(screen: .nowPlaying(volumeExpanded: false), height: 760))),
        // Half height (the sheet's first detent): no big cover, small one next to the title.
        Story(group: "Zene", title: "Most szól – félmagas", config: [:],
              variants: [.init(name: "alap", states: states()),
                         // TestFlight build 27 froze here: a frame sized from volume × measured width grew every pass.
                         .init(name: "hangerő 1 fölött", states: states(volume: 1.4))],
              kind: .music(MusicStory(screen: .nowPlaying(volumeExpanded: false, expanded: false), height: 420))),
        // The track is a favourite: filled heart (tap clears it through MA's API).
        Story(group: "Zene", title: "Most szól – kedvenc dal", config: [:],
              variants: [.init(name: "kedvenc", states: states())],
              kind: .music(MusicStory(screen: .nowPlaying(volumeExpanded: false, expanded: false), height: 640, queue: true, favorite: true))),
        Story(group: "Zene", title: "Most szól – hangerők lenyitva", config: [:],
              variants: [.init(name: "alap", states: states(groups: four))],
              kind: .music(MusicStory(screen: .nowPlaying(volumeExpanded: true), height: 900))),
        // Music Assistant slow to answer (here a speaker's volume): the spinner is on the play / pause button only.
        Story(group: "Zene", title: "Most szól – lassú Music Assistant", config: [:],
              variants: [.init(name: "alap", states: states(groups: pair))],
              kind: .music(MusicStory(screen: .nowPlaying(volumeExpanded: true), height: 900)))
            .with(behavior: .delay(ms: 1500), slow: [MusicModel.pendingKey("volume_set", "media_player.konyha")]),
    ]
}
#endif
