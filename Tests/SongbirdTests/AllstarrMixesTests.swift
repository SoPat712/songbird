import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

/// Mixes: the list, a mix's songs as light rows, and a mix id in either spelling.
struct AllstarrMixesTests {
    private static func connection() -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.test/music")!,
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device", userId: "user", isAllstarr: true
        )
    }

    @Test func theListReadsTheServersRows() throws {
        let body = #"""
            {"mixes":[
              {"id":"mix_0123456789abcdef0123456789abcdef","kind":"daily","name":"Daily Mix 1","description":"Stonefox and more",
               "state":"ready","itemCount":40,"durationMs":8640000,"updatedAt":"2026-11-18T06:00:00.123Z",
               "coverUrl":"/allstarr/v1/mixes/mix_0123456789abcdef0123456789abcdef/cover?v=7","inApps":true,
               "playlistId":"pl_77","playlistLibraryId":"0f0e0d0c0b0a09080706050403020100",
               "artworkUrls":["/allstarr/v1/artwork/one","/allstarr/v1/artwork/two"],
               "section":"madeForYou","source":null,"sourcePlaylistId":null,"appsUnavailableReason":null},
              {"id":"mix_broken","kind":"daily"},
              {"id":"mix_ffffffffffffffffffffffffffffffff","kind":"feed","name":"Fresh on Orbit","description":"",
               "state":"building","itemCount":0,"durationMs":0,"updatedAt":null,"coverUrl":"/allstarr/v1/mixes/mix_f/cover",
               "inApps":false,"playlistId":null,"section":"yourServices","source":"orbit-feeds","sourceName":"Orbit Music","sourcePlaylistId":"feed-1",
               "appsUnavailableReason":"needs-listening"}
            ]}
            """#
        let mixes = try AllstarrMixes.mixes(from: Data(body.utf8), connection: Self.connection())
        // A row this build can't read is left out; the rest keep the server's order.
        #expect(mixes.map(\.id) == ["mix_0123456789abcdef0123456789abcdef", "mix_ffffffffffffffffffffffffffffffff"])
        let daily = try #require(mixes.first)
        #expect(daily.name == "Daily Mix 1" && daily.description == "Stonefox and more" && daily.kind == "daily")
        #expect(daily.state == .ready && daily.itemCount == 40 && daily.duration == 8640)
        #expect(daily.updatedAt != nil)
        #expect(
            daily.coverURL?.absoluteString
                == "https://music.test/music/allstarr/v1/mixes/mix_0123456789abcdef0123456789abcdef/cover?v=7")
        // The playlist page opens by the media server's id, not allstarr's own.
        #expect(daily.playlistId == "0f0e0d0c0b0a09080706050403020100")
        #expect(daily.artworkURLs?.count == 2 && daily.section == "madeForYou" && daily.inApps)
        let feed = mixes[1]
        #expect(
            feed.state == .building && feed.playlistId == nil && feed.source == "orbit-feeds" && feed.updatedAt == nil)
        #expect(ServiceNames.shared.name(for: "orbit-feeds") == "Orbit Music")
    }

    @Test func aSongBySeveralNamesEachArtistWithAPage() throws {
        let body = #"""
            {"id":"mix_0123456789abcdef0123456789abcdef","updatedAt":"2026-11-18T06:00:00Z","rows":[
              {"id":"trk_1","aliases":["ext-deezer-song-1"],"libraryItemId":null,"title":"Dreamstate",
               "artists":[{"id":"art_1","name":"Stonefox","aliases":["ext-deezer-artist-9"]},
                 {"id":"art_2","name":"Two","libraryId":"library-artist"},{"id":"art_3","name":"Guest"},
                 {"id":"art_1","name":"Stonefox","aliases":["ext-deezer-artist-9"]}],
               "album":null,"durationMs":null,"artwork":null,"isExternal":true,"provider":null}
            ]}
            """#
        let track = try #require(try AllstarrMixes.rows(from: Data(body.utf8), connection: Self.connection()).first)
        #expect(
            track.artists == [
                TrackArtist(id: "ext-deezer-artist-9", name: "Stonefox"),
                TrackArtist(id: "library-artist", name: "Two"),
            ])
        // Kept with the song wherever it is saved; one saved by an older build still opens.
        let saved = try JSONEncoder().encode(track)
        #expect(try JSONDecoder().decode(PlayableTrack.self, from: saved) == track)
        let older = Data(#"{"id":"song-1","title":"Northbound","artist":"Juno Reyes","artistId":"artist-1"}"#.utf8)
        #expect(try JSONDecoder().decode(PlayableTrack.self, from: older).artists == nil)
    }

    @Test func aMixesSongsComeAsTheIdsTheAppPlaysBy() throws {
        let body = #"""
            {"id":"mix_0123456789abcdef0123456789abcdef","updatedAt":"2026-11-18T06:00:00Z","rows":[
              {"id":"trk_1","aliases":["ext-deezer-song-1"],"libraryItemId":null,"title":"Dreamstate",
               "artists":[{"id":"art_1","name":"Stonefox","aliases":["ext-deezer-artist-9"]},{"id":"art_3","name":"Guest"}],
               "album":{"id":"alb_1","name":"Dreamstate","libraryId":"library-album"},"durationMs":201000,
               "artwork":{"url":"/allstarr/v1/artwork/abc"},"isExternal":true,"provider":{"id":"deezer","name":"Deezer"}},
              {"id":"trk_unreadable"},
              {"id":"trk_2","aliases":["library-2","ext-allstarr-song-2"],"libraryItemId":"library-2","title":"Second",
               "artists":[{"id":"art_2","name":"Two","libraryId":"library-artist"}],"album":null,"durationMs":null,
               "artwork":null,"isExternal":false,"provider":null}
            ]}
            """#
        let tracks = try AllstarrMixes.rows(from: Data(body.utf8), connection: Self.connection())
        // A row this build can't read is left out; the rest keep the mix's order.
        #expect(tracks.map(\.id) == ["ext-deezer-song-1", "library-2"])
        #expect(tracks[0].title == "Dreamstate" && tracks[0].artist == "Stonefox, Guest" && tracks[0].duration == 201)
        #expect(tracks[0].artistId == "ext-deezer-artist-9" && tracks[0].albumId == "library-album")
        #expect(tracks[0].album == "Dreamstate")
        // The guest has no page that opens, so the song's menu has one artist to go to.
        #expect(tracks[0].artists == nil)
        #expect(tracks[0].artworkURL?.absoluteString == "https://music.test/music/allstarr/v1/artwork/abc")
        #expect(tracks[1].artistId == "library-artist" && tracks[1].duration == nil)
        // A library song whose row names no cover gets the media server's own, as the retired API's items did.
        #expect(tracks[1].artworkURL?.path == "/music/Items/library-2/Images/Primary")
    }

    @Test func aMixIsTheSameMixInEitherSpelling() {
        let own = "mix_0123456789abcdef0123456789abcdef"
        let dashed = "01234567-89ab-cdef-0123-456789abcdef"
        #expect(AllstarrMixID.matches(own, dashed) && AllstarrMixID.matches(dashed, own))
        #expect(AllstarrMixID.matches(own, own))
        #expect(!AllstarrMixID.matches(own, "mix_ffffffffffffffffffffffffffffffff"))
        #expect(AllstarrMixID.matches("feed-1", "feed-1") && !AllstarrMixID.matches("feed-1", "feed-2"))
    }

    @Test func theRequestsGoToTheCurrentRoutes() throws {
        let list = try AllstarrMixes.listRequest(timeZoneId: "America/New_York", connection: Self.connection())
        #expect(
            list.url?.absoluteString == "https://music.test/music/allstarr/v1/mixes?timeZoneId=America/New_York"
                || list.url?.absoluteString
                    == "https://music.test/music/allstarr/v1/mixes?timeZoneId=America%2FNew_York"
        )
        #expect(list.value(forHTTPHeaderField: "Authorization")?.contains("test-token") == true)
        let rows = try AllstarrMixes.rowsRequest(
            mixId: "01234567-89ab-cdef-0123-456789abcdef", connection: Self.connection())
        #expect(rows.url?.path == "/music/allstarr/v1/mixes/01234567-89ab-cdef-0123-456789abcdef/rows")
    }
}
