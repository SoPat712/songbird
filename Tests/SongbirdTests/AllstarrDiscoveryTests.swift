import Foundation
import HTTPTypes
import SongbirdModels
@testable import ServerKit
import Testing

/// Releases, follows, appearances and similar albums read from v2: each thing is named by the id its page opens by.
struct AllstarrDiscoveryTests {
    private static func connection() -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.test/music")!,
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device", userId: "user", isAllstarr: true
        )
    }

    @Test func releasesOpenByTheLibrarysOrTheServicesId() throws {
        let body = #"""
        {"releases":[
          {"id":"rel_1","title":"In the Library","kind":"album","releaseDate":"2026-11-14",
           "artist":{"id":"art_1","name":"Stonefox","imageUrl":"/Items/library-artist/Images/Primary?tag=abc","libraryId":"library-artist"},
           "albumId":"alb_1","albumLibraryId":"library-album","coverUrl":"/allstarr/v2/releases/rel_1/cover?v=3"},
          {"id":"rel_2","title":"On a Service","kind":"single","releaseDate":"2026-11",
           "artist":{"id":"art_2","name":"Orbit","imageUrl":"/allstarr/v2/artwork/orbit","aliases":["ext-deezer-artist-7"]},
           "albumId":"alb_2","albumAliases":["ext-deezer-album-9"],"coverUrl":"/allstarr/v2/releases/rel_2/cover"},
          {"id":"rel_unreadable","title":"No artist"},
          {"id":"rel_3","title":"Only v2 ids","kind":"ep","releaseDate":null,
           "artist":{"id":null,"name":"Name Only","imageUrl":null},"albumId":"alb_3","coverUrl":""}
        ],"followedArtists":[
          {"id":"art_1","name":"Stonefox","imageUrl":null,"libraryId":"library-artist","aliases":null},
          {"id":"art_2","name":"Orbit","imageUrl":null,"aliases":["ext-deezer-artist-7"]}
        ]}
        """#
        let inbox = try AllstarrDiscovery.releases(from: Data(body.utf8), connection: Self.connection())
        #expect(inbox.releases.map(\.id) == ["rel_1", "rel_2", "rel_3"])
        #expect(inbox.releases.map(\.albumId) == ["library-album", "ext-deezer-album-9", "alb_3"])
        #expect(inbox.releases.map(\.artist.artistId) == ["library-artist", "ext-deezer-artist-7", nil])
        #expect(inbox.releases[0].date == "2026-11-14" && inbox.releases[1].kind == "single" && inbox.releases[2].date == nil)
        #expect(inbox.releases[0].coverURL?.absoluteString == "https://music.test/music/allstarr/v2/releases/rel_1/cover?v=3")
        #expect(inbox.releases[2].coverURL == nil)
        // A library artist's picture is the media server's own, by its item id and tag.
        let picture = try #require(inbox.releases[0].artist.imageURL)
        #expect(picture.path.hasPrefix("/music/Items/library-artist/Images/Primary") && picture.query?.contains("tag=abc") == true)
        #expect(inbox.releases[1].artist.imageURL?.absoluteString == "https://music.test/music/allstarr/v2/artwork/orbit")
        #expect(inbox.followedArtists.map(\.artistId) == ["library-artist", "ext-deezer-artist-7"])
    }

    @Test func aFollowAnswersWithItsArtist() throws {
        let body = #"{"followed":true,"artist":{"id":"art_2","name":"Orbit","imageUrl":null,"aliases":["ext-deezer-artist-7"]}}"#
        let artist = try AllstarrDiscovery.followedArtist(from: Data(body.utf8), connection: Self.connection())
        #expect(artist.artistId == "ext-deezer-artist-7" && artist.name == "Orbit" && artist.imageURL == nil)

        let follow = try AllstarrDiscovery.followRequest(true, artistId: "library-artist", connection: Self.connection())
        #expect(follow.httpMethod == "PUT" && follow.url?.path == "/music/allstarr/v2/artists/library-artist/follow")
        let unfollow = try AllstarrDiscovery.followRequest(false, artistId: "ext-deezer-artist-7", connection: Self.connection())
        #expect(unfollow.httpMethod == "DELETE" && unfollow.url?.path == "/music/allstarr/v2/artists/ext-deezer-artist-7/follow")
        #expect(unfollow.value(forHTTPHeaderField: "Authorization")?.contains("test-token") == true)
    }

    @Test func aPlaylistASongIsOnOpensByTheMediaServersId() throws {
        let body = #"""
        {"trackId":"trk_1","songCount":1,"appearances":[
          {"kind":"mix","id":"mix_0123456789abcdef0123456789abcdef","title":"Daily Mix 1","subtitle":"Made for you",
           "coverUrl":"/allstarr/v2/mixes/mix_0123456789abcdef0123456789abcdef/cover","matchedSongCount":1,
           "playlistId":"pl_9","playlistLibraryId":"library-playlist-9"},
          {"kind":"playlist","id":"pl_4","title":"Road trip","subtitle":null,"coverUrl":"","matchedSongCount":3,
           "playlistId":"pl_4","playlistLibraryId":"library-playlist-4"},
          {"kind":"playlist","id":"pl_5","title":"Not in the library","subtitle":null,"coverUrl":"","matchedSongCount":2,
           "playlistId":"pl_5"},
          {"kind":"station","id":"st_1","title":"A newer kind","subtitle":null,"coverUrl":"","matchedSongCount":1,"playlistId":null}
        ]}
        """#
        let appearances = try AllstarrDiscovery.appearances(from: Data(body.utf8), connection: Self.connection())
        #expect(appearances.map(\.id) == ["mix_0123456789abcdef0123456789abcdef", "library-playlist-4"])
        #expect(appearances.map(\.kind) == [.mix, .playlist])
        // A mix saved into the listener's apps names that playlist, so it isn't shown a second time as one.
        #expect(appearances.map(\.playlistId) == ["library-playlist-9", "library-playlist-4"])
        #expect(appearances.map(\.songCount) == [1, 3])
        #expect(appearances[0].subtitle == "Made for you" && appearances[1].coverURL == nil)
        // v1's mix routes take the dashed spelling of the same id.
        #expect(AllstarrMixID.dashed(appearances[0].id) == "01234567-89ab-cdef-0123-456789abcdef")
        #expect(AllstarrMixID.dashed("01234567-89ab-cdef-0123-456789abcdef") == "01234567-89ab-cdef-0123-456789abcdef")
        #expect(AllstarrMixID.dashed("feed-1") == "feed-1")

        let request = try AllstarrDiscovery.appearancesRequest(itemId: "ext-deezer-song-1", connection: Self.connection())
        #expect(request.url?.path == "/music/allstarr/v2/tracks/ext-deezer-song-1/appearances")
    }

    @Test func albumsLikeAnotherOpenByTheLibrarysOrTheServicesId() throws {
        let body = #"""
        {"albumId":"alb_1","basedOn":"Stonefox","albums":[
          {"id":"alb_7","title":"From the Library","artists":[{"id":"art_7","name":"Seven","libraryId":"library-artist-7"}],
           "year":2019,"isExternal":false,"artwork":null,"songCount":11,"source":"library","provider":null,
           "libraryId":"library-album-7"},
          {"id":"alb_8","title":"From a Service","artists":[{"id":"art_8","name":"Eight","aliases":["ext-deezer-artist-8"]},{"id":null,"name":"Guest"}],
           "year":null,"isExternal":true,"artwork":{"url":"/allstarr/v2/artwork/eight"},"songCount":null,"source":"deezer",
           "provider":{"id":"deezer","name":"Deezer","iconUrl":"/allstarr/v2/providers/deezer/icon","glyphUrl":null},
           "aliases":["ext-deezer-album-8"]},
          {"id":"alb_unreadable"}
        ]}
        """#
        let albums = try AllstarrDiscovery.similarAlbums(from: Data(body.utf8), connection: Self.connection())
        #expect(albums.map(\.id) == ["library-album-7", "ext-deezer-album-8"])
        #expect(albums.map(\.artistId) == ["library-artist-7", "ext-deezer-artist-8"])
        #expect(albums[0].isFromLibrary && !albums[0].isExternal && albums[0].album.year == 2019 && albums[0].album.songCount == 11)
        // A library album without a named cover falls back to the media server's own.
        #expect(albums[0].album.artworkURL?.path == "/music/Items/library-album-7/Images/Primary")
        #expect(albums[1].album.artist == "Eight, Guest" && albums[1].source == "deezer" && albums[1].isExternal)
        #expect(albums[1].album.artworkURL?.absoluteString == "https://music.test/music/allstarr/v2/artwork/eight")
        #expect(albums[1].provider?.name == "Deezer" && albums[1].provider?.glyphURL == nil)
        #expect(albums[1].provider?.iconURL?.absoluteString == "https://music.test/music/allstarr/v2/providers/deezer/icon")

        let request = try AllstarrDiscovery.similarAlbumsRequest(albumId: "library-album", limit: 12, connection: Self.connection())
        #expect(request.url?.absoluteString == "https://music.test/music/allstarr/v2/albums/library-album/similar?limit=12")
    }

    @Test func heldCallsWaitOnV1() {
        // Nothing held goes to v2 in a normal build: not yet timed against v1 on a real account, or slower there.
        for feature in AllstarrV2Hold.held { #expect(AllstarrV2Hold.holds(feature)) }
        #expect(AllstarrV2Hold.holds(.v2Search) && !AllstarrV2Hold.holds(.v2Releases) && !AllstarrV2Hold.holds(.v2Stats))
        let all = AllstarrCapabilities(
            serverVersion: "2", apiVersion: 2,
            features: Dictionary(uniqueKeysWithValues: AllstarrCapabilities.Feature.allCases.map { ($0.rawValue, true) })
        )
        // Search's first rows still come later on v2 on an account with history, so its route stays v1's; stats moved.
        #expect(all.liveRoute(.v2Search, v2: "v2/search", v1: "v1/search") == "v1/search")
        #expect(all.liveRoute(.v2Stats, v2: "v2/me/stats", v1: "v1/me/stats") == "v2/me/stats")
        #expect(all.liveRoute(.v2HistoryImports, v2: "v2/imports", v1: "v1/imports") == "v2/imports")
        // The generated client's calls respect the hold through the same question.
        func moved(_ method: HTTPRequest.Method, _ path: String) -> AllstarrV2Routes.Route? {
            AllstarrV2Routes.moved(method: method, path: path) { all.supports($0) && !AllstarrV2Hold.holds($0) }
        }
        #expect(moved(.get, "/allstarr/v1/items/abc/lyrics/sources")?.path == "/allstarr/v2/tracks/abc/lyrics/sources")
        #expect(moved(.get, "/allstarr/v1/items/abc/lyrics")?.path == "/allstarr/v2/tracks/abc/lyrics")
        #expect(moved(.get, "/allstarr/v1/items/abc/match")?.path == "/allstarr/v2/tracks/abc/match")
    }
}
