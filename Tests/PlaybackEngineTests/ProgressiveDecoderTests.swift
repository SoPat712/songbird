import AVFAudio
import Foundation
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct ProgressiveDecoderTests {
    static let sampleRate = 44_100.0
    static let frameCount = 265_377

    static func fixture() throws -> Data {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/tone-320.mp3")
        return try Data(contentsOf: url)
    }

    private func decoder(
        url: URL, container: String = "mp3", startTime: TimeInterval = 0, timeout: TimeInterval = 30,
        expectedDuration: TimeInterval? = nil
    ) throws -> ProgressiveDecoder {
        try ProgressiveDecoder(
            url: url, headers: ["X-Stream-Test": "progressive"], container: container, startTime: startTime,
            configuration: ChunkedServer.configuration, timeout: timeout, expectedDuration: expectedDuration
        )
    }

    private func ticks(in url: URL) -> [String?] {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .filter { $0.name == "startTimeTicks" }.map(\.value) ?? []
    }

    @Test func decodesChunkedMP3ToItsGaplessLength() throws {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try Self.fixture(), path: path)
        let decoder = try decoder(url: url)
        #expect(decoder.processingFormat.sampleRate == Self.sampleRate)
        #expect(decoder.processingFormat.channelCount == 2)
        #expect(decoder.processingFormat.commonFormat == .pcmFormatFloat32)
        #expect(!decoder.processingFormat.isInterleaved)
        #expect(decoder.knownLengthInFrames == nil)
        #expect(decoder.position == 0)

        var decoded = 0
        var lengths: [AVAudioFrameCount] = []
        var firstSamples: [[Float]] = []
        while let buffer = try decoder.read(maxFrames: 8192) {
            if firstSamples.isEmpty {
                firstSamples = (0..<2).map {
                    Array(
                        UnsafeBufferPointer(
                            start: buffer.floatChannelData![$0], count: min(64, Int(buffer.frameLength))))
                }
            }
            lengths.append(buffer.frameLength)
            decoded += Int(buffer.frameLength)
        }
        #expect(decoded == Self.frameCount, "LAME priming and padding must be removed")
        #expect(decoder.position == AVAudioFramePosition(Self.frameCount))
        #expect(lengths.dropLast().allSatisfy { $0 == 8192 })
        #expect(try decoder.read(maxFrames: 8192) == nil)
        #expect(firstSamples.count == 2)
        for channel in firstSamples.indices {
            #expect(firstSamples[channel].count == 64)
            let frequency = channel == 0 ? 440.0 : 660.0
            let expected = (0..<64).map {
                Float((16_384 * sin(2 * .pi * frequency * Double($0) / Self.sampleRate)).rounded() / 32_768)
            }
            let worst = zip(firstSamples[channel], expected).map { abs($0 - $1) }.max() ?? 1
            #expect(worst < 0.05, "channel \(channel) starts with a shifted tone or silence: \(worst)")
        }

        let requests = ChunkedServer.requests(path)
        #expect(requests.count == 1)
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Range") == nil })
        #expect(requests.first?.value(forHTTPHeaderField: "X-Stream-Test") == "progressive")
        #expect(try #require(requests.first?.url).absoluteString == url.absoluteString)
    }

    @Test func startingOffsetReplacesTheExistingQueryAndSetsPosition() throws {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try Self.fixture(), path: path)
        var components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        components.queryItems = [
            URLQueryItem(name: "quality", value: "high"),
            URLQueryItem(name: "startTimeTicks", value: "1"),
            URLQueryItem(name: "startTimeTicks", value: "2"),
        ]
        let decoder = try decoder(url: #require(components.url), startTime: 2.5)
        #expect(decoder.position == 110_250)
        let request = try #require(ChunkedServer.requestedURLs(path).first)
        #expect(ticks(in: request) == ["25000000"])
        #expect(
            URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems?
                .contains(URLQueryItem(name: "quality", value: "high")) == true)
        let buffer = try #require(try decoder.read(maxFrames: 512))
        #expect(decoder.position == 110_250 + AVAudioFramePosition(buffer.frameLength))
    }

    @Test func seekingRestartsTheTranscodeWithoutRanges() throws {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try Self.fixture(), path: path, stallAfter: 48 * 1024)
        let decoder = try decoder(url: url)
        _ = try decoder.read(maxFrames: 512)
        try decoder.seek(to: 88_200)
        #expect(decoder.position == 88_200)
        let requests = ChunkedServer.requestedURLs(path)
        #expect(requests.count == 2)
        #expect(ticks(in: try #require(requests.last)) == ["20000000"])
        #expect(ChunkedServer.requests(path).allSatisfy { $0.value(forHTTPHeaderField: "Range") == nil })

        try decoder.seek(to: 0)
        #expect(decoder.position == 0)
        #expect(ticks(in: try #require(ChunkedServer.requestedURLs(path).last)).isEmpty)
    }

    @Test(arguments: [false, true])
    func eachResponseTrimsPrimingAtANonzeroTimelineOffset(_ seekAfterOpening: Bool) throws {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try Self.fixture(), path: path)
        let startTime = 2.5
        let startFrame = AVAudioFramePosition(startTime * Self.sampleRate)
        let decoder = try decoder(url: url, startTime: seekAfterOpening ? 0 : startTime)
        if seekAfterOpening {
            _ = try decoder.read(maxFrames: 512)
            try decoder.seek(to: startFrame)
        }
        #expect(decoder.position == startFrame)
        let first = try #require(try decoder.read(maxFrames: 512))
        let channels = try #require(first.floatChannelData)
        for channel in 0..<2 {
            let worst =
                (0..<64).map {
                    abs(channels[channel][$0] - StreamDecoderTests.tone(frame: $0, channel: channel))
                }.max() ?? 1
            #expect(worst < 0.05)
        }
        var decoded = Int(first.frameLength)
        while let buffer = try decoder.read() { decoded += Int(buffer.frameLength) }
        #expect(decoded == Self.frameCount)
        #expect(decoder.position == startFrame + AVAudioFramePosition(Self.frameCount))
    }

    @Test func openingRejectsNonretryableHTTPFailures() {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(Data(), path: path, statusCode: 403)
        #expect(throws: ProgressiveDecoder.Failure.httpStatus(403)) {
            try decoder(url: url)
        }
    }

    @Test(arguments: [false, true])
    func fullFileResponsesDiscardToTheSeekTargetAndRememberIgnoredTicks(acceptsRanges: Bool) throws {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(
            try Self.fixture(), path: path, declaresLength: true, acceptsRanges: acceptsRanges
        )
        let decoder = try decoder(url: url)
        _ = try decoder.read(maxFrames: 512)

        // Include non-periodic offsets: 2.5 seconds is a whole number of both tone cycles.
        let targets: [AVAudioFramePosition] = [110_250, 138_342, 4096, 0]
        for target in targets {
            try decoder.seek(to: target)
            #expect(decoder.position == target)
            let first = try #require(try decoder.read(maxFrames: 512))
            expectTone(first, at: target)
            #expect(decoder.position == target + AVAudioFramePosition(first.frameLength))
            var frames = Int(first.frameLength)
            while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
            #expect(frames == Self.frameCount - Int(target))
            #expect(decoder.position == AVAudioFramePosition(Self.frameCount))
        }

        let urls = ChunkedServer.requestedURLs(path)
        #expect(urls.count == 5)
        #expect(urls.map { ticks(in: $0) } == [[], ["25000000"], [], [], []])
        #expect(ChunkedServer.requests(path).allSatisfy { $0.value(forHTTPHeaderField: "Range") == nil })
    }

    @Test func fullFileResponseAtAnInitialOffsetDiscardsAfterEncoderPriming() throws {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try Self.fixture(), path: path, declaresLength: true, acceptsRanges: true)
        let decoder = try decoder(url: url, startTime: 2.5)
        #expect(decoder.position == 110_250)
        let first = try #require(try decoder.read(maxFrames: 512))
        expectTone(first, at: 110_250)
        var frames = Int(first.frameLength)
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        #expect(frames == Self.frameCount - 110_250)
        #expect(decoder.position == AVAudioFramePosition(Self.frameCount))
        #expect(ChunkedServer.requests(path).count == 1)
    }

    @Test func discardingToTheEndFinishesWithoutReconnecting() throws {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try Self.fixture(), path: path, declaresLength: true, acceptsRanges: true)
        let decoder = try decoder(url: url)
        let target = AVAudioFramePosition(Self.frameCount)
        try decoder.seek(to: target)
        #expect(decoder.position == target)
        #expect(try decoder.read() == nil)
        #expect(ChunkedServer.requests(path).count == 2)
    }

    @Test(arguments: [false, true])
    func replacingAnInterruptedDecoderRemembersTheSongsOffsetBehavior(acceptsRanges: Bool) throws {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(
            try Self.fixture(), path: path, declaresLength: true, acceptsRanges: acceptsRanges
        )
        do {
            let original = try decoder(url: url)
            #expect(original.position == 0)
        }
        do {
            let firstSeek = try decoder(url: url, startTime: 2.5)
            #expect(firstSeek.position == 110_250)
        }
        let replacement = try decoder(url: url, startTime: Double(138_342) / Self.sampleRate)
        #expect(replacement.position == 138_342)
        let first = try #require(try replacement.read(maxFrames: 512))
        expectTone(first, at: 138_342)
        #expect(replacement.position == 138_342 + AVAudioFramePosition(first.frameLength))
        let urls = ChunkedServer.requestedURLs(path)
        #expect(urls.count == 3)
        #expect(urls.map { ticks(in: $0) } == [[], ["25000000"], []])
    }

    @Test(arguments: [false, true])
    func chunkedTranscodesHonorTicksWithoutDiscarding(acceptsRanges: Bool) throws {
        let target: AVAudioFramePosition = 110_250
        let tickValue = Int64(25_000_000)
        let path = "/Audio/\(UUID().uuidString)/stream.flac"
        let url = ChunkedServer.register(
            try transcodeTone(startFrame: 0), path: path, acceptsRanges: acceptsRanges,
            dataAtStartTicks: [tickValue: try transcodeTone(startFrame: Int(target))]
        )
        let decoder = try decoder(url: url, container: "flac")
        for _ in 0..<2 {
            try decoder.seek(to: target)
            #expect(decoder.position == target)
            let first = try #require(try decoder.read(maxFrames: 512))
            expectTone(first, at: target)
            var frames = Int(first.frameLength)
            while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
            // A progressively decoded FLAC fixture can end up to one block short; a wrong discard
            // would be off by the whole 110,250-frame target, so this still proves nothing was skipped.
            #expect(abs(frames - (Self.frameCount - Int(target))) < 4_096)
            #expect(decoder.position == target + AVAudioFramePosition(frames))
        }
        let urls = ChunkedServer.requestedURLs(path)
        #expect(urls.count == 3)
        #expect(urls.map { ticks(in: $0) } == [[], [String(tickValue)], [String(tickValue)]])
    }

    /// Subsonic servers start a conversion at a whole second. The part before the start asked for used to play, and
    /// the song's position and lyrics were up to a second off from there on.
    @Test func aServerThatTakesWholeSecondsStillStartsWhereItWasAsked() throws {
        let target: AVAudioFramePosition = 119_070  // 2.7 s
        let path = "/\(UUID().uuidString)/rest/stream.view"
        let url = ChunkedServer.register(
            try transcodeTone(startFrame: 0), path: path,
            dataAtStartTicks: [20_000_000: try transcodeTone(startFrame: 88_200)])
        let decoder = try decoder(url: url, container: "flac")
        try decoder.seek(to: target)
        #expect(decoder.position == target)
        let first = try #require(try decoder.read(maxFrames: 512))
        expectTone(first, at: target)
        var frames = Int(first.frameLength)
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        #expect(abs(frames - (Self.frameCount - Int(target))) < 4_096)
    }

    /// Navidrome sends a stretch it has converted before as a finished file with byte ranges. It begins where it was
    /// asked to; taken for the whole song, playback jumped to twice the position.
    @Test func aConvertedStretchSentAsAFinishedFileIsNotTakenForTheWholeSong() throws {
        let target: AVAudioFramePosition = 88_200
        let rest = try transcodeTone(startFrame: Int(target))
        let duration = Double(Self.frameCount) / Self.sampleRate
        let bitrate = Int(Double(rest.count) * 8 / (duration - 2) / 1_000)
        let path = "/\(UUID().uuidString)/rest/stream.view"
        let address = ChunkedServer.register(
            try transcodeTone(startFrame: 0), path: path, declaresLength: true, acceptsRanges: true,
            dataAtStartTicks: [20_000_000: rest])
        let url = address.appending(queryItems: [URLQueryItem(name: "maxBitRate", value: String(bitrate))])
        let decoder = try decoder(url: url, container: "flac", startTime: 2, expectedDuration: duration)
        #expect(decoder.position == target)
        let first = try #require(try decoder.read(maxFrames: 512))
        expectTone(first, at: target)
        var frames = Int(first.frameLength)
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        #expect(abs(frames - (Self.frameCount - Int(target))) < 4_096)
    }

    /// allstarr cuts a song in its original quality the same way, where no bitrate tells the stretch from the whole.
    @Test func aStretchWhoseStartTheServerNamesIsNotTakenForTheWholeSong() throws {
        let target: AVAudioFramePosition = 88_200
        let path = "/Audio/\(UUID().uuidString)/stream"
        let url = ChunkedServer.register(
            try transcodeTone(startFrame: 0), path: path, declaresLength: true, acceptsRanges: true,
            dataAtStartTicks: [20_000_000: try transcodeTone(startFrame: Int(target))], statesStart: true)
        let duration = Double(Self.frameCount) / Self.sampleRate
        let decoder = try decoder(url: url, container: "flac", startTime: 2, expectedDuration: duration)
        #expect(decoder.position == target)
        let first = try #require(try decoder.read(maxFrames: 512))
        expectTone(first, at: target)
        var frames = Int(first.frameLength)
        while let buffer = try decoder.read() { frames += Int(buffer.frameLength) }
        #expect(abs(frames - (Self.frameCount - Int(target))) < 4_096)
        // Nothing was missing at the end that had to be asked for again.
        #expect(ChunkedServer.requestedURLs(path).count == 1)
    }

    private func expectTone(_ buffer: AVAudioPCMBuffer, at frame: AVAudioFramePosition) {
        for channel in 0..<2 {
            let worst =
                (0..<min(64, Int(buffer.frameLength))).map {
                    abs(
                        buffer.floatChannelData![channel][$0]
                            - StreamDecoderTests.tone(frame: Int(frame) + $0, channel: channel))
                }.max() ?? 1
            #expect(worst < 0.05, "channel \(channel) does not start at frame \(frame): \(worst)")
        }
    }

    private func transcodeTone(startFrame: Int) throws -> Data {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "Progressive transcode \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "tone.flac")
        let file = try AVAudioFile(
            forWriting: url, settings: StreamDecoderTests.Codec.flac.settings,
            commonFormat: .pcmFormatFloat32, interleaved: false
        )
        let count = AVAudioFrameCount(Self.frameCount - startFrame)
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

    @Test(arguments: [Data(), Data([0xff, 0xfb, 0xe0])])
    func openingRejectsBodiesWithoutAudio(_ body: Data) {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(body, path: path)
        #expect(throws: (any Error).self) {
            try decoder(url: url)
        }
    }

    @Test func openingTimesOutWhileWaitingForAudio() {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(Data([0]), path: path, stallAfter: 0)
        #expect(throws: ProgressiveDecoder.Failure.timedOut) {
            try decoder(url: url, timeout: 0.05)
        }
    }

    @Test func readsLargerThanTheFIFOResumeTheDownload() throws {
        // Omit the fixture's first MPEG frame, which carries the Xing/LAME header, so each
        // repetition supplies audio packets without declaring the original six-second length.
        let audioPackets = try Self.fixture().dropFirst(1044)
        var body = Data()
        for _ in 0..<10 { body.append(contentsOf: audioPackets) }
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(body, path: path)
        let decoder = try decoder(url: url)
        let buffer = try #require(try decoder.read(maxFrames: 2_000_000))
        #expect(buffer.frameLength == 2_000_000)
        var remaining = 0
        while let buffer = try decoder.read(maxFrames: 8192) { remaining += Int(buffer.frameLength) }
        #expect(remaining > 0)
        #expect(decoder.position == 2_000_000 + AVAudioFramePosition(remaining))
        #expect(ChunkedServer.requests(path).count == 1)
    }

    @Test func networkFailureIsThrownInsteadOfEndingTheAudio() throws {
        let path = "/Audio/\(UUID().uuidString)/stream.mp3"
        let url = ChunkedServer.register(try Self.fixture(), path: path, failAfter: 48 * 1024)
        do {
            let decoder = try decoder(url: url)
            while try decoder.read(maxFrames: 8192) != nil {}
            Issue.record("A failed download must throw")
        } catch let error as ProgressiveDecoder.Failure {
            // A drop before any audio now retries within the startup allowance, so giving up can be
            // reported as the network failure or as the allowance running out. Either way it throws.
            switch error {
            case .network, .timedOut: break
            default: Issue.record("Expected a network failure or timeout, got \(error)")
            }
        }
    }
}

struct ProgressiveDecoderSeekParameterTests {
    @Test func theLengthTellsAConvertedStretchFromTheWholeSong() {
        func fromTheStart(
            _ length: Int64, ranges: Bool = true, full: Int64? = nil, bitrate: Double? = 64_000,
            statedStart: TimeInterval? = nil
        ) -> Bool {
            ProgressiveStream.answersFromTheStart(
                length: length, time: 60, statedStart: statedStart, acceptsRanges: ranges, fullFileLength: full,
                bitrate: bitrate, duration: 286)
        }
        // 226 s at 64 kbps, as Navidrome sent it.
        #expect(!fromTheStart(1_811_415))
        // The original, which the server sent in place of a conversion.
        #expect(fromTheStart(10_552_623))
        #expect(fromTheStart(1_811_415, full: 1_811_415))
        #expect(!fromTheStart(10_552_623, ranges: false))
        // Without a bitrate to measure by, ranges still mean a file.
        #expect(fromTheStart(1_811_415, bitrate: nil))
        // A server that names the start knows best.
        #expect(!fromTheStart(10_552_623, bitrate: nil, statedStart: 60))
        #expect(!fromTheStart(1_811_415, full: 1_811_415, statedStart: 60))
        #expect(fromTheStart(1_811_415, statedStart: 0))
    }

    @Test func theAddressSaysTheBitrateAskedFor() throws {
        let jellyfin = try #require(URL(string: "https://music.test/Audio/a/universal?audioBitRate=128000"))
        let subsonic = try #require(URL(string: "https://music.test/rest/stream.view?format=mp3&maxBitRate=128"))
        #expect(ProgressiveStream.requestedBitrate(in: jellyfin) == 128_000)
        #expect(ProgressiveStream.requestedBitrate(in: subsonic) == 128_000)
        #expect(ProgressiveStream.requestedBitrate(in: try #require(URL(string: "https://music.test/a"))) == nil)
    }

    @Test func eachServerGetsItsOwnStartParameter() {
        #expect(ProgressiveStream.seekParameter(forPath: "/Audio/abc/universal") == ("startTimeTicks", false))
        #expect(ProgressiveStream.seekParameter(forPath: "/music/rest/stream.view") == ("timeOffset", true))
        #expect(ProgressiveStream.seekParameter(forPath: "/rest/getTranscodeStream.view") == ("offset", true))
    }
}
