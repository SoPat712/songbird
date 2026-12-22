import Foundation
import Observation
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

@MainActor
@Suite(.patientLimit)
struct ItemFactsObservationTests {
    @Test func aSongsChangeRedrawsOnlyThatSongsRows() async throws {
        let transport = ObservedFactsTransport()
        let store = ItemFactsStore(service: service(transport))
        store.request(["first", "second"])
        try await waitUntil { store.facts(for: "first") != nil && store.facts(for: "second") != nil }
        let first = observe {
            _ = store.facts(for: "first")
            _ = store.isFavorite(for: "first")
        }
        let second = observe {
            _ = store.facts(for: "second")
            _ = store.isFavorite(for: "second")
        }

        store.setFavorite(false, for: "first")
        #expect(store.isFavorite(for: "first") == false)
        store.request(["third"])
        try await waitUntil { store.facts(for: "third") != nil }
        await store.receive(.keepUpdated(itemId: "first", state: .inProgress, progress: 0.5))
        await store.finishDetails()

        #expect(first.value == 1)
        #expect(second.value == 0)
    }

    @Test func writesThatChangeNothingDoNotRedraw() async throws {
        let transport = ObservedFactsTransport()
        let store = ItemFactsStore(service: service(transport))
        store.request(["song"])
        try await waitUntil { store.facts(for: "song") != nil }
        let reader = observe {
            _ = store.facts(for: "song")
            _ = store.isFavorite(for: "song")
            _ = store.match(for: "song")
        }

        store.setFavorite(true, for: "song")
        await store.refresh(["song"])
        await store.finishDetails()

        #expect(await transport.ids.count == 2)
        #expect(reader.value == 0)
    }

    @Test func evictingASongRedrawsOnlyItsOwnRows() async throws {
        let transport = ObservedFactsTransport()
        let store = ItemFactsStore(service: service(transport), cacheLimit: 2)
        store.request(["first"])
        try await waitUntil { store.facts(for: "first") != nil }
        store.request(["second"])
        try await waitUntil { store.facts(for: "second") != nil }
        let first = observe { _ = store.facts(for: "first") }
        let second = observe { _ = store.facts(for: "second") }

        store.request(["third"])
        try await waitUntil { store.facts(for: "third") != nil }

        #expect(store.facts(for: "first") == nil)
        #expect(first.value == 1)
        #expect(second.value == 0)
    }

    @Test func reconnectingKeepsSongsAndAlbumSummariesUntilTheyReload() async throws {
        let gate = ObservedFactsGate()
        defer { Task { await gate.open() } }
        let transport = ObservedFactsTransport(keep: "kept", gate: gate)
        await gate.open()
        let store = ItemFactsStore(service: service(transport))
        let album = ["one", "two"]
        store.request(album)
        try await waitUntil { album.allSatisfy { store.facts(for: $0) != nil } }
        #expect(store.keep(for: album)?.state == .kept)
        await gate.close()
        let reader = observe { _ = store.facts(for: "one") }

        await store.receive(.resync)

        #expect(store.facts(for: "one")?.keep.state == .kept)
        #expect(store.keep(for: album)?.state == .kept)
        #expect(reader.value == 0)
        await transport.waitForIDs(4)
        await gate.open()
        await store.finishDetails()
        #expect(store.keep(for: album)?.state == .kept)
    }

    @Test func reconnectsRefreshTheLibraryAtMostOncePerInterval() async throws {
        let transport = ObservedFactsTransport()
        defer { withExtendedLifetime(transport) {} }
        let store = ItemFactsStore(service: service(transport))
        store.resyncRefreshInterval = .milliseconds(300)
        let initial = store.libraryRevision

        await store.receive(.resync)
        let refreshed = store.libraryRevision
        await store.receive(.resync)
        await store.receive(.resync)

        #expect(refreshed != initial)
        #expect(store.libraryRevision == refreshed)
        // The reconnects inside the interval share one refresh at its end.
        try await waitUntil { store.libraryRevision != refreshed }
        let deferred = store.libraryRevision
        await store.receive(.resync)
        #expect(store.libraryRevision == deferred)
        // A real change refreshes at once and covers the reconnect still waiting.
        await store.receive(.mixUpdated(mixId: "daily"))
        let changed = store.libraryRevision
        #expect(changed != deferred)
        try await Task.sleep(for: .milliseconds(450))
        #expect(store.libraryRevision == changed)
    }

    /// A view that sees both changes as one must not take the news for a mere reconnect and skip it.
    @Test func newsAndAReconnectTogetherStillCountAsNews() async throws {
        let transport = ObservedFactsTransport()
        defer { withExtendedLifetime(transport) {} }
        let store = ItemFactsStore(service: service(transport))
        let initial = store.libraryRevision

        await store.receive(.releasesUpdated(count: 1))
        await store.receive(.resync)

        #expect(store.libraryRevision.news == initial.news + 1)
        #expect(store.libraryRevision.gaps == initial.gaps + 1)
    }

    /// An open mix page, or the playlist it's published as, reloads when allstarr changes the mix.
    @Test func aChangedMixCountsAgainstItsMixAndPlaylist() async throws {
        let transport = ObservedFactsTransport()
        defer { withExtendedLifetime(transport) {} }
        let store = ItemFactsStore(service: service(transport))
        #expect(store.mixChanges["daily"] == nil)

        await store.receive(.mixUpdated(mixId: "daily", playlistId: "playlist-daily"))
        await store.receive(.mixUpdated(mixId: "daily"))

        #expect(store.mixChanges["daily"] == 2)
        #expect(store.mixChanges["playlist-daily"] == 1)
        #expect(store.mixChanges["weekly"] == nil)
    }

    @Test func longListsPrefetchAWindowAroundTheVisibleRows() async throws {
        let transport = ObservedFactsTransport()
        let store = ItemFactsStore(service: service(transport))
        let ids = (0..<5_000).map { "song-\($0)" }
        let prefetcher = FactsPrefetcher()

        prefetcher.prefetch(count: ids.count, around: 0, into: store) { ids[$0] }
        prefetcher.prefetch(count: ids.count, around: 40, into: store) { ids[$0] }
        await store.finishDetails()
        #expect(Set(await transport.ids) == Set(ids.prefix(FactsPrefetchWindow.size)))

        prefetcher.prefetch(count: ids.count, around: 1_000, into: store) { ids[$0] }
        await store.finishDetails()
        let requested = Set(await transport.ids)
        #expect(requested.isSuperset(of: ids[850..<1_250]))
        #expect(requested.count <= 2 * FactsPrefetchWindow.size)
        #expect(store.facts(for: ids[0]) != nil)
    }

    private func observe(_ read: () -> Void) -> ObservationCount {
        let count = ObservationCount()
        withObservationTracking(read) { count.increment() }
        return count
    }

    private func service(_ transport: ObservedFactsTransport) -> AllstarrService {
        AllstarrService(
            connection: JellyfinConnection(
                baseURL: transport.server.address, authorization: "test-token",
                deviceId: "facts-device", userId: "listener", isAllstarr: true
            ),
            capabilities: AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["tracksFacts": true]),
            session: transport.server.session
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

private final class ObservationCount: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

/// Songs' facts for these tests, answered by the facts read.
private final class ObservedFactsTransport: Sendable {
    let server: AllstarrTestServer
    private let state: ObservedFactsState

    init(keep: String = "none", gate: ObservedFactsGate? = nil) {
        let state = ObservedFactsState(keep: keep, gate: gate)
        self.state = state
        server = AllstarrTestServer { await state.answer($0.ids) }
    }

    var ids: [String] { get async { await state.ids } }

    func waitForIDs(_ total: Int) async { await state.waitForIDs(total) }
}

private actor ObservedFactsState {
    private(set) var ids: [String] = []
    private let keep: String
    private let gate: ObservedFactsGate?
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    init(keep: String, gate: ObservedFactsGate?) {
        self.keep = keep
        self.gate = gate
    }

    func waitForIDs(_ total: Int) async {
        guard ids.count < total else { return }
        await withCheckedContinuation { waiters.append((total, $0)) }
    }

    func answer(_ requested: [String]) async -> AllstarrTestServer.Reply {
        ids.append(contentsOf: requested)
        let ready = waiters.filter { $0.0 <= ids.count }
        waiters.removeAll { $0.0 <= ids.count }
        for (_, waiter) in ready { waiter.resume() }
        await gate?.wait()
        return .tracks(
            requested.map { id in
                AllstarrTestServer.track(
                    id,
                    [
                        "isExternal": true, "saved": true, "explicit": false,
                        "provider": ["id": "orbit", "name": "Orbit", "iconUrl": "/providers/orbit/icon"],
                        "keep": ["state": keep, "progress": NSNull()],
                    ])
            })
    }
}

private actor ObservedFactsGate {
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

    func close() { isOpen = false }
}
