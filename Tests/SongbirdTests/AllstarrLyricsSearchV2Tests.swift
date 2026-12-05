import Foundation
@testable import ServerKit
import SongbirdModels
import Testing

struct AllstarrLyricsSearchV2Tests {
    /// v2's hits read as v1's did: a library song by its library id, a service song by its older id, the line with
    /// its timing and the lines around it, and the stored source.
    @Test func hitsNameTheirSongsByTheIdsPagesOpenBy() throws {
        let hits = try AllstarrLyricsSearchV2.hits(from: Data(Self.body.utf8), connection: Self.connection())

        #expect(hits.map(\.itemId) == ["library-song", "ext-deezer-song-1"])
        let library = try #require(hits.first)
        #expect(library.title == "Sweet Thing")
        #expect(library.artist == "Example, Guest")
        #expect(library.album == "Example Album")
        #expect(library.albumId == "library-album")
        #expect(!library.isExternal)
        #expect(library.text == "you make me feel brand new")
        #expect(library.startMs == 61_000)
        #expect(library.endMs == 64_500)
        #expect(library.before == "and every time")
        #expect(library.after == "so sweet")
        #expect(library.synced == true)
        #expect(library.highlights == [NSRange(location: 4, length: 7)])
        #expect(library.score == 1)
        #expect(library.source == .init(id: "lrclib", name: "LRCLIB"))

        let service = hits[1]
        #expect(service.isExternal)
        #expect(service.albumId == "ext-deezer-album-7")
        #expect(service.synced == false)
        #expect(service.startMs == nil)
        // A range that runs past the line's end is left out rather than trapping in the highlighter.
        #expect(service.highlights.isEmpty)
    }

    /// One track this build can't read costs that hit alone.
    @Test func aTrackThatCantBeReadDropsOnlyItsHit() throws {
        let broken = Self.body.replacingOccurrences(of: #""title":"Sweet Thing""#, with: #""title":7"#)
        let hits = try AllstarrLyricsSearchV2.hits(from: Data(broken.utf8), connection: Self.connection())
        #expect(hits.map(\.itemId) == ["ext-deezer-song-1"])
    }

    /// The search asks v2's resource with the line and the limit, signed in as the listener; it stays on v1 until
    /// timed against it.
    @Test func theSearchAsksV2sResourceAndStaysHeldUntilTimed() throws {
        let request = try AllstarrLyricsSearchV2.request(q: "brand new", limit: 20, connection: Self.connection())
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path == "/music/allstarr/v2/search/lyrics")
        #expect(components.queryItems?.first { $0.name == "q" }?.value == "brand new")
        #expect(components.queryItems?.first { $0.name == "limit" }?.value == "20")
        #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("test-token") == true)
        #expect(!AllstarrV2Hold.held.contains(.v2LyricsSearch))
    }

    private static func connection() -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.test/music")!,
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device", userId: "user", isAllstarr: true
        )
    }

    private static func track(
        id: String, aliases: String, libraryItemId: String, isExternal: Bool, title: String, album: String
    ) -> String {
        #"""
        {"id":"\#(id)","aliases":\#(aliases),"isExternal":\#(isExternal),"libraryItemId":\#(libraryItemId),
         "provider":null,"externalIds":{},"title":"\#(title)",
         "artists":[{"id":"art_1","name":"Example","libraryId":"library-artist"},{"id":"art_2","name":"Guest"}],
         "albumArtists":[],"featuring":[],"album":\#(album),"disc":1,"track":2,"durationMs":201000,
         "artwork":null,"format":null,"explicit":false,"saved":false,"playCount":null,"lastPlayedAt":null,
         "keep":{"state":"none"},"match":null,"lyrics":{"available":true,"format":"synced","source":"lrclib"}}
        """#
    }

    private static let librarySong = track(
        id: "trk_sweet", aliases: "[]", libraryItemId: #""library-song""#, isExternal: false, title: "Sweet Thing",
        album: #"{"id":"alb_1","name":"Example Album","libraryId":"library-album"}"#
    )
    private static let serviceSong = track(
        id: "trk_walk", aliases: #"["ext-deezer-song-1"]"#, libraryItemId: "null", isExternal: true,
        title: "Walk", album: #"{"id":"alb_2","name":"Walk","aliases":["ext-deezer-album-7"]}"#
    )

    private static let body = #"""
    {"results":[
      {"track":\#(librarySong),
       "line":{"text":"you make me feel brand new","startMs":61000,"endMs":64500,"before":"and every time",
               "after":"so sweet","synced":true},
       "highlights":[{"start":4,"length":7}],"score":1,"source":{"id":"lrclib","name":"LRCLIB"}},
      {"track":\#(serviceSong),
       "line":{"text":"brand new","startMs":null,"endMs":null,"before":null,"after":null,"synced":false},
       "highlights":[{"start":6,"length":9}],"score":0.8,"source":{"id":"lrclib","name":"LRCLIB"}}
    ],"truncated":false}
    """#
}
