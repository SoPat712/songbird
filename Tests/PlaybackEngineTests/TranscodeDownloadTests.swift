import AVFAudio
import Foundation
import Synchronization
import Testing

@testable import PlaybackEngine

/// A transcode downloads whole into a file, plays and seeks from it, and rides out dropped connections.
@Suite(.patientLimit)
struct TranscodeDownloadTests {
    private static let frameCount = ProgressiveDecoderTests.frameCount

    @Test func aTranscodeDownloadsToTheEndWhileItsAudioWaitsAndHandsOverTheServersFile() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Twelve times the fixture's packets: far more than the 30 seconds of decoded audio kept ready.
        let packets = try ProgressiveDecoderTests.fixture().dropFirst(1044)
        var long = Data()
        for _ in 0..<12 { long.append(contentsOf: packets) }
        for body in [try ProgressiveDecoderTests.fixture(), long] {
            let path = "/Audio/\(UUID().uuidString)/stream.mp3"
            let url = ChunkedServer.register(body, path: path)
            let completion = CompletionRecorder()
            let source = try StreamCache.withCompletion({ completion.record($0) }) {
                try PCMSourceFactory.openNetworkSource(
                    .transcode(url: url, headers: [:], container: "mp3"), startTime: 0,
                    configuration: ChunkedServer.configuration, directory: directory
                )
            }
            #expect(await completion.first() == body)
            #expect(completion.count == 1)
            #expect(
                completion.files.allSatisfy {
                    $0?.deletingLastPathComponent().lastPathComponent == directory.lastPathComponent
                })
            #expect(source.position == 0)
            #expect(ChunkedServer.requests(path).count == 1)
            withExtendedLifetime(source) {}
        }
        #expect(try storedFilesGo(from: directory))
    }

    @Test func seeksInsideTheDownloadPlayFromTheFile() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try ProgressiveDecoderTests.fixture(), path: path)
        let completion = CompletionRecorder()
        let decoder = try StreamCache.withCompletion({ completion.record($0) }) {
            try decoder(url: url, directory: directory)
        }
        _ = await completion.first()
        let duration = Double(Self.frameCount) / 44_100
        #expect(decoder.loadedAudio == LoadedAudio(ranges: [0...duration], isComplete: true))
        _ = try decoder.read(maxFrames: 512)

        // Include frames that aren't a whole number of either tone's cycles, and both ends.
        for target: AVAudioFramePosition in [110_250, 138_342, 4096, 0, 200_001] {
            try decoder.seek(to: target)
            #expect(decoder.position == target)
            let first = try #require(try decoder.read(maxFrames: 512))
            expectTone(first, at: target)
            var frames = Int(first.frameLength)
            while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
            #expect(frames == Self.frameCount - Int(target))
            #expect(decoder.position == AVAudioFramePosition(Self.frameCount))
        }
        try decoder.seek(to: AVAudioFramePosition(Self.frameCount))
        #expect(try decoder.read() == nil)
        #expect(ChunkedServer.requests(path).count == 1)
    }

    @Test func aSeekPastTheDownloadOpensATranscodeAtTheTarget() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        // Each response stops after about 1.2 seconds of audio.
        let url = ChunkedServer.register(try ProgressiveDecoderTests.fixture(), path: path, stallAfter: 48 * 1024)
        let decoder = try decoder(url: url, directory: directory)
        _ = try decoder.read(maxFrames: 512)
        let before = try #require(decoder.loadedAudio)
        #expect(before.ranges.count == 1)
        #expect(before.ranges.first.map { $0.lowerBound == 0 && (1...1.3).contains($0.upperBound) } == true)
        #expect(!before.isComplete)

        // 3 seconds is a whole number of both tones' cycles, so the restarted fixture lines up with it.
        let target: AVAudioFramePosition = 132_300
        try decoder.seek(to: target)
        #expect(decoder.position == target)
        // A new stretch starts at the target, so a jump back before it needs the server again.
        #expect(decoder.loadedAudio?.ranges.map(\.lowerBound) == [3])
        expectTone(try #require(try decoder.read(maxFrames: 512)), at: target)
        #expect(ChunkedServer.requestedURLs(path).map(ticks) == [[], ["30000000"]])

        // Inside the new stretch plays from the file; before it opens another transcode.
        try decoder.seek(to: target + 22_050)
        expectTone(try #require(try decoder.read(maxFrames: 512)), at: target + 22_050)
        #expect(ChunkedServer.requests(path).count == 2)
        try decoder.seek(to: 22_050)
        #expect(ChunkedServer.requestedURLs(path).map(ticks) == [[], ["30000000"], ["5000000"]])
        #expect(ChunkedServer.requests(path).allSatisfy { $0.value(forHTTPHeaderField: "Range") == nil })
    }

    @Test func aSeekJustPastTheDownloadWaitsForItInsteadOfRestarting() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ControlledStreamServer.register(
            try ProgressiveDecoderTests.fixture(), path: path, initialBytes: 48 * 1024)
        defer { ControlledStreamServer.finish(path) }
        let clock = ReconnectTestClock()
        let decoder = try decoder(
            url: url, directory: directory, configuration: ControlledStreamServer.configuration, clock: clock.clock
        )
        let received = await waitForReconnectEvent { decoder.receivedByteCount == 48 * 1024 }
        try #require(received)
        // Half a second for 1.2 seconds of audio: the 1.5-second target is a fraction of a second away.
        clock.advance(by: 0.5)
        let target: AVAudioFramePosition = 66_150
        let seeking = Task.detached {
            try decoder.seek(to: target)
            let buffer = try #require(try decoder.read(maxFrames: 512))
            return (0..<2).map { Array(UnsafeBufferPointer(start: buffer.floatChannelData![$0], count: 64)) }
        }
        try await Task.sleep(for: .milliseconds(50))
        ControlledStreamServer.finish(path)
        let samples = try await seeking.value
        for channel in 0..<2 {
            let worst =
                samples[channel].indices.map {
                    abs(samples[channel][$0] - StreamDecoderTests.tone(frame: Int(target) + $0, channel: channel))
                }.max() ?? 1
            #expect(worst < 0.05, "channel \(channel) does not start at frame \(target): \(worst)")
        }
        #expect(ControlledStreamServer.requests(path).count == 1)
    }

    @Test func aDroppedConnectionPlaysOnFromTheFileAndResumesWhereTheDownloadStopped() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = TranscodeScriptServer.register(
            [
                .init(data: Data(audio.prefix(96 * 1024)), end: .open),
                .init(data: audio, end: .held),
            ], path: path)
        defer { TranscodeScriptServer.release(path) }
        let decoder = try decoder(url: url, directory: directory, configuration: TranscodeScriptServer.configuration)
        let received = await waitForReconnectEvent { decoder.receivedByteCount == 96 * 1024 }
        try #require(received)
        TranscodeScriptServer.drop(path)

        // The download reconnects right away, before playback has used what's stored.
        let reconnected = await waitForReconnectEvent { TranscodeScriptServer.requests(path).count == 2 }
        try #require(reconnected)
        #expect(decoder.position == 0)
        let resumedURL = try #require(TranscodeScriptServer.requests(path).last?.url)
        let resumedTicks = try #require(ticks(resumedURL).first.flatMap { $0.flatMap(Int64.init) })
        let resumed = AVAudioFramePosition((Double(resumedTicks) * 44_100 / 10_000_000).rounded())
        #expect(resumed > 88_200)

        // While the new response is held, every stored frame plays, up to exactly where it resumes.
        let reading = Task.detached {
            var frames = 0
            while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
            return frames
        }
        let playedStored = await waitForReconnectEvent { decoder.position == resumed }
        #expect(playedStored)
        #expect(try storedFiles(in: directory).count == 1)
        TranscodeScriptServer.release(path)
        let frames = try await reading.value
        #expect(AVAudioFramePosition(frames) == resumed + AVAudioFramePosition(Self.frameCount))
        #expect(TranscodeScriptServer.requests(path).count == 2)
    }

    @Test func aReopenedDecoderTakesOverTheRunningDownload() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try ProgressiveDecoderTests.fixture(), path: path)
        let finished = DispatchSemaphore(value: 0)
        // Both open on this thread, as a feeder reopens its source after a superseded seek.
        var first: ProgressiveDecoder? = try StreamCache.withCompletion({ _ in finished.signal() }) {
            try decoder(url: url, directory: directory)
        }
        #expect(finished.wait(timeout: .now() + 5) == .success)
        var second: ProgressiveDecoder? = try decoder(url: url, directory: directory, startTime: 2.5)
        #expect(ChunkedServer.requests(path).count == 1)
        #expect(throws: ProgressiveDecoder.Failure.cancelled) { try first?.read() }
        first = nil
        #expect(second?.position == 110_250)
        expectTone(try #require(try second?.read(maxFrames: 512)), at: 110_250)
        #expect(try storedFiles(in: directory).count == 1)
        second = nil
        #expect(try storedFilesGo(from: directory))
    }

    @Test func aFeederSeekInsideTheDownloadMakesNoRequest() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try ProgressiveDecoderTests.fixture(), path: path)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let completion = CompletionRecorder()
        let feeder = EngineFeeder(
            stream: .transcode(url: url, headers: [:], container: "mp3"), startTime: 0, format: format,
            factory: PCMSourceFactory { stream, startTime in
                try StreamCache.withCompletion({ completion.record($0) }) {
                    try PCMSourceFactory.openNetworkSource(
                        stream, startTime: startTime, configuration: ChunkedServer.configuration, directory: directory
                    )
                }
            }, offline: false
        )
        defer { feeder.cancel() }
        feeder.request(through: 8192)
        _ = await completion.first()

        feeder.seek(to: 2.5)
        feeder.request(through: 8192)
        let ready = await waitForReconnectEvent { feeder.snapshot.generated >= 8192 || feeder.snapshot.failure != nil }
        try #require(ready)
        #expect(feeder.snapshot.failure == nil)
        let first = try #require(feeder.takeReady().first)
        expectTone(first.buffer, at: 110_250, gain: engineDeckGain)
        #expect(ChunkedServer.requests(path).count == 1)
        #expect(feeder.loadedAudio?.isComplete == true)
    }

    @Test func aTranscodeOpenedPartWayDownloadsItsStartWholeSoASeekBackMakesNoRequest() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(audio, path: path)
        let completion = CompletionRecorder()
        // 3 seconds is a whole number of both tones' cycles, so the fixture sent again from there lines up.
        let decoder = try StreamCache.withCompletion({ completion.record($0) }) {
            try decoder(url: url, directory: directory, startTime: 3)
        }

        // After the stretch from 3 seconds reaches the end, the song downloads from its start into a
        // file of its own: one clean copy, as the server sent it, for the song cache.
        #expect(await completion.first() == audio)
        #expect(completion.count == 1)
        #expect(ChunkedServer.requestedURLs(path).map(ticks) == [["30000000"], []])
        let loaded = try #require(decoder.loadedAudio)
        #expect(loaded.isComplete)
        #expect(loaded.ranges.count == 1 && loaded.ranges.first?.lowerBound == 0)
        #expect(try storedFiles(in: directory).count == 2)

        // Scrolling back before 3 seconds plays from the phone.
        try decoder.seek(to: 44_100)
        #expect(decoder.position == 44_100)
        expectTone(try #require(try decoder.read(maxFrames: 512)), at: 44_100)
        #expect(ChunkedServer.requests(path).count == 2)
        withExtendedLifetime(decoder) {}
    }

    @Test func withoutTheSongCacheTheStartStopsWhereTheStretchAfterItTakesOver() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try ProgressiveDecoderTests.fixture(), path: path)
        // No completion handler, as with the song cache off: nothing will keep a whole copy.
        var decoder: ProgressiveDecoder? = try decoder(url: url, directory: directory, startTime: 3)
        let loaded = await waitForReconnectEvent { decoder?.loadedAudio?.isComplete == true }
        try #require(loaded)
        #expect(decoder?.loadedAudio?.ranges.count == 1)
        #expect(ChunkedServer.requests(path).count == 2)

        // Playing from 2 seconds runs through the start's end and on into the later stretch,
        // with every frame where it belongs.
        let from: AVAudioFramePosition = 88_200
        try decoder?.seek(to: from)
        var frame = from
        while frame < from + 4 * 44_100, let buffer = try decoder?.read(maxFrames: 512) {
            expectTone(buffer, at: frame)
            frame += AVAudioFramePosition(buffer.frameLength)
        }
        #expect(frame >= from + 4 * 44_100)
        #expect(ChunkedServer.requests(path).count == 2)
        decoder = nil
        #expect(try storedFilesGo(from: directory))
    }

    @Test func eachConversionIsNamedByItsPlayItsStartAndItsBitrate() {
        var later = [
            URLQueryItem(name: "audioBitRate", value: "128000"), URLQueryItem(name: "playSessionId", value: "play"),
            URLQueryItem(name: "startTimeTicks", value: "115000000"),
        ]
        ProgressiveStream.nameConversion(in: &later, startTicks: 115_000_000)
        #expect(later.first { $0.name == "playSessionId" }?.value == "play-115000000-128000")
        // The same play asked from its start is another conversion, and so is another bitrate.
        var leadIn = [
            URLQueryItem(name: "audioBitRate", value: "128000"), URLQueryItem(name: "playSessionId", value: "play"),
        ]
        ProgressiveStream.nameConversion(in: &leadIn, startTicks: 0)
        #expect(leadIn.last?.value == "play-0-128000")
        var smaller = [
            URLQueryItem(name: "AudioBitRate", value: "64000"), URLQueryItem(name: "PlaySessionId", value: "play"),
        ]
        ProgressiveStream.nameConversion(in: &smaller, startTicks: 0)
        #expect(smaller.last?.value == "play-0-64000")
        // An address with no play session, as a Subsonic stream's, is left as it is.
        var plain = [URLQueryItem(name: "id", value: "song")]
        ProgressiveStream.nameConversion(in: &plain, startTicks: 0)
        #expect(plain == [URLQueryItem(name: "id", value: "song")])
    }

    @Test func aSeekWhileTheLeadInIsHeldHandsOverBeforeItsTruncatedEndIsFlushed() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = try ProgressiveDecoderTests.fixture()
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let initialBytes = 128 * 1024
        let url = ControlledStreamServer.register(audio, path: path, initialBytes: initialBytes)
        defer { ControlledStreamServer.finish(path) }
        let endedConversions = Mutex(0)
        let conversion = ProgressiveConversion { converter, output, input in
            let result = ProgressiveConversion.live.convert(converter, output, input)
            if result.status == .endOfStream { endedConversions.withLock { $0 += 1 } }
            return result
        }
        var decoder: ProgressiveDecoder? = try decoder(
            url: url, directory: directory, startTime: 3,
            configuration: ControlledStreamServer.configuration, conversion: conversion
        )
        ControlledStreamServer.finish(path)

        // The later stretch is whole, but the lead-in is held at about 3.2 seconds. Its ranges
        // already cover the song even though its final packets have not arrived.
        let held = await waitForReconnectEvent {
            decoder?.receivedByteCount == Int64(audio.count + initialBytes)
                && endedConversions.withLock { $0 == 1 }
        }
        try #require(held)
        #expect(decoder?.loadedAudio?.isComplete == true)
        #expect(decoder?.loadedAudio?.ranges.count == 1)
        #expect(ControlledStreamServer.requests(path).compactMap(\.url).map(ticks) == [["30000000"], []])

        let from: AVAudioFramePosition = 88_200
        try decoder?.seek(to: from)
        var frame = from
        while frame < 3 * 44_100 + 512, let buffer = try decoder?.read(maxFrames: 512) {
            expectTone(buffer, at: frame)
            frame += AVAudioFramePosition(buffer.frameLength)
        }
        #expect(frame >= 3 * 44_100 + 512)
        #expect(ControlledStreamServer.cancellations(path) == 0)

        // Force a truncated response near four seconds, regardless of URLSession's chunk batching.
        ControlledStreamServer.send(path, through: 176 * 1024)
        let stopped = await waitForReconnectEvent { ControlledStreamServer.cancellations(path) == 1 }
        try #require(stopped)
        while frame < from + 4 * 44_100, let buffer = try decoder?.read(maxFrames: 512) {
            expectTone(buffer, at: frame)
            frame += AVAudioFramePosition(buffer.frameLength)
        }
        #expect(frame >= from + 4 * 44_100)
        while try decoder?.read() != nil {}
        #expect(
            endedConversions.withLock { $0 == 2 },
            "Only the complete later stretch may be flushed, before and after the seek")
        #expect(ControlledStreamServer.requests(path).count == 2)
        decoder = nil
        #expect(try storedFilesGo(from: directory))
    }

    @Test func theLoadedRangesGrowFromTheStartAsItDownloads() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        // Each response sends about 1.2 seconds of audio, then waits to be finished.
        let url = ControlledStreamServer.register(
            try ProgressiveDecoderTests.fixture(), path: path, initialBytes: 48 * 1024)
        defer { ControlledStreamServer.finish(path) }
        let decoder = try decoder(
            url: url, directory: directory, startTime: 3, configuration: ControlledStreamServer.configuration
        )
        #expect(decoder.loadedAudio?.ranges.first?.lowerBound == 3)
        ControlledStreamServer.finish(path)

        // The stretch from 3 seconds is whole, and the start shows as it arrives.
        let split = await waitForReconnectEvent { decoder.loadedAudio?.ranges.count == 2 }
        try #require(split)
        let ranges = try #require(decoder.loadedAudio?.ranges)
        #expect(ranges[0].lowerBound == 0 && (1...1.3).contains(ranges[0].upperBound))
        #expect(ranges[1].lowerBound == 3)
        #expect(decoder.loadedAudio?.isComplete == false)

        ControlledStreamServer.finish(path)
        let whole = await waitForReconnectEvent { decoder.loadedAudio?.isComplete == true }
        #expect(whole)
        #expect(decoder.loadedAudio?.ranges.map(\.lowerBound) == [0])
        #expect(ControlledStreamServer.requests(path).count == 2)
    }

    @Test(arguments: [false, true])
    func anOriginalReportsItsDownloadedBytesAsShareOfTheSong(stalls: Bool) async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let body = Data((0..<(300 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 11) })
        let url = RangeServer.register(
            body, path: "/loaded-\(UUID().uuidString)", stallAfter: stalls ? 100 * 1024 : nil)
        let cache = try StreamCache(url: url, directory: directory, configuration: RangeServer.configuration)
        defer { cache.cancel() }
        cache.start()
        let expected = stalls ? 100 * 1024 : body.count
        let received = await waitForReconnectEvent { cache.downloadedCount == Int64(expected) }
        try #require(received)
        let loaded = cache.loadedFractions
        #expect(loaded.ranges == [0...(Double(expected) / Double(body.count))])
        #expect(loaded.isComplete == !stalls)
    }

    private func decoder(
        url: URL, directory: URL, startTime: TimeInterval = 0,
        configuration: URLSessionConfiguration = ChunkedServer.configuration,
        clock: StreamClock = ReconnectTestClock.frozen,
        conversion: ProgressiveConversion = .live
    ) throws -> ProgressiveDecoder {
        try ProgressiveDecoder(
            url: url, headers: [:], container: "mp3", startTime: startTime, configuration: configuration,
            timeout: 5, reconnectPolicy: StreamReconnectPolicy(delays: [0.01, 0.02, 0.04]), clock: clock,
            keepsDownload: true, directory: directory, conversion: conversion
        )
    }

    private func ticks(_ url: URL) -> [String?] {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .filter { $0.name == "startTimeTicks" }.map(\.value) ?? []
    }

    private func expectTone(_ buffer: AVAudioPCMBuffer, at frame: AVAudioFramePosition, gain: Float = 1) {
        for channel in 0..<2 {
            let worst =
                (0..<min(64, Int(buffer.frameLength))).map {
                    abs(
                        buffer.floatChannelData![channel][$0]
                            - StreamDecoderTests.tone(frame: Int(frame) + $0, channel: channel) * gain)
                }.max() ?? 1
            #expect(worst < 0.05 * gain, "channel \(channel) does not start at frame \(frame): \(worst)")
        }
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Transcode downloads \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Whether the directory empties. A file goes with the last reference to its download, which the network's thread can
    /// hold a moment longer than the test does.
    private func storedFilesGo(from directory: URL) throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10 * TestPatience.minutes)
        while try !storedFiles(in: directory).isEmpty {
            guard ContinuousClock.now < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return true
    }

    private func storedFiles(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }
}

/// Answers each request for a path with its next step: some bytes, then the end of the response;
/// some bytes on a connection left open until dropped; or nothing at all until released.
// `registry` guards scripts and recordings; `lock` serializes an instance's callbacks and cancellation.
private final class TranscodeScriptServer: URLProtocol, @unchecked Sendable {
    enum End: Sendable { case finish, open, held }

    struct Step: Sendable {
        let data: Data
        let end: End
    }

    private struct Script {
        let steps: [Step]
        var requests: [URLRequest] = []
        var waiting: [TranscodeScriptServer] = []
    }

    private static let registry = Mutex<[String: Script]>([:])
    private let lock = NSRecursiveLock()
    private var stopped = false
    private var step: Step?

    static func register(_ steps: [Step], path: String) -> URL {
        registry.withLock { $0[path] = Script(steps: steps) }
        return URL(string: "https://transcode-script.test\(path)")!
    }

    static func requests(_ path: String) -> [URLRequest] { registry.withLock { $0[path]?.requests ?? [] } }

    /// Fails the connections left open, as when the signal drops.
    static func drop(_ path: String) {
        for response in waiting(path, end: .open) { response.finish(failing: true) }
    }

    /// Sends the held responses in full.
    static func release(_ path: String) {
        for response in waiting(path, end: .held) { response.finish(failing: false) }
    }

    private static func waiting(_ path: String, end: End) -> [TranscodeScriptServer] {
        registry.withLock { registry in
            let waiting = registry[path]?.waiting ?? []
            registry[path]?.waiting = waiting.filter { $0.step?.end != end }
            return waiting.filter { $0.step?.end == end }
        }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TranscodeScriptServer.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "transcode-script.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, let path = request.url?.path(percentEncoded: false) else { return }
        let step = Self.registry.withLock { registry -> Step? in
            guard var script = registry[path], !script.steps.isEmpty else { return nil }
            let step = script.steps[min(script.requests.count, script.steps.count - 1)]
            script.requests.append(request)
            if step.end != .finish { script.waiting.append(self) }
            registry[path] = script
            return step
        }
        guard let step else { return }
        self.step = step
        switch step.end {
        case .finish:
            send(step.data)
            finish(failing: false)
        case .open:
            send(step.data)
        case .held:
            break
        }
    }

    override func stopLoading() {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
    }

    private func send(_ data: Data) {
        guard !stopped, let url = request.url, let client else { return }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "audio/mpeg", "Transfer-Encoding": "chunked"]
        )!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var offset = 0
        while !stopped, offset < data.count {
            let next = min(data.count, offset + 8192)
            client.urlProtocol(self, didLoad: data.subdata(in: offset..<next))
            offset = next
        }
    }

    private func finish(failing: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, let client, let step else { return }
        if step.end == .held { send(step.data) }
        guard !stopped else { return }
        if failing {
            // A generic error, so CFNetwork doesn't retry the request on its own.
            client.urlProtocol(self, didFailWithError: NSError(domain: "TranscodeScriptServer", code: 1))
        } else {
            client.urlProtocolDidFinishLoading(self)
        }
    }
}
