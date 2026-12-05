import Foundation
import SongbirdModels
import Synchronization
@testable import Persistence
@testable import ServerKit
import Testing

@MainActor
@Suite(.serialized)
struct MusicLibrarySyncTests {
    private static let music = MusicLibrary(id: "music", name: "Music")
    private static let family = MusicLibrary(id: "family", name: "Family music")

    @Test func thePhonesEarlierChoiceGoesUpAndIsRestoredWhenTheServerLosesIt() async throws {
        let fixture = try await MusicLibrarySyncFixture(phone: [Self.music])
        let id = fixture.account.id
        #expect(fixture.manager.serverKeepsMusicLibraries(for: id))

        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.selected == ["music"])
        #expect(fixture.server.changes == 1)
        #expect(fixture.manager.currentAccount?.musicLibraries == [Self.music])

        // Another app narrows the choice: the phone takes it.
        fixture.server.select(["family"])
        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.changes == 1)
        #expect(fixture.manager.currentAccount?.musicLibraries == [Self.family])

        // The server loses the choice (a rollback): the phone's is never cleared; it goes up again.
        fixture.server.select(nil)
        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.changes == 2)
        #expect(fixture.server.selected == ["family"])
        #expect(fixture.manager.currentAccount?.musicLibraries == [Self.family])
        #expect(fixture.manager.connection(for: id)?.musicLibraryIds == ["family"])
    }

    @Test func aChoiceTheServerAlreadyHoldsWinsTheFirstComparison() async throws {
        let fixture = try await MusicLibrarySyncFixture(phone: [Self.music], server: ["family"])
        let id = fixture.account.id

        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.changes == 0)
        #expect(fixture.manager.currentAccount?.musicLibraries == [Self.family])
        #expect(fixture.manager.connection(for: id)?.musicLibraryIds == ["family"])
    }

    @Test func aChoiceMadeOnThePhoneIsSentAndOneThatFailedGoesUpLater() async throws {
        let fixture = try await MusicLibrarySyncFixture(phone: [], server: ["music"])
        let id = fixture.account.id
        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.manager.currentAccount?.musicLibraries == [Self.music])

        try await fixture.manager.chooseMusicLibraries([Self.family], for: id, cache: fixture.cache)
        #expect(fixture.server.selected == ["family"])

        // The server is away for the next change: the phone keeps it and sends it with the next comparison.
        fixture.server.fail(true)
        try await fixture.manager.chooseMusicLibraries([], for: id, cache: fixture.cache)
        #expect(fixture.server.selected == ["family"])
        #expect(fixture.manager.currentAccount?.musicLibraries == [])
        fixture.server.fail(false)
        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.selected == nil)
        #expect(fixture.manager.currentAccount?.musicLibraries == [])
    }

    @Test func aServerThatKeepsNoChoiceLeavesThePhonesAlone() async throws {
        let fixture = try await MusicLibrarySyncFixture(phone: [Self.music], keepsChoice: false)
        let id = fixture.account.id
        #expect(!fixture.manager.serverKeepsMusicLibraries(for: id))

        try await fixture.manager.chooseMusicLibraries([Self.family], for: id, cache: fixture.cache)
        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.reads == 0 && fixture.server.changes == 0)
        #expect(fixture.manager.currentAccount?.musicLibraries == [Self.family])
    }
}

/// An allstarr that keeps the listener's library choice, answered in memory.
private final class MyLibrariesServer: Sendable {
    private struct State {
        var selected: [String]?
        var reads = 0
        var changes = 0
        var fails = false
        var revision = 0
    }

    private let state: Mutex<State>
    private let keepsChoice: Bool
    /// Whether the server counts saves, as newer ones do.
    private let countsRevisions: Bool

    init(selected: [String]?, keepsChoice: Bool, countsRevisions: Bool = false) {
        state = Mutex(State(selected: selected, revision: selected == nil ? 0 : 1))
        self.keepsChoice = keepsChoice
        self.countsRevisions = countsRevisions
    }

    /// A save made in another app.
    func saveElsewhere(_ ids: [String]?) {
        state.withLock {
            $0.selected = ids
            $0.revision += 1
        }
    }

    /// A rollback: the choice and its count are gone.
    func loseEverything() {
        state.withLock {
            $0.selected = nil
            $0.revision = 0
        }
    }

    var selected: [String]? { state.withLock { $0.selected } }
    var reads: Int { state.withLock { $0.reads } }
    var changes: Int { state.withLock { $0.changes } }

    func select(_ ids: [String]?) { state.withLock { $0.selected = ids } }
    func fail(_ fails: Bool) { state.withLock { $0.fails = fails } }

    func response(to request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        func reply(_ status: Int, _ body: String) throws -> (HTTPURLResponse, Data) {
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
            ))
            return (response, Data(body.utf8))
        }
        switch url.path(percentEncoded: false) {
        case "/System/Info/Public":
            return try reply(200, #"{"Id":"server","ServerName":"Home"}"#)
        case "/allstarr/v1/capabilities":
            let capabilities = AllstarrCapabilities(serverVersion: "2.0.0", apiVersion: 1, features: ["v2Tracks": true])
            return try reply(200, String(decoding: try JSONEncoder().encode(capabilities), as: UTF8.self))
        case "/allstarr/v2/session":
            // New features are announced here only.
            return try reply(200, #"""
            {"listener":{"id":"listener","name":"Listener"},"serverVersion":"2.0.0",
             "features":{"tracks":true,"myLibraries":\#(keepsChoice)}}
            """#)
        case "/allstarr/v2/me/preferences":
            if state.withLock({ $0.fails }) { return try reply(503, "") }
            if request.httpMethod == "PATCH" {
                let body = try #require(requestBody(request))
                let change = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                let libraries = try #require(change["libraries"] as? [String: Any])
                state.withLock {
                    $0.selected = libraries["selected"] as? [String]
                    $0.changes += 1
                    $0.revision += 1
                }
            } else {
                state.withLock { $0.reads += 1 }
            }
            let (selected, revision) = try state.withLock { state -> (String, Int) in
                guard let ids = state.selected else { return ("null", state.revision) }
                return (String(decoding: try JSONEncoder().encode(ids), as: UTF8.self), state.revision)
            }
            let count = countsRevisions ? #","revision":\#(revision)"# : ""
            return try reply(200, #"""
            {"heartAction":"keep","libraries":{"selected":\#(selected),"available":[
              {"id":"music","name":"Music"},{"id":"family","name":"Family music"}]\#(count)}}
            """#)
        default:
            return try reply(404, "")
        }
    }

    private func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            body.append(buffer, count: count)
        }
        return body
    }
}

@MainActor
private struct MusicLibrarySyncFixture {
    let manager: AccountManager
    let account: Account
    let server: MyLibrariesServer
    let cache: ResponseCache
    private let session: ServerTestSession

    init(
        phone: [MusicLibrary], server selected: [String]? = nil, keepsChoice: Bool = true, countsRevisions: Bool = false
    ) async throws {
        let server = MyLibrariesServer(selected: selected, keepsChoice: keepsChoice, countsRevisions: countsRevisions)
        let session = ServerTestSession { try server.response(to: $0) }
        let database = try AppDatabase.makeInMemory()
        var account = try database.save(Account(
            serverId: "server", serverName: "Home", userId: "listener", userName: "Listener", addresses: [session.address]
        ))
        if !phone.isEmpty {
            account = try #require(try database.saveMusicLibraries(phone, asked: true, accountId: account.id))
        }
        try database.setCurrentAccountId(account.id)
        let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
        let manager = AccountManager(
            database: database, tokens: InMemoryTokenStore(), identity: identity,
            auth: JellyfinAuthClient(identity: identity, session: session.session),
            probe: ServerProbe(session: session.session), detector: AllstarrDetector(session: session.session),
            listenerSession: session.session
        )
        await manager.load()
        self.manager = manager
        self.account = account
        self.server = server
        self.session = session
        cache = ResponseCache(directory: FileManager.default.temporaryDirectory
            .appending(path: "Music Library Sync \(UUID().uuidString)", directoryHint: .isDirectory))
    }
}

extension MusicLibrarySyncTests {
    @Test func aChoiceTheServerDoesNotKnowIsNeverCleared() async throws {
        // The phone's library has an id the server doesn't list, and the server holds no choice of its own.
        let unknown = MusicLibrary(id: "elsewhere", name: "Elsewhere")
        let fixture = try await MusicLibrarySyncFixture(phone: [unknown])
        let id = fixture.account.id

        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.changes == 0)
        #expect(fixture.manager.currentAccount?.musicLibraries == [unknown])
    }
}

extension MusicLibrarySyncTests {
    @Test func withRevisionsEveryLibraryChosenElsewhereArrivesAndALostChoiceIsRestored() async throws {
        let fixture = try await MusicLibrarySyncFixture(phone: [Self.music], countsRevisions: true)
        let id = fixture.account.id
        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.selected == ["music"])

        // Every library saved in another app: now the phone can tell it from a lost choice, and takes it.
        fixture.server.saveElsewhere(nil)
        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.changes == 1)
        #expect(fixture.manager.currentAccount?.musicLibraries == [])

        // A choice made on the phone, then a rollback on the server: the phone's goes up again.
        try await fixture.manager.chooseMusicLibraries([Self.family], for: id, cache: fixture.cache)
        #expect(fixture.server.selected == ["family"])
        fixture.server.loseEverything()
        await fixture.manager.syncMusicLibraries(for: id, cache: fixture.cache)
        #expect(fixture.server.selected == ["family"])
        #expect(fixture.manager.currentAccount?.musicLibraries == [Self.family])
    }
}
