import Foundation
import HTTPTypes
import SongbirdModels
import Testing

@testable import ServerKit

/// Releases, follows, appearances and similar albums: each thing is named by the id its page opens by.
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
               "albumId":"alb_1","albumLibraryId":"library-album","coverUrl":"/allstarr/v1/releases/rel_1/cover?v=3"},
              {"id":"rel_2","title":"On a Service","kind":"single","releaseDate":"2026-11",
               "artist":{"id":"art_2","name":"Orbit","imageUrl":"/allstarr/v1/artwork/orbit","aliases":["ext-deezer-artist-7"]},
               "albumId":"alb_2","albumAliases":["ext-deezer-album-9"],"coverUrl":"/allstarr/v1/releases/rel_2/cover"},
              {"id":"rel_unreadable","title":"No artist"},
              {"id":"rel_3","title":"Only allstarr ids","kind":"ep","releaseDate":null,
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
        #expect(
            inbox.releases[0].date == "2026-11-14" && inbox.releases[1].kind == "single"
                && inbox.releases[2].date == nil)
        #expect(
            inbox.releases[0].coverURL?.absoluteString
                == "https://music.test/music/allstarr/v1/releases/rel_1/cover?v=3")
        #expect(inbox.releases[2].coverURL == nil)
        // A library artist's picture is the media server's own, by its item id and tag.
        let picture = try #require(inbox.releases[0].artist.imageURL)
        #expect(
            picture.path.hasPrefix("/music/Items/library-artist/Images/Primary")
                && picture.query?.contains("tag=abc") == true)
        #expect(
            inbox.releases[1].artist.imageURL?.absoluteString == "https://music.test/music/allstarr/v1/artwork/orbit")
        #expect(inbox.followedArtists.map(\.artistId) == ["library-artist", "ext-deezer-artist-7"])
    }

    @Test func aFollowAnswersWithItsArtist() throws {
        let body =
            #"{"followed":true,"artist":{"id":"art_2","name":"Orbit","imageUrl":null,"aliases":["ext-deezer-artist-7"]}}"#
        let artist = try AllstarrDiscovery.followedArtist(from: Data(body.utf8), connection: Self.connection())
        #expect(artist.artistId == "ext-deezer-artist-7" && artist.name == "Orbit" && artist.imageURL == nil)

        let follow = try AllstarrDiscovery.followRequest(
            true, artistId: "library-artist", connection: Self.connection())
        #expect(follow.httpMethod == "PUT" && follow.url?.path == "/music/allstarr/v1/artists/library-artist/follow")
        let unfollow = try AllstarrDiscovery.followRequest(
            false, artistId: "ext-deezer-artist-7", connection: Self.connection())
        #expect(
            unfollow.httpMethod == "DELETE"
                && unfollow.url?.path == "/music/allstarr/v1/artists/ext-deezer-artist-7/follow")
        #expect(unfollow.value(forHTTPHeaderField: "Authorization")?.contains("test-token") == true)
    }

    @Test func aPlaylistASongIsOnOpensByTheMediaServersId() throws {
        let body = #"""
            {"trackId":"trk_1","songCount":1,"appearances":[
              {"kind":"mix","id":"mix_0123456789abcdef0123456789abcdef","title":"Daily Mix 1","subtitle":"Made for you",
               "coverUrl":"/allstarr/v1/mixes/mix_0123456789abcdef0123456789abcdef/cover","matchedSongCount":1,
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
        // The older dashed spelling names the same mix.
        #expect(AllstarrMixID.dashed(appearances[0].id) == "01234567-89ab-cdef-0123-456789abcdef")
        #expect(AllstarrMixID.dashed("01234567-89ab-cdef-0123-456789abcdef") == "01234567-89ab-cdef-0123-456789abcdef")
        #expect(AllstarrMixID.dashed("feed-1") == "feed-1")

        let request = try AllstarrDiscovery.appearancesRequest(
            itemId: "ext-deezer-song-1", connection: Self.connection())
        #expect(request.url?.path == "/music/allstarr/v1/tracks/ext-deezer-song-1/appearances")
    }

    @Test func albumsLikeAnotherOpenByTheLibrarysOrTheServicesId() throws {
        let body = #"""
            {"albumId":"alb_1","basedOn":"Stonefox","albums":[
              {"id":"alb_7","title":"From the Library","artists":[{"id":"art_7","name":"Seven","libraryId":"library-artist-7"}],
               "year":2019,"isExternal":false,"artwork":null,"songCount":11,"source":"library","provider":null,
               "libraryId":"library-album-7"},
              {"id":"alb_8","title":"From a Service","artists":[{"id":"art_8","name":"Eight","aliases":["ext-deezer-artist-8"]},{"id":null,"name":"Guest"}],
               "year":null,"isExternal":true,"artwork":{"url":"/allstarr/v1/artwork/eight"},"songCount":null,"source":"deezer",
               "provider":{"id":"deezer","name":"Deezer","iconUrl":"/allstarr/v1/providers/deezer/icon","glyphUrl":null},
               "aliases":["ext-deezer-album-8"]},
              {"id":"alb_unreadable"}
            ]}
            """#
        let albums = try AllstarrDiscovery.similarAlbums(from: Data(body.utf8), connection: Self.connection())
        #expect(albums.map(\.id) == ["library-album-7", "ext-deezer-album-8"])
        #expect(albums.map(\.artistId) == ["library-artist-7", "ext-deezer-artist-8"])
        #expect(
            albums[0].isFromLibrary && !albums[0].isExternal && albums[0].album.year == 2019
                && albums[0].album.songCount == 11)
        // A library album without a named cover falls back to the media server's own.
        #expect(albums[0].album.artworkURL?.path == "/music/Items/library-album-7/Images/Primary")
        #expect(albums[1].album.artist == "Eight, Guest" && albums[1].source == "deezer" && albums[1].isExternal)
        #expect(albums[1].album.artworkURL?.absoluteString == "https://music.test/music/allstarr/v1/artwork/eight")
        #expect(albums[1].provider?.name == "Deezer" && albums[1].provider?.glyphURL == nil)
        #expect(
            albums[1].provider?.iconURL?.absoluteString == "https://music.test/music/allstarr/v1/providers/deezer/icon")

        let request = try AllstarrDiscovery.similarAlbumsRequest(
            albumId: "library-album", limit: 12, connection: Self.connection())
        #expect(
            request.url?.absoluteString == "https://music.test/music/allstarr/v1/albums/library-album/similar?limit=12")
    }
}
