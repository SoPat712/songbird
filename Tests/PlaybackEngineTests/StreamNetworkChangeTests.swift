import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct StreamNetworkChangeTests {
    @Test func aQuietOriginalResumesAtItsLastByteWithoutBackoff() async throws {
        let fixture = try NetworkCacheFixture()
        defer { fixture.close() }
        fixture.cache.start()
        try #require(await waitForReconnectEvent { fixture.cache.downloadedCount == 1024 })

        fixture.clock.advance(by: 0.75)
        fixture.changes.networkChanged()

        try #require(await waitForReconnectEvent { fixture.cache.loadedFractions.isComplete })
        #expect(RangeServer.requestedOffsets(fixture.path) == [0, 1024])
        #expect(fixture.cache.requestsMade == 2)
        #expect(fixture.clock.now == 0.75)
        #expect(await waitForReconnectEvent { RangeServer.cancellations(fixture.path) == 1 })
        let bytes = try Data(contentsOf: fixture.cache.fileURL)
        #expect(bytes == fixture.body)
    }

    @Test func anOriginalWaitingForItsFirstBytesReconnects() async throws {
        let fixture = try NetworkCacheFixture(stallAfter: 0)
        defer { fixture.close() }
        fixture.cache.start()
        try #require(await waitForReconnectEvent { RangeServer.requestedOffsets(fixture.path) == [0] })

        fixture.clock.advance(by: 0.75)
        fixture.changes.networkChanged()

        try #require(await waitForReconnectEvent { RangeServer.requestedOffsets(fixture.path) == [0, 0] })
        #expect(fixture.clock.now == 0.75)
    }

    @Test func anOriginalWithRecentDataKeepsItsRequest() async throws {
        let fixture = try NetworkCacheFixture()
        defer { fixture.close() }
        fixture.cache.start()
        try #require(await waitForReconnectEvent { fixture.cache.downloadedCount == 1024 })

        fixture.clock.advance(by: 0.749)
        fixture.changes.networkChanged()

        await expectUnchanged { fixture.cache.requestsMade == 1 && RangeServer.cancellations(fixture.path) == 0 }
    }

    @Test func aFinishedOriginalSendsNothing() async throws {
        let fixture = try NetworkCacheFixture(stallAfter: nil)
        defer { fixture.close() }
        fixture.cache.start()
        try #require(await waitForReconnectEvent { fixture.cache.loadedFractions.isComplete })

        fixture.clock.advance(by: 1)
        fixture.changes.networkChanged()

        await expectUnchanged { fixture.cache.requestsMade == 1 }
    }

    @Test(arguments: [0, 1])
    func anOriginalKeepsItsExistingRetryBudget(spentAttempts: Int) async throws {
        var policy = StreamReconnectPolicy()
        for _ in 0..<spentAttempts { _ = policy.nextDelay() }
        let fixture = try NetworkCacheFixture(holdsLaterRequests: true, policy: policy)
        defer { fixture.close() }
        fixture.cache.start()
        try #require(await waitForReconnectEvent { fixture.cache.downloadedCount == 1024 })

        fixture.clock.advance(by: 0.75)
        fixture.changes.networkChanged()
        try #require(await waitForReconnectEvent { RangeServer.requestedOffsets(fixture.path).count == 2 })
        #expect(fixture.clock.now == 0.75)

        fixture.clock.advance(by: 8)
        let nextDelay: TimeInterval = spentAttempts == 0 ? 1 : 2
        try #require(await waitForReconnectEvent { fixture.clock.hasScheduled(after: nextDelay) })
        #expect(fixture.cache.requestsMade == 2)
        fixture.clock.advance(by: nextDelay)
        try #require(await waitForReconnectEvent { RangeServer.requestedOffsets(fixture.path).count == 3 })
        #expect(RangeServer.requestedOffsets(fixture.path) == [0, 1024, 1024])
    }

    @Test func aCancelledOriginalDoesNotReconnectAndIsReleased() async throws {
        let directory = try networkDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/network-cancel-\(UUID().uuidString)"
        let url = RangeServer.register(Data(repeating: 7, count: 32 * 1024), path: path, stallAfter: 1024)
        let clock = ReconnectTestClock()
        let changes = StreamNetworkChangeRegistry()
        var cache: StreamCache? = try StreamCache(
            url: url, directory: directory, configuration: RangeServer.configuration,
            reconnectPolicy: StreamReconnectPolicy(), clock: clock.clock, networkChanges: changes
        )
        weak var released = cache
        cache?.start()
        try #require(await waitForReconnectEvent { cache?.downloadedCount == 1024 })
        #expect(changes.count == 1)

        cache?.cancel()
        #expect(changes.count == 0)
        clock.advance(by: 1)
        changes.networkChanged()
        await expectUnchanged { RangeServer.requestedOffsets(path) == [0] }
        cache = nil
        #expect(await waitForReconnectEvent { released == nil })
    }

    @Test func aQuietTranscodeResumesItsDownloadedTimelineWithoutBackoff() async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/network-\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(audio, path: path, stallAfter: 48 * 1024)
        let clock = ReconnectTestClock()
        let changes = StreamNetworkChangeRegistry()
        let decoder = try await openTranscode(url, clock: clock, changes: changes)
        try #require(await waitForReconnectEvent { decoder.receivedByteCount == 48 * 1024 })

        clock.advance(by: 0.75)
        changes.networkChanged()

        try #require(await waitForReconnectEvent { decoder.receivedByteCount == 96 * 1024 })
        let requests = ChunkedServer.requests(path)
        #expect(requests.count == 2)
        let resumedURL = try #require(requests.last?.url)
        let ticks = URLComponents(url: resumedURL, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "startTimeTicks" }?.value.flatMap(Int64.init)
        #expect((ticks ?? 0) > 0)
        #expect(requests.map { $0.value(forHTTPHeaderField: "X-Songbird-Attempt") } == ["1", "2"])
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Range") == nil })
        #expect(clock.now == 0.75)
        withExtendedLifetime(decoder) {}
    }

    @Test func aTranscodeWithRecentDataKeepsItsRequest() async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/network-recent-\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(audio, path: path, stallAfter: 48 * 1024)
        let clock = ReconnectTestClock()
        let changes = StreamNetworkChangeRegistry()
        let decoder = try await openTranscode(url, clock: clock, changes: changes)
        try #require(await waitForReconnectEvent { decoder.receivedByteCount == 48 * 1024 })

        clock.advance(by: 0.749)
        changes.networkChanged()

        await expectUnchanged { ChunkedServer.requests(path).count == 1 }
        withExtendedLifetime(decoder) {}
    }

    @Test func aTranscodeWaitingForItsFirstBytesReconnects() async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/network-opening-\(UUID().uuidString)/stream.mp3"
        let url = ControlledStreamServer.register(audio, path: path, initialBytes: 0)
        let clock = ReconnectTestClock()
        let changes = StreamNetworkChangeRegistry()
        let cancellation = EngineCancellation()
        defer { cancellation.cancel() }
        let opening = Task.detached {
            try cancellation.withCurrent {
                try ProgressiveDecoder(
                    url: url, headers: [:], container: "mp3", startTime: 0,
                    configuration: ControlledStreamServer.configuration, timeout: 5,
                    clock: clock.clock, networkChanges: changes
                )
            }
        }
        try #require(await waitForReconnectEvent { ControlledStreamServer.requests(path).count == 1 })

        clock.advance(by: 0.75)
        changes.networkChanged()

        try #require(await waitForReconnectEvent { ControlledStreamServer.requests(path).count == 2 })
        #expect(clock.now == 0.75)
        ControlledStreamServer.finish(path)
        let decoder = try await opening.value
        #expect(decoder.processingFormat.sampleRate == 44_100)
        withExtendedLifetime(decoder) {}
    }

    @Test func anAdoptedDownloadReconnectsOnceAtItsLastByte() async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/network-adopted-\(UUID().uuidString)/stream.mp3"
        let url = RangeServer.register(audio, path: path, stallAfter: 48 * 1024)
        let directory = try networkDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = ReconnectTestClock()
        let changes = StreamNetworkChangeRegistry()
        let cache = try StreamCache(
            url: url, directory: directory, configuration: RangeServer.configuration,
            reconnectPolicy: StreamReconnectPolicy(), clock: clock.clock, networkChanges: changes
        )
        defer { cache.cancel() }
        cache.start()
        try #require(await waitForReconnectEvent { cache.downloadedCount == 48 * 1024 })
        let decoder = try await Task.detached {
            try ProgressiveDecoder(
                url: url, headers: [:], container: "mp3", startTime: 0,
                configuration: RangeServer.configuration, timeout: 5,
                clock: clock.clock, adopting: cache, networkChanges: changes
            )
        }.value
        try #require(await waitForReconnectEvent { decoder.receivedByteCount == 48 * 1024 })

        clock.advance(by: 0.75)
        changes.networkChanged()

        try #require(await waitForReconnectEvent { decoder.receivedByteCount == Int64(audio.count) })
        await expectUnchanged { RangeServer.requestedOffsets(path) == [0, 48 * 1024] }
        #expect(cache.loadedFractions.isComplete)
        withExtendedLifetime(decoder) {}
    }

    @Test func aFinishedTranscodeSendsNothing() async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/network-finished-\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(audio, path: path)
        let clock = ReconnectTestClock()
        let changes = StreamNetworkChangeRegistry()
        let completion = CompletionRecorder()
        let decoder = try await Task.detached {
            try StreamCache.withCompletion({ completion.record($0) }) {
                try ProgressiveDecoder(
                    url: url, headers: [:], container: "mp3", startTime: 0,
                    configuration: ChunkedServer.configuration, timeout: 5,
                    clock: clock.clock, networkChanges: changes
                )
            }
        }.value
        try #require(await waitForReconnectEvent { completion.count == 1 })

        clock.advance(by: 1)
        changes.networkChanged()

        await expectUnchanged { ChunkedServer.requests(path).count == 1 && completion.count == 1 }
        withExtendedLifetime(decoder) {}
    }

    @Test(arguments: [0, 1])
    func aTranscodeKeepsItsExistingRetryBudget(spentAttempts: Int) async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/network-budget-\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(audio, path: path, stallAfter: 48 * 1024)
        let clock = ReconnectTestClock()
        let changes = StreamNetworkChangeRegistry()
        var policy = StreamReconnectPolicy()
        for _ in 0..<spentAttempts { _ = policy.nextDelay() }
        let decoder = try await openTranscode(url, clock: clock, changes: changes, policy: policy)
        try #require(await waitForReconnectEvent { decoder.receivedByteCount == 48 * 1024 })

        clock.advance(by: 0.75)
        changes.networkChanged()
        try #require(await waitForReconnectEvent { decoder.receivedByteCount == 96 * 1024 })
        let frames = try await Task.detached { try decoder.read(maxFrames: 512)?.frameLength }.value
        #expect(frames == 512)

        clock.advance(by: 8)
        let nextDelay: TimeInterval = spentAttempts == 0 ? 1 : 2
        try #require(await waitForReconnectEvent { clock.hasScheduled(after: nextDelay) })
        #expect(ChunkedServer.requests(path).count == 2)
        clock.advance(by: nextDelay)
        try #require(await waitForReconnectEvent { ChunkedServer.requests(path).count == 3 })
        withExtendedLifetime(decoder) {}
    }

    @Test func aCancelledTranscodeDoesNotReconnectAndIsReleased() async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/network-cancelled-\(UUID().uuidString)/stream.mp3"
        let url = ControlledStreamServer.register(audio, path: path, initialBytes: 48 * 1024)
        let clock = ReconnectTestClock()
        let changes = StreamNetworkChangeRegistry()
        let cancellation = EngineCancellation()
        var decoder: ProgressiveDecoder? = try await Task.detached {
            try cancellation.withCurrent {
                try ProgressiveDecoder(
                    url: url, headers: [:], container: "mp3", startTime: 0,
                    configuration: ControlledStreamServer.configuration, timeout: 5,
                    clock: clock.clock, networkChanges: changes
                )
            }
        }.value
        weak var released = decoder
        try #require(await waitForReconnectEvent { decoder?.receivedByteCount == 48 * 1024 })
        #expect(changes.count == 1)

        cancellation.cancel()
        #expect(changes.count == 0)
        clock.advance(by: 1)
        changes.networkChanged()
        try #require(await waitForReconnectEvent { ControlledStreamServer.cancellations(path) == 1 })
        await expectUnchanged { ControlledStreamServer.requests(path).count == 1 }
        decoder = nil
        #expect(await waitForReconnectEvent { released == nil })
    }

    @Test func theRegistryUsesWeakReferencesAndRemovesObservers() {
        let changes = StreamNetworkChangeRegistry()
        var observer: NetworkChangeRecorder? = NetworkChangeRecorder()
        weak var released = observer
        if let observer {
            changes.register(observer)
            changes.networkChanged()
            #expect(observer.count == 1)
            changes.unregister(observer)
            changes.networkChanged()
            #expect(observer.count == 1)
            changes.register(observer)
        }
        observer = nil
        #expect(released == nil)
        changes.networkChanged()
        #expect(changes.count == 0)
    }

    private func openTranscode(
        _ url: URL, clock: ReconnectTestClock, changes: StreamNetworkChangeRegistry,
        policy: StreamReconnectPolicy = StreamReconnectPolicy()
    ) async throws -> ProgressiveDecoder {
        try await Task.detached {
            try ProgressiveDecoder(
                url: url, headers: [:], container: "mp3", startTime: 0,
                configuration: ChunkedServer.configuration, timeout: 5,
                reconnectPolicy: policy, clock: clock.clock, networkChanges: changes
            )
        }.value
    }

    private func expectUnchanged(_ predicate: () -> Bool) async {
        for _ in 0..<100 {
            guard predicate() else {
                Issue.record("A network change unexpectedly replaced the request")
                return
            }
            do { try await Task.sleep(for: .milliseconds(1)) } catch { return }
        }
        #expect(predicate())
    }
}

private struct NetworkCacheFixture: Sendable {
    let body = Data((0..<(32 * 1024)).map { UInt8(truncatingIfNeeded: $0 * 31) })
    let path = "/network-\(UUID().uuidString)"
    let directory: URL
    let clock = ReconnectTestClock()
    let changes = StreamNetworkChangeRegistry()
    let cache: StreamCache

    init(
        stallAfter: Int? = 1024, holdsLaterRequests: Bool = false,
        policy: StreamReconnectPolicy = StreamReconnectPolicy()
    ) throws {
        directory = try networkDirectory()
        let url = RangeServer.register(body, path: path, stallAfter: stallAfter, holdsLaterRequests: holdsLaterRequests)
        cache = try StreamCache(
            url: url, directory: directory, configuration: RangeServer.configuration,
            reconnectPolicy: policy, openingTimeout: 1, clock: clock.clock, networkChanges: changes
        )
    }

    func close() {
        cache.cancel()
        try? FileManager.default.removeItem(at: directory)
    }
}

private func networkDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(
        path: "Stream network changes \(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private final class NetworkChangeRecorder: StreamNetworkChangeObserving {
    private let calls = Mutex(0)

    var count: Int { calls.withLock { $0 } }

    func networkDidChange() { calls.withLock { $0 += 1 } }
}
