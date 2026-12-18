import AVFAudio
import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct PlaybackReadRegressionTests {
    @Test func seekingOneStalledFileLeavesTheOtherFeederAlone() async throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let currentRead = StalledFileSource(format: format)
        let nextRead = StalledFileSource(format: format)
        let stalled = ["current": currentRead, "next": nextRead]
        let sources = engineTestSources([
            "current": .init(frames: 176_400, signal: .ramp),
            "next": .init(frames: 176_400, signal: .ramp),
        ])
        let factory = PCMSourceFactory { stream, startTime in
            guard case .file(let url, _, _) = stream, let read = stalled[url.lastPathComponent] else {
                throw EngineTestSourceError.reading
            }
            if read.claimFirstOpen() {
                EngineCancellation.current?.register { read.cancel() }
                return read
            }
            return try sources.open(stream, startTime)
        }
        let current = EngineFeeder(
            stream: .file(url: URL(filePath: "/engine-tests/current"), headers: [:], container: "pcm"),
            startTime: 0, format: format, factory: factory, offline: false
        )
        let next = EngineFeeder(
            stream: .file(url: URL(filePath: "/engine-tests/next"), headers: [:], container: "pcm"),
            startTime: 0, format: format, factory: factory, offline: false
        )
        defer {
            current.cancel()
            next.cancel()
            currentRead.cancel()
            nextRead.cancel()
        }
        current.request(through: 8_192)
        next.request(through: 8_192)
        let blocked = await waitFor { currentRead.waiting && nextRead.waiting }
        try #require(blocked)

        current.seek(to: 1)
        current.seek(to: 2)
        current.request(through: 8_192)
        let completed = await waitFor { current.snapshot.generated >= 8_192 || current.snapshot.failure != nil }
        try #require(completed)
        #expect(current.snapshot.failure == nil)
        let first = try #require(current.takeReady().first)
        let channels = try #require(first.buffer.floatChannelData)
        #expect(first.offset == 0)
        #expect(abs(channels[0][0] - 0.0882 * engineDeckGain) < 1e-6)
        #expect(currentRead.wasCancelled)
        #expect(!nextRead.wasCancelled)
        #expect(nextRead.waiting)
        #expect(next.snapshot.generated == 0)
        #expect(next.snapshot.failure == nil)
    }

    @Test func aSeekInterruptsAStalledTranscodeRead() async throws {
        let path = "/seek-\(UUID().uuidString)/stream.mp3"
        let url = ControlledStreamServer.register(
            try ProgressiveDecoderTests.fixture(), path: path, initialBytes: 48 * 1024)
        let activity = ProgressiveReadActivity()
        let feeder = try feeder(url: url, activity: activity)
        defer {
            feeder.cancel()
            ControlledStreamServer.finish(path)
        }
        feeder.request(through: 1_000_000)
        try await requireStalledRead(feeder, activity: activity)

        let started = ContinuousClock.now
        feeder.seek(to: 2)
        feeder.request(through: 8_192)
        let completed = await waitFor { feeder.snapshot.generated >= 8_192 || feeder.snapshot.failure != nil }
        try #require(completed)
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(feeder.snapshot.failure == nil)
        let first = try #require(feeder.takeReady().first)
        #expect(first.offset == 0)
        let channels = try #require(first.buffer.floatChannelData)
        let worst =
            (0..<64).map {
                abs(channels[0][$0] - StreamDecoderTests.tone(frame: $0, channel: 0) * engineDeckGain)
            }.max() ?? 1
        #expect(worst < 0.1)
        let requests = ControlledStreamServer.requests(path)
        #expect(requests.count == 2)
        let lastURL = try #require(requests.last?.url)
        #expect(
            URLComponents(url: lastURL, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(URLQueryItem(name: "startTimeTicks", value: "20000000")) == true)
        #expect(await waitFor { ControlledStreamServer.cancellations(path) >= 1 })
    }

    @Test(arguments: [false, true])
    func stoppingAStalledTranscodeReleasesItsWorker(_ whileOpening: Bool) async throws {
        let path = "/stop-\(UUID().uuidString)/stream.mp3"
        let url = ControlledStreamServer.register(
            try ProgressiveDecoderTests.fixture(), path: path, initialBytes: whileOpening ? 0 : 48 * 1024
        )
        let activity = ProgressiveReadActivity()
        var feeder: EngineFeeder? = try feeder(url: url, activity: activity)
        defer {
            feeder?.cancel()
            ControlledStreamServer.finish(path)
        }
        feeder?.request(through: 1_000_000)
        if whileOpening {
            let opened = await waitFor { !ControlledStreamServer.requests(path).isEmpty }
            try #require(opened)
        } else {
            try await requireStalledRead(#require(feeder), activity: activity)
        }

        weak var released = feeder
        feeder?.cancel()
        feeder = nil
        #expect(await waitFor { released == nil })
        #expect(await waitFor { ControlledStreamServer.cancellations(path) == 1 })
        if !whileOpening { #expect(activity.released == 1) }
    }

    @Test func aRangeIgnoringResponseReachesADistantOffsetWithoutRepeatedRestarts() async throws {
        let body = Data(
            (0..<(512 * 1024)).map {
                UInt8(truncatingIfNeeded: ($0 * 31) ^ ($0 >> 8) ^ ($0 >> 16))
            })
        let path = "/range-\(UUID().uuidString)/stream"
        let url = ControlledStreamServer.register(body, path: path, initialBytes: 1024, declaresLength: true)
        let cache = try StreamCache(url: url, configuration: ControlledStreamServer.configuration, jumpDistance: 4096)
        defer {
            cache.cancel()
            ControlledStreamServer.finish(path)
        }
        cache.start()
        let receivedPrefix = await waitFor { cache.downloadedCount == 1024 }
        try #require(receivedPrefix)
        let completion = StreamReadCompletion()
        let offset = 384 * 1024
        let read = Task.detached {
            defer { completion.finish() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            let count = try bytes.withUnsafeMutableBytes {
                try cache.read(into: $0.baseAddress!, offset: Int64(offset), count: $0.count)
            }
            return Data(bytes.prefix(count))
        }
        let waiting = await waitFor { cache.sequentialReadWaitCount == 1 }
        try #require(waiting)
        #expect(!completion.isFinished)
        #expect(cache.requestsMade == 2)
        #expect(
            ControlledStreamServer.requests(path).map { $0.value(forHTTPHeaderField: "Range") } == [
                "bytes=0-", "bytes=\(offset)-",
            ])
        ControlledStreamServer.finish(path)
        let completed = await waitFor { completion.isFinished }
        if !completed { cache.cancel() }
        #expect(completed)
        #expect(try await read.value == body.subdata(in: offset..<(offset + 1024)))
        // The distant offset isn't asked for again; only the bytes before it, to fill the file.
        #expect(
            ControlledStreamServer.requests(path).dropFirst(2).allSatisfy {
                $0.value(forHTTPHeaderField: "Range") == "bytes=1024-\(offset - 1)"
            })
    }

    private func feeder(url: URL, activity: ProgressiveReadActivity) throws -> EngineFeeder {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        return EngineFeeder(
            stream: .transcode(url: url, headers: [:], container: "mp3"), startTime: 0, format: format,
            factory: PCMSourceFactory { _, startTime in
                let decoder = try ProgressiveDecoder(
                    url: url, headers: [:], container: "mp3", startTime: startTime,
                    configuration: ControlledStreamServer.configuration, timeout: 5
                )
                return ObservedProgressiveSource(decoder: decoder, activity: activity)
            }, offline: false
        )
    }

    private func requireStalledRead(_ feeder: EngineFeeder, activity: ProgressiveReadActivity) async throws {
        var generated = feeder.snapshot.generated
        var stalled = false
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            let next = feeder.snapshot.generated
            if activity.reading, next > 0, next == generated {
                stalled = true
                break
            }
            generated = next
        }
        try #require(stalled)
    }

    private func waitFor(_ predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
        }
        return predicate()
    }
}

// `condition` guards the first-open claim, the blocked read and its cancellation.
private final class StalledFileSource: PCMSource, @unchecked Sendable {
    let processingFormat: AVAudioFormat
    let knownLengthInFrames: AVAudioFramePosition? = 176_400
    let position: AVAudioFramePosition = 0
    private let condition = NSCondition()
    private var claimed = false
    private var reading = false
    private var cancelled = false

    init(format: AVAudioFormat) { processingFormat = format }

    var waiting: Bool { condition.withLock { reading } }
    var wasCancelled: Bool { condition.withLock { cancelled } }

    func claimFirstOpen() -> Bool {
        condition.withLock {
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }

    func read(maxFrames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        condition.lock()
        defer { condition.unlock() }
        reading = true
        while !cancelled { condition.wait() }
        reading = false
        throw CancellationError()
    }

    func seek(to frame: AVAudioFramePosition) throws {}

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }
}

private final class StreamReadCompletion: Sendable {
    private let finished = Mutex(false)

    var isFinished: Bool { finished.withLock { $0 } }
    func finish() { finished.withLock { $0 = true } }
}

private final class ProgressiveReadActivity: Sendable {
    private struct State {
        var reading = false
        var released = 0
    }

    private let state = Mutex(State())

    var reading: Bool { state.withLock { $0.reading } }
    var released: Int { state.withLock { $0.released } }

    func beginRead() { state.withLock { $0.reading = true } }
    func endRead() { state.withLock { $0.reading = false } }
    func release() { state.withLock { $0.released += 1 } }
}

private final class ObservedProgressiveSource: PCMSource {
    private let decoder: ProgressiveDecoder
    private let activity: ProgressiveReadActivity

    init(decoder: ProgressiveDecoder, activity: ProgressiveReadActivity) {
        self.decoder = decoder
        self.activity = activity
    }

    deinit { activity.release() }

    var processingFormat: AVAudioFormat { decoder.processingFormat }
    var knownLengthInFrames: AVAudioFramePosition? { nil }
    var position: AVAudioFramePosition { decoder.position }

    func read(maxFrames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        activity.beginRead()
        defer { activity.endRead() }
        return try decoder.read(maxFrames: maxFrames)
    }

    func seek(to frame: AVAudioFramePosition) throws {
        try decoder.seek(to: frame)
    }
}
