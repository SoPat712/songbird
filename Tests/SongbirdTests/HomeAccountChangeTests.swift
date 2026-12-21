import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

@MainActor
@Suite(.patientLimit)
struct HomeAccountChangeTests {
    /// Home puts the playing song on Recently played itself and keeps it there until the server lists the play. The
    /// next account's server never will.
    @Test func aSongNotedForOneAccountIsNotOnTheNextAccountsHome() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "Home Account \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(URL(string: "https://music.example.com/jellyfin"))
        let connection = JellyfinConnection(
            baseURL: url, authorization: "test-authorization", deviceId: "device", userId: "listener",
            isAllstarr: false
        )
        let model = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: HomeAccountChangeTransport()) },
            firstLoad: HomeFirstLoad(), savedPages: SavedPageStore(directory: directory)
        )
        let first = UUID()
        let second = UUID()

        await model.load(connection: connection, source: HomeSourceID(accountID: first, connection: connection))
        model.notePlayed(PlayableTrack(id: "noted", title: "Harbor Lights", artist: "The Tidelines"))
        #expect(model.feed?.recentlyPlayed.first?.id == "noted")

        await model.load(connection: connection, source: HomeSourceID(accountID: second, connection: connection))
        #expect(model.feed?.recentlyPlayed.isEmpty == false)
        #expect(model.feed?.recentlyPlayed.contains { $0.id == "noted" } == false)

        try await ResponseCache.shared.removeSnapshots(accountID: first)
        try await ResponseCache.shared.removeSnapshots(accountID: second)
    }
}

private struct HomeAccountChangeTransport: ClientTransport {
    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let json =
            if request.path?.lowercased().contains("ids=") == true {
                #"{"Items":[{"Id":"album","Type":"MusicAlbum","Name":"Album"}]}"#
            } else {
                #"{"Items":[{"Id":"song","Type":"Audio","Name":"Song","AlbumId":"album","UserData":{"PlayCount":3,"LastPlayedDate":"2026-11-02T12:00:00Z"}}]}"#
            }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
