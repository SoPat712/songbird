import Foundation
import Persistence
import Synchronization
import Testing

@testable import Player
@testable import ServerKit

/// Jellyfin undoes a star given while its song plays when the song stops; the app sends it again then.
struct JellyfinPlayingFavoritesTests {
    private func key(_ item: String = "song", userId: String = "listener") -> JellyfinPlayingFavorites.Key {
        .init(userId: userId, itemId: item)
    }

    @Test func aStarGivenWhileTheSongPlaysIsSentAgainWhenItStops() async {
        let favorites = JellyfinPlayingFavorites()
        await favorites.reported(key(), session: "1", position: 0)
        await favorites.favoriteChanged(true, for: key())
        await favorites.reported(key(), session: "1", position: 10)

        let first = await favorites.stopped(key(), session: "1")
        #expect(first == .added)
        // Once is enough: the song's next play starts from the saved star.
        await favorites.reported(key(), session: "2", position: 0)
        let second = await favorites.stopped(key(), session: "2")
        #expect(second == nil)
    }

    @Test func aStarGivenWhileTheSongIsNotPlayingNeedsNothing() async {
        let favorites = JellyfinPlayingFavorites()
        await favorites.favoriteChanged(true, for: key())
        await favorites.reported(key(), session: "1", position: 0)
        let before = await favorites.stopped(key(), session: "1")
        #expect(before == nil)

        // Another song playing doesn't make this one's star a change during playback.
        await favorites.reported(key("other"), session: "2", position: 0)
        await favorites.favoriteChanged(true, for: key())
        let other = await favorites.stopped(key("other"), session: "2")
        let this = await favorites.stopped(key(), session: "2")
        #expect(other == nil)
        #expect(this == nil)
    }

    @Test func theLastChangeDuringThePlayIsTheOneSent() async {
        let favorites = JellyfinPlayingFavorites()
        await favorites.reported(key(), session: "1", position: 0)
        await favorites.favoriteChanged(true, for: key())
        await favorites.favoriteChanged(false, for: key())

        let sent = await favorites.stopped(key(), session: "1")
        #expect(sent == .removed)
    }

    @Test func aSongPlayingTwiceAtOnceSendsItsChangeAfterEachStop() async {
        let favorites = JellyfinPlayingFavorites()
        await favorites.reported(key(), session: "1", position: 0)
        await favorites.reported(key(), session: "2", position: 0)
        await favorites.favoriteChanged(true, for: key())

        let first = await favorites.stopped(key(), session: "1")
        let last = await favorites.stopped(key(), session: "2")
        let after = await favorites.stopped(key(), session: "2")
        #expect(first == .added)
        #expect(last == .added)
        #expect(after == nil)
    }

    @Test func listenersAreKeptApart() async {
        let favorites = JellyfinPlayingFavorites()
        await favorites.reported(key(), session: "1", position: 0)
        await favorites.favoriteChanged(true, for: key(userId: "someone else"))

        let sent = await favorites.stopped(key(), session: "1")
        #expect(sent == nil)
    }

    @Test func aChangeOutlastsTheAppBeingClosedDuringTheSong() async throws {
        let kept = try KeptFavorites()
        defer { kept.remove() }
        let before = try kept.launch()
        await before.reported(key("unchanged"), session: "0", position: 0)
        await before.reported(key(), session: "1", position: 0)
        await before.favoriteChanged(true, for: key())
        await before.reported(key(), session: "1", position: 42)

        let after = try kept.launch()
        let waiting = await after.interrupted(userId: "listener")
        #expect(waiting.map(\.key) == [key()])
        #expect(waiting.map(\.change) == [.added])
        #expect(waiting.first?.plays.map(\.session) == ["1"])
        #expect(waiting.first?.plays.map(\.position) == [42])
        #expect(await after.interrupted(userId: "someone else").isEmpty)
        // Its own stop is still on its way and will bring the star along.
        #expect(await after.interrupted(userId: "listener", stopping: ["1"]).isEmpty)
        #expect(await after.stopped(key(), session: "1") == .added)

        #expect(await after.interrupted(userId: "listener").isEmpty)
        #expect(await (try kept.launch()).interrupted(userId: "listener").isEmpty)
    }

    @Test func aStarChangedAgainAfterTheRestartIsTheOneSent() async throws {
        let kept = try KeptFavorites()
        defer { kept.remove() }
        let before = try kept.launch()
        await before.reported(key(), session: "1", position: 0)
        await before.favoriteChanged(true, for: key())

        let after = try kept.launch()
        await after.favoriteChanged(false, for: key())
        #expect(await after.interrupted(userId: "listener").map(\.change) == [.removed])
    }

    // MARK: The queue that reports the plays

    @Test func theQueueSendsTheStarAgainAfterTheStop() async throws {
        let server = try ReportServer()
        defer { server.close() }
        let favorites = JellyfinPlayingFavorites()
        let transport = server.transport(favorites)

        try await transport.send(server.report("started"), connection: server.connection())
        await favorites.favoriteChanged(true, for: key())
        try await transport.send(server.report("progress"), connection: server.connection())
        try await transport.send(server.report("stopped"), connection: server.connection())

        #expect(server.heard == ["Playing song", "Progress song", "Stopped song", "star song true"])
    }

    @Test func allstarrSendsItsStarsItself() async throws {
        let server = try ReportServer()
        defer { server.close() }
        let favorites = JellyfinPlayingFavorites()
        let transport = server.transport(favorites)

        try await transport.send(server.report("started"), connection: server.connection(isAllstarr: true))
        await favorites.favoriteChanged(true, for: key())
        try await transport.send(server.report("stopped"), connection: server.connection(isAllstarr: true))

        #expect(server.heard == ["Playing song", "Stopped song"])
    }

    @Test(arguments: [(TimeInterval(60), true), (3_600, false)])
    func aCutOffPlayIsEndedBeforeAnotherOneStarts(age: TimeInterval, isEnded: Bool) async throws {
        let kept = try KeptFavorites()
        defer { kept.remove() }
        let before = try kept.launch()
        await before.reported(key(), session: "old", position: 42, at: .now.addingTimeInterval(-age))
        await before.favoriteChanged(true, for: key())
        let server = try ReportServer()
        defer { server.close() }
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let queue = PendingReportQueue(database: { database }, transport: server.transport(try kept.launch()))
        try database.enqueueReport(server.report("started", session: "new"))

        await queue.configure(accountId: server.accountId, connection: server.connection(), online: true)

        // Jellyfin has ended a play by itself that it last heard of an hour ago.
        #expect(server.heard == (isEnded ? ["Stopped song"] : []) + ["star song true", "Playing song"])
        #expect(await (try kept.launch()).interrupted(userId: "listener").isEmpty)
    }

    @Test func aCutOffStarWaitsForTheServer() async throws {
        let kept = try KeptFavorites()
        defer { kept.remove() }
        let before = try kept.launch()
        await before.reported(key(), session: "old", position: 42)
        await before.favoriteChanged(true, for: key())
        let server = try ReportServer(isReachable: false)
        defer { server.close() }
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let queue = PendingReportQueue(database: { database }, transport: server.transport(try kept.launch()))

        await queue.configure(accountId: server.accountId, connection: server.connection(), online: true)

        #expect(server.heard.isEmpty)
        #expect(await (try kept.launch()).interrupted(userId: "listener").count == 1)
    }
}

/// The phone's own store, across launches.
private struct KeptFavorites {
    private let name = "playing-favorites-\(UUID().uuidString)"

    init() throws { _ = try #require(UserDefaults(suiteName: name)) }

    func launch() throws -> JellyfinPlayingFavorites {
        JellyfinPlayingFavorites(defaults: try #require(UserDefaults(suiteName: name)))
    }

    func remove() { UserDefaults.standard.removePersistentDomain(forName: name) }
}

/// Answers play reports and writes down what it hears, in order.
private final class ReportServer: Sendable {
    let accountId = UUID()
    private let address: URL
    private let session: URLSession
    private let log = Mutex<[String]>([])

    var heard: [String] { log.withLock { $0 } }

    init(isReachable: Bool = true) throws {
        let host = "\(UUID().uuidString.lowercased()).test"
        address = try #require(URL(string: "https://\(host)"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReportProtocol.self]
        session = URLSession(configuration: configuration)
        ReportProtocol.handlers.withLock { handlers in
            handlers[host] = { [weak self] request in
                guard isReachable else { return false }
                self?.log.withLock { $0.append("\(request.url?.lastPathComponent ?? "") song") }
                return true
            }
        }
    }

    func close() {
        session.invalidateAndCancel()
        _ = ReportProtocol.handlers.withLock { $0.removeValue(forKey: address.host() ?? "") }
    }

    func transport(_ favorites: JellyfinPlayingFavorites) -> URLSessionReportTransport {
        URLSessionReportTransport(session: session, favorites: favorites) { [self] isFavorite, itemId, _ in
            log.withLock { $0.append("star \(itemId) \(isFavorite)") }
        }
    }

    func connection(isAllstarr: Bool = false) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: address, authorization: "test-authorization", deviceId: "device", userId: "listener",
            isAllstarr: isAllstarr)
    }

    func report(_ kind: String, session: String = "session") -> PendingReportRecord {
        PendingReportRecord(
            accountId: accountId, sessionId: session, itemId: "song", kind: kind, position: 10, isPaused: false,
            method: "DirectPlay")
    }
}

// The handlers Mutex guards the registry; URLSession owns each protocol's request and client.
private final class ReportProtocol: URLProtocol, @unchecked Sendable {
    static let handlers = Mutex<[String: @Sendable (URLRequest) -> Bool]>([:])
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let handler = Self.handlers.withLock({ $0[url.host() ?? ""] }), handler(request),
            let response = HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
