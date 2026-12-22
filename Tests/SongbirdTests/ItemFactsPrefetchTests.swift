import Foundation
import Observation
import Persistence
import SongbirdModels
import Testing

@testable import ServerKit

@MainActor
@Suite(.patientLimit)
struct ItemFactsPrefetchTests {
    @Test func prefetchBatchesDeduplicatesAndSkipsFreshFacts() async throws {
        let transport = FactsPrefetchTransport()
        let store = ItemFactsStore(service: service(transport))
        let ids = (0..<250).map { "song-\($0)" }
        store.prefetch(ids + ["", ids[0]])
        store.request([ids[0]])
        try await waitUntil { ids.allSatisfy { store.facts(for: $0) != nil } }

        let firstRequests = await transport.requests
        #expect(firstRequests.count == 3)
        #expect(firstRequests.allSatisfy { $0.count <= 100 })
        #expect(Set(firstRequests.flatMap { $0 }) == Set(ids))
        #expect(firstRequests.flatMap { $0 }.count == ids.count)

        store.prefetch(ids + ["new-song"])
        try await waitUntil { store.facts(for: "new-song") != nil }
        let followingRequests = await transport.requests.dropFirst(firstRequests.count)
        #expect(Array(followingRequests) == [["new-song"]])
    }

    @Test func aSelectionLargerThanMemoryStillPrefetchesEveryId() async throws {
        let transport = FactsPrefetchTransport()
        let store = ItemFactsStore(service: service(transport), cacheLimit: 2)
        let ids = (0..<450).map { "song-\($0)" }
        store.prefetch(ids)
        await transport.waitForIDs(ids.count)
        let requests = await transport.requests
        #expect(Set(requests.flatMap { $0 }) == Set(ids))
        #expect(requests.allSatisfy { $0.count <= 100 })
    }

    @Test func overlappingPrefetchAndRowsShareInFlightRequests() async throws {
        let gate = FactsPrefetchGate()
        defer { Task { await gate.open() } }
        let transport = FactsPrefetchTransport(gate: gate)
        let store = ItemFactsStore(service: service(transport))
        store.prefetch(["one", "two"])
        await transport.waitForRequests(1)
        store.prefetch(["two", "three"])
        store.request(["one", "two", "three"])
        await gate.open()
        try await waitUntil { store.facts(for: "three") != nil }
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.flatMap { $0 }.count == 3)
        #expect(Set(requests.flatMap { $0 }) == ["one", "two", "three"])
    }

    @Test func persistedRowsAreImmediatelyUsableButRefreshOnDemand() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(makeAccount())
        try await database.saveItemFacts([cachedFacts()], accountId: account.id)
        let gate = FactsPrefetchGate()
        defer { Task { await gate.open() } }
        let transport = FactsPrefetchTransport(gate: gate)
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        try await waitUntil { store.facts(for: "song") != nil }

        #expect(store.facts(for: "song")?.provider?.name == "Previous source")
        #expect(store.facts(for: "song")?.provider?.glyphURL == cachedFacts().provider?.glyphURL)
        #expect(store.facts(for: "song")?.explicit == true)
        #expect(store.isFavorite(for: "song") == nil)
        #expect(await transport.requests.isEmpty)

        store.prefetch(["song"])
        await transport.waitForRequests(1)
        #expect(store.facts(for: "song")?.provider?.name == "Previous source")
        await gate.open()
        try await waitUntil { store.facts(for: "song")?.provider?.name == "Current source" }
        await store.finishPersistence()
        #expect(try await database.itemFacts(accountId: account.id).first?.provider?.name == "Current source")

        let reopened = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        try await waitUntil { reopened.facts(for: "song")?.provider?.name == "Current source" }
        reopened.prefetch(["song"])
        await transport.waitForRequests(2)
    }

    /// A song seen on an earlier launch has a saved row without its plays. Read as allstarr's answer, it put the
    /// media server's count on screen, and the real one replaced it a moment later.
    @Test func persistedRowsDoNotStandInForThePlayCount() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(makeAccount())
        try await database.saveItemFacts([cachedFacts()], accountId: account.id)
        let gate = FactsPrefetchGate()
        defer { Task { await gate.open() } }
        let transport = FactsPrefetchTransport(gate: gate)
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        try await waitUntil { store.facts(for: "song") != nil }
        let song = LibraryTrack(
            track: PlayableTrack(id: "song", title: "Paper Moons", artist: "Juno Reyes"), playCount: 5)
        let album = AlbumDetail(
            summary: AlbumSummary(id: "album", title: "Paper Moons", artist: "Juno Reyes"), genres: [], songCount: 1,
            totalDuration: 100, playCount: 5, quality: nil, releaseDate: nil, label: nil, tracks: [song],
            moreFromArtist: [])

        #expect(store.awaitsPlays(of: "song"))
        #expect(song.shownPlayCount(store) == nil)
        #expect(album.shownPlayCount(store) == nil)
        #expect(song.shownPlayCount(nil) == 5)
        #expect(album.shownPlayCount(nil) == 5)

        store.prefetch(["song"])
        await transport.waitForRequests(1)
        #expect(album.shownPlayCount(store) == nil)
        await gate.open()
        try await waitUntil { store.playCount(for: "song", fallback: 5) != nil }
        #expect(song.shownPlayCount(store) == 29)
        #expect(album.shownPlayCount(store) == 29)
    }

    @Test func itemEventsInvalidatePersistedRowsOutsideMemoryDemand() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(makeAccount())
        try await database.saveItemFacts([cachedFacts()], accountId: account.id)
        let transport = FactsPrefetchTransport()
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        try await waitUntil { store.facts(for: "song") != nil }

        await store.receive(.matchUpdated(itemId: "song", state: "matched"))
        await store.finishPersistence()
        #expect(try await database.itemFacts(accountId: account.id).isEmpty)
        #expect(store.facts(for: "song")?.provider?.name == "Previous source")
        #expect(await transport.requests.isEmpty)
    }

    @Test func reconnectKeepsPersistedRowsUntilTheyReload() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(makeAccount())
        try await database.saveItemFacts([cachedFacts()], accountId: account.id)
        let transport = FactsPrefetchTransport()
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        try await waitUntil { store.facts(for: "song") != nil }

        await store.receive(.resync)
        await store.finishPersistence()
        #expect(try await database.itemFacts(accountId: account.id).map(\.provider?.name) == ["Previous source"])
        #expect(store.facts(for: "song")?.provider?.name == "Previous source")
        #expect(await transport.requests.isEmpty)

        store.request(["song"])
        try await waitUntil { store.facts(for: "song")?.provider?.name == "Current source" }
        await store.finishPersistence()
        #expect(try await database.itemFacts(accountId: account.id).map(\.provider?.name) == ["Current source"])
    }

    @Test func signOutClearsFactsAndRejectsLateResponses() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(makeAccount())
        try await database.saveItemFacts([cachedFacts()], accountId: account.id)
        let tokens = InMemoryTokenStore()
        try tokens.setToken("test-token", for: account.id)
        let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "facts-device")
        let accounts = AccountManager(
            database: database, tokens: tokens, identity: identity, auth: JellyfinAuthClient(identity: identity)
        )
        let gate = FactsPrefetchGate()
        defer { Task { await gate.open() } }
        let transport = FactsPrefetchTransport(gate: gate)
        let store = ItemFactsStore(service: service(transport), database: database, accountId: account.id)
        try await waitUntil { store.facts(for: "song") != nil }
        store.prefetch(["song"])
        await transport.waitForRequests(1)

        let signedOut = await accounts.signOut(account.id)
        #expect(signedOut)
        let afterSignOut = try await database.itemFacts(accountId: account.id)
        #expect(afterSignOut.isEmpty)
        store.use(accountId: nil, connection: nil, capabilities: nil)
        #expect(store.facts(for: "song") == nil)
        await gate.open()
        try await database.saveItemFacts([cachedFacts()], accountId: account.id)
        let afterLateWrite = try await database.itemFacts(accountId: account.id)
        #expect(afterLateWrite.isEmpty)
    }

    private func service(_ transport: FactsPrefetchTransport) -> AllstarrService {
        AllstarrService(
            connection: JellyfinConnection(
                baseURL: transport.server.address, authorization: "test-token",
                deviceId: "facts-device", userId: "listener", isAllstarr: true
            ),
            capabilities: AllstarrCapabilities(
                serverVersion: "2", apiVersion: 2, features: ["tracksFacts": true, "playCounts": true]),
            session: transport.server.session
        )
    }

    private func makeAccount() -> Account {
        Account(
            serverId: "server", serverName: "Music", userId: "listener", userName: "Listener",
            addresses: [URL(string: "https://music.example")!], isAllstarr: true
        )
    }

    private func cachedFacts() -> ItemFacts {
        ItemFacts(
            id: "song", isExternal: true, canonicalRecordingId: nil, isrc: nil,
            provider: .init(
                id: "previous", name: "Previous source",
                iconURL: URL(string: "https://music.example/providers/previous/icon"),
                glyphURL: URL(string: "https://music.example/providers/previous/glyph")
            ),
            audio: nil, explicit: true, saved: true, keep: .init(state: .kept, progress: nil),
            match: nil, lyrics: .init(available: false, format: nil, source: nil)
        )
    }

    /// Waits for the store to reach a state, woken by its own changes rather than a wall-clock deadline, which
    /// a paused test process can overrun. The suite's time limit catches a state that never comes.
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        while true {
            try Task.checkCancellation()
            let changes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let satisfied = withObservationTracking {
                condition()
            } onChange: {
                changes.continuation.yield(())
            }
            if satisfied {
                changes.continuation.finish()
                return
            }
            var iterator = changes.stream.makeAsyncIterator()
            await iterator.next()
            changes.continuation.finish()
        }
    }
}

/// Songs' facts for these tests, answered by the facts read.
private final class FactsPrefetchTransport: Sendable {
    let server: AllstarrTestServer
    private let state: FactsPrefetchState

    init(gate: FactsPrefetchGate? = nil) {
        let state = FactsPrefetchState(gate: gate)
        self.state = state
        server = AllstarrTestServer { await state.answer($0.ids) }
    }

    var requests: [[String]] { get async { await state.requests } }

    func waitForRequests(_ count: Int) async { await state.wait { $0.count >= count } }

    func waitForIDs(_ count: Int) async { await state.wait { $0.joined().count >= count } }
}

private actor FactsPrefetchState {
    private(set) var requests: [[String]] = []
    private let gate: FactsPrefetchGate?
    private var waiters: [(@Sendable ([[String]]) -> Bool, CheckedContinuation<Void, Never>)] = []

    init(gate: FactsPrefetchGate?) { self.gate = gate }

    func wait(_ condition: @escaping @Sendable ([[String]]) -> Bool) async {
        guard !condition(requests) else { return }
        await withCheckedContinuation { waiters.append((condition, $0)) }
    }

    func answer(_ ids: [String]) async -> AllstarrTestServer.Reply {
        requests.append(ids)
        let waiting = waiters
        waiters = []
        for (condition, continuation) in waiting {
            if condition(requests) { continuation.resume() } else { waiters.append((condition, continuation)) }
        }
        await gate?.wait()
        return .tracks(
            ids.map { id in
                AllstarrTestServer.track(
                    id,
                    [
                        "isExternal": true, "saved": true, "explicit": false, "playCount": 29,
                        "provider": [
                            "id": "current", "name": "Current source", "iconUrl": "/providers/current/icon",
                            "glyphUrl": "/providers/current/glyph",
                        ],
                    ])
            })
    }
}

private actor FactsPrefetchGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}
