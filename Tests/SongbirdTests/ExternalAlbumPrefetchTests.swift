import Foundation
import ServerKit
import SongbirdModels
import Testing

@MainActor
@Suite(.patientLimit)
struct ExternalAlbumPrefetchTests {
    @Test func waitsForTheCardToRemainVisible() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let request = fixture.request("ext-album")
        _ = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(299))
        #expect(fixture.loader.ids.isEmpty)
        fixture.clock.advance(by: .milliseconds(1))
        try await waitUntil { fixture.loader.ids == [request.id] }
        fixture.loader.finish(request.id)
        try await waitUntil { fixture.prefetcher.cached(request) != nil }
        let loaded = try await fixture.prefetcher.load(request)
        #expect(loaded.id == request.id)
        #expect(fixture.loader.ids == [request.id])
    }

    @Test func startsAtMostTwoPrefetchesAtOnce() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        for index in 0..<4 { _ = fixture.prefetcher.appear(fixture.request("ext-\(index)")) }
        try await waitUntil { fixture.clock.count == 4 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 2 }
        #expect(fixture.loader.maximumActive == 2)
        fixture.loader.finish(fixture.loader.ids[0])
        try await waitUntil { fixture.loader.ids.count == 3 }
        fixture.loader.finish(fixture.loader.ids[1])
        try await waitUntil { fixture.loader.ids.count == 4 }
        #expect(fixture.loader.maximumActive == 2)
    }

    @Test func disappearingBeforeTheDelayCancelsTheAttempt() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let request = fixture.request("ext-album")
        let token = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.prefetcher.disappear(token)
        try await waitUntil { fixture.clock.count == 0 }
        fixture.clock.advance(by: .seconds(1))
        #expect(fixture.loader.ids.isEmpty)

        _ = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids == [request.id] }
    }

    @Test func disappearingWhileQueuedRemovesTheAlbum() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        _ = fixture.prefetcher.appear(fixture.request("ext-first"))
        _ = fixture.prefetcher.appear(fixture.request("ext-second"))
        try await waitUntil { fixture.clock.count == 2 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 2 }
        let token = fixture.prefetcher.appear(fixture.request("ext-queued"))
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        fixture.prefetcher.disappear(token)
        fixture.loader.finishAll()
        try await waitUntil { fixture.loader.active == 0 }
        #expect(fixture.loader.ids.count == 2)
    }

    @Test func duplicateCardsShareTheDelayAndTenMinuteCooldown() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let request = fixture.request("ext-album")
        let first = fixture.prefetcher.appear(request)
        _ = fixture.prefetcher.appear(request)
        fixture.prefetcher.disappear(first)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 1 }
        fixture.loader.finish(request.id)
        try await waitUntil { fixture.prefetcher.cached(request) != nil }
        fixture.clock.advance(by: .seconds(599))
        _ = fixture.prefetcher.appear(request)
        #expect(fixture.clock.count == 0)
        #expect(fixture.loader.ids.count == 1)
        fixture.clock.advance(by: .seconds(1))
        _ = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 2 }
    }

    @Test func libraryAlbumsAreSkipped() {
        let fixture = Fixture()
        let token = fixture.prefetcher.appear(fixture.request("library-album"))
        let directServer = fixture.prefetcher.appear(fixture.request("ext-album", isAllstarr: false))
        #expect(token == nil)
        #expect(directServer == nil)
        #expect(fixture.clock.count == 0)
        #expect(fixture.loader.ids.isEmpty)
    }

    @Test func aWrongCopyIsAskedForAgainWhileItsAlbumIsOnScreen() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let request = fixture.request("ext-album")
        _ = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 1 }
        fixture.loader.finish(request.id)
        try await waitUntil { fixture.prefetcher.cached(request) != nil }

        fixture.prefetcher.replace(request)
        #expect(fixture.prefetcher.cached(request) == nil)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 2 }
    }

    @Test func aFailedPrefetchAlsoKeepsTheCooldown() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        fixture.loader.failure = URLError(.badServerResponse)
        let request = fixture.request("ext-album")
        _ = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 1 }
        fixture.loader.finish(request.id)
        try await waitUntil { fixture.loader.active == 0 }
        _ = fixture.prefetcher.appear(request)
        #expect(fixture.prefetcher.cached(request) == nil)
        #expect(fixture.clock.count == 0)
        #expect(fixture.loader.ids.count == 1)
    }

    @Test(arguments: [BlockedNetwork.expensive, .constrained, .offline])
    func costlyOrUnavailableNetworksAreSkipped(_ network: BlockedNetwork) async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        fixture.prefetcher.networkChanged(
            connected: network != .offline, expensive: network == .expensive, constrained: network == .constrained
        )
        _ = fixture.prefetcher.appear(fixture.request("ext-album"))
        #expect(fixture.clock.count == 0)
        #expect(fixture.loader.ids.isEmpty)
        fixture.prefetcher.networkChanged(connected: true, expensive: false, constrained: false)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.prefetcher.networkChanged(connected: true, expensive: true, constrained: false)
        try await waitUntil { fixture.clock.count == 0 }
        fixture.clock.advance(by: .seconds(1))
        #expect(fixture.loader.ids.isEmpty)
    }

    @Test func aTimedOutPageRetriesTheSameRunningRequest() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let request = fixture.request("ext-album")
        _ = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 1 }
        let page = Task { try await fixture.prefetcher.load(request, timeout: .seconds(15)) }
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .seconds(15))
        do {
            _ = try await page.value
            Issue.record("The page should stop waiting after fifteen seconds")
        } catch {
            #expect((error as? URLError)?.code == .timedOut)
        }
        let retry = Task { try await fixture.prefetcher.load(request, timeout: .seconds(15)) }
        try await waitUntil { fixture.clock.count == 1 }
        #expect(fixture.loader.ids.count == 1)
        fixture.loader.finish(request.id)
        let loaded = try await retry.value
        #expect(loaded.id == request.id)
        #expect(fixture.loader.ids.count == 1)
    }

    @Test func foregroundWorkBypassesAndPausesThePrefetchQueue() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        for index in 0..<3 { _ = fixture.prefetcher.appear(fixture.request("ext-\(index)")) }
        try await waitUntil { fixture.clock.count == 3 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 2 }
        let page = Task { try await fixture.prefetcher.load(fixture.request("ext-opened")) }
        try await waitUntil { fixture.loader.ids.count == 3 }
        fixture.loader.finish(fixture.loader.ids[0])
        try await waitUntil { fixture.loader.active == 2 }
        #expect(fixture.loader.ids.count == 3)
        fixture.loader.finish("ext-opened")
        _ = try await page.value
        try await waitUntil { fixture.loader.ids.count == 4 }
    }

    @Test func accountsHaveSeparateRequestsAndRejectLateSignedOutResults() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let first = fixture.request("ext-album")
        let second = fixture.request("ext-album", accountID: UUID())
        _ = fixture.prefetcher.appear(first)
        _ = fixture.prefetcher.appear(second)
        try await waitUntil { fixture.clock.count == 2 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 2 }
        fixture.prefetcher.retainAccounts([second.accountID])
        fixture.loader.finishAll()
        try await waitUntil { fixture.prefetcher.cached(second) != nil }
        #expect(fixture.prefetcher.cached(first) == nil)
    }

    @Test func aNetworkCostChangeDoesNotCancelThePagesSharedRequest() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let request = fixture.request("ext-album")
        _ = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 1 }
        let page = Task { try await fixture.prefetcher.load(request, timeout: .seconds(15)) }
        try await waitUntil { fixture.clock.count == 1 }
        fixture.prefetcher.networkChanged(connected: true, expensive: true, constrained: false)
        fixture.loader.finish(request.id)
        let loaded = try await page.value
        #expect(loaded.id == request.id)
        #expect(fixture.loader.ids.count == 1)
    }

    @Test func aPageOpenedAsTheNetworkEndsAPrefetchAsksForItself() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let request = fixture.request("ext-album")
        _ = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 1 }
        // The prefetch is told to stop and hasn't yet when the album is opened.
        fixture.prefetcher.networkChanged(connected: true, expensive: true, constrained: false)
        let page = Task { try await fixture.prefetcher.load(request, timeout: .seconds(15)) }
        try await waitUntil { fixture.loader.ids.count == 2 }
        fixture.loader.finishAll()
        let loaded = try await page.value
        #expect(loaded.id == request.id)
    }

    @Test func aPrefetchTheNetworkEndedStartsAgainOnceItMay() async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let request = fixture.request("ext-album")
        _ = fixture.prefetcher.appear(request)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 1 }
        fixture.prefetcher.networkChanged(connected: true, expensive: true, constrained: false)
        fixture.loader.finishAll()
        try await waitUntil { fixture.loader.active == 0 }
        fixture.prefetcher.networkChanged(connected: true, expensive: false, constrained: false)
        try await waitUntil { fixture.clock.count == 1 }
        fixture.clock.advance(by: .milliseconds(300))
        try await waitUntil { fixture.loader.ids.count == 2 }
        fixture.loader.finishAll()
        try await waitUntil { fixture.prefetcher.cached(request) != nil }
    }

    @Test(arguments: [true, false])
    func aPageGetsItsAlbumOverTheNetworkThePhoneMovedTo(throughOffline: Bool) async throws {
        let fixture = Fixture()
        defer { fixture.loader.finishAll() }
        let network = fixture.prefetcher
        network.networkChanged(connected: true, expensive: false, constrained: false, interface: "en0")
        let request = fixture.request("ext-album")
        let page = Task { try await network.load(request, timeout: .seconds(15)) }
        try await waitUntil { fixture.loader.ids.count == 1 }
        // The same network reported again changes nothing.
        network.networkChanged(connected: true, expensive: false, constrained: false, interface: "en0")
        #expect(fixture.loader.ids.count == 1)
        if throughOffline { network.networkChanged(connected: false, expensive: false, constrained: false) }
        network.networkChanged(
            connected: true, expensive: !throughOffline, constrained: false,
            interface: throughOffline ? "en0" : "pdp_ip0")
        try await waitUntil { fixture.loader.ids.count == 2 }
        fixture.loader.finishAll()
        let loaded = try await page.value
        #expect(loaded.id == request.id)
        #expect(network.cached(request)?.id == request.id)
    }

    enum BlockedNetwork: Sendable {
        case expensive, constrained, offline
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<1_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(condition())
        throw WaitFailure.unfinished
    }

    private enum WaitFailure: Error { case unfinished }

    @MainActor
    private final class Fixture {
        let clock = Clock()
        let loader = Loader()
        let accountID = UUID()
        let prefetcher: ExternalAlbumPrefetcher

        init() {
            let clock = clock
            let loader = loader
            prefetcher = ExternalAlbumPrefetcher(
                loader: { try await loader.load($0) }, now: { clock.instant },
                wait: { try await clock.sleep(for: $0) }
            )
            prefetcher.networkChanged(connected: true, expensive: false, constrained: false)
        }

        func request(_ id: String, accountID: UUID? = nil, isAllstarr: Bool = true) -> ExternalAlbumPrefetcher.Request {
            .init(
                id: id, accountID: accountID ?? self.accountID,
                connection: JellyfinConnection(
                    baseURL: URL(string: "https://music.example.test")!, authorization: "test-token",
                    deviceId: "prefetch-tests", userId: "listener", isAllstarr: isAllstarr
                ))
        }
    }

    @MainActor
    private final class Loader {
        private(set) var ids: [String] = []
        private(set) var active = 0
        private(set) var maximumActive = 0
        var failure: URLError?
        private var continuations: [String: [CheckedContinuation<Void, Never>]] = [:]

        func load(_ request: ExternalAlbumPrefetcher.Request) async throws -> AlbumDetail {
            ids.append(request.id)
            active += 1
            maximumActive = max(maximumActive, active)
            defer { active -= 1 }
            await withCheckedContinuation { continuations[request.id, default: []].append($0) }
            if let failure { throw failure }
            return AlbumDetail(
                summary: AlbumSummary(id: request.id, title: "Album", artist: "Artist"),
                genres: [], songCount: 1, totalDuration: 180, playCount: 0, quality: nil,
                releaseDate: nil, label: nil,
                tracks: [LibraryTrack(track: PlayableTrack(id: "song", title: "Song", artist: "Artist"))],
                moreFromArtist: []
            )
        }

        func finish(_ id: String) {
            for continuation in continuations.removeValue(forKey: id) ?? [] { continuation.resume() }
        }

        func finishAll() {
            for id in Array(continuations.keys) { finish(id) }
        }
    }

    @MainActor
    private final class Clock {
        private struct Sleeper {
            let deadline: ContinuousClock.Instant
            let continuation: CheckedContinuation<Void, Error>
        }

        private(set) var instant = ContinuousClock.now
        private var sleepers: [UUID: Sleeper] = [:]
        var count: Int { sleepers.count }

        func sleep(for duration: Duration) async throws {
            let token = UUID()
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await withCheckedThrowingContinuation { continuation in
                    sleepers[token] = Sleeper(deadline: instant.advanced(by: duration), continuation: continuation)
                }
            } onCancel: {
                Task { @MainActor in
                    self.sleepers.removeValue(forKey: token)?.continuation.resume(throwing: CancellationError())
                }
            }
        }

        func advance(by duration: Duration) {
            instant = instant.advanced(by: duration)
            for token in Array(sleepers.keys) {
                guard let sleeper = sleepers[token], sleeper.deadline <= instant else { continue }
                sleepers[token] = nil
                sleeper.continuation.resume()
            }
        }
    }
}
