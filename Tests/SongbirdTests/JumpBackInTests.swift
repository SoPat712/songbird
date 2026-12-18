import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import Testing

struct JumpBackInTests {
    @Test(arguments: [false, true])
    func keepsTwentyFourUniqueTilesInRecentOrder(includesArtist: Bool) async throws {
        let songs = (0..<30).reversed().map { index in
            let artist =
                includesArtist && index < 5
                ? #", "ArtistItems":[{"Id":"favorite","Name":"Favorite artist"}]"# : ""
            let minute = String(format: "%02d", 59 - index)
            return
                #"{"Id":"song-\#(index)","Type":"Audio","Name":"Song","AlbumId":"\#(index)"\#(artist),"UserData":{"LastPlayedDate":"2026-11-02T11:\#(minute):00Z","PlayCount":1}}"#
        }
        let duplicate =
            #"{"Id":"older-song","Type":"Audio","Name":"Older song","AlbumId":"0","UserData":{"LastPlayedDate":"2026-11-01T12:00:00Z","PlayCount":1}}"#
        let transport = JumpBackInTransport(history: "{\"Items\":[\((songs + [duplicate]).joined(separator: ","))]}")
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!,
            authorization: "test-authorization", deviceId: "device", userId: "listener", isAllstarr: false
        )

        let tiles = try await JellyfinLibrary(connection: connection, transport: transport).homeJumpBackIn()

        var expected = (0..<(includesArtist ? 23 : 24)).map { "album-\($0)" }
        if includesArtist { expected.insert("artist-favorite", at: 1) }
        #expect(tiles.map(\.id) == expected)
        #expect(Set(tiles.map(\.id)).count == 24)
        #expect(tiles.map(\.playedAt) == tiles.map(\.playedAt).sorted(by: >))

        let requests = await transport.requests
        #expect(requests.count == 2)
        let queries = try requests.map(jumpBackInQuery)
        let historyQuery = try #require(queries.first { $0["ids"] == nil })
        #expect(historyQuery["limit"] == "50")
        #expect(historyQuery["sortBy"] == "DatePlayed")
        #expect(historyQuery["filters"] == "IsPlayed")
        let summaryQuery = try #require(queries.first { $0["ids"] != nil })
        let summaryIDs = try #require(summaryQuery["ids"]).split(separator: ",").map(String.init)
        let expectedIDs = (0..<(includesArtist ? 23 : 24)).map(String.init) + (includesArtist ? ["favorite"] : [])
        #expect(summaryIDs == expectedIDs)
    }
}

private func jumpBackInQuery(_ request: HTTPRequest) throws -> [String: String] {
    let path = try #require(request.path)
    let components = try #require(URLComponents(string: "https://music.example" + path))
    return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) {
        "\($0),\($1)"
    }
}

private actor JumpBackInTransport: ClientTransport {
    let history: String
    private(set) var requests: [HTTPRequest] = []

    init(history: String) {
        self.history = history
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        #expect(operationID == "GetItems")
        requests.append(request)
        let query = try jumpBackInQuery(request)
        let json: String
        if let ids = query["ids"] {
            let summaries = ids.split(separator: ",").map { id in
                id == "favorite"
                    ? #"{"Id":"favorite","Type":"MusicArtist","Name":"Favorite artist"}"#
                    : #"{"Id":"\#(id)","Type":"MusicAlbum","Name":"Album \#(id)","AlbumArtist":"Artist"}"#
            }
            json = "{\"Items\":[\(summaries.joined(separator: ","))]}"
        } else {
            json = history
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
