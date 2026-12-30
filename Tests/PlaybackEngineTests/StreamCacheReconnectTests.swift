import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite
struct StreamCacheReconnectTests {
    @Test(arguments: [false, true])
    func aFailureBeforeAnyBytesRetriesAndDecodesTheOriginalFile(nonHTTPResponse: Bool) async throws {
        let fixture = try CacheReconnectFixture(
            replies: [.init(bytes: 0, completion: .reset, isHTTPResponse: !nonHTTPResponse), .init()],
            body: try ProgressiveDecoderTests.fixture()
        )
        defer { fixture.close() }
        let frames = try await Task.detached {
            let decoder = try StreamDecoder(cache: fixture.cache, typeHint: StreamDecoder.typeHint(forContainer: "mp3"))
            var frames = 0
            while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
            return frames
        }.value

        #expect(frames == ProgressiveDecoderTests.frameCount)
        #expect(fixture.offsets == [0, 0])
        #expect(CacheReconnectServer.attempts(fixture.path) == ["1", "2"])
    }

    /// Every request answered 503: the server is reachable and the song's source failed, which a slow line
    /// doesn't explain, so the song is reported as failed on the server.
    @Test func errorAnswersBeforeAnyAudioAreTheServersFailure() async throws {
        let fixture = try CacheReconnectFixture(
            replies: [
                .init(bytes: 0, statusCode: 503), .init(bytes: 0, statusCode: 502), .init(bytes: 0, statusCode: 503),
            ],
            policy: StreamReconnectPolicy(delays: [0.01, 0.01], stallTimeout: 8)
        )
        defer { fixture.close() }
        do {
            _ = try await readAll(fixture.cache, count: fixture.body.count)
            Issue.record("Expected the song to fail")
        } catch {
            #expect(error as? StreamCache.Failure == .network("server"))
        }
    }

    /// Part of the song downloaded, then the server answered 503 to every reconnect (a restart, a source gone):
    /// the bytes already here still play, and only a read past them fails, as the server's failure rather than a
    /// weak line's.
    @Test func storedAudioStillPlaysAfterTheServerFailsMidSong() async throws {
        let fixture = try CacheReconnectFixture(
            replies: [
                .init(bytes: 2048, completion: .reset), .init(bytes: 0, statusCode: 503),
                .init(bytes: 0, statusCode: 503), .init(bytes: 0, statusCode: 502),
            ],
            policy: StreamReconnectPolicy(delays: [0.01, 0.01], stallTimeout: 8)
        )
        defer { fixture.close() }
        let cache = fixture.cache
        let pastStored = await Task.detached { () -> StreamCache.Failure? in
            var buffer = [UInt8](repeating: 0, count: 1024)
            do {
                _ = try buffer.withUnsafeMutableBytes { bytes in
                    guard let base = bytes.baseAddress else { return 0 }
                    return try cache.read(into: base, offset: 4096, count: 1024)
                }
                return nil
            } catch {
                return error as? StreamCache.Failure
            }
        }.value
        #expect(pastStored == .network("server"))

        let stored = try await Task.detached { () -> [UInt8] in
            var buffer = [UInt8](repeating: 0, count: 2048)
            let count = try buffer.withUnsafeMutableBytes { bytes in
                guard let base = bytes.baseAddress else { return 0 }
                return try cache.read(into: base, offset: 0, count: 2048)
            }
            return Array(buffer.prefix(count))
        }.value
        #expect(stored == Array(fixture.body.prefix(2048)))
    }

    @Test func anEmptyUnknownLengthResponseRetriesInsteadOfFinishingTheSong() async throws {
        let fixture = try CacheReconnectFixture(replies: [
            .init(bytes: 0, ignoresRange: true, declaresLength: false), .init(),
        ])
        defer { fixture.close() }
        let bytes = try await readAll(fixture.cache, count: fixture.body.count)
        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0, 0])
    }

    @Test func retriesAndTheirBackoffCannotExtendTheInitialAllowance() async throws {
        let clock = ReconnectTestClock()
        let fixture = try CacheReconnectFixture(
            replies: [.init(bytes: 0, completion: .reset)],
            policy: StreamReconnectPolicy(delays: [0.3, 0.3, 0.8]), openingTimeout: 0.5,
            clock: clock.clock
        )
        defer { fixture.close() }
        let reading = Task.detached { try cacheReconnectRead(fixture.cache, count: fixture.body.count) }
        let firstBackoff = await waitFor { clock.hasScheduled(after: 0.3) }
        try #require(firstBackoff)
        #expect(fixture.offsets == [0])
        clock.advance(by: 0.3)
        let secondBackoff = await waitFor { clock.hasScheduled(after: 0.3) }
        try #require(secondBackoff)
        #expect(fixture.offsets == [0, 0])
        clock.advance(by: 0.2)
        do {
            _ = try await reading.value
            Issue.record("Expected the startup allowance to expire during backoff")
        } catch {
            // The server closed each request at once without a byte, so it refused the song rather than stalled.
            #expect(error as? StreamCache.Failure == .network("refused"))
        }
        #expect(clock.now >= 0.49)
        #expect(fixture.offsets == [0, 0])
        clock.advance(by: 0.35)
        #expect(fixture.offsets == [0, 0])
    }

    /// While the song plays from another source, nobody waits for this one, and its server may take longer to answer.
    @Test func aServerHasLongerWhileTheSongPlaysFromElsewhere() async throws {
        let clock = ReconnectTestClock()
        let fixture = try CacheReconnectFixture(
            replies: [.init(delaysHeaders: true)], songID: "ext-chosen", clock: clock.clock, standIn: StreamStandIn())
        defer { fixture.close() }
        let failed = Mutex(false)
        let reading = Task.detached {
            defer { failed.withLock { $0 = true } }
            return try cacheReconnectRead(fixture.cache, count: fixture.body.count)
        }
        let waiting = await waitFor { clock.hasScheduled(after: 60) }
        try #require(waiting)
        clock.advance(by: 30)
        #expect(!failed.withLock { $0 })
        clock.advance(by: 30)
        await #expect(throws: StreamCache.Failure.self) { try await reading.value }
        #expect(fixture.offsets == [0])
    }

    @Test(arguments: [CacheReconnectCompletion.finish, .reset])
    func interruptedKnownLengthResumesAtTheLastWrittenByte(completion: CacheReconnectCompletion) async throws {
        let fixture = try CacheReconnectFixture(replies: [
            .init(bytes: 1024, completion: completion), .init(),
        ])
        defer { fixture.close() }

        let bytes = try await readAll(fixture.cache, count: fixture.body.count)

        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0, 1024])
        #expect(fixture.cache.requestsMade == 2)
        #expect(CacheReconnectServer.attempts(fixture.path) == ["1", "2"])
        #expect(CacheReconnectServer.allRequests(fixture.path).count == 2)
    }

    @Test func ignoredResumeRangeDiscardsTheReplayedPrefix() async throws {
        let fixture = try CacheReconnectFixture(replies: [
            .init(bytes: 1024, completion: .reset),
            .init(ignoresRange: true, corruptPrefix: 1024),
        ])
        defer { fixture.close() }

        let bytes = try await readAll(fixture.cache, count: fixture.body.count)

        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0, 1024])
        #expect(fixture.cache.downloadedCount == Int64(fixture.body.count))
        #expect(fixture.cache.requestsMade == 2)
    }

    @Test(arguments: [false, true])
    func aReplayedResponsePreservesEveryWrittenByte(ignoresRange: Bool) async throws {
        let fixture = try CacheReconnectFixture(replies: [
            .init(bytes: 1024), .init(bytes: 1024, completion: .replay),
        ])
        defer { fixture.close() }
        fixture.cache.start()
        let received = await waitFor { fixture.cache.downloadedCount == 2048 }
        try #require(received)

        // Replay the same task only after its prefix is committed to the cache.
        CacheReconnectServer.replay(fixture.path, ignoresRange: ignoresRange, corruptPrefix: 2048)
        let bytes = try await readAll(fixture.cache, count: fixture.body.count)

        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0, 1024])
        #expect(fixture.cache.requestsMade == 2)
        #expect(fixture.cache.downloadedCount == Int64(fixture.body.count))
        #expect(CacheReconnectServer.attempts(fixture.path) == ["1", "2"])
    }

    @Test func aStalledBodyResumesWithoutWaitingForAReader() async throws {
        let clock = ReconnectTestClock()
        let fixture = try CacheReconnectFixture(
            replies: [.init(bytes: 1024, completion: .stall), .init()],
            policy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04], stallTimeout: 0.03),
            openingTimeout: 0.03, clock: clock.clock
        )
        defer { fixture.close() }
        fixture.cache.start()
        let stalled = await waitFor {
            fixture.cache.downloadedCount == 1024 && clock.hasScheduled(after: 0.03)
        }
        try #require(stalled)
        clock.advance(by: 0.03)
        let scheduled = await waitFor { clock.hasScheduled(after: 0.01) }
        try #require(scheduled)
        clock.advance(by: 0.01)
        let downloaded = await waitFor { fixture.cache.downloadedCount == Int64(fixture.body.count) }
        try #require(downloaded)

        let bytes = try await readAll(fixture.cache, count: fixture.body.count)

        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0, 1024])
    }

    @Test(arguments: [CacheReconnectCompletion.finish, .reset])
    func repeatedInterruptionsExhaustThreeReconnects(completion: CacheReconnectCompletion) async throws {
        let fixture = try CacheReconnectFixture(replies: [.init(bytes: 0, completion: completion)])
        defer { fixture.close() }

        do {
            _ = try await readAll(fixture.cache, count: fixture.body.count)
            Issue.record("Expected the interrupted stream to exhaust its reconnects")
        } catch {
            guard let failure = error as? StreamCache.Failure, case .network = failure else {
                Issue.record("Expected a network failure after reconnect exhaustion")
                return
            }
        }

        #expect(fixture.offsets == [0, 0, 0, 0])
        #expect(fixture.cache.requestsMade == 4)
    }

    @Test func reconnectsThatBringAudioBackKeepALongSongGoingPastThreeDrops() async throws {
        let drops = Array(repeating: CacheReconnectReply(bytes: 1024, completion: .reset), count: 6)
        let fixture = try CacheReconnectFixture(
            replies: drops + [.init()],
            policy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04], stallTimeout: 8, refundBytes: 512)
        )
        defer { fixture.close() }

        let bytes = try await readAll(fixture.cache, count: fixture.body.count)

        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0, 1024, 2048, 3072, 4096, 5120, 6144])
        #expect(fixture.cache.requestsMade == 7)
    }

    @Test func aRefundGivesEveryReconnectBack() {
        var policy = StreamReconnectPolicy(delays: [1, 2, 4])
        #expect(policy.nextDelay() == 1)
        #expect(policy.nextDelay() == 2)
        policy.refund()
        #expect(policy.attempts == 0)
        #expect(policy.nextDelay() == 1)
    }

    @Test(arguments: [408, 429, 500, 503])
    func resumedHTTPFailuresConsumeTheRemainingReconnects(status: Int) async throws {
        let fixture = try CacheReconnectFixture(replies: [
            .init(bytes: 1024, completion: .reset), .init(statusCode: status),
        ])
        defer { fixture.close() }

        do {
            _ = try await readAll(fixture.cache, count: fixture.body.count)
            Issue.record("Expected resumed HTTP failures to exhaust reconnects")
        } catch {
            guard let failure = error as? StreamCache.Failure, case .network = failure else {
                Issue.record("Expected a network failure after resumed HTTP failures")
                return
            }
        }

        #expect(fixture.offsets == [0, 1024, 1024, 1024])
        #expect(fixture.cache.requestsMade == 4)
    }

    @Test(arguments: [408, 429, 500, 503])
    func anInitialTransientHTTPFailureRetriesBeforeReturningTheFile(status: Int) async throws {
        let fixture = try CacheReconnectFixture(replies: [.init(statusCode: status), .init()])
        defer { fixture.close() }
        let bytes = try await readAll(fixture.cache, count: fixture.body.count)
        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0, 0])
    }

    @Test func anInitialNonretryableHTTPFailureRemainsTerminal() async throws {
        let fixture = try CacheReconnectFixture(replies: [.init(statusCode: 403)])
        defer { fixture.close() }

        do {
            _ = try await readAll(fixture.cache, count: fixture.body.count)
            Issue.record("Expected the initial HTTP failure")
        } catch {
            #expect(error as? StreamCache.Failure == .httpStatus(403))
        }

        #expect(fixture.offsets == [0])
    }

    /// The sign-in page of a hotel's Wi-Fi came in place of the song: it isn't kept, and the song is asked for again.
    @Test func aWebPageInPlaceOfTheSongIsAskedPast() async throws {
        let fixture = try CacheReconnectFixture(
            replies: [.init(page: ("text/html", "<html>Welcome to our Wi-Fi</html>")), .init()])
        defer { fixture.close() }

        let bytes = try await readAll(fixture.cache, count: fixture.body.count)

        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0, 0])
    }

    /// A changed password must ask the listener to sign in, not skip one song after another.
    @Test func aSubsonicErrorInPlaceOfTheSongFailsWithItsReason() async throws {
        let fixture = try CacheReconnectFixture(
            replies: [
                .init(page: ("application/json", #"{"subsonic-response":{"status":"failed","error":{"code":40}}}"#))
            ])
        defer { fixture.close() }

        do {
            _ = try await readAll(fixture.cache, count: fixture.body.count)
            Issue.record("Expected the server's refusal")
        } catch {
            #expect(error as? StreamCache.Failure == .httpStatus(401))
        }

        #expect(fixture.offsets == [0])
    }

    @Test func nonHTTPResponsesExhaustReconnectsBeforeFailingWaitingReaders() async throws {
        let fixture = try CacheReconnectFixture(replies: [.init(isHTTPResponse: false)])
        defer { fixture.close() }

        do {
            _ = try await readAll(fixture.cache, count: fixture.body.count)
            Issue.record("Expected a non-HTTP response failure")
        } catch {
            #expect(error as? StreamCache.Failure == .network("reset"))
        }

        #expect(fixture.offsets == [0, 0, 0, 0])
    }

    @Test func unknownLengthIsDerivedAfterTheSequentialDownload() async throws {
        let fixture = try CacheReconnectFixture(replies: [.init(ignoresRange: true, declaresLength: false)])
        defer { fixture.close() }
        let finished = Mutex(false)
        let measuring = Task.detached {
            defer { finished.withLock { $0 = true } }
            return try fixture.cache.length()
        }
        let completed = await waitFor { finished.withLock { $0 } }
        if !completed { fixture.cache.cancel() }
        try #require(completed)

        let length = try await measuring.value
        let bytes = try await readAll(fixture.cache, count: fixture.body.count)

        #expect(length == Int64(fixture.body.count))
        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0])
    }

    @Test(arguments: ["ext-slow-song", "library-song"])
    func pendingInitialHeadersKeepTheirStartupGrace(songID: String) async throws {
        let clock = ReconnectTestClock()
        let fixture = try CacheReconnectFixture(
            replies: [.init(delaysHeaders: true)],
            policy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04], stallTimeout: 0.01),
            songID: songID, clock: clock.clock
        )
        defer { fixture.close() }
        fixture.cache.start()
        let requested = await waitFor { fixture.offsets.count == 1 }
        try #require(requested)

        clock.advance(by: 0.1)

        #expect(fixture.offsets == [0])
        #expect(CacheReconnectServer.cancellations(fixture.path) == 0)
        CacheReconnectServer.releaseHeaders(fixture.path)
        let bytes = try await readAll(fixture.cache, count: fixture.body.count)
        #expect(bytes == fixture.body)
        #expect(fixture.cache.requestsMade == 1)
    }

    @Test(arguments: [0, 1024])
    func initialResponseKeepsItsStartupGrace(initialBytes: Int) async throws {
        let clock = ReconnectTestClock()
        let fixture = try CacheReconnectFixture(
            replies: [.init(bytes: initialBytes, completion: .stall)],
            policy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04], stallTimeout: 0.01),
            clock: clock.clock
        )
        defer { fixture.close() }
        fixture.cache.start()
        let requested = await waitFor { fixture.offsets.count == 1 }
        try #require(requested)
        let received = await waitFor { fixture.cache.downloadedCount == Int64(initialBytes) }
        try #require(received)

        clock.advance(by: 0.1)

        #expect(fixture.offsets == [0])
        #expect(fixture.cache.downloadedCount == Int64(initialBytes))
        #expect(CacheReconnectServer.cancellations(fixture.path) == 0)
    }

    @Test func waitingReadersDoNotBypassReconnectBackoff() async throws {
        let clock = ReconnectTestClock()
        let fixture = try CacheReconnectFixture(
            replies: [.init(bytes: 1024, completion: .reset), .init()],
            policy: StreamReconnectPolicy(delays: [0.2, 0.2, 0.2], stallTimeout: 8),
            clock: clock.clock
        )
        defer { fixture.close() }
        let finished = Mutex(false)
        let reading = Task.detached {
            defer { finished.withLock { $0 = true } }
            return try cacheReconnectRead(fixture.cache, count: fixture.body.count)
        }
        let requested = await waitFor { clock.hasScheduled(after: 0.2) }
        try #require(requested)

        clock.advance(by: 0.06)

        #expect(fixture.offsets == [0])
        #expect(!finished.withLock { $0 })
        clock.advance(by: 0.14)
        let bytes = try await reading.value
        #expect(bytes == fixture.body)
        #expect(fixture.offsets == [0, 1024])
    }

    @Test func cancellingDuringBackoffPreventsTheScheduledRequest() async throws {
        let clock = ReconnectTestClock()
        let fixture = try CacheReconnectFixture(
            replies: [.init(bytes: 0, completion: .reset)],
            policy: StreamReconnectPolicy(delays: [0.2, 0.2, 0.2], stallTimeout: 8),
            clock: clock.clock
        )
        defer { fixture.close() }
        fixture.cache.start()
        let requested = await waitFor { clock.hasScheduled(after: 0.2) }
        try #require(requested)
        clock.advance(by: 0.05)

        fixture.cache.cancel()
        clock.advance(by: 0.25)

        #expect(fixture.offsets == [0])
        do {
            _ = try cacheReconnectRead(fixture.cache, count: 1)
            Issue.record("Expected a cancelled cache read")
        } catch {
            #expect(error as? StreamCache.Failure == .cancelled)
        }
    }

    @Test func playbackContextRestoresNestedBindingsAndStartupTimeouts() {
        let before = StreamCache.currentPlaybackContext
        let external = PlayableTrack(id: "ext-song", title: "Song", artist: "Artist", duration: 123)
        let ordinary = PlayableTrack(id: "library-song", title: "Song", artist: "Artist")
        StreamCache.withPlaybackContext(track: external) {
            let outer = StreamCache.currentPlaybackContext
            #expect(outer?.songID == external.id)
            #expect(outer?.duration == 123)
            #expect(outer?.startupTimeout == 20)
            StreamCache.withPlaybackContext(track: ordinary) {
                let inner = StreamCache.currentPlaybackContext
                #expect(inner?.songID == ordinary.id)
                #expect(inner?.startupTimeout == 15)
            }
            let restored = StreamCache.currentPlaybackContext
            #expect(restored?.songID == external.id)
        }
        let after = StreamCache.currentPlaybackContext
        #expect(after?.songID == before?.songID)
    }

    private func readAll(_ cache: StreamCache, count: Int) async throws -> Data {
        let finished = Mutex(false)
        let reading = Task.detached {
            defer { finished.withLock { $0 = true } }
            return try cacheReconnectRead(cache, count: count)
        }
        let completed = await waitFor { finished.withLock { $0 } }
        if !completed { cache.cancel() }
        try #require(completed)
        return try await reading.value
    }

    private func waitFor(_ predicate: () -> Bool) async -> Bool {
        await waitForReconnectEvent(predicate)
    }
}

private func cacheReconnectRead(_ cache: StreamCache, count: Int) throws -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    let read = try bytes.withUnsafeMutableBytes {
        try cache.read(into: $0.baseAddress!, offset: 0, count: $0.count)
    }
    return Data(bytes.prefix(read))
}

private struct CacheReconnectFixture: Sendable {
    let body: Data
    let directory: URL
    let path: String
    let cache: StreamCache

    init(
        replies: [CacheReconnectReply],
        policy: StreamReconnectPolicy = StreamReconnectPolicy(delays: [0.01, 0.02, 0.04], stallTimeout: 8),
        songID: String = "ext-cache-song",
        openingTimeout: TimeInterval? = nil,
        body: Data? = nil,
        clock: StreamClock = ReconnectTestClock.frozen,
        standIn: StreamStandIn? = nil
    ) throws {
        self.body = body ?? Data((0..<(32 * 1024)).map { UInt8(truncatingIfNeeded: ($0 * 31) ^ ($0 >> 8)) })
        let directory = FileManager.default.temporaryDirectory.appending(path: "stream reconnect \(UUID().uuidString)")
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        path = "/\(UUID().uuidString)/Audio/\(songID)/stream"
        let url = CacheReconnectServer.register(self.body, replies: replies, path: path)
        let track = PlayableTrack(id: songID, title: "Song", artist: "Artist")
        cache = try StreamCache.withPlaybackContext(track: track, standIn: standIn) {
            try StreamCache(
                url: url, directory: directory, configuration: CacheReconnectServer.configuration,
                reconnectPolicy: policy, openingTimeout: openingTimeout, clock: clock
            )
        }
        CacheReconnectServer.observeDelivery(to: cache, path: path)
    }

    var offsets: [Int] { CacheReconnectServer.offsets(path) }

    func close() {
        cache.cancel()
        CacheReconnectServer.remove(path)
        try? FileManager.default.removeItem(at: directory)
    }
}

enum CacheReconnectCompletion: Sendable {
    case finish, reset, stall, replay
}

private struct CacheReconnectReply: Sendable {
    var bytes: Int? = nil
    var completion: CacheReconnectCompletion = .finish
    var ignoresRange = false
    var declaresLength = true
    var delaysHeaders = false
    var corruptPrefix = 0
    var statusCode: Int? = nil
    var isHTTPResponse = true
    /// Sent whole, with this type and status 200, in place of the song.
    var page: (type: String, text: String)? = nil
}

// `registry` guards scripts and request records; `loadingLock` guards each request's callbacks.
private final class CacheReconnectServer: URLProtocol, @unchecked Sendable {
    private struct Entry: Sendable {
        let body: Data
        let replies: [CacheReconnectReply]
        var offsets: [Int] = []
        var attempts: [String] = []
        var allRequests: [URLRequest] = []
        var active: [CacheReconnectServer] = []
        var cancellations = 0
        var hasReceived: (@Sendable (Range<Int64>) -> Bool)?
    }

    private static let registry = Mutex<[String: Entry]>([:])
    private let loadingLock = NSRecursiveLock()
    private var body = Data()
    private var reply = CacheReconnectReply()
    private var offset = 0
    private var sentHeaders = false
    private var stopped = false
    private var finished = false
    private var resetTask: Task<Void, Never>?

    static func register(_ body: Data, replies: [CacheReconnectReply], path: String) -> URL {
        registry.withLock { $0[path] = Entry(body: body, replies: replies) }
        return URL(string: "https://cache-reconnect.test\(path)")!
    }

    static func remove(_ path: String) { _ = registry.withLock { $0.removeValue(forKey: path) } }
    static func offsets(_ path: String) -> [Int] { registry.withLock { $0[path]?.offsets ?? [] } }
    static func attempts(_ path: String) -> [String] { registry.withLock { $0[path]?.attempts ?? [] } }
    static func allRequests(_ path: String) -> [URLRequest] { registry.withLock { $0[path]?.allRequests ?? [] } }
    static func cancellations(_ path: String) -> Int { registry.withLock { $0[path]?.cancellations ?? 0 } }

    static func observeDelivery(to cache: StreamCache, path: String) {
        registry.withLock {
            $0[path]?.hasReceived = { [weak cache] range in
                cache?.isCached(range) == true
            }
        }
    }

    static func releaseHeaders(_ path: String) {
        let active = registry.withLock { $0[path]?.active ?? [] }
        for request in active {
            request.loadingLock.lock()
            request.sendResponse()
            request.loadingLock.unlock()
        }
    }

    static func replay(_ path: String, ignoresRange: Bool, corruptPrefix: Int) {
        let active = registry.withLock { $0[path]?.active ?? [] }
        for request in active {
            request.loadingLock.lock()
            if request.reply.completion == .replay {
                request.reply.bytes = nil
                request.reply.completion = .finish
                request.reply.ignoresRange = ignoresRange
                request.reply.corruptPrefix = corruptPrefix
                request.sentHeaders = false
                request.sendResponse()
            }
            request.loadingLock.unlock()
        }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CacheReconnectServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "cache-reconnect.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        guard !stopped, let url = request.url,
            let attempt = request.value(forHTTPHeaderField: "X-Songbird-Attempt")
        else { return }
        offset =
            request.value(forHTTPHeaderField: "Range")?
            .split(separator: "=").last?.split(separator: "-").first.flatMap { Int($0) } ?? 0
        let registered = Self.registry.withLock { entries -> (Data, CacheReconnectReply)? in
            guard var entry = entries[url.path(percentEncoded: false)], !entry.replies.isEmpty else { return nil }
            // A transparent retry keeps its attempt header and its original scripted response.
            let previous = entry.attempts.firstIndex(of: attempt)
            let reply = entry.replies[min(previous ?? entry.attempts.count, entry.replies.count - 1)]
            if previous == nil {
                entry.offsets.append(offset)
                entry.attempts.append(attempt)
            }
            entry.allRequests.append(request)
            entry.active.append(self)
            entries[url.path(percentEncoded: false)] = entry
            return (entry.body, reply)
        }
        guard let registered else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        body = registered.0
        reply = registered.1
        if !reply.delaysHeaders { sendResponse() }
    }

    override func stopLoading() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        guard !stopped, !finished else { return }
        stopped = true
        resetTask?.cancel()
        resetTask = nil
        removeActive(cancelled: true)
    }

    // Call with `loadingLock` locked; callbacks may synchronously cancel this request.
    private func sendResponse() {
        guard !stopped, !finished, !sentHeaders, let url = request.url, let client else { return }
        sentHeaders = true
        if let page = reply.page,
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": page.type])
        {
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            guard !stopped else { return }
            client.urlProtocol(self, didLoad: Data(page.text.utf8))
            guard !stopped else { return }
            finished = true
            removeActive(cancelled: false)
            client.urlProtocolDidFinishLoading(self)
            return
        }
        let start = reply.ignoresRange ? 0 : offset
        var headers: [String: String] = [:]
        if reply.declaresLength { headers["Content-Length"] = String(body.count - start) }
        if !reply.ignoresRange { headers["Content-Range"] = "bytes \(start)-\(body.count - 1)/\(body.count)" }
        let response: URLResponse
        if reply.isHTTPResponse {
            response = HTTPURLResponse(
                url: url, statusCode: reply.statusCode ?? (reply.ignoresRange ? 200 : 206),
                httpVersion: "HTTP/1.1", headerFields: headers
            )!
        } else {
            response = URLResponse(
                url: url, mimeType: "audio/mpeg", expectedContentLength: body.count, textEncodingName: nil)
        }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let prefix = min(reply.corruptPrefix, body.count)
        if prefix > 0 { body.replaceSubrange(0..<prefix, with: repeatElement(UInt8(255), count: prefix)) }
        let end = min(body.count, start + (reply.bytes ?? body.count))
        if !stopped, start < end { client.urlProtocol(self, didLoad: body.subdata(in: start..<end)) }
        guard !stopped else { return }
        switch reply.completion {
        case .finish:
            finished = true
            removeActive(cancelled: false)
            client.urlProtocolDidFinishLoading(self)
        case .reset:
            if start >= end {
                finishReset()
            } else {
                let path = url.path(percentEncoded: false)
                let range = Int64(start)..<Int64(end)
                // An immediate failure lets URLSession discard body callbacks still awaiting delivery.
                resetTask = Task.detached { @Sendable [self, path, range] in
                    while !Task.isCancelled {
                        let hasReceived = Self.registry.withLock { $0[path]?.hasReceived }
                        if hasReceived?(range) == true {
                            finishReset()
                            return
                        }
                        do { try await Task.sleep(for: .milliseconds(1)) } catch { return }
                    }
                }
            }
        case .stall, .replay:
            break
        }
    }

    private func finishReset() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        guard !stopped, !finished else { return }
        finished = true
        resetTask = nil
        removeActive(cancelled: false)
        // Keep reader retries independent of CFNetwork's special handling of -1005.
        client?.urlProtocol(self, didFailWithError: NSError(domain: "CacheReconnectServer", code: 1))
    }

    private func removeActive(cancelled: Bool) {
        guard let path = request.url?.path(percentEncoded: false) else { return }
        Self.registry.withLock {
            $0[path]?.active.removeAll { $0 === self }
            if cancelled { $0[path]?.cancellations += 1 }
        }
    }
}
