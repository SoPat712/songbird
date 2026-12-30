import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

struct AllstarrLyricsSearchTests {
    /// The hits read as the retired API's did: a library song by its library id, a service song by its older id, the
    /// line with its timing and the lines around it, and the stored source.
    @Test func hitsNameTheirSongsByTheIdsPagesOpenBy() throws {
        let hits = try AllstarrLyricsSearch.hits(
            from: Data(Self.body.utf8), query: "make me", connection: Self.connection())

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
        let hits = try AllstarrLyricsSearch.hits(
            from: Data(broken.utf8), query: "make me", connection: Self.connection())
        #expect(hits.map(\.itemId) == ["ext-deezer-song-1"])
    }

    /// The words of a phrase that goes on in the next line are found on both, whatever their case and punctuation.
    @Test func aPhraseOverALinesEndIsFoundOnBothLines() throws {
        let line = "Though it's just a line to you"
        let after = "For me it's true"
        let phrase = try #require(LyricPhrase("you for me", before: "The night before", line: line, after: after))
        #expect(phrase.before.isEmpty)
        #expect(phrase.line.map { (line as NSString).substring(with: $0) } == ["you"])
        #expect(phrase.after.map { (after as NSString).substring(with: $0) } == ["For me"])
        let back = try #require(LyricPhrase("dont go now", before: "Please, don’t", line: "go now!", after: nil))
        #expect(back.before == [NSRange(location: 8, length: 5)])
        #expect(back.line == [NSRange(location: 0, length: 6)])
    }

    @Test func hyphensStandBetweenWords() throws {
        let line = "Just a line to you"
        let after = "For me it's true"
        let phrase = try #require(LyricPhrase("you-for-me", before: nil, line: line, after: after))
        #expect(phrase.after.map { (after as NSString).substring(with: $0) } == ["For me"])
        let sung = try #require(LyricPhrase("uh huh honey", before: nil, line: "Uh-huh", after: "Honey"))
        #expect(sung.line.map { ("Uh-huh" as NSString).substring(with: $0) } == ["Uh-huh"])
    }

    /// Within one line the server's own ranges stay, as they do when the words don't stand together.
    @Test func aPhraseWithinItsLineIsLeftToTheServer() {
        #expect(LyricPhrase("line to you", before: nil, line: "Just a line to you", after: "For me") == nil)
        #expect(LyricPhrase("you and me", before: nil, line: "Just a line to you", after: "For me") == nil)
        #expect(LyricPhrase("you", before: "you", line: "you", after: "you") == nil)
        #expect(LyricPhrase("", before: nil, line: "", after: nil) == nil)
    }

    /// The search asks its resource with the line and the limit, signed in as the listener.
    @Test func theSearchAsksItsResource() throws {
        let request = try AllstarrLyricsSearch.request(q: "brand new", limit: 20, connection: Self.connection())
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path == "/music/allstarr/v1/search/lyrics")
        #expect(components.queryItems?.first { $0.name == "q" }?.value == "brand new")
        #expect(components.queryItems?.first { $0.name == "limit" }?.value == "20")
        #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("test-token") == true)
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
