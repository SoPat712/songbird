import Foundation
import HTTPTypes
import OpenAPIRuntime
import ServerKit
import Testing

@MainActor
@Suite(.patientLimit)
struct HomeOfflineTests {
    @Test func offlineHomeShowsWhatItsLastLoadSavedAndAsksNothing() async throws {
        let directory = homeOfflineDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (memory, forget) = try homeOfflineMemory()
        defer { forget() }
        let store = SavedPageStore(directory: directory)
        let transport = HomeOfflineTransport()
        let accountID = UUID()
        let connection = homeOfflineConnection()
        let source = HomeSourceID(accountID: accountID, connection: connection)
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-03T12:00:00Z"))

        let online = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: HomeFirstLoad(),
            savedPages: store, offlineMode: memory
        )
        await online.load(connection: connection, source: source, now: now)
        let asked = await transport.requestCount
        #expect(asked > 0)
        #expect(online.feed?.recentlyPlayed.count == 8)
        // iOS emptied Caches while the app was away; only the saved pages are left.
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)

        let offline = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: HomeFirstLoad(),
            savedPages: store, offlineMode: memory
        )
        await offline.load(
            musicConnection: MusicAccountConnection(connection), source: source, isOffline: true, now: now)
        await offline.refresh(now: now)

        #expect(await transport.requestCount == asked)
        #expect(offline.isOffline)
        #expect(offline.feed?.recentlyPlayed.map(\.id) == online.feed?.recentlyPlayed.map(\.id))
        #expect(offline.feed?.jumpBackIn.map(\.id) == online.feed?.jumpBackIn.map(\.id))
        #expect(offline.feed?.madeForYou.map(\.id) == online.feed?.madeForYou.map(\.id))
        #expect(offline.feed?.albums == online.feed?.albums)
        #expect(offline.playNow == online.playNow && offline.playNow != nil)
        #expect(offline.emptySections.isEmpty)
        #expect(!offline.isLoading && !offline.hasError)
        #expect(offline.failedSections.isEmpty)
    }

    @Test func offlineHomeWithNothingSavedKeepsItsSectionsAsPlaceholdersUntilTheServerIsBack() async throws {
        let directory = homeOfflineDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (memory, forget) = try homeOfflineMemory()
        defer { forget() }
        let transport = HomeOfflineTransport()
        let accountID = UUID()
        let connection = homeOfflineConnection()
        let source = HomeSourceID(accountID: accountID, connection: connection)
        let model = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: HomeFirstLoad(),
            savedPages: SavedPageStore(directory: directory), offlineMode: memory
        )

        await model.load(musicConnection: MusicAccountConnection(connection), source: source, isOffline: true)

        #expect(await transport.requestCount == 0)
        #expect(model.emptySections == source.visibleSections)
        #expect(!source.visibleSections.isEmpty)
        #expect(model.loadingSections.isEmpty)
        #expect(!model.isLoading && !model.hasError)
        #expect(model.failedSections.isEmpty)

        await model.load(musicConnection: MusicAccountConnection(connection), source: source, isOffline: false)
        #expect(await transport.requestCount > 0)
        #expect(!model.isOffline)
        #expect(model.emptySections.isEmpty)
        #expect(model.feed?.recentlyPlayed.count == 8)
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
    }

    @Test func aLaunchWithOfflineModeLastSeenOnStartsNoLoad() async throws {
        let directory = homeOfflineDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (memory, forget) = try homeOfflineMemory()
        defer { forget() }
        let transport = HomeOfflineTransport()
        let accountID = UUID()
        let connection = homeOfflineConnection()
        let source = HomeSourceID(accountID: accountID, connection: connection)
        let model = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: HomeFirstLoad(),
            savedPages: SavedPageStore(directory: directory), offlineMode: memory
        )
        memory.remember(true, for: accountID)
        await model.prepare(connection: connection, source: source)

        model.startFirstLoad()
        await model.load(musicConnection: MusicAccountConnection(connection), source: source, isOffline: true)
        #expect(await transport.requestCount == 0)

        // With the switch last seen off, the same launch call loads as it always did.
        memory.remember(false, for: accountID)
        let next = HomeModel(
            makeLibrary: { JellyfinLibrary(connection: $0, transport: transport) }, firstLoad: HomeFirstLoad(),
            savedPages: SavedPageStore(directory: directory), offlineMode: memory
        )
        await next.prepare(connection: connection, source: source)
        next.startFirstLoad()
        await next.load(connection: connection, source: source)
        #expect(await transport.requestCount > 0)
        try await ResponseCache.shared.removeSnapshots(accountID: accountID)
    }
}

private func homeOfflineConnection() -> JellyfinConnection {
    JellyfinConnection(
        baseURL: URL(string: "https://music.example/jellyfin")!, authorization: "test-authorization",
        deviceId: "device", userId: "listener", isAllstarr: false
    )
}

private func homeOfflineDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appending(path: "Home Offline \(UUID().uuidString)", directoryHint: .isDirectory)
}

/// A memory of the Offline mode switch in defaults of its own, and what removes them again.
@MainActor
private func homeOfflineMemory() throws -> (OfflineModeMemory, @MainActor () -> Void) {
    let suite = "home-offline-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (OfflineModeMemory(defaults: defaults), { defaults.removePersistentDomain(forName: suite) })
}

/// Answers Home's requests at once and counts them.
private actor HomeOfflineTransport: ClientTransport {
    private(set) var requestCount = 0

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        requestCount += 1
        let json: String
        if request.path?.lowercased().contains("ids=") == true {
            json = #"{"Items":[{"Id":"album","Type":"MusicAlbum","Name":"Album"}]}"#
        } else {
            let songs = (0..<8).map {
                #"{"Id":"song-\#($0)","Type":"Audio","Name":"Song","AlbumId":"album","UserData":{"PlayCount":10,"LastPlayedDate":"2026-11-02T12:00:00Z"}}"#
            }.joined(separator: ",")
            json = "{\"Items\":[\(songs)]}"
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(Data(json.utf8)))
    }
}
