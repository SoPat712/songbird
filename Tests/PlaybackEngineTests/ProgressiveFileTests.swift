import AVFAudio
import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct ProgressiveFileTests {
    private static let sampleRate = StreamDecoderTests.sampleRate
    private static let frameCount = Int(StreamDecoderTests.frameCount)
    private static let duration = Double(frameCount) / sampleRate

    @Test @MainActor func firstPCMAndTrackDurationAreAvailableWhileTheOriginalIsStillDownloading() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try streamingFLAC(encodedTone(in: directory))
        let path = "/Audio/ext-\(UUID().uuidString)/stream"
        let url = ChunkedServer.register(data, path: path, stallAfter: data.count / 2)
        let track = track(url: url)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2))
        let feeder = EngineFeeder(
            stream: .file(url: url, headers: [:], container: "flac"), startTime: 0, format: format,
            factory: PCMSourceFactory { stream, startTime in
                try StreamCache.withPlaybackContext(track: track) {
                    try PCMSourceFactory.openNetworkSource(
                        stream, startTime: startTime, configuration: ChunkedServer.configuration, directory: directory
                    )
                }
            }, offline: false
        )
        defer { feeder.cancel() }
        feeder.request(through: 8192)
        let ready = await waitFor { feeder.snapshot.generated >= 8192 || feeder.snapshot.failure != nil }
        try #require(ready)
        #expect(feeder.snapshot.failure == nil)
        try #require(feeder.snapshot.generated >= 8192)
        #expect(!feeder.snapshot.ended)
        #expect(feeder.snapshot.duration == nil)
        #expect(feeder.snapshot.expectedFrames == nil)
        #expect(ChunkedServer.finishedRequests(path) == 0)

        let song = EngineSong(track: track)
        song.startFrame = 1234
        song.snapshot = feeder.snapshot
        #expect(song.duration == Self.duration)
        #expect(song.transitionEndFrame(rate: Self.sampleRate) == 1234 + Int64(Self.frameCount))
        #expect(song.position(at: 1234 + Int64(Self.frameCount) + 8192, rate: Self.sampleRate) == Self.duration)
        let first = try #require(feeder.takeReady().first)
        expectTone(first.buffer, at: 0, gain: engineDeckGain)

        // The progressive decoder carries on with the download the first request started.
        let requests = ChunkedServer.requests(path)
        #expect(requests.count == 1)
        #expect(requests.first?.value(forHTTPHeaderField: "Range") == "bytes=0-")
    }

    @Test(arguments: [false, true])
    func unknownLengthOriginalsSeekWithTicksAndDecodeTheRequestedSamples(initialOffset: Bool) throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target: AVAudioFramePosition = 138_342
        let startTime = Double(target) / Self.sampleRate
        let ticks = Int64(startTime * 10_000_000)
        let path = "/Audio/ext-\(UUID().uuidString)/stream"
        // Each response stops after about 1.7 seconds, so 3.1 seconds is past what's downloaded.
        let url = ChunkedServer.register(
            try streamingFLAC(encodedTone(in: directory)), path: path, stallAfter: 48 * 1024,
            dataAtStartTicks: [ticks: try streamingFLAC(encodedTone(in: directory, startFrame: Int(target)))]
        )
        try withSource(url: url, directory: directory, startTime: initialOffset ? startTime : 0) { source in
            #expect(source is ProgressiveDecoder)
            #expect(source.knownLengthInFrames == nil)
            if !initialOffset {
                _ = try source.read(maxFrames: 512)
                try source.seek(to: target)
            }
            #expect(source.position == target)
            let first = try #require(try source.read(maxFrames: 512))
            expectTone(first, at: target)
            #expect(source.position == target + Int64(first.frameLength))
        }
        // The download from the start serves the opening, and the seek or later start replaces it.
        let requests = ChunkedServer.requests(path)
        #expect(requests.count == 2)
        #expect(requests.first?.value(forHTTPHeaderField: "Range") == "bytes=0-")
        #expect(requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "Range") == nil })
        let lastURL = try #require(requests.last?.url)
        let query = URLComponents(url: lastURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "startTimeTicks", value: String(ticks))))
    }

    @Test func aZeroDecodedLengthAlsoUsesProgressivePlayback() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/Audio/ext-\(UUID().uuidString)/stream"
        let url = ChunkedServer.register(
            try streamingFLAC(encodedTone(in: directory)), path: path, declaresLength: true
        )
        try withSource(url: url, directory: directory) { source in
            #expect(source is ProgressiveDecoder)
            #expect(source.knownLengthInFrames == nil)
            let first = try #require(try source.read(maxFrames: 512))
            expectTone(first, at: 0)
        }
        #expect(ChunkedServer.requests(path).count == 1)
        #expect(ChunkedServer.requests(path).last?.value(forHTTPHeaderField: "Range") == "bytes=0-")
    }

    @Test func reopeningTheSameOriginalUsesRangesOnceItIsCached() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cachedFrameCount = Self.frameCount * 10
        let duration = Double(cachedFrameCount) / Self.sampleRate
        let cached = try encodedTone(in: directory, frameCount: cachedFrameCount)
        let path = "/Audio/ext-\(UUID().uuidString)/stream"
        let url = ChunkedServer.register(try streamingFLAC(cached), path: path, stallAfter: cached.count / 2)
        try withSource(url: url, directory: directory, duration: duration) { source in
            #expect(source is ProgressiveDecoder)
            let first = try #require(try source.read(maxFrames: 512))
            expectTone(first, at: 0)
        }
        let beforeReplay = ChunkedServer.requests(path).count
        ChunkedServer.cache(cached, path: path, stallAfter: 48 * 1024)
        let target = AVAudioFramePosition(cachedFrameCount * 4 / 5 + 137)
        try withSource(
            url: url, directory: directory, startTime: Double(target) / Self.sampleRate, duration: duration
        ) { source in
            #expect(!(source is ProgressiveDecoder))
            #expect(source.knownLengthInFrames == Int64(cachedFrameCount))
            #expect(source.position == target)
            let first = try #require(try source.read(maxFrames: 512))
            expectTone(first, at: target)
            var frames = Int(first.frameLength)
            while let buffer = try source.read(maxFrames: 8192) { frames += Int(buffer.frameLength) }
            #expect(frames == cachedFrameCount - Int(target))
        }
        let replayRequests = ChunkedServer.requests(path).dropFirst(beforeReplay)
        try #require(!replayRequests.isEmpty)
        #expect(replayRequests.allSatisfy { $0.value(forHTTPHeaderField: "Range") != nil })
        #expect(replayRequests.contains { $0.value(forHTTPHeaderField: "Range") != "bytes=0-" })
        #expect(
            replayRequests.allSatisfy {
                URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?
                    .contains { $0.name == "startTimeTicks" } != true
            })
    }

    private func withSource(
        url: URL, directory: URL, startTime: TimeInterval = 0, duration: TimeInterval = Self.duration,
        operation: (any PCMSource) throws -> Void
    ) throws {
        let cancellation = EngineCancellation()
        let deadline = Task.detached {
            try await Task.sleep(for: .seconds(5))
            cancellation.cancel()
        }
        defer {
            deadline.cancel()
            cancellation.cancel()
        }
        try cancellation.withCurrent {
            try StreamCache.withPlaybackContext(track: track(url: url, duration: duration)) {
                let source = try PCMSourceFactory.openNetworkSource(
                    .file(url: url, headers: ["X-Stream-Test": "original"], container: "flac"),
                    startTime: startTime, configuration: ChunkedServer.configuration, directory: directory
                )
                try operation(source)
            }
        }
    }

    private func track(url: URL, duration: TimeInterval = Self.duration) -> PlayableTrack {
        PlayableTrack(
            id: StreamDiagnostics.songID(from: url), title: "Tone", artist: "Test",
            duration: duration, container: "flac"
        )
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Progressive originals \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func encodedTone(in directory: URL, startFrame: Int = 0, frameCount: Int = Self.frameCount) throws -> Data {
        let url = directory.appending(path: "tone.flac")
        let file = try AVAudioFile(
            forWriting: url, settings: StreamDecoderTests.Codec.flac.settings,
            commonFormat: .pcmFormatFloat32, interleaved: false
        )
        let count = AVAudioFrameCount(frameCount - startFrame)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count))
        buffer.frameLength = count
        for channel in 0..<2 {
            for frame in 0..<Int(count) {
                buffer.floatChannelData![channel][frame] = StreamDecoderTests.tone(
                    frame: startFrame + frame, channel: channel)
            }
        }
        try file.write(from: buffer)
        file.close()
        return try Data(contentsOf: url)
    }

    private func streamingFLAC(_ data: Data) throws -> Data {
        var bytes = [UInt8](data)
        try #require(bytes.count >= 42)
        try #require(bytes.starts(with: Array("fLaC".utf8)))
        try #require(bytes[4] & 0x7f == 0 && Array(bytes[5..<8]) == [0, 0, 34])
        // STREAMINFO keeps the format bits, with no total sample count or whole-file checksum.
        bytes[21] &= 0xf0
        for index in 22..<42 { bytes[index] = 0 }
        return Data(bytes)
    }

    private func expectTone(_ buffer: AVAudioPCMBuffer, at frame: AVAudioFramePosition, gain: Float = 1) {
        for channel in 0..<2 {
            let worst =
                (0..<min(64, Int(buffer.frameLength))).map {
                    abs(
                        buffer.floatChannelData![channel][$0]
                            - StreamDecoderTests.tone(frame: Int(frame) + $0, channel: channel) * gain)
                }.max() ?? 1
            #expect(worst < 1e-3, "channel \(channel) does not start at frame \(frame): \(worst)")
        }
    }

    private func waitFor(_ predicate: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate(), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
        }
        return predicate()
    }
}
