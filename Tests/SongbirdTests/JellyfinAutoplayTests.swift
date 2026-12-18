import Foundation
import HTTPTypes
import OpenAPIRuntime
import SongbirdModels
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
