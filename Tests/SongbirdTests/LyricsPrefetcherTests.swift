import Foundation
import LyricsKit
import PlaybackEngine
import SongbirdModels
import Testing

@testable import ServerKit

struct LyricsPrefetchTargetTests {
    @Test func followsListenerContextAndAutoplayPriority() throws {
        var queue = PlayQueue()
        queue.start([track("current"), track("context")])
        queue.playNext([track("listener")])
        queue.appendAutoplay([track("similar")])

        for expected in ["listener", "context", "similar"] {
            let before = queue
            let target = try #require(LyricsPrefetchTarget(queue: queue))
            #expect(target.track.id == expected)
            #expect(target.track == queue.peekNext())
            #expect(!target.startsRepeatCycle)
            #expect(queue == before)
            #expect(queue.advance() == target.track)
            #expect(queue.current?.id == target.entryId)
        }
        #expect(LyricsPrefetchTarget(queue: queue) == nil)
        #expect(LyricsPrefetchTarget(queue: PlayQueue()) == nil)
    }

    @Test func repeatOneWarmsTheCurrentOccurrenceBeforeListenerEntries() throws {
        var queue = PlayQueue()
        queue.start([track("current"), track("context")])
        queue.playNext([track("listener")])
        queue.setRepeat(.one)

        let target = try #require(LyricsPrefetchTarget(queue: queue))
        #expect(target.entryId == queue.current?.id)
        #expect(target.track == queue.current?.track)
        #expect(!target.startsRepeatCycle)
        #expect(queue.advance() == target.track)
    }

    @Test func duplicateSongsRetainDistinctUpcomingIdentities() throws {
        var queue = PlayQueue()
        queue.start([track("current")])
        queue.playNext([track("duplicate"), track("duplicate")])
        let first = try #require(LyricsPrefetchTarget(queue: queue))
        queue.remove([first.entryId])
        let second = try #require(LyricsPrefetchTarget(queue: queue))

        #expect(first.track == second.track)
        #expect(first.entryId != second.entryId)
    }

    @Test(arguments: [false, true])
    func shuffleAndRepeatAllUseTheEnginePlannedOrder(shuffle: Bool) throws {
        var queue = PlayQueue()
        var generator = LyricsQueueGenerator()
        queue.start((0..<5).map { track("song-\($0)") }, shuffle: shuffle, using: &generator)
        while queue.upcomingCount > 0 {
            let target = try #require(LyricsPrefetchTarget(queue: queue))
            #expect(target.entryId == queue.continuePlaying.first?.id)
            #expect(queue.advance(using: &generator) == target.track)
        }
        queue.setRepeat(.all)
        let before = queue
        let target = try #require(LyricsPrefetchTarget(queue: queue))

        #expect(target.startsRepeatCycle)
        #expect(target.entryId == queue.current?.id)
        #expect(target == LyricsPrefetchTarget(queue: queue))
        #expect(queue == before)
        #expect(queue.advance(using: &generator) == target.track)
        #expect(queue.current?.id != target.entryId)
    }

    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist")
    }
}

@MainActor
@Suite(.patientLimit)
struct LyricsPrefetcherTests {
    @Test func prefetchesTheNextTwoSongsInOrderAndReusesThemForNowPlaying() async throws {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        var queue = queue()
        queue.appendAutoplay([track("later"), track("last")])
        let request = request(queue)
        prefetcher.update(request, connection: connection)
        #expect(prefetcher.prefetchTask == nil)

        prefetcher.networkChanged(online: true, cellular: false, constrained: false)
        await prefetcher.prefetchTask?.value
        // The song after next too, so a second quick skip finds its words; not the third.
        #expect(probe.calls.map(\.itemId) == ["next", "later"])
        #expect(probe.calls.map(\.rich) == [true, true])
        #expect(prefetcher.cachedLyrics(itemId: "next", allstarrRich: true)?.lyrics == probe.value)
        #expect(prefetcher.cachedLyrics(itemId: "later", allstarrRich: true)?.lyrics == probe.value)
        #expect(prefetcher.cachedLyrics(itemId: "last", allstarrRich: true) == nil)

        let loaded = try await prefetcher.lyrics(itemId: "next", allstarrRich: true)
        #expect(loaded == probe.value)
        prefetcher.update(self.request(queue), connection: connection)
        #expect(prefetcher.prefetchTask == nil)
        #expect(probe.calls.count == 2)
    }

    @Test func skipsOfflineAndPausedPlayback() async {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.networkChanged(online: true, cellular: false, constrained: false)
        for policy in [(playing: false, offline: false), (playing: true, offline: true)] {
            prefetcher.update(
                request(queue(), playing: policy.playing, offline: policy.offline), connection: connection)
            #expect(prefetcher.prefetchTask == nil)
        }
        #expect(probe.calls.isEmpty)
    }

    @Test func downloadedSongsWarmMissingLyricsAndReuseStoredResults() async {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.networkChanged(online: true, cellular: false, constrained: false)
        prefetcher.update(request(queue(), downloaded: true), connection: connection)
        await prefetcher.prefetchTask?.value
        #expect(probe.calls.map(\.itemId) == ["next"])

        prefetcher.update(request(queue(), downloaded: true), connection: connection)
        #expect(prefetcher.prefetchTask == nil)
        #expect(probe.calls.count == 1)
    }

    @Test func constrainedCellularAndOfflinePathsWaitForAnAllowedNetwork() async {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.update(request(queue()), connection: connection)
        prefetcher.networkChanged(online: false, cellular: false, constrained: false)
        #expect(prefetcher.prefetchTask == nil)
        prefetcher.networkChanged(online: true, cellular: true, constrained: true)
        #expect(prefetcher.prefetchTask == nil)

        prefetcher.networkChanged(online: true, cellular: true, constrained: false)
        await prefetcher.prefetchTask?.value
        #expect(probe.calls.map(\.itemId) == ["next"])

        var queue = queue()
        queue.playNext([track("wifi-next")])
        prefetcher.networkChanged(online: false, cellular: false, constrained: false)
        prefetcher.update(request(queue), connection: connection)
        prefetcher.networkChanged(online: true, cellular: false, constrained: true)
        await prefetcher.prefetchTask?.value
        #expect(probe.calls.map(\.itemId) == ["next", "wifi-next"])
    }

    @Test func changingTheNextEntryCancelsItsLookupAndWarmsTheReplacement() async throws {
        let started = LyricsPrefetchGate()
        let release = LyricsPrefetchGate()
        let cancelled = LyricsPrefetchGate()
        let probe = LyricsPrefetchProbe(started: started, release: release, cancelled: cancelled)
        let prefetcher = makePrefetcher(probe)
        prefetcher.networkChanged(online: true, cellular: false, constrained: false)
        var queue = queue()
        prefetcher.update(request(queue), connection: connection)
        let original = try #require(prefetcher.prefetchTask)
        await started.wait()

        // Two songs ahead of it, so the old next song is no longer one of the two warmed.
        queue.playNext([track("replacement"), track("after")])
        prefetcher.update(request(queue), connection: connection)
        await cancelled.wait()
        await release.open()
        await original.value
        await prefetcher.prefetchTask?.value

        #expect(probe.calls.map(\.itemId) == ["next", "replacement", "after"])
        #expect(prefetcher.cachedLyrics(itemId: "next", allstarrRich: true) == nil)
        #expect(prefetcher.cachedLyrics(itemId: "replacement", allstarrRich: true)?.lyrics == probe.value)
    }

    @Test func accountSwitchClearsTheCacheAndRejectsLateResults() async throws {
        let started = LyricsPrefetchGate()
        let release = LyricsPrefetchGate()
        let probe = LyricsPrefetchProbe(started: started, release: release, honorsCancellation: false)
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let loading = Task { try await prefetcher.lyrics(itemId: "song", allstarrRich: true) }
        await started.wait()

        prefetcher.use(accountId: UUID(), connection: connection)
        await release.open()
        do {
            _ = try await loading.value
            Issue.record("An old account's lyrics lookup completed after the account switch")
        } catch is CancellationError {
        }
        #expect(prefetcher.cachedLyrics(itemId: "song", allstarrRich: true) == nil)

        _ = try await prefetcher.lyrics(itemId: "song", allstarrRich: true)
        #expect(prefetcher.cachedLyrics(itemId: "song", allstarrRich: true) != nil)
        prefetcher.use(accountId: accountId, connection: connection)
        #expect(prefetcher.cachedLyrics(itemId: "song", allstarrRich: true) == nil)
    }

    @Test func connectionChangeClearsResultsWithinTheSameAccount() async throws {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        _ = try await prefetcher.lyrics(itemId: "song", allstarrRich: true)
        let changed = JellyfinConnection(
            baseURL: connection.baseURL, authorization: connection.authorization,
            deviceId: connection.deviceId, userId: connection.userId, isAllstarr: true,
            credentialGeneration: UUID()
        )
        prefetcher.use(accountId: accountId, connection: changed)
        #expect(prefetcher.cachedLyrics(itemId: "song", allstarrRich: true) == nil)
    }

    @Test(arguments: [false, true])
    func failedPrefetchRetriesTheSameOccurrenceWhenConnectivityReturns(withoutLyrics: Bool) async throws {
        let probe = LyricsPrefetchProbe()
        probe.failuresRemaining = 1
        if withoutLyrics { probe.value = nil }
        let prefetcher = makePrefetcher(probe)
        let sameRequest = request(queue())
        prefetcher.update(sameRequest, connection: connection)
        prefetcher.networkChanged(online: true, cellular: false, constrained: false)
        let failed = try #require(prefetcher.prefetchTask)
        await failed.value

        let missing = prefetcher.cachedLyrics(itemId: "next", allstarrRich: true)
        #expect(missing == nil)
        #expect(prefetcher.prefetchTask == nil)
        #expect(probe.calls.count == 1)

        prefetcher.networkChanged(online: false, cellular: false, constrained: false)
        prefetcher.networkChanged(online: true, cellular: false, constrained: false)
        let retried = try #require(prefetcher.prefetchTask)
        await retried.value
        let cached = prefetcher.cachedLyrics(itemId: "next", allstarrRich: true)
        let entry = try #require(cached)
        #expect(entry.lyrics == probe.value)
        #expect(probe.calls.count == 2)

        prefetcher.update(sameRequest, connection: connection)
        prefetcher.networkChanged(online: false, cellular: false, constrained: false)
        prefetcher.networkChanged(online: true, cellular: false, constrained: false)
        #expect(prefetcher.prefetchTask == nil)
        #expect(probe.calls.count == 2)
    }

    @Test func lyricsUpdateRefreshesContentWithTheSameSelectedSource() async throws {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let selection = AllstarrLyricsChosen(sourceId: "same-source", layer: "personal")
        let original = try await prefetcher.lyrics(itemId: "song", allstarrRich: true, selection: selection)
        let revision = prefetcher.revision
        probe.value = LyricsParser.lrc("[00:01]Updated lyrics")

        prefetcher.receive(
            .lyricsUpdated(
                itemId: "song",
                revision: AllstarrLyricsRevision(personal: .init(id: "same-source", revision: 2), household: nil)
            ))
        let invalidated = prefetcher.cachedLyrics(itemId: "song", allstarrRich: true, selection: selection)
        #expect(invalidated == nil)
        #expect(prefetcher.revision != revision)
        let refreshed = try await prefetcher.lyrics(itemId: "song", allstarrRich: true, selection: selection)
        #expect(refreshed == probe.value)
        #expect(refreshed != original)
        #expect(probe.calls.count == 2)
    }

    @Test(arguments: [
        AllstarrEvent.lyricsUpdated(itemId: "song", revision: .init(personal: nil, household: nil)),
        .matchUpdated(itemId: "song", state: "matched"),
    ])
    func itemUpdatesEvictEveryRouteAndSelectionWhilePreservingOtherItems(event: AllstarrEvent) async throws {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let selections: [AllstarrLyricsChosen?] = [
            nil, .init(sourceId: "first", layer: "personal"), .init(sourceId: "second", layer: "household"),
        ]
        for rich in [false, true] {
            for selection in selections {
                _ = try await prefetcher.lyrics(itemId: "song", allstarrRich: rich, selection: selection)
            }
        }
        _ = try await prefetcher.lyrics(itemId: "other", allstarrRich: true)

        prefetcher.receive(event)

        for rich in [false, true] {
            for selection in selections {
                let cached = prefetcher.cachedLyrics(itemId: "song", allstarrRich: rich, selection: selection)
                #expect(cached == nil)
            }
        }
        let unaffected = prefetcher.cachedLyrics(itemId: "other", allstarrRich: true)
        #expect(unaffected?.lyrics == probe.value)
    }

    @Test func unrelatedEventsPreserveCachedLyricsAndRevision() async throws {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        _ = try await prefetcher.lyrics(itemId: "song", allstarrRich: true)
        let revision = prefetcher.revision
        let unrelated: [AllstarrEvent] = [
            .keepUpdated(itemId: "song", state: .kept, progress: nil),
            .mixUpdated(mixId: "mix"), .releasesUpdated(count: 1), .playbackUpdated(itemId: "song"),
        ]
        for event in unrelated { prefetcher.receive(event) }

        let cached = prefetcher.cachedLyrics(itemId: "song", allstarrRich: true)
        #expect(cached?.lyrics == probe.value)
        #expect(prefetcher.revision == revision)
    }

    @Test func resyncKeepsCachedLyricsButRefreshesThem() async throws {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        _ = try await prefetcher.lyrics(itemId: "song", allstarrRich: true)
        _ = try await prefetcher.lyrics(itemId: "other", allstarrRich: false)
        let revision = prefetcher.revision

        prefetcher.receive(.resync)

        let first = try #require(prefetcher.cachedLyrics(itemId: "song", allstarrRich: true))
        let second = try #require(prefetcher.cachedLyrics(itemId: "other", allstarrRich: false))
        #expect(first.lyrics != nil && first.needsRefresh)
        #expect(second.lyrics != nil && second.needsRefresh)
        #expect(prefetcher.revision != revision)
    }

    @Test(arguments: [
        AllstarrEvent.lyricsUpdated(itemId: "next", revision: .init(personal: nil, household: nil)),
        .matchUpdated(itemId: "next", state: "matched"), .resync,
    ])
    func invalidationWarmsTheSameUpcomingOccurrenceAgain(event: AllstarrEvent) async throws {
        let probe = LyricsPrefetchProbe()
        let prefetcher = makePrefetcher(probe)
        let sameRequest = request(queue())
        prefetcher.networkChanged(online: true, cellular: false, constrained: false)
        prefetcher.update(sameRequest, connection: connection)
        await prefetcher.prefetchTask?.value
        #expect(probe.calls.count == 1)

        prefetcher.receive(event)
        let refreshed = try #require(prefetcher.prefetchTask)
        await refreshed.value

        #expect(probe.calls.map(\.itemId) == ["next", "next"])
        let cached = prefetcher.cachedLyrics(itemId: "next", allstarrRich: true)
        #expect(cached?.lyrics == probe.value)
    }

    @Test func resyncSharesTheLookupOnItsWayInsteadOfSendingItAgain() async throws {
        let started = LyricsPrefetchGate()
        let release = LyricsPrefetchGate()
        let probe = LyricsPrefetchProbe(started: started, release: release)
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let first = Task { try await prefetcher.lyrics(itemId: "song", allstarrRich: true) }
        await started.wait()

        // A reconnect after a gap doesn't change lyrics asked for after it.
        prefetcher.receive(.resync)
        let second = Task { try await prefetcher.lyrics(itemId: "song", allstarrRich: true) }
        await release.open()

        #expect(try await first.value == probe.value)
        #expect(try await second.value == probe.value)
        #expect(probe.calls.count == 1)
    }

    @Test(arguments: [
        AllstarrEvent.lyricsUpdated(itemId: "song", revision: .init(personal: nil, household: nil)),
        .matchUpdated(itemId: "song", state: "matched"),
    ])
    func invalidationRejectsLateResultsWithoutReplacingANewerLoad(event: AllstarrEvent) async throws {
        let started = LyricsPrefetchGate()
        let release = LyricsPrefetchGate()
        let probe = LyricsPrefetchProbe(
            started: started, release: release, honorsCancellation: false, blocksFirstLoadOnly: true
        )
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let old = Task { try await prefetcher.lyrics(itemId: "song", allstarrRich: true) }
        await started.wait()

        prefetcher.receive(event)
        probe.value = LyricsParser.lrc("[00:01]New content")
        let refreshed = try await prefetcher.lyrics(itemId: "song", allstarrRich: true)
        await release.open()
        do {
            _ = try await old.value
            Issue.record("An invalidated lyrics lookup completed after its replacement")
        } catch is CancellationError {
        }

        let cached = prefetcher.cachedLyrics(itemId: "song", allstarrRich: true)
        #expect(refreshed == probe.value)
        #expect(cached?.lyrics == refreshed)
        #expect(probe.calls.count == 2)
    }

    @Test func targetedInvalidationPreservesAnUnrelatedInFlightLookup() async throws {
        let started = LyricsPrefetchGate()
        let release = LyricsPrefetchGate()
        let probe = LyricsPrefetchProbe(started: started, release: release)
        let prefetcher = makePrefetcher(probe)
        prefetcher.use(accountId: accountId, connection: connection)
        let unaffected = Task { try await prefetcher.lyrics(itemId: "other", allstarrRich: true) }
        await started.wait()

        prefetcher.receive(.lyricsUpdated(itemId: "song", revision: .init(personal: nil, household: nil)))
        await release.open()
        let loaded = try await unaffected.value

        let cached = prefetcher.cachedLyrics(itemId: "other", allstarrRich: true)
        #expect(loaded == probe.value)
        #expect(cached?.lyrics == probe.value)
    }

    @Test func eventDispatchMatchesTheAccountAndExactConnectionSnapshot() async throws {
        let probe = LyricsPrefetchProbe()
        let matching = makePrefetcher(probe)
        let otherAccount = makePrefetcher(probe)
        let otherConnection = makePrefetcher(probe)
        let changed = JellyfinConnection(
            baseURL: connection.baseURL, authorization: connection.authorization,
            deviceId: connection.deviceId, userId: connection.userId, isAllstarr: true,
            credentialGeneration: UUID()
        )
        matching.use(accountId: accountId, connection: connection)
        otherAccount.use(accountId: UUID(), connection: connection)
        otherConnection.use(accountId: accountId, connection: changed)
        for prefetcher in [matching, otherAccount, otherConnection] {
            _ = try await prefetcher.lyrics(itemId: "song", allstarrRich: true)
        }

        LyricsPrefetcher.receive(
            .lyricsUpdated(itemId: "song", revision: .init(personal: nil, household: nil)),
            accountId: accountId, connection: connection
        )

        let invalidated = matching.cachedLyrics(itemId: "song", allstarrRich: true)
        let accountCache = otherAccount.cachedLyrics(itemId: "song", allstarrRich: true)
        let connectionCache = otherConnection.cachedLyrics(itemId: "song", allstarrRich: true)
        #expect(invalidated == nil)
        #expect(accountCache?.lyrics == probe.value)
        #expect(connectionCache?.lyrics == probe.value)
    }

    private let accountId = UUID()
    private var connection: JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-token",
            deviceId: "device", userId: "user", isAllstarr: true)
    }

    private func makePrefetcher(_ probe: LyricsPrefetchProbe) -> LyricsPrefetcher {
        LyricsPrefetcher(
            loader: { connection, itemId, rich in
                try await probe.load(connection: connection, itemId: itemId, rich: rich)
            }, delay: .zero)
    }

    private func request(
        _ queue: PlayQueue, playing: Bool = true, offline: Bool = false, downloaded: Bool = false
    ) -> LyricsPrefetchRequest {
        LyricsPrefetchRequest(
            source: ItemFactsConnectionID(
                accountId: accountId, connection: connection,
                capabilities: AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: ["lyricsRich": true])
            ),
            playbackId: UUID(), target: LyricsPrefetchTarget(queue: queue),
            isPlaying: playing, isOffline: offline, nextIsDownloaded: downloaded
        )
    }

    private func queue() -> PlayQueue {
        var queue = PlayQueue()
        queue.start([track("current"), track("next")])
        return queue
    }

    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist")
    }
}

private struct LyricsQueueGenerator: RandomNumberGenerator {
    private var state: UInt64 = 41

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1
        return state
    }
}

@MainActor
private final class LyricsPrefetchProbe {
    struct Call {
        let itemId: String
        let rich: Bool
    }

    var calls: [Call] = []
    var value: Lyrics? = LyricsParser.lrc("[00:01]Cached lyrics")
    var failuresRemaining = 0
    private let started: LyricsPrefetchGate?
    private let release: LyricsPrefetchGate?
    private let cancelled: LyricsPrefetchGate?
    private let honorsCancellation: Bool
    private let blocksFirstLoadOnly: Bool

    init(
        started: LyricsPrefetchGate? = nil, release: LyricsPrefetchGate? = nil,
        cancelled: LyricsPrefetchGate? = nil, honorsCancellation: Bool = true,
        blocksFirstLoadOnly: Bool = false
    ) {
        self.started = started
        self.release = release
        self.cancelled = cancelled
        self.honorsCancellation = honorsCancellation
        self.blocksFirstLoadOnly = blocksFirstLoadOnly
    }

    func load(connection: JellyfinConnection, itemId: String, rich: Bool) async throws -> Lyrics? {
        calls.append(Call(itemId: itemId, rich: rich))
        let value = value
        let waits = !blocksFirstLoadOnly || calls.count == 1
        if waits { await started?.open() }
        if waits, let release {
            await withTaskCancellationHandler {
                await release.wait()
            } onCancel: { [cancelled] in
                Task { await cancelled?.open() }
            }
        }
        if honorsCancellation { try Task.checkCancellation() }
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw URLError(.networkConnectionLost)
        }
        return value
    }
}

private actor LyricsPrefetchGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting { waiter.resume() }
    }
}
