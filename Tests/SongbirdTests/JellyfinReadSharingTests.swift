import Foundation
import GRDB
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession
import Persistence
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

@Suite(.patientLimit)
struct JellyfinReadSharingTests {
    @Test func concurrentPlaylistListsShareOneRequestAcrossLibraryInstances() async throws {
        let server = LibraryReadServer(holding: ["/Items"])
        let reads = JellyfinReadCache()
        let first = server.library(reads: reads)
        let second = server.library(reads: reads)
        let playlists = Task { try await first.playlists() }
        let adding = Task { try await second.playlistsForAdding() }
        let pins = Task { try await second.libraryPlaylists() }
        await reads.waitForWaiters(scope: first.readScope, operation: "playlists", count: 3)
        await server.replies.release("/Items")

        #expect(try await playlists.value.map(\.id) == ["playlist"])
        #expect(try await adding.value.map(\.id) == ["playlist"])
        #expect(try await pins.value.shown.map(\.id) == ["playlist"])
        #expect(await server.replies.requests(at: "/Items").count == 1)
    }

    @Test func recentPlaylistResultsAreReusedAndExpire() async throws {
        let server = LibraryReadServer()
        let instant = Mutex(ContinuousClock.now)
        let reads = JellyfinReadCache(now: { instant.withLock { $0 } })
        _ = try await server.library(reads: reads).playlists()
        instant.withLock { $0 = $0.advanced(by: .seconds(2)) }
        _ = try await server.library(reads: reads).playlistsForAdding()
        #expect(await server.replies.requests(at: "/Items").count == 1)

        instant.withLock { $0 = $0.advanced(by: .seconds(2)) }
        _ = try await server.library(reads: reads).playlists()
        #expect(await server.replies.requests(at: "/Items").count == 2)
    }

    @Test func capabilityChangesKeepHeaderDependentPlaylistRequestsSeparate() async throws {
        let server = LibraryReadServer(holding: ["/Items"])
        let reads = JellyfinReadCache()
        let first = server.library(reads: reads)
        let detected = server.library(reads: reads, isAllstarr: true)
        let beforeDetection = Task { try await first.playlists() }
        let afterDetection = Task { try await detected.playlistsForAdding() }
        await server.replies.waitForRequests(at: "/Items", count: 2)
        await server.replies.release("/Items")
        #expect(try await beforeDetection.value.map(\.id) == ["playlist"])
        #expect(try await afterDetection.value.map(\.id) == ["playlist"])
        let requests = await server.replies.requests(at: "/Items")
        #expect(requests.count == 2)
        #expect(requests.filter { $0.value(forHTTPHeaderField: "X-Allstarr-Title-Markers") == nil }.count == 1)
        #expect(requests.filter { $0.value(forHTTPHeaderField: "X-Allstarr-Title-Markers") == "none" }.count == 1)

        _ = try await first.item(id: "album")
        _ = try await detected.item(id: "album")
        #expect(await server.replies.requests(at: "/Items/album").count == 2)
    }

    @Test func failedPlaylistReadsCanBeRetriedImmediately() async throws {
        let server = LibraryReadServer()
        let library = server.library(reads: JellyfinReadCache())
        await server.replies.failNext("/Items")
        await #expect(throws: (any Error).self) { try await library.playlists() }
        #expect(try await library.playlists().map(\.id) == ["playlist"])
        #expect(await server.replies.requests(at: "/Items").count == 2)
    }

    @Test func librariesWithDifferentCredentialsDoNotShareResults() async throws {
        let server = LibraryReadServer()
        let reads = JellyfinReadCache()
        _ = try await server.library(reads: reads).playlists()
        let other = JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: server.session.address, authorization: "other-authorization", deviceId: "device",
                userId: "listener", isAllstarr: false
            ), transport: server.transport, reads: reads)
        _ = try await other.playlists()
        #expect(await server.replies.requests(at: "/Items").count == 2)
    }

    @Test(arguments: ["add", "remove", "move", "create", "pins", "favorite"])
    func editsInvalidateRecentListsAndEveryWriteGoesOut(edit: String) async throws {
        let server = LibraryReadServer()
        let library = server.library(reads: JellyfinReadCache())
        _ = try await library.playlists()
        for _ in 0..<2 {
            switch edit {
            case "add": try await library.add(["song"], toPlaylist: "playlist")
            case "remove": try await library.remove(entryIds: ["entry"], fromPlaylist: "playlist")
            case "move": try await library.move(entryId: "entry", inPlaylist: "playlist", to: 1)
            case "create": _ = try await library.createPlaylist(named: "New", itemIds: [])
            case "pins": try await library.setPins([PinReference(kind: .playlist, id: "playlist")])
            default: try await library.setFavorite(true, itemId: "album")
            }
        }
        let playlists = try await library.playlists()
        #expect(playlists.first?.name == "Playlist 2")
        #expect(await server.replies.requests(at: "/Items").filter { $0.httpMethod == "GET" }.count == 2)
        #expect(await server.replies.writes.count == 2)
    }

    @Test func anEditDoesNotJoinOrRetainAnOlderPlaylistFlight() async throws {
        let server = LibraryReadServer(holding: ["/Items"])
        let reads = JellyfinReadCache()
        let library = server.library(reads: reads)
        let older = Task { try await library.playlists() }
        await server.replies.waitForRequests(at: "/Items", count: 1)
        try await library.add(["song"], toPlaylist: "playlist")
        let newer = Task { try await library.playlists() }
        await server.replies.waitForRequests(at: "/Items", count: 2)
        await server.replies.release("/Items")

        #expect(try await older.value.first?.name == "Playlist 0")
        #expect(try await newer.value.first?.name == "Playlist 1")
        #expect(try await library.playlists().first?.name == "Playlist 1")
        #expect(await server.replies.requests(at: "/Items").count == 2)
    }

    @Test func aCancelledReaderLeavesTheSharedPlaylistRequestForOtherReaders() async throws {
        let server = LibraryReadServer(holding: ["/Items"])
        let reads = JellyfinReadCache()
        let library = server.library(reads: reads)
        let leaving = Task { try await library.playlists() }
        let staying = Task { try await library.playlists() }
        await reads.waitForWaiters(scope: library.readScope, operation: "playlists", count: 2)
        leaving.cancel()
        await #expect(throws: CancellationError.self) { try await leaving.value }
        await server.replies.release("/Items")
        #expect(try await staying.value.map(\.id) == ["playlist"])
        #expect(await server.replies.requests(at: "/Items").count == 1)
    }

    @Test func albumSongsArtistShelfAndHeaderShareAlbumMetadata() async throws {
        let server = LibraryReadServer(holding: ["/Items/album"])
        let reads = JellyfinReadCache()
        let library = server.library(reads: reads)
        let album = Task { try await library.album(id: "album", includesMoreFromArtist: false) }
        let shelf = Task { try await server.library(reads: reads).moreFromArtist(ofAlbum: "album") }
        let header = Task { try await server.library(reads: reads).item(id: "album") }
        await reads.waitForWaiters(scope: library.readScope, operation: "item", count: 3)
        await server.replies.release("/Items/album")
        #expect(try await album.value.summary.id == "album")
        #expect(try await shelf.value.isEmpty)
        #expect(try await header.value.id == "album")
        _ = try await library.item(id: "album")
        #expect(await server.replies.requests(at: "/Items/album").count == 1)
    }

    @MainActor
    @Test func accountSwitchAndHidesInvalidateRecentPlaylistResults() async throws {
        let server = LibraryReadServer()
        let writer = try DatabaseQueue()
        let database = try AppDatabase(writer)
        let first = server.account(userId: "first", createdAt: Date(timeIntervalSince1970: 1))
        let second = server.account(userId: "second")
        try await writer.write { db in
            try first.insert(db)
            try second.insert(db)
        }
        let accounts = server.accounts(database: database)
        await accounts.load()
        #expect(accounts.currentAccountId == first.id)
        let connection = try #require(accounts.currentConnection)
        let library = JellyfinLibrary(connection: connection, transport: server.transport)
        _ = try await library.playlists()
        await accounts.switchTo(second.id)
        _ = try await library.playlists()
        #expect(await server.replies.requests(at: "/Items").count == 2)

        await accounts.switchTo(first.id)
        let playlist = try #require(try await library.playlists().first)
        accounts.hiddenPlaylists.hide(playlist, for: first.id)
        let hiddenConnection = try #require(accounts.currentConnection)
        let shown = try await JellyfinLibrary(connection: hiddenConnection, transport: server.transport).playlists()
        #expect(shown.isEmpty)
        #expect(await server.replies.requests(at: "/Items").count == 4)
        accounts.hiddenPlaylists.unhide(playlist.id, for: first.id)
    }

    @MainActor
    @Test func launchingAndLoadingAScreenProbesOnceAndDetectsCapabilitiesOnce() async throws {
        let server = LibraryReadServer()
        let writer = try DatabaseQueue()
        let database = try AppDatabase(writer)
        let account = server.account()
        try await writer.write { db in try account.insert(db) }
        let accounts = server.accounts(database: database)
        async let launch: Void = accounts.load()
        async let screen: Void = accounts.load()
        _ = await (launch, screen)
        let connection = try #require(accounts.currentConnection)
        _ = try await JellyfinLibrary(connection: connection, transport: server.transport).playlists()
        _ = try await ServerProbe(session: server.session.session).summary(at: connection.baseURL, reuseVerified: true)

        #expect(await server.replies.requests(at: "/System/Info/Public").count == 1)
        #expect(await server.replies.requests(at: "/allstarr/v1/session").count == 1)
    }

    @MainActor
    @Test func signingInReusesTheServerThatWasJustVerified() async throws {
        let server = LibraryReadServer()
        let database = try AppDatabase.makeInMemory()
        let accounts = server.accounts(database: database)
        await accounts.load()
        let summary = try await ServerProbe(session: server.session.session).firstReachable([server.session.address])
        let account = try await accounts.addAccount(
            server: summary,
            result: SignInResult(
                serverId: "server", userId: "listener", userName: "Listener", accessToken: "test-token")
        )
        #expect(accounts.currentAccountId == account.id)
        #expect(accounts.currentReachability == .reachable)
        #expect(await server.replies.requests(at: "/System/Info/Public").count == 1)
        #expect(await server.replies.requests(at: "/allstarr/v1/session").count == 1)
    }

    @MainActor
    @Test func anAvatarDoesNotRetryTheLaunchProbeWhenTheServerIsOffline() async throws {
        let server = LibraryReadServer()
        let writer = try DatabaseQueue()
        let database = try AppDatabase(writer)
        let account = server.account()
        try await writer.write { db in try account.insert(db) }
        await server.replies.failNext("/System/Info/Public")
        let accounts = server.accounts(database: database)
        await accounts.load()
        await accounts.loadUserImage(for: account.id)
        #expect(accounts.currentReachability == .unreachable)
        #expect(await server.replies.requests(at: "/System/Info/Public").count == 1)
        #expect(await server.replies.requests(at: "/Users/Me").isEmpty)
    }
}

private final class LibraryReadServer: Sendable {
    let replies: LibraryReadReplies
    let session: ServerTestSession
    let transport: LibraryReadTransport

    init(holding: Set<String> = []) {
        let replies = LibraryReadReplies(holding: holding)
        self.replies = replies
        session = ServerTestSession { try await replies.response(to: $0) }
        transport = LibraryReadTransport(session: session.session)
    }

    func library(reads: JellyfinReadCache, isAllstarr: Bool = false) -> JellyfinLibrary {
        JellyfinLibrary(
            connection: JellyfinConnection(
                baseURL: session.address, authorization: "test-authorization", deviceId: "device", userId: "listener",
                isAllstarr: isAllstarr
            ), transport: transport, reads: reads)
    }

    func account(userId: String = "listener", createdAt: Date = .now) -> Account {
        Account(
            serverId: "server", serverName: "Home", userId: userId, userName: userId, addresses: [session.address],
            createdAt: createdAt)
    }

    @MainActor
    func accounts(database: AppDatabase) -> AccountManager {
        let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
        let suite = "read-sharing.\(session.address.host()!)"
        return AccountManager(
            database: database, tokens: InMemoryTokenStore(), identity: identity,
            auth: JellyfinAuthClient(identity: identity, session: session.session),
            probe: ServerProbe(session: session.session), detector: AllstarrDetector(session: session.session),
            hiddenPlaylists: HiddenPlaylists(defaults: UserDefaults(suiteName: suite)!)
        )
    }
}

private actor LibraryReadTransport: ClientTransport {
    private let transport: URLSessionTransport

    init(session: URLSession) {
        transport = URLSessionTransport(configuration: .init(session: session))
    }

    func send(
        _ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        try await transport.send(request, body: body, baseURL: baseURL, operationID: operationID)
    }
}

private actor LibraryReadReplies {
    private var all: [URLRequest] = []
    private var revision = 0
    private var failures: Set<String> = []
    private var holding: Set<String>
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var requestWaiters: [(String, Int, CheckedContinuation<Void, Never>)] = []

    init(holding: Set<String>) { self.holding = holding }

    var writes: [URLRequest] { all.filter { $0.httpMethod != "GET" } }

    func failNext(_ path: String) { failures.insert(path) }

    func requests(at path: String) -> [URLRequest] { all.filter { $0.url?.path(percentEncoded: false) == path } }

    func waitForRequests(at path: String, count: Int) async {
        guard requests(at: path).count < count else { return }
        await withCheckedContinuation { requestWaiters.append((path, count, $0)) }
    }

    func release(_ path: String) {
        holding.remove(path)
        for continuation in held.removeValue(forKey: path) ?? [] { continuation.resume() }
    }

    func response(to request: URLRequest) async throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let path = url.path(percentEncoded: false)
        all.append(request)
        let ready = requestWaiters.filter { requests(at: $0.0).count >= $0.1 }
        requestWaiters.removeAll { requests(at: $0.0).count >= $0.1 }
        for waiter in ready { waiter.2.resume() }
        if failures.remove(path) != nil {
            throw URLError(.networkConnectionLost)
        }
        let json: String
        let status: Int
        if request.httpMethod != "GET" {
            revision += 1
            status = path == "/Playlists" || path.hasPrefix("/UserFavoriteItems/") ? 200 : 204
            json = path == "/Playlists" ? #"{"Id":"playlist"}"# : "{}"
        } else {
            status = 200
            switch path {
            case "/System/Info/Public": json = #"{"Id":"server","ServerName":"Home"}"#
            case "/allstarr/v1/session": json = #"{"serverVersion":"1","features":{}}"#
            case "/Items/album": json = #"{"Id":"album","Name":"Album","UserData":{"IsFavorite":false}}"#
            case "/Items/playlist": json = #"{"Id":"playlist","Name":"Playlist"}"#
            case "/DisplayPreferences/songbird-pins": json = #"{"CustomPrefs":{"pinnedPlaylists":"playlist"}}"#
            default:
                let types = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name.lowercased() == "includeitemtypes" }?.value
                json =
                    types == "Playlist"
                    ? #"{"Items":[{"Id":"playlist","Name":"Playlist \#(revision)","Type":"Playlist","ChildCount":1}],"TotalRecordCount":1}"#
                    : #"{"Items":[],"TotalRecordCount":0}"#
            }
        }
        if holding.contains(path) { await withCheckedContinuation { held[path, default: []].append($0) } }
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
            ))
        return (response, Data(json.utf8))
    }
}
