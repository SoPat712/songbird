import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite
struct ProgressiveReconnectTests {
    @Test(arguments: [ReconnectResponse.End.eof, .reset, .stall])
    private func interruptedAudioReconnectsAfterItsBufferedTimeline(_ end: ReconnectResponse.End) async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: Data(audio.prefix(48 * 1024)), end: end),
                .init(data: audio, end: .eof),
            ], path: path)
        let clock = ReconnectTestClock()
        let decoder = try open(
            url, expectedDuration: end == .eof ? 8 : nil,
            clock: end == .stall ? clock.clock : ReconnectTestClock.frozen
        )
        let reading = Task.detached {
            var frames = 0
            while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
            return frames
        }
        if end == .stall {
            let received = await waitFor { decoder.receivedByteCount == 48 * 1024 }
            try #require(received)
            clock.advance(by: 0.08)
            let scheduled = await waitFor { clock.hasScheduled(after: 0.01) }
            try #require(scheduled)
            clock.advance(by: 0.01)
        }
        let frames = try await reading.value

        let requests = ReconnectResponse.requests(path)
        #expect(requests.count == 2)
        let resumedURL = try #require(requests.last?.url)
        let ticks = try #require(startTicks(resumedURL))
        let resumedFrame = Int((Double(ticks) * 44_100 / 10_000_000).rounded())
        #expect(resumedFrame > 512)
        #expect(frames == resumedFrame + ProgressiveDecoderTests.frameCount)
        #expect(decoder.position == Int64(frames))
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Range") == nil })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Reconnect-Test") == "audio" })
        #expect(requests.map { $0.value(forHTTPHeaderField: "X-Songbird-Attempt") } == ["1", "2"])
        #expect(ReconnectResponse.allRequests(path).count == requests.count)
    }

    /// Some servers keep the connection open after a song's last byte. All of it is here, so nothing is asked again.
    @Test func aStallAfterTheWholeSongEndsItWithoutAnotherRequest() async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [.init(data: audio, end: .stall), .init(data: audio, end: .eof)], path: path)
        let clock = ReconnectTestClock()
        let decoder = try open(
            url, expectedDuration: Double(ProgressiveDecoderTests.frameCount) / 44_100, clock: clock.clock)
        let reading = Task.detached {
            var frames = 0
            while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
            return frames
        }
        let received = await waitFor { decoder.receivedByteCount == Int64(audio.count) }
        try #require(received)
        clock.advance(by: 0.08)

        let frames = try await reading.value
        #expect(abs(frames - ProgressiveDecoderTests.frameCount) < 4_410)
        #expect(ReconnectResponse.requests(path).count == 1)
    }

    @Test(arguments: [ReconnectResponse.End.replay, .systemReset])
    private func aSystemReplayReconnectsWithoutAppendingItsAudio(_ end: ReconnectResponse.End) async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: Data(audio.prefix(48 * 1024)), end: end, replayData: audio),
                .init(data: audio, end: .eof),
            ], path: path)
        let decoder = try open(url, stallTimeout: 8)
        let received = await waitFor { decoder.receivedByteCount == 48 * 1024 }
        try #require(received)
        let first = try #require(try decoder.read(maxFrames: 512))
        var frames = Int(first.frameLength)

        // Release only after the first response's audio has reached the reader.
        ReconnectResponse.release(path)
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }

        let requests = ReconnectResponse.requests(path)
        #expect(requests.map { $0.value(forHTTPHeaderField: "X-Songbird-Attempt") } == ["1", "2"])
        let resumedURL = try #require(requests.last?.url)
        let ticks = try #require(startTicks(resumedURL))
        let resumedFrame = Int((Double(ticks) * 44_100 / 10_000_000).rounded())
        #expect(resumedFrame > 512)
        #expect(frames == resumedFrame + ProgressiveDecoderTests.frameCount)
        #expect(decoder.position == Int64(frames))
        #expect(decoder.receivedByteCount == Int64(48 * 1024 + audio.count))
        let loads = ReconnectResponse.allRequests(path)
        #expect(
            loads.allSatisfy { load in
                requests.contains {
                    $0.url == load.url
                        && $0.value(forHTTPHeaderField: "X-Songbird-Attempt")
                            == load.value(forHTTPHeaderField: "X-Songbird-Attempt")
                }
            })
    }

    @Test func resetsGiveUpAfterThreeReconnectsWithIncreasingBackoff() async throws {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let clock = ReconnectTestClock()
        let url = ReconnectResponse.register(
            [
                .init(data: Data(try ProgressiveDecoderTests.fixture().prefix(48 * 1024)), end: .reset)
            ], path: path, clock: clock.clock)
        let decoder = try open(url, delays: [0.02, 0.04, 0.08], clock: clock.clock)
        let reading = Task.detached {
            var frames = 0
            do {
                while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
                Issue.record("An exhausted reset must fail instead of reporting the end of the song")
            } catch let failure as ProgressiveDecoder.Failure {
                guard case .network = failure else {
                    Issue.record("Expected the connection reset, got \(failure)")
                    return frames
                }
            }
            return frames
        }
        for delay in [0.02, 0.04, 0.08] {
            let scheduled = await waitFor { clock.hasScheduled(after: delay) }
            try #require(scheduled)
            clock.advance(by: delay)
        }
        let frames = try await reading.value
        let requests = ReconnectResponse.requests(path)
        let times = ReconnectResponse.requestTimes(path)
        #expect(frames > 0)
        #expect(requests.count == 4)
        #expect(times.count == 4)
        if times.count == 4 {
            for (index, delay) in [0.02, 0.04, 0.08].enumerated() {
                #expect(times[index + 1] - times[index] >= delay * 0.9)
            }
        }
        let positions = requests.compactMap(\.url).compactMap(startTicks)
        #expect(positions.count == 3)
        #expect(zip(positions, positions.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// Three reconnects used to be all a conversion ever got, however far apart its drops were.
    @Test func dropsFarApartEachGetTheFullSetOfReconnects() async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let drop = ReconnectResponse.Step(data: audio + audio, end: .reset)
        let url = ReconnectResponse.register(
            Array(repeating: drop, count: 5) + [.init(data: audio, end: .eof)], path: path)
        let decoder = try open(url, delays: [0, 0, 0])
        let reading = Task.detached {
            var frames = 0
            while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
            return frames
        }
        let frames = try await reading.value
        #expect(ReconnectResponse.requests(path).count == 6)
        #expect(frames > 10 * ProgressiveDecoderTests.frameCount)
    }

    @Test func bufferedAudioCanBeReadDuringReconnectBackoff() async throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: Data(audio.prefix(48 * 1024)), end: .reset), .init(data: audio, end: .eof),
            ], path: path)
        let clock = ReconnectTestClock()
        let decoder = try open(url, delays: [0.3], clock: clock.clock)
        let buffer = try #require(try decoder.read(maxFrames: 8192))
        #expect(buffer.frameLength == 8192)
        #expect(clock.now == 0)
        #expect(ReconnectResponse.requests(path).count == 1)
        let scheduled = await waitFor { clock.hasScheduled(after: 0.3) }
        try #require(scheduled)
        clock.advance(by: 0.3)
        while try decoder.read() != nil {}
        #expect(ReconnectResponse.requests(path).count == 2)
    }

    @Test(arguments: [ReconnectResponse.End.eof, .reset])
    private func aClosedConnectionBeforeFirstAudioUsesBackoffWithoutWaitingForTheOpeningDeadline(
        _ end: ReconnectResponse.End
    ) async throws {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let clock = ReconnectTestClock()
        let url = ReconnectResponse.register(
            [
                .init(data: Data(), end: end), .init(data: try ProgressiveDecoderTests.fixture(), end: .eof),
            ], path: path, clock: clock.clock)
        let opening = Task.detached { try open(url, clock: clock.clock) }
        let scheduled = await waitFor { clock.hasScheduled(after: 0.01) }
        try #require(scheduled)
        #expect(ReconnectResponse.requests(path).count == 1)
        clock.advance(by: 0.01)
        let decoder = try await opening.value
        var frames = 0
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        #expect(frames == ProgressiveDecoderTests.frameCount)
        #expect(decoder.position == Int64(frames))
        let times = ReconnectResponse.requestTimes(path)
        #expect(times.count == 2)
        if times.count == 2 {
            #expect(times[1] - times[0] >= 0.009)
            #expect(times[1] - times[0] < 0.8)
        }
    }

    @Test func anInitialNetworkFailureUsesTheReconnectPolicyBeforeAudioExists() throws {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: Data(), end: .eof, isHTTPResponse: false),
                .init(data: try ProgressiveDecoderTests.fixture(), end: .eof),
            ], path: path)
        let decoder = try open(url)
        var frames = 0
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        #expect(frames == ProgressiveDecoderTests.frameCount)
        #expect(
            ReconnectResponse.requests(path).map { $0.value(forHTTPHeaderField: "X-Songbird-Attempt") } == ["1", "2"])
    }

    @Test func resetsBeforeAudioExhaustExactlyThreeReconnects() {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register([.init(data: Data(), end: .reset)], path: path)
        #expect(throws: (any Error).self) {
            try open(url)
        }
        #expect(
            ReconnectResponse.requests(path).map { $0.value(forHTTPHeaderField: "X-Songbird-Attempt") } == [
                "1", "2", "3", "4",
            ])
    }

    @Test func retriesAndTheirBackoffShareOneStartupAllowance() async throws {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register([.init(data: Data(), end: .reset)], path: path)
        let clock = ReconnectTestClock()
        let opening = Task.detached {
            try open(url, timeout: 0.5, delays: [0.3, 0.3, 0.8], clock: clock.clock)
        }
        let firstBackoff = await waitFor { clock.hasScheduled(after: 0.3) }
        try #require(firstBackoff)
        #expect(ReconnectResponse.requests(path).count == 1)
        clock.advance(by: 0.3)
        let secondBackoff = await waitFor { clock.hasScheduled(after: 0.3) }
        try #require(secondBackoff)
        #expect(ReconnectResponse.requests(path).count == 2)
        clock.advance(by: 0.2)
        do {
            _ = try await opening.value
            Issue.record("Expected the shared startup allowance to expire")
        } catch {
            #expect(error as? ProgressiveDecoder.Failure == .timedOut)
        }
        #expect(clock.now >= 0.49)
        #expect(ReconnectResponse.requests(path).count == 2)
    }

    @Test func anEmptyRetryResponseKeepsItsPositionAndUsesTheNextAttempt() throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: Data(audio.prefix(48 * 1024)), end: .reset),
                .init(data: Data(), end: .eof),
                .init(data: audio, end: .eof),
            ], path: path)
        let decoder = try open(url)
        while try decoder.read() != nil {}
        let urls = ReconnectResponse.requests(path).compactMap(\.url)
        #expect(urls.count == 3)
        if urls.count == 3 {
            #expect(startTicks(urls[1]) == startTicks(urls[2]))
            #expect((startTicks(urls[2]) ?? 0) > 0)
        }
    }

    @Test func aNetworkFailureBeforeTheFirstAudioKeepsReconnecting() throws {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: Data(), end: .eof),
                .init(data: Data(), end: .eof, isHTTPResponse: false),
                .init(data: try ProgressiveDecoderTests.fixture(), end: .eof),
            ], path: path)
        let decoder = try open(url)
        var frames = 0
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        #expect(frames == ProgressiveDecoderTests.frameCount)
        let requests = ReconnectResponse.requests(path)
        #expect(requests.map { $0.value(forHTTPHeaderField: "X-Songbird-Attempt") } == ["1", "2", "3"])
    }

    @Test(arguments: [408, 429, 500, 503])
    func transientHTTPFailuresBeforeFirstAudioConsumeThreeReconnects(status: Int) throws {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: Data(), end: .eof, statusCode: status)
            ], path: path)

        #expect(throws: ProgressiveDecoder.Failure.httpStatus(status)) { try open(url) }

        let requests = ReconnectResponse.requests(path)
        #expect(requests.map { $0.value(forHTTPHeaderField: "X-Songbird-Attempt") } == ["1", "2", "3", "4"])
    }

    @Test(arguments: [408, 429, 500, 503])
    func anInitialTransientHTTPFailureRetriesAndPlays(status: Int) throws {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: Data(), end: .eof, statusCode: status),
                .init(data: try ProgressiveDecoderTests.fixture(), end: .eof),
            ], path: path)
        let decoder = try open(url)
        var frames = 0
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        #expect(frames == ProgressiveDecoderTests.frameCount)
        #expect(ReconnectResponse.requests(path).count == 2)
    }

    @Test func aSubsonicErrorInPlaceOfTheStreamFailsWithItsReason() {
        let path = "/rest/\(UUID().uuidString)/stream"
        let message = #"<subsonic-response status="failed"><error code="40" message="Wrong"/></subsonic-response>"#
        let url = ReconnectResponse.register(
            [.init(data: Data(message.utf8), end: .eof, contentType: "application/xml")], path: path)

        #expect(throws: ProgressiveDecoder.Failure.httpStatus(401)) { try open(url) }
        #expect(ReconnectResponse.requests(path).count == 1)
    }

    @Test func aWebPageInPlaceOfTheStreamIsAskedPast() throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/rest/\(UUID().uuidString)/stream"
        let url = ReconnectResponse.register(
            [
                .init(data: Data("<html>Welcome to our Wi-Fi</html>".utf8), end: .eof, contentType: "text/html"),
                .init(data: audio, end: .eof),
            ], path: path)

        let decoder = try open(url)
        var frames = 0
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }

        #expect(frames == ProgressiveDecoderTests.frameCount)
        #expect(ReconnectResponse.requests(path).count == 2)
    }

    @Test func anEOFWithinTwoSecondsOfTheExpectedDurationFinishesNormally() throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register([.init(data: audio, end: .eof)], path: path)
        let decoder = try open(url, expectedDuration: 7.5)
        var frames = 0
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        #expect(frames == ProgressiveDecoderTests.frameCount)
        #expect(ReconnectResponse.requests(path).count == 1)
    }

    /// A transcode can come out seconds shorter than the library's length. The reconnect from where it ended
    /// brings nothing more, and that is the song's end, not a dropped connection to retry until it fails.
    @Test func aStreamShorterThanItsLibraryLengthEndsWhenTheServerHasNothingMore() throws {
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: audio, end: .eof),
                .init(data: Data(), end: .eof),
            ], path: path)
        let expected = Double(ProgressiveDecoderTests.frameCount) / 44_100 + 5
        let decoder = try open(url, expectedDuration: expected)
        var frames = 0
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        // The encoder's padding is trimmed only when decoding hadn't finished the first response by the time
        // the empty answer came; either way the whole song plays.
        #expect(frames >= ProgressiveDecoderTests.frameCount && frames < ProgressiveDecoderTests.frameCount + 2_304)
        #expect(decoder.position == Int64(frames))
        let urls = ReconnectResponse.requests(path).compactMap(\.url)
        #expect(urls.count == 2)
        if urls.count == 2 { #expect((startTicks(urls[1]) ?? 0) > 0) }
    }

    @Test func noHeadersDuringStartupDoNotTriggerThePlayingStallTimeout() async throws {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: try ProgressiveDecoderTests.fixture(), end: .held)
            ], path: path)
        let clock = ReconnectTestClock()
        let opening = Task.detached { try open(url, timeout: 0.5, stallTimeout: 0.02, clock: clock.clock) }
        let requested = await waitFor { ReconnectResponse.requests(path).count == 1 }
        try #require(requested)
        clock.advance(by: 0.12)
        #expect(ReconnectResponse.requests(path).count == 1)
        #expect(ReconnectResponse.cancellations(path) == 0)
        ReconnectResponse.release(path)
        let decoder = try await opening.value
        #expect(decoder.processingFormat.sampleRate == 44_100)
        #expect(ReconnectResponse.requests(path).count == 1)
    }

    @Test func cancellationInvalidatesAScheduledReconnect() async throws {
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register(
            [
                .init(data: Data(try ProgressiveDecoderTests.fixture().prefix(48 * 1024)), end: .reset)
            ], path: path)
        let cancellation = EngineCancellation()
        let clock = ReconnectTestClock()
        let decoder = try cancellation.withCurrent { try open(url, delays: [0.3], clock: clock.clock) }
        let scheduled = await waitFor { clock.hasScheduled(after: 0.3) }
        try #require(scheduled)
        clock.advance(by: 0.05)
        cancellation.cancel()
        clock.advance(by: 0.35)
        #expect(ReconnectResponse.requests(path).count == 1)
        #expect(throws: ProgressiveDecoder.Failure.cancelled) { try decoder.read() }
    }

    @Test func socketReadingContinuesPastThirtySecondsWithoutPCMReads() async throws {
        let packets = try ProgressiveDecoderTests.fixture().dropFirst(1044)
        var audio = Data()
        for _ in 0..<12 { audio.append(contentsOf: packets) }
        let path = "/Audio/ext-\(UUID().uuidString)/stream.mp3"
        let url = ReconnectResponse.register([.init(data: audio, end: .eof)], path: path)
        let decoder = try open(url)
        let length = Int64(audio.count)
        let downloaded = await waitFor { decoder.receivedByteCount == length }
        #expect(downloaded)
        #expect(decoder.position == 0)
        #expect(ReconnectResponse.requests(path).count == 1)
    }

    @Test func defaultPolicyUsesOneTwoAndFourSecondsAndSeparateStartupGrace() {
        var policy = StreamReconnectPolicy()
        let first = policy.nextDelay()
        let second = policy.nextDelay()
        let third = policy.nextDelay()
        let exhausted = policy.nextDelay()
        #expect([first, second, third] == [1, 2, 4])
        #expect(exhausted == nil)
        #expect(policy.attempts == 3)
        #expect(policy.stallTimeout == 8)
        #expect(StreamPlaybackContext(songID: "ext-song", duration: nil).startupTimeout == 20)
        #expect(StreamPlaybackContext(songID: "song", duration: nil).startupTimeout == 15)
    }

    /// `timeout` runs on the real clock, also while the CPU guard holds the test process, so it is long unless a
    /// test is about running out of it.
    private func open(
        _ url: URL, expectedDuration: TimeInterval? = nil, timeout: TimeInterval = 60,
        delays: [TimeInterval] = [0.01, 0.02, 0.04], stallTimeout: TimeInterval = 0.08,
        clock: StreamClock = ReconnectTestClock.frozen
    ) throws -> ProgressiveDecoder {
        let decoder = try ProgressiveDecoder(
            url: url, headers: ["X-Reconnect-Test": "audio"], container: "mp3", startTime: 0,
            configuration: ReconnectResponse.configuration, timeout: timeout,
            expectedDuration: expectedDuration,
            reconnectPolicy: StreamReconnectPolicy(delays: delays, stallTimeout: stallTimeout), clock: clock
        )
        ReconnectResponse.observeDelivery(to: decoder, path: url.path(percentEncoded: false))
        return decoder
    }

    private func startTicks(_ url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "startTimeTicks" }?.value.flatMap(Int64.init)
    }

    private func waitFor(_ predicate: () -> Bool) async -> Bool {
        await waitForReconnectEvent(predicate)
    }
}

// `registry` guards scripts and recordings; `loadingLock` serializes an instance's callbacks and cancellation.
private final class ReconnectResponse: URLProtocol, @unchecked Sendable {
    enum End: Sendable { case eof, reset, stall, held, replay, systemReset }

    struct Step: Sendable {
        let data: Data
        let end: End
        var replayData: Data? = nil
        var statusCode = 200
        var isHTTPResponse = true
        var contentType = "audio/mpeg"
    }

    private struct Script: Sendable {
        let steps: [Step]
        let now: @Sendable () -> TimeInterval
        var requests: [URLRequest] = []
        var allRequests: [URLRequest] = []
        var times: [TimeInterval] = []
        var held: [ReconnectResponse] = []
        var cancellations = 0
        var sentByteCount: Int64 = 0
        var hasReceived: (@Sendable (Int64) -> Bool)?
    }

    private static let registry = Mutex<[String: Script]>([:])
    private let loadingLock = NSRecursiveLock()
    private var stopped = false
    private var heldData: Data?
    private var heldReset = false
    private var resetTask: Task<Void, Never>?

    static func register(_ steps: [Step], path: String, clock: StreamClock = ReconnectTestClock.frozen) -> URL {
        registry.withLock { $0[path] = Script(steps: steps, now: clock.now) }
        return URL(string: "https://reconnect-audio.test\(path)")!
    }

    static func requests(_ path: String) -> [URLRequest] { registry.withLock { $0[path]?.requests ?? [] } }
    static func allRequests(_ path: String) -> [URLRequest] { registry.withLock { $0[path]?.allRequests ?? [] } }
    static func requestTimes(_ path: String) -> [TimeInterval] { registry.withLock { $0[path]?.times ?? [] } }
    static func cancellations(_ path: String) -> Int { registry.withLock { $0[path]?.cancellations ?? 0 } }

    static func observeDelivery(to decoder: ProgressiveDecoder, path: String) {
        registry.withLock {
            $0[path]?.hasReceived = { [weak decoder] count in
                (decoder?.receivedByteCount ?? 0) >= count
            }
        }
    }

    static func release(_ path: String) {
        let held = registry.withLock { registry -> [ReconnectResponse] in
            let held = registry[path]?.held ?? []
            registry[path]?.held.removeAll()
            return held
        }
        for response in held { response.release() }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReconnectResponse.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "reconnect-audio.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        guard !stopped, let url = request.url,
            let attempt = request.value(forHTTPHeaderField: "X-Songbird-Attempt")
        else { return }
        let step = Self.registry.withLock { registry -> Step? in
            let path = url.path(percentEncoded: false)
            guard var script = registry[path], !script.steps.isEmpty else { return nil }
            script.allRequests.append(request)
            // A transparent retry keeps its attempt header and its original scripted response.
            let previous = script.requests.firstIndex { $0.value(forHTTPHeaderField: "X-Songbird-Attempt") == attempt }
            let index = previous ?? script.requests.count
            var step = script.steps[min(index, script.steps.count - 1)]
            if previous == nil {
                script.requests.append(request)
                script.times.append(script.now())
            } else if step.end == .systemReset {
                step = Step(data: step.replayData ?? step.data, end: .eof)
            }
            if step.end == .held || step.end == .replay || step.end == .systemReset { script.held.append(self) }
            registry[path] = script
            return step
        }
        guard let step else { return }
        if step.end == .held {
            heldData = step.data
        } else {
            if step.end == .replay { heldData = step.replayData ?? step.data }
            if step.end == .systemReset { heldReset = true }
            send(
                step.data, ending: step.end, statusCode: step.statusCode, isHTTPResponse: step.isHTTPResponse,
                contentType: step.contentType)
        }
    }

    override func stopLoading() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        guard !stopped else { return }
        stopped = true
        resetTask?.cancel()
        resetTask = nil
        if let path = request.url?.path(percentEncoded: false) {
            Self.registry.withLock { $0[path]?.cancellations += 1 }
        }
    }

    private func release() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        guard !stopped else { return }
        if heldReset {
            heldReset = false
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        guard let data = heldData else { return }
        heldData = nil
        send(data, ending: .eof)
    }

    private func send(
        _ data: Data, ending: End, statusCode: Int = 200, isHTTPResponse: Bool = true,
        contentType: String = "audio/mpeg"
    ) {
        guard !stopped, let url = request.url, let client else { return }
        let plain = URLResponse(
            url: url, mimeType: "audio/mpeg", expectedContentLength: data.count, textEncodingName: nil)
        let http = HTTPURLResponse(
            url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType])
        let response = isHTTPResponse ? http ?? plain : plain
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var offset = 0
        while !stopped, offset < data.count {
            let end = min(data.count, offset + 8192)
            client.urlProtocol(self, didLoad: data.subdata(in: offset..<end))
            offset = end
        }
        guard !stopped else { return }
        let path = url.path(percentEncoded: false)
        let sentByteCount = Self.registry.withLock { registry -> Int64 in
            guard var script = registry[path] else { return Int64(offset) }
            script.sentByteCount += Int64(offset)
            registry[path] = script
            return script.sentByteCount
        }
        switch ending {
        case .eof: client.urlProtocolDidFinishLoading(self)
        case .reset:
            if offset == 0 {
                finishReset()
            } else {
                // An immediate failure lets URLSession discard body callbacks still awaiting delivery.
                resetTask = Task.detached { @Sendable [self, path, sentByteCount] in
                    while !Task.isCancelled {
                        let hasReceived = Self.registry.withLock { $0[path]?.hasReceived }
                        if hasReceived?(sentByteCount) == true {
                            finishReset()
                            return
                        }
                        do { try await Task.sleep(for: .milliseconds(1)) } catch { return }
                    }
                }
            }
        case .stall, .held, .replay, .systemReset: break
        }
    }

    private func finishReset() {
        loadingLock.lock()
        defer { loadingLock.unlock() }
        guard !stopped else { return }
        resetTask = nil
        // Keep reader retries independent of CFNetwork's special handling of -1005.
        client?.urlProtocol(self, didFailWithError: NSError(domain: "ReconnectResponse", code: 1))
    }
}
