import SongbirdModels
import Foundation
import HTTPTypes
import OpenAPIRuntime
@testable import ServerKit
import Testing

struct AllstarrAlbumShelfTests {
    @Test func appearancesMapMixesAndSyncedPlaylistsAndSkipUnknownKinds() async throws {
        let transport = AlbumShelfTestTransport { request in
            #expect(request.operationID == "getItemAppearances")
            #expect(request.path == "/allstarr/v1/items/talk/appearances")
            return .ok(#"""
            {"itemId":"talk","songCount":11,"appearances":[
              {"kind":"mix","id":"0b6c1f3e-mix","title":"Daily Mix 1","subtitle":"Made for you",
               "coverUrl":"/allstarr/v1/mixes/0b6c1f3e-mix/cover","matchedSongCount":4,"playlistId":"mix-playlist"},
              {"kind":"playlist","id":"synced","title":"Road trip","subtitle":"From Spotify",
               "coverUrl":"/Items/synced/Images/Primary","matchedSongCount":2,"playlistId":"synced"},
              {"kind":"station","id":"future","title":"Later","subtitle":null,"coverUrl":"/x","matchedSongCount":9,"playlistId":null}
            ]}
            """#)
        }
        let appearances = try await shelfService(transport).appearances(of: "talk")
        #expect(appearances.map(\.kind) == [.mix, .playlist])
        let mix = try #require(appearances.first)
        #expect(mix.id == "0b6c1f3e-mix" && mix.title == "Daily Mix 1" && mix.subtitle == "Made for you")
        #expect(mix.coverURL?.absoluteString == "https://music.example/jellyfin/allstarr/v1/mixes/0b6c1f3e-mix/cover")
        #expect(mix.songCount == 4 && mix.playlistId == "mix-playlist")
        let playlist = try #require(appearances.last)
        #expect(playlist.id == "synced" && playlist.playlistId == "synced" && playlist.subtitle == "From Spotify")
        #expect(playlist.coverURL?.absoluteString == "https://music.example/jellyfin/Items/synced/Images/Primary")
    }

    @Test func similarAlbumsMapLibraryAndServiceAlbumsWithTheirSource() async throws {
        let transport = AlbumShelfTestTransport { request in
            #expect(request.operationID == "getSimilarAlbums")
            #expect(request.path == "/allstarr/v1/items/talk/similar?limit=12")
            return .ok(#"""
            {"itemId":"talk","basedOn":"deezer","albums":[
              {"id":"ext-deezer-album-7","title":"Northern Glass","artist":"Vale Static","artistId":"ext-deezer-artist-3",
               "year":2024,"songCount":11,"coverUrl":"/Items/ext-deezer-album-7/Images/Primary?tag=abc","source":"deezer",
               "isExternal":true,"provider":{"id":"deezer","name":"Deezer","iconUrl":"/allstarr/v1/providers/deezer/icon",
               "glyphUrl":"/allstarr/v1/providers/deezer/icon?variant=glyph"}},
              {"id":"fields","title":"Fields","artist":"Low Hum","artistId":null,"year":null,"songCount":null,
               "coverUrl":null,"source":"library","isExternal":false,
               "provider":{"id":"jellyfin","name":"Jellyfin","iconUrl":null}}
            ]}
            """#)
        }
        let picks = try await shelfService(transport).similarAlbums(to: "talk")
        #expect(picks.map(\.id) == ["ext-deezer-album-7", "fields"])
        let service = try #require(picks.first)
        #expect(service.album.title == "Northern Glass" && service.album.artist == "Vale Static")
        #expect(service.album.year == 2024 && service.album.songCount == 11 && service.artistId == "ext-deezer-artist-3")
        #expect(service.album.artworkURL?.absoluteString == "https://music.example/jellyfin/Items/ext-deezer-album-7/Images/Primary?tag=abc")
        #expect(service.source == "deezer" && service.isExternal && !service.isFromLibrary)
        #expect(service.provider?.name == "Deezer")
        #expect(service.provider?.iconURL?.absoluteString == "https://music.example/jellyfin/allstarr/v1/providers/deezer/icon")
        let library = try #require(picks.last)
        #expect(library.isFromLibrary && !library.isExternal)
        #expect(library.album.year == nil && library.album.songCount == nil)
        // Without a cover from allstarr the album's own Jellyfin image is used.
        #expect(library.album.artworkURL?.absoluteString.contains("/jellyfin/Items/fields/Images/Primary?") == true)
    }

    @Test func similarAlbumsKeepTheLimitWithinWhatTheServerAccepts() async throws {
        let transport = AlbumShelfTestTransport { _ in .ok(#"{"itemId":"talk","basedOn":null,"albums":[]}"#) }
        let service = shelfService(transport)
        _ = try await service.similarAlbums(to: "talk", limit: 50)
        #expect(try await service.similarAlbums(to: "talk", limit: 0).isEmpty)
        #expect(await transport.requests.map(\.path) == ["/allstarr/v1/items/talk/similar?limit=24"])
    }

    @Test func unknownItemsHaveNoAppearancesOrSuggestions() async throws {
        let transport = AlbumShelfTestTransport { _ in
            .init(status: .notFound, text: #"{"code":"not_found","error":"Unknown item."}"#)
        }
        let service = shelfService(transport)
        #expect(try await service.appearances(of: "missing").isEmpty)
        #expect(try await service.similarAlbums(to: "missing").isEmpty)
    }

    @Test func shelvesAskAllstarrOnlyWhenItAdvertisesThem() async throws {
        let transport = AlbumShelfTestTransport { _ in
            Issue.record("Servers without the capability must not be asked")
            return .ok("{}")
        }
        // Plain Jellyfin, a server with the client API off, and an older allstarr without these features.
        let older = AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: ["mixes": true, "lyricsSources": true])
        let services = [
            shelfService(transport, isAllstarr: false),
            shelfService(transport, capabilities: nil),
            shelfService(transport, capabilities: older),
            shelfService(transport, capabilities: .init(serverVersion: "1", apiVersion: 1, features: ["appearances": false, "similarAlbums": false])),
        ]
        for service in services {
            #expect(try await service.appearances(of: "talk").isEmpty)
            #expect(try await service.similarAlbums(to: "talk").isEmpty)
        }
        #expect(await transport.requests.isEmpty)
        // Each feature gates only its own lookup.
        let appearancesOnly = AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: ["appearances": true])
        #expect(appearancesOnly.supports(.appearances) && !appearancesOnly.supports(.similarAlbums))
    }

    @Test func capabilitiesDecodeBothNewFeatures() throws {
        let json = #"{"serverVersion":"2","apiVersion":1,"features":{"mixes":true,"appearances":true,"similarAlbums":true}}"#
        let capabilities = try JSONDecoder().decode(AllstarrCapabilities.self, from: Data(json.utf8))
        #expect(capabilities.supports(.appearances) && capabilities.supports(.similarAlbums))
        let older = try JSONDecoder().decode(AllstarrCapabilities.self, from: Data(#"{"serverVersion":"1","apiVersion":1,"features":{"mixes":true}}"#.utf8))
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
        let playlists = [appearance("spotify-road", songs: 2, total: 120), appearance("made-here", songs: 2), appearance("gym", songs: 1)]
        let merged = AlbumFeature.merged(allstarr, playlists: playlists)
        #expect(merged.map(\.id) == ["mix:daily", "playlist:spotify-road", "playlist:made-here", "mix:rewind", "playlist:gym"])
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
        #expect(run.playlist.artworkURL?.absoluteString == "https://music.example/jellyfin/Items/tidal-run/Images/Primary")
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

    @Test func allstarrsPicksComeFirstAndLibraryAlbumsStay() {
        let picks = [pick("ext-glass", source: "deezer"), pick("fields", source: "library"), pick("talk", source: "library")]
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
        PlaylistAppearance(playlist: PlaylistSummary(id: id, name: id, songCount: total, duration: 9_000), songCount: songs)
    }

    private func mix(_ id: String, songs: Int, playlistId: String? = nil) -> AllstarrAppearance {
        AllstarrAppearance(
            kind: .mix, id: id, title: id, subtitle: "Made for you",
            coverURL: URL(string: "https://music.example/jellyfin/allstarr/v1/mixes/\(id)/cover"), songCount: songs, playlistId: playlistId
        )
    }

    private func synced(_ id: String, songs: Int) -> AllstarrAppearance {
        AllstarrAppearance(
            kind: .playlist, id: id, title: "\(id) playlist", subtitle: "From Spotify",
            coverURL: URL(string: "https://music.example/jellyfin/Items/\(id)/Images/Primary"), songCount: songs, playlistId: id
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
    _ transport: AlbumShelfTestTransport, isAllstarr: Bool = true,
    capabilities: AllstarrCapabilities? = .init(serverVersion: "2", apiVersion: 1, features: ["appearances": true, "similarAlbums": true])
) -> AllstarrService {
    AllstarrService(
        connection: JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
            deviceId: "device-1", userId: "user-1", isAllstarr: isAllstarr
        ),
        capabilities: capabilities, transport: transport
    )
}

private actor AlbumShelfTestTransport: ClientTransport {
    struct Request: Sendable {
        let operationID: String
        let path: String?
    }

    struct Reply: Sendable {
        var status: HTTPResponse.Status = .ok
        var text: String

        static func ok(_ text: String) -> Reply { .init(text: text) }
    }

    private(set) var requests: [Request] = []
    private let reply: @Sendable (Request) -> Reply

    init(reply: @escaping @Sendable (Request) -> Reply) {
        self.reply = reply
    }

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        let recorded = Request(operationID: operationID, path: request.path)
        requests.append(recorded)
        let result = reply(recorded)
        var response = HTTPResponse(status: result.status)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(result.text.utf8)))
    }
}
