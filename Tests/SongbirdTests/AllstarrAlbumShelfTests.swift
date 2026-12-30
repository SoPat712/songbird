import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct AllstarrAlbumShelfTests {
    @Test func similarAlbumsKeepTheLimitWithinWhatTheServerAccepts() async throws {
        let server = AllstarrTestServer { _ in .init(body: #"{"albumId":"talk","albums":[]}"#) }
        let service = shelfService(server)
        _ = try await service.similarAlbums(to: "talk", limit: 50)
        #expect(try await service.similarAlbums(to: "talk", limit: 0).isEmpty)
        #expect(
            server.requests.map { $0.request.url?.path(percentEncoded: false) } == [
                "/jellyfin/allstarr/v1/albums/talk/similar"
            ])
        #expect(server.requests.first?.request.url?.query == "limit=24")
    }

    @Test func anAlbumsAppearancesComeFromTheAlbumRoute() async throws {
        let server = AllstarrTestServer { _ in
            .init(
                body: #"""
                    {"albumId":"talk","songCount":12,"appearances":[
                      {"kind":"mix","id":"mix_1","title":"Heavy Rotation","subtitle":null,"coverUrl":null,"matchedSongCount":3,"playlistId":"pl_1"}
                    ]}
                    """#)
        }
        let appearances = try await shelfService(server).albumAppearances(of: "talk")
        #expect(appearances.map(\.title) == ["Heavy Rotation"])
        #expect(
            server.requests.map { $0.request.url?.path(percentEncoded: false) } == [
                "/jellyfin/allstarr/v1/albums/talk/appearances"
            ])
        // A server that answers only the song route has no album shelf: the album isn't sent to the song route.
        let songOnly = shelfService(
            server, capabilities: .init(serverVersion: "2", apiVersion: 2, features: ["appearances": true]))
        #expect(try await songOnly.albumAppearances(of: "talk").isEmpty)
        #expect(server.requests.count == 1)
    }

    @Test func unknownItemsHaveNoAppearancesOrSuggestions() async throws {
        let server = AllstarrTestServer { _ in
            .init(status: 404, body: #"{"code":"not_found","error":"Unknown item."}"#)
        }
        let service = shelfService(server)
        #expect(try await service.appearances(of: "missing").isEmpty)
        #expect(try await service.similarAlbums(to: "missing").isEmpty)
        #expect(server.requests.count == 2)
    }

    @Test func shelvesAskAllstarrOnlyWhenItAdvertisesThem() async throws {
        let server = AllstarrTestServer { request in
            Issue.record("Servers without the capability must not be asked")
            return .init(body: "{}")
        }
        // Plain Jellyfin, a server with the client API off, one without these features, and one with them turned off.
        let others = AllstarrCapabilities(
            serverVersion: "1", apiVersion: 1, features: ["mixes": true, "lyricsSources": true])
        let services = [
            shelfService(server, isAllstarr: false),
            shelfService(server, capabilities: nil),
            shelfService(server, capabilities: others),
            shelfService(
                server,
                capabilities: .init(
                    serverVersion: "2", apiVersion: 2, features: ["appearances": false, "similarAlbums": false])),
        ]
        for service in services {
            #expect(try await service.appearances(of: "talk").isEmpty)
            #expect(try await service.similarAlbums(to: "talk").isEmpty)
        }
        #expect(server.requests.isEmpty)
        // Each feature gates only its own lookup.
        let appearancesOnly = AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: ["appearances": true])
        #expect(appearancesOnly.supports(.appearances) && !appearancesOnly.supports(.similarAlbums))
    }

    @Test func capabilitiesDecodeBothNewFeatures() throws {
        let json =
            #"{"serverVersion":"2","apiVersion":1,"features":{"mixes":true,"appearances":true,"similarAlbums":true}}"#
        let capabilities = try JSONDecoder().decode(AllstarrCapabilities.self, from: Data(json.utf8))
        #expect(capabilities.supports(.appearances) && capabilities.supports(.similarAlbums))
        let older = try JSONDecoder().decode(
            AllstarrCapabilities.self,
            from: Data(#"{"serverVersion":"1","apiVersion":1,"features":{"mixes":true}}"#.utf8))
        #expect(!older.supports(.appearances) && !older.supports(.similarAlbums))
    }
}

struct AlbumShelfMergeTests {
    @Test func withoutAllstarrFeaturedOnIsTheListenersPlaylistsUnchanged() {
        let playlists = [appearance("late", songs: 3), appearance("road", songs: 1)]
        #expect(AlbumFeature.merged([], playlists: playlists) == playlists.map(AlbumFeature.playlist))
    }

    @Test func featuredOnJoinsMixesSyncedPlaylistsAndJellyfinOnlyPlaylistsMostSongsFirst() {
        let allstarr = [
            mix("daily", songs: 4),
            synced("spotify-road", songs: 2),
            mix("rewind", songs: 1),
        ]
        // Songbird's own scan finds the synced playlist too, and a playlist made in Jellyfin that allstarr doesn't know.
        let playlists = [
            appearance("spotify-road", songs: 2, total: 120), appearance("made-here", songs: 2),
            appearance("gym", songs: 1),
        ]
        let merged = AlbumFeature.merged(allstarr, playlists: playlists)
        #expect(
            merged.map(\.id) == [
                "mix:daily", "playlist:spotify-road", "playlist:made-here", "mix:rewind", "playlist:gym",
            ])
        // The synced playlist opens with the length Songbird read for it.
        guard case .playlist(let road) = merged[1] else {
            Issue.record("Expected the synced playlist")
            return
        }
        #expect(road.playlist.songCount == 120 && road.songCount == 2)
    }

    @Test func aMixSavedIntoTheListenersAppsStaysAMix() {
        let allstarr = [mix("daily", songs: 3, playlistId: "daily-playlist")]
        let playlists = [appearance("daily-playlist", songs: 3), appearance("late", songs: 1)]
        #expect(AlbumFeature.merged(allstarr, playlists: playlists).map(\.id) == ["mix:daily", "playlist:late"])
    }

    @Test func aSyncedPlaylistSongbirdDidNotFindStillOpensAsAPlaylist() {
        let merged = AlbumFeature.merged([synced("tidal-run", songs: 5)], playlists: [])
        guard case .playlist(let run) = merged.first else {
            Issue.record("Expected a playlist")
            return
        }
        #expect(run.playlist.id == "tidal-run" && run.playlist.name == "tidal-run playlist" && run.songCount == 5)
        #expect(
            run.playlist.artworkURL?.absoluteString == "https://music.example/jellyfin/Items/tidal-run/Images/Primary")
    }

    @Test func equalCountsKeepMixesBeforePlaylistsAndAllstarrsOrder() {
        let allstarr = [mix("one", songs: 2), mix("two", songs: 2), synced("synced", songs: 2), mix("one", songs: 2)]
        let merged = AlbumFeature.merged(allstarr, playlists: [appearance("own", songs: 2)])
        #expect(merged.map(\.id) == ["mix:one", "mix:two", "playlist:synced", "playlist:own"])
    }

    @Test func withoutAllstarrSuggestionsAreTheLibrarysSimilarAlbums() {
        let library = [album("fields"), album("ember")]
        #expect(AlbumSuggestion.merged([], library: library, excluding: "talk") == library.map(AlbumSuggestion.library))
    }

    @Test func suggestionsLeaveOutTheAlbumsAboveThem() {
        let suggestions = AlbumSuggestion.merged(
            [pick("ext-glass", source: "deezer")], library: [album("fields"), album("ember")], excluding: "talk")
        #expect(
            AlbumSuggestion.leavingOut([album("fields"), album("other")], of: suggestions).map(\.id)
                == ["album:ext-glass", "album:ember"])
    }

    @Test func allstarrsPicksComeFirstAndLibraryAlbumsStay() {
        let picks = [
            pick("ext-glass", source: "deezer"), pick("fields", source: "library"), pick("talk", source: "library"),
        ]
        let library = [album("fields"), album("ember"), album("ext-glass")]
        let merged = AlbumSuggestion.merged(picks, library: library, excluding: "talk")
        #expect(merged.map(\.id) == ["album:ext-glass", "album:fields", "album:ember"])
        guard case .allstarr(let first) = merged.first, case .library(let last) = merged.last else {
            Issue.record("Expected allstarr's pick first and the library's album last")
            return
        }
        #expect(!first.isFromLibrary && last.id == "ember")
    }

    private func appearance(_ id: String, songs: Int, total: Int = 40) -> PlaylistAppearance {
        PlaylistAppearance(
            playlist: PlaylistSummary(id: id, name: id, songCount: total, duration: 9_000), songCount: songs)
    }

    private func mix(_ id: String, songs: Int, playlistId: String? = nil) -> AllstarrAppearance {
        AllstarrAppearance(
            kind: .mix, id: id, title: id, subtitle: "Made for you",
            coverURL: URL(string: "https://music.example/jellyfin/allstarr/v1/mixes/\(id)/cover"), songCount: songs,
            playlistId: playlistId
        )
    }

    private func synced(_ id: String, songs: Int) -> AllstarrAppearance {
        AllstarrAppearance(
            kind: .playlist, id: id, title: "\(id) playlist", subtitle: "From Spotify",
            coverURL: URL(string: "https://music.example/jellyfin/Items/\(id)/Images/Primary"), songCount: songs,
            playlistId: id
        )
    }

    private func album(_ id: String) -> AlbumSummary {
        AlbumSummary(id: id, title: id, artist: "Low Hum")
    }

    private func pick(_ id: String, source: String) -> AllstarrSimilarAlbum {
        AllstarrSimilarAlbum(
            album: album(id), artistId: nil, source: source, isExternal: source != "library",
            provider: AllstarrProvider(id: source, name: source, iconURL: nil)
        )
    }
}

private func shelfService(
    _ server: AllstarrTestServer, isAllstarr: Bool = true,
    capabilities: AllstarrCapabilities? = .init(
        serverVersion: "2", apiVersion: 2,
        features: ["appearances": true, "albumAppearances": true, "similarAlbums": true]
    )
) -> AllstarrService {
    AllstarrService(
        connection: JellyfinConnection(
            baseURL: server.address.appending(path: "jellyfin"), authorization: "test-authorization",
            deviceId: "device-1", userId: "user-1", isAllstarr: isAllstarr
        ),
        capabilities: capabilities, session: server.session
    )
}
