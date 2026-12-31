import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import SongbirdModels
import Testing

@MainActor
@Suite(.patientLimit)
struct HomeMixSourceTests {
    /// Right after a sign-in the server's capabilities aren't known yet, so Home shows the app's own mixes; once
    /// they arrive and the server keeps mixes of its own, those take the section's place at once instead of the
    /// app's mixes staying until the server's list answers.
    @Test func theServersMixesReplaceTheAppsOwnOnceItsCapabilitiesArrive() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "Home Mix Source \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "home-mix-source-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = HomeMixSourceTransport()
        let accountID = UUID()
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
            deviceId: "device", userId: "listener", isAllstarr: true
        )
        let model = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: HomeFirstLoad(),
            savedPages: SavedPageStore(directory: directory), offlineMode: OfflineModeMemory(defaults: defaults)
        )

        let unknown = HomeSourceID(accountID: accountID, connection: connection)
        #expect(!unknown.supportsMixes)
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-03T12:00:00Z"))
        await model.load(connection: connection, source: unknown, now: now)
        #expect(model.storedMixes == nil)
        #expect(model.feed?.madeForYou.map(\.id) == ["heavy-rotation"])

        let capabilities = AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: ["mixes": true])
        let known = HomeSourceID(accountID: accountID, connection: connection, capabilities: capabilities)
        #expect(known.supportsMixes)
        await model.prepare(connection: connection, source: known, capabilities: capabilities)
        #expect(model.storedMixes == [])
        #expect(!known.makesOwnMixes)

        // And back: a server that stops keeping mixes shows the app's own again.
        await model.prepare(connection: connection, source: unknown)
        #expect(model.storedMixes == nil)
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
    }
}

/// Answers every library request with a few played songs.
private actor HomeMixSourceTransport: ClientTransport {
    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        let songs = (0..<8).map {
            #"{"Id":"song-\#($0)","Type":"Audio","Name":"Song","AlbumId":"album","UserData":{"PlayCount":10,"LastPlayedDate":"2026-11-02T12:00:00Z"}}"#
        }.joined(separator: ",")
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data("{\"Items\":[\(songs)]}".utf8)))
    }
}
