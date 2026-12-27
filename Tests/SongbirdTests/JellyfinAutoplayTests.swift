import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

struct JellyfinAutoplayTests {
    private func library(_ transport: AutoplayTestTransport) -> JellyfinLibrary {
        JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
                deviceId: "device", userId: "user", isAllstarr: false
            ),
            transport: transport
        )
    }

    @Test func aSongWithNoMixFallsBackToItsArtistsMix() async throws {
        let transport = AutoplayTestTransport(mixes: ["artist": ["a1", "a2"]])
        let tracks = try await library(transport).similarTracks(to: "song")
        #expect(tracks.map(\.id) == ["a1", "a2"])
    }

    @Test func theAlbumsMixIsNextWhenTheArtistHasNone() async throws {
        let transport = AutoplayTestTransport(mixes: ["album": ["b1"]])
        let tracks = try await library(transport).similarTracks(to: "song")
        #expect(tracks.map(\.id) == ["b1"])
    }

    @Test func theArtistsSongsShuffleInWhenNoMixHasAnything() async throws {
        let transport = AutoplayTestTransport(mixes: [:], artistSongs: ["c1", "song", "c2"])
        let tracks = try await library(transport).similarTracks(to: "song")
        #expect(tracks.map(\.id) == ["c1", "c2"])
    }

    @Test func theSongsOwnMixStillComesFirst() async throws {
        let transport = AutoplayTestTransport(mixes: ["song": ["d1"], "artist": ["a1"]])
        let tracks = try await library(transport).similarTracks(to: "song")
        #expect(tracks.map(\.id) == ["d1"])
    }

    @Test func anArtistsRadioIsTheServersMixForThem() async throws {
        let transport = AutoplayTestTransport(mixes: ["artist": ["a1", "a2"]], artistSongs: ["c1"])
        let tracks = try await library(transport).artistRadio(id: "artist", limit: 50)
        #expect(tracks.map(\.id) == ["a1", "a2"])
    }

    @Test func anArtistWithNoMixHasTheirOwnSongsForARadio() async throws {
        let transport = AutoplayTestTransport(mixes: [:], artistSongs: ["c1", "c2", "c3"])
        let tracks = try await library(transport).artistRadio(id: "artist", limit: 2)
        #expect(tracks.count == 2)
        #expect(Set(tracks.map(\.id)).isSubset(of: ["c1", "c2", "c3"]))
    }

    /// allstarr's autoplay is for songs and knows no artist: asked for one, it answers "not found".
    @Test func anArtistsRadioOnAllstarrStartsFromOneOfTheirSongs() async throws {
        let asked = Mutex<[String]>([])
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            asked.withLock { $0.append(url.path) }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil))
            return (response, Data(#"{"tracks":[\#(Self.recommended)],"next":null}"#.utf8))
        }
        let library = JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: server.address, authorization: "test-authorization", deviceId: "device", userId: "user",
                isAllstarr: true
            ),
            transport: AutoplayTestTransport(mixes: ["artist": ["a1"]], artistSongs: ["c1"])
        )
        let tracks = try await library.artistRadio(id: "artist", limit: 50, session: server.session)
        #expect(tracks.map(\.id) == ["c1", "r1"])
        #expect(asked.withLock { $0 } == ["/allstarr/v1/tracks/c1/autoplay"])
    }

    private static let recommended = """
        {"id":"trk-r1","aliases":["r1"],"isExternal":true,"libraryItemId":null,"provider":null,"externalIds":{},\
        "title":"Recommended","artists":[{"id":"artist-1","name":"Artist"}],\
        "albumArtists":[{"id":"artist-1","name":"Artist"}],"featuring":[],"album":null,"disc":null,"track":null,\
        "durationMs":1000,"year":null,"explicit":false,"artwork":null,"format":null,"trackGainDb":null,\
        "albumGainDb":null,"saved":false,"playCount":null,"lastPlayedAt":null,\
        "keep":{"state":"none","progress":null},"match":null,\
        "lyrics":{"available":false,"format":null,"source":null}}
        """
}

private actor AutoplayTestTransport: ClientTransport {
    let mixes: [String: [String]]
    let artistSongs: [String]

    init(mixes: [String: [String]], artistSongs: [String] = []) {
        self.mixes = mixes
        self.artistSongs = artistSongs
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let ids: [String]
        var json: String?
        switch operationID {
        case "GetInstantMixFromItem":
            let seed = mixes.keys.first { request.path?.contains("/Items/\($0)/InstantMix") == true }
            ids = seed.flatMap { mixes[$0] } ?? []
        case "GetSimilarItems":
            ids = []
        case "GetItem":
            ids = []
            json =
                #"{"Id":"song","Name":"Song","Type":"Audio","AlbumId":"album","AlbumArtists":[{"Name":"Artist","Id":"artist"}]}"#
        default:
            ids = artistSongs
        }
        let items = ids.map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"Audio","RunTimeTicks":2000000000}"# }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        let text = json ?? #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count)}"#
        return (response, HTTPBody(Data(text.utf8)))
    }
}
