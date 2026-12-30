import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct AllstarrTrackFactsTests {
    @Test func eachAskedIdGetsTheFactsOfTheTrackThatNamesIt() throws {
        let body = #"""
            {"tracks":[\#(Self.track(id: "trk_1", aliases: ["ext-deezer-song-1"], library: nil, saved: true)),
                       \#(Self.track(id: "trk_2", aliases: [], library: "library-2", saved: false))],
             "missing":["gone"]}
            """#
        let values = try AllstarrTrackFacts.values(
            from: Data(body.utf8), asked: ["ext-deezer-song-1", "library-2", "trk_1", "gone"],
            connection: Self.connection()
        )
        // The facts carry the id that was asked, whichever spelling the server answered with.
        #expect(values["ext-deezer-song-1"]?.id == "ext-deezer-song-1")
        #expect(values["ext-deezer-song-1"]?.saved == true)
        #expect(values["ext-deezer-song-1"]?.isExternal == true)
        #expect(values["ext-deezer-song-1"]?.provider?.name == "Deezer")
        #expect(
            values["ext-deezer-song-1"]?.audio
                == AllstarrAudioFacts(codec: "flac", bitDepth: 16, sampleRate: 44_100, bitrate: nil))
        #expect(values["ext-deezer-song-1"]?.keep.state == .kept)
        #expect(values["ext-deezer-song-1"]?.lyrics.available == true)
        #expect(values["ext-deezer-song-1"]?.canonicalRecordingId == "recording-trk_1")
        #expect(values["library-2"]?.id == "library-2" && values["library-2"]?.saved == false)
        #expect(values["trk_1"]?.id == "trk_1")
        // An id the server doesn't know is left out.
        #expect(values["gone"] == nil)
        #expect(values.count == 3)
    }

    /// A recording one service has alone is named by that service; the server leaves the field out for every other song.
    @Test func aSongOnlyOneServiceHasIsTold() throws {
        func facts(_ field: String) throws -> ItemFacts {
            let body = #"""
                {"tracks":[{"id":"trk_1","aliases":["ext-orbit-song-1"],"libraryItemId":null,"canonicalRecordingId":"rec",
                  \#(field)"isExternal":true,"provider":{"id":"orbit","name":"Orbit","iconUrl":null,"glyphUrl":null},
                  "format":null,"explicit":null,"saved":false,"playCount":0,"lastPlayedAt":null,
                  "keep":{"state":"none","progress":null},"match":null,
                  "lyrics":{"available":false,"format":null,"source":null}}],"missing":[]}
                """#
            let values = try AllstarrTrackFacts.values(
                from: Data(body.utf8), asked: ["ext-orbit-song-1"], connection: Self.connection())
            return try #require(values["ext-orbit-song-1"])
        }
        #expect(try facts(#""onlyAtProvider":true,"#).isOnlyAtProvider)
        #expect(try !facts("").isOnlyAtProvider)
    }

    @Test func theFactsAloneReadWithoutTheRestOfTheTrack() throws {
        let body = #"""
            {"tracks":[{"id":"trk_1","aliases":["ext-deezer-song-1"],"libraryItemId":null,"canonicalRecordingId":null,
              "isExternal":true,"provider":{"id":"deezer","name":"Deezer","iconUrl":null,"glyphUrl":null},
              "format":{"container":"m4a","codec":"alac","bitrate":null,"sampleRate":48000,"bitDepth":24},
              "explicit":true,"saved":false,"playCount":0,"lastPlayedAt":null,
              "keep":{"state":"none","progress":null},"match":{"state":"matched","confidence":0.9,"authority":"server"},
              "lyrics":{"available":false,"format":null,"source":null}}],"missing":[]}
            """#
        let values = try AllstarrTrackFacts.values(
            from: Data(body.utf8), asked: ["ext-deezer-song-1"], connection: Self.connection())
        let facts = try #require(values["ext-deezer-song-1"])
        // The codec is the label.
        #expect(facts.audio == AllstarrAudioFacts(codec: "alac", bitDepth: 24, sampleRate: 48_000, bitrate: nil))
        #expect(facts.explicit == true && facts.match?.state == "matched" && facts.isrc == nil)
    }

    @Test func damagedPartsOfAFileAreReadInSeconds() throws {
        let track = Self.track(id: "trk_1", aliases: [], library: "library-1", saved: false)
        let ranges = #"[{"startMs":21180,"endMs":29910},{"startMs":5,"endMs":5}]"#
        let damaged =
            track.dropLast() + #","fileDamage":{"checkedAt":"2026-12-20T18:04:11+00:00","ranges":\#(ranges)}}"#
        let whole = Self.track(id: "trk_2", aliases: [], library: "library-2", saved: false)
        let values = try AllstarrTrackFacts.values(
            from: Data(#"{"tracks":[\#(damaged),\#(whole)],"missing":[]}"#.utf8), asked: ["library-1", "library-2"],
            connection: Self.connection())
        #expect(values["library-1"]?.damagedParts == [21.18...29.91])
        #expect(values["library-2"]?.damagedParts == [])
    }

    @Test func aTrackThisBuildCannotReadDoesNotLoseTheOthers() throws {
        let body =
            #"{"tracks":[{"id":"trk_bad"},\#(Self.track(id: "trk_2", aliases: [], library: "library-2", saved: true))],"missing":[]}"#
        let values = try AllstarrTrackFacts.values(
            from: Data(body.utf8), asked: ["trk_bad", "library-2"], connection: Self.connection())
        #expect(values.keys.sorted() == ["library-2"])
    }

    @Test func aServerWithTrackFactsIsAskedForTracksAndAnOlderOneIsNot() async throws {
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                ))
            let body =
                #"{"tracks":[\#(Self.track(id: "trk_1", aliases: ["ext-deezer-song-1"], library: nil, saved: true))],"missing":["library-9"]}"#
            return (response, Data(body.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let service = AllstarrService(
            connection: Self.connection(server.address),
            capabilities: AllstarrCapabilities(
                serverVersion: "2", apiVersion: 2,
                features: [
                    "itemDetails": true, "tracks": true, "tracksFacts": true,
                ]),
            detailsCoalescing: .zero, session: server.session
        )
        #expect(service.readsFactsFromTracks)

        let values = await service.details(for: ["ext-deezer-song-1", "library-9"])

        #expect(values["ext-deezer-song-1"]?.saved == true)
        #expect(values["library-9"] == nil)
        let request = try #require(requests.withLock { $0.first })
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        // The facts alone are asked for: the rows already have each song's names and cover.
        #expect(components.path == "/music/allstarr/v1/tracks/facts")
        let ids = try #require(components.queryItems?.first { $0.name == "ids" }?.value)
        #expect(Set(ids.split(separator: ",").map(String.init)) == ["ext-deezer-song-1", "library-9"])
        #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("test-token") == true)
        // Both answers are kept: asking again makes no second request.
        _ = await service.details(for: ["ext-deezer-song-1", "library-9"])
        #expect(requests.withLock { $0.count } == 1)

        // A server that can only send whole tracks is asked nothing: that read measured several times slower, and
        // its songs have no facts, as on a plain server.
        let older = AllstarrService(
            connection: Self.connection(server.address),
            capabilities: AllstarrCapabilities(
                serverVersion: "2", apiVersion: 2,
                features: [
                    "itemDetails": true, "tracks": true,
                ]),
            detailsCoalescing: .zero, session: server.session
        )
        #expect(!older.readsFactsFromTracks)
        #expect(await older.details(for: ["ext-deezer-song-2"]).isEmpty)
        #expect(requests.withLock { $0.count } == 1)
    }

    private static func connection(_ address: URL = URL(string: "https://music.test")!) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: address.appending(path: "music"),
            authorization: #"MediaBrowser Client="Songbird", Token="test-token""#,
            deviceId: "device", userId: "user", isAllstarr: true
        )
    }

    private static func track(id: String, aliases: [String], library: String?, saved: Bool) -> String {
        let aliasList = aliases.map { "\"\($0)\"" }.joined(separator: ",")
        let libraryId = library.map { "\"\($0)\"" } ?? "null"
        let provider = library == nil ? #"{"id":"deezer","name":"Deezer","iconUrl":null,"glyphUrl":null}"# : "null"
        return #"""
            {"id":"\#(id)","aliases":[\#(aliasList)],"canonicalRecordingId":"recording-\#(id)","isExternal":\#(library == nil),
             "libraryItemId":\#(libraryId),"provider":\#(provider),"externalIds":{"isrc":"USABC2600001"},
             "title":"Dreamstate","artists":[{"id":"art_1","name":"Stonefox"}],"albumArtists":[],"featuring":[],
             "album":{"id":"alb_1","name":"Dreamstate"},"disc":1,"track":1,"durationMs":201000,"year":2016,"explicit":false,
             "artwork":{"url":"/artwork/\#(id)"},
             "format":{"container":"flac","codec":"flac","bitrate":null,"sampleRate":44100,"bitDepth":16,"channels":2,"isLossless":true},
             "trackGainDb":null,"albumGainDb":null,"saved":\#(saved),"playCount":3,"lastPlayedAt":"2026-11-16T10:00:00Z",
             "keep":{"state":"kept","progress":1},"match":null,"lyrics":{"available":true,"format":"line","source":"neteaselyrics"}}
            """#
    }
}
