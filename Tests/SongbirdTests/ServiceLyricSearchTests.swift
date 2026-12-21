import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct ServiceLyricSearchTests {
    private static let line = "Something in the way that you walk"

    @Test func hitsCarryThePlayableSongTheLineAndWhoDidNotAnswer() throws {
        let search = try ServiceLyricSearch(response: Data(Self.body.utf8), connection: Self.connection())

        #expect(search.hits.count == 2)
        let matched = try #require(search.hits.first)
        #expect(matched.title == "Dreamstate")
        #expect(matched.artist == "Stonefox")
        #expect(matched.text == Self.line)
        // Offsets are UTF-16 units within the line; one that runs past its end is left out.
        #expect(matched.highlights == [NSRange(location: 0, length: 9)])
        #expect(matched.provider.name == "NetEase")
        #expect(matched.source?.name == "Deezer")
        #expect(matched.track?.id == "ext-deezer-song-1")
        #expect(matched.track?.title == "Dreamstate")
        // A service-only artist and album open by the older ids on their references.
        #expect(matched.track?.artistId == "ext-deezer-artist-9")
        #expect(matched.track?.albumId == "ext-deezer-album-7")
        #expect(matched.track?.artworkURL?.path() == "/music/artwork/trk_dream")
        #expect(matched.trackIDs == ["trk_dream", "ext-deezer-song-1"])

        // A song allstarr matched to nothing playable is known by its title and artist only.
        let unmatched = search.hits[1]
        #expect(unmatched.title == "Walk")
        #expect(unmatched.track == nil)
        #expect(unmatched.trackIDs.isEmpty)
        #expect(unmatched.source == nil)

        #expect(search.unavailable == ["QQ Music"])
    }

    @Test func aReferenceOpensByItsLibraryIdThenItsOlderServiceIdThenItsOwn() throws {
        func page(_ json: String) throws -> String? {
            try JSONDecoder().decode(BatchTrack.Ref.self, from: Data(json.utf8)).pageID
        }
        #expect(
            try page(#"{"id":"art_1","name":"A","libraryId":"library-1","aliases":["ext-x-artist-1"]}"#) == "library-1")
        #expect(try page(#"{"id":"art_1","name":"A","aliases":["ext-x-artist-1"]}"#) == "ext-x-artist-1")
        // A credit made from a name alone: only allstarr's id, which the pages can't open and the player's menu hides.
        #expect(try page(#"{"id":"art_1","name":"A"}"#) == "art_1")
        #expect(try page(#"{"id":null,"name":"A"}"#) == nil)
    }

    @Test func theFirstOfTwoAnswersHasTheSongsAndTheSecondAddsWhatTheyPlayToTheSameRows() throws {
        let early = try ServiceLyricSearch(
            response: Data(Self.earlyBody.utf8), connection: Self.connection(), isMatching: true
        )
        let full = try ServiceLyricSearch(response: Data(Self.body.utf8), connection: Self.connection())

        #expect(early.hits.map(\.title) == ["Dreamstate", "Walk"])
        #expect(early.hits.allSatisfy { $0.isMatching && $0.track == nil && $0.trackIDs.isEmpty })
        // The answer's own `resolved` says which of the two it is, whatever was asked.
        let marked = Self.earlyBody.replacingOccurrences(of: #"{"results":"#, with: #"{"resolved":false,"results":"#)
        #expect(
            try ServiceLyricSearch(response: Data(marked.utf8), connection: Self.connection()).hits.allSatisfy(
                \.isMatching))
        let whole = Self.body.replacingOccurrences(of: #"{"results":"#, with: #"{"resolved":true,"results":"#)
        let asked = try ServiceLyricSearch(response: Data(whole.utf8), connection: Self.connection(), isMatching: true)
        #expect(asked.hits.allSatisfy { !$0.isMatching })
        #expect(early.hits.first?.text == Self.line)
        #expect(early.unavailable == ["QQ Music"])
        // The rows stay where they are when the second answer comes: the same ids, now with songs to play.
        #expect(early.hits.map(\.id) == full.hits.map(\.id))
        #expect(full.hits.allSatisfy { !$0.isMatching })
        #expect(full.hits.first?.track?.id == "ext-deezer-song-1")

        // Before its ids are known, a song already among the library's matches is told by title and artist.
        let library = LyricSearchHit(
            itemId: "library-song", title: "dreamstate", artist: "Stonefox", album: nil, albumId: nil,
            isExternal: false,
            text: Self.line, startMs: nil, endMs: nil, before: nil, after: nil, highlights: [], score: 1,
            source: .init(id: "stored", name: "Stored lyrics")
        )
        #expect(early.excluding([library]).map(\.title) == ["Walk"])
        // The same holds once matched: a service's own copy of a song the library's match shows isn't a second row.
        var walk = library
        walk.title = "Walk"
        walk.artist = "Griff"
        #expect(full.excluding([walk]).map(\.title) == ["Dreamstate"])
        // Without the second answer nothing is being looked for any more.
        #expect(early.settled.hits.allSatisfy { !$0.isMatching && $0.track == nil })
    }

    @Test func eachSongSaysWhetherItsMatchIsStillToCome() throws {
        // The whole answer after the server's time limit: one matched, one cut off, one that plays nothing.
        let body = #"""
            {"resolved":true,"results":[
              {"title":"Dreamstate","artist":"Stonefox","line":{"text":"walk"},"highlights":[],"matchState":"matched",
               "provider":{"id":"neteaselyrics","name":"NetEase","iconUrl":null,"glyphUrl":null},"track":\#(Self.track)},
              {"title":"Walk","artist":"Griff","line":{"text":"walk"},"highlights":[],"matchState":"pending",
               "provider":{"id":"neteaselyrics","name":"NetEase","iconUrl":null,"glyphUrl":null},"track":null},
              {"title":"Higher Than This","artist":"Vallis Alps","line":{"text":"walk"},"highlights":[],"matchState":"none",
               "provider":{"id":"neteaselyrics","name":"NetEase","iconUrl":null,"glyphUrl":null},"track":null}
            ],"providers":[]}
            """#
        let search = try ServiceLyricSearch(response: Data(body.utf8), connection: Self.connection())
        #expect(search.hits.map(\.isMatching) == [false, true, false])
        #expect(search.hasPending)
        #expect(search.hits.first?.track != nil)
        #expect(!search.settled.hasPending && search.settled.hits.count == 3)
    }

    @Test func eachSongCarriesTheServicesCoverFromTheFirstAnswer() throws {
        let body = #"""
            {"resolved":false,"results":[
              {"title":"Walk","artist":"Griff","line":{"text":"walk"},"highlights":[],"matchState":"pending",
               "provider":{"id":"neteaselyrics","name":"NetEase","iconUrl":null,"glyphUrl":null},"track":null,
               "artwork":{"url":"/allstarr/v1/search/lyrics/services/art/abc123"}},
              {"title":"Higher Than This","artist":"Vallis Alps","line":{"text":"walk"},"highlights":[],
               "matchState":"pending","provider":{"id":"neteaselyrics","name":"NetEase","iconUrl":null,"glyphUrl":null},
               "track":null,"artwork":null}
            ],"providers":[]}
            """#
        let search = try ServiceLyricSearch(response: Data(body.utf8), connection: Self.connection())
        #expect(
            search.hits.first?.cover?.absoluteString
                == "https://music.test/music/allstarr/v1/search/lyrics/services/art/abc123?w=300")
        #expect(search.hits.last?.cover == nil)
    }

    @Test func aServiceThatFoundTheSameSongTwiceGivesTwoRowsWithTheirOwnIds() throws {
        let twice = #"""
            {"query": "walk", "results": [
              {"title": "Walk", "artist": "Griff", "line": {"text": "walk"}, "highlights": [],
               "provider": {"id": "neteaselyrics", "name": "NetEase", "iconUrl": null, "glyphUrl": null}},
              {"title": "Walk", "artist": "Griff", "line": {"text": "walk on"}, "highlights": [],
               "provider": {"id": "neteaselyrics", "name": "NetEase", "iconUrl": null, "glyphUrl": null}}
            ], "providers": []}
            """#
        let early = try ServiceLyricSearch(response: Data(twice.utf8), connection: Self.connection(), isMatching: true)
        #expect(early.hits.count == 2 && Set(early.hits.map(\.id)).count == 2)
        // Once matched, two hits that play nothing different are one row, as before.
        let full = try ServiceLyricSearch(response: Data(twice.utf8), connection: Self.connection())
        #expect(full.hits.count == 1 && full.hits.first?.id == early.hits.first?.id)
    }

    @Test func aSongAlreadyAmongTheLibrarysMatchesIsNotShownTwice() throws {
        let search = try ServiceLyricSearch(response: Data(Self.body.utf8), connection: Self.connection())
        let library = LyricSearchHit(
            itemId: "ext-deezer-song-1", title: "Dreamstate", artist: "Stonefox", album: nil, albumId: nil,
            isExternal: true,
            text: Self.line, startMs: nil, endMs: nil, before: nil, after: nil, highlights: [], score: 1,
            source: .init(id: "stored", name: "Stored lyrics")
        )

        #expect(search.excluding([]).map(\.title) == ["Dreamstate", "Walk"])
        #expect(search.excluding([library]).map(\.title) == ["Walk"])
    }

    @Test func theSearchAsksTheServicesResourceWithTheLine() async throws {
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            return (try Self.response(request), Data(Self.body.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        let found = try await Self.service(server).searchLyricsAtServices("  \(Self.line) ", session: server.session)

        #expect(found?.hits.count == 2)
        let request = try #require(requests.withLock { $0.first })
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path == "/music/allstarr/v1/search/lyrics/services")
        #expect(components.queryItems?.first { $0.name == "q" }?.value == Self.line)
        #expect(components.queryItems?.first { $0.name == "limit" }?.value == "10")
        #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("test-token") == true)
    }

    @Test func theFirstAnswerIsAskedForOnlyOfAServerThatGivesTwo() async throws {
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            return (try Self.response(request), Data(Self.earlyBody.utf8))
        }
        defer { withExtendedLifetime(server) {} }

        let old = try await Self.service(server).searchLyricsAtServices(
            Self.line, resolvesTracks: false, session: server.session)
        #expect(old == nil && requests.withLock { $0.isEmpty })

        let found = try await Self.service(server, twoAnswers: true)
            .searchLyricsAtServices(Self.line, resolvesTracks: false, session: server.session)
        #expect(found?.hits.count == 2 && found?.hits.allSatisfy(\.isMatching) == true)
        let url = try #require(requests.withLock { $0.first }?.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first { $0.name == "resolve" }?.value == "false")
    }

    @Test func aServerWithoutTheSearchIsNotAsked() async throws {
        let server = ServerTestSession { request in
            Issue.record("No request expected")
            return (try Self.response(request), Data())
        }
        defer { withExtendedLifetime(server) {} }

        let found = try await Self.service(server, supported: false).searchLyricsAtServices(
            Self.line, session: server.session)

        #expect(found == nil)
    }

    private static func connection(_ address: URL = URL(string: "https://music.test")!) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: address.appending(path: "music"),
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device", userId: "user", isAllstarr: true
        )
    }

    private static func service(
        _ server: ServerTestSession, supported: Bool = true, twoAnswers: Bool = false
    ) -> AllstarrService {
        AllstarrService(
            connection: connection(server.address),
            capabilities: AllstarrCapabilities(
                serverVersion: "2", apiVersion: 2,
                features: [
                    "lyricsSearchServices": supported, "lyricsSearchServicesResolve": twoAnswers,
                ])
        )
    }

    private static func response(_ request: URLRequest) throws -> HTTPURLResponse {
        let url = try #require(request.url)
        return try #require(
            HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
            ))
    }

    private static let track = #"""
        {"id":"trk_dream","aliases":["ext-deezer-song-1"],"isExternal":true,"libraryItemId":null,
         "provider":{"id":"deezer","name":"Deezer","iconUrl":null,"glyphUrl":null},"externalIds":{},
         "title":"Dreamstate","artists":[{"id":"art_1","name":"Stonefox","aliases":["ext-deezer-artist-9"]}],
         "albumArtists":[],"featuring":[],
         "album":{"id":"alb_1","name":"Dreamstate","aliases":["ext-deezer-album-7"]},"disc":1,"track":1,"durationMs":201000,
         "year":2016,"explicit":false,
         "artwork":{"url":"/artwork/trk_dream"},
         "format":{"container":"flac","codec":"flac","bitrate":null,"sampleRate":44100,"bitDepth":16,"channels":2,"isLossless":true},
         "trackGainDb":null,"albumGainDb":null,"saved":false,"playCount":0,"lastPlayedAt":null,
         "keep":{"state":"none","progress":null},"match":null,"lyrics":{"available":true,"format":"line","source":"neteaselyrics"}}
        """#

    /// The first of the two answers (`resolve=false`): the same hits with `track` left out.
    private static let earlyBody = #"""
        {"results":[
          {"title":"Dreamstate","artist":"Stonefox","line":{"text":"Something in the way that you walk"},
           "highlights":[{"start":0,"length":9},{"start":30,"length":20}],
           "provider":{"id":"neteaselyrics","name":"NetEase","iconUrl":null,"glyphUrl":null}},
          {"title":"Walk","artist":"Griff","line":{"text":"Something in the way that you walk"},"highlights":[],
           "provider":{"id":"neteaselyrics","name":"NetEase","iconUrl":null,"glyphUrl":null}}
        ],"providers":[{"id":"neteaselyrics","name":"NetEase","state":"ok"},{"id":"qqlyrics","name":"QQ Music","state":"unavailable"}]}
        """#

    private static let body = #"""
        {"results":[
          {"title":"Dreamstate","artist":"Stonefox","line":{"text":"Something in the way that you walk"},
           "highlights":[{"start":0,"length":9},{"start":30,"length":20}],
           "provider":{"id":"neteaselyrics","name":"NetEase","iconUrl":null,"glyphUrl":null},"track":\#(track)},
          {"title":"Walk","artist":"Griff","line":{"text":"Something in the way that you walk"},"highlights":[],
           "provider":{"id":"neteaselyrics","name":"NetEase","iconUrl":null,"glyphUrl":null},"track":null}
        ],"providers":[{"id":"neteaselyrics","name":"NetEase","state":"ok"},{"id":"qqlyrics","name":"QQ Music","state":"unavailable"}]}
        """#
}
