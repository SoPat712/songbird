import AVFAudio
import AudioToolbox
import Foundation
import Testing

@testable import PlaybackEngine

/// Encodes a known tone, streams it through `StreamCache` and decodes it with `StreamDecoder`.
/// Exact frame counts are the gapless requirement: no encoder delay or padding may survive.
@Suite(.patientLimit)
struct StreamDecoderTests {
    static let sampleRate = 44_100.0
    /// Deliberately not a multiple of any codec's frame size, so padding has to be trimmed.
    static let frameCount = AVAudioFrameCount(44_100 * 6 + 777)

    enum Codec: String, CaseIterable, CustomTestStringConvertible {
        case aac, alac, flac

        var testDescription: String { rawValue }
        var fileExtension: String { self == .flac ? "flac" : "m4a" }
        var isLossless: Bool { self != .aac }

        var settings: [String: Any] {
            var settings: [String: Any] = [
                AVSampleRateKey: StreamDecoderTests.sampleRate,
                AVNumberOfChannelsKey: 2,
            ]
            switch self {
            case .aac:
                settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
                settings[AVEncoderBitRateKey] = 256_000
            case .alac:
                settings[AVFormatIDKey] = kAudioFormatAppleLossless
                settings[AVEncoderBitDepthHintKey] = 16
            case .flac:
                settings[AVFormatIDKey] = kAudioFormatFLAC
                settings[AVEncoderBitDepthHintKey] = 16
            }
            return settings
        }
    }

    /// Left 440 Hz, right 660 Hz, at half scale.
    static func tone(frame: Int, channel: Int) -> Float {
        let frequency = channel == 0 ? 440.0 : 660.0
        return Float(0.5 * sin(2 * .pi * frequency * Double(frame) / sampleRate))
    }

    static func encodedTone(_ codec: Codec) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appending(
            path: "tone-\(UUID().uuidString).\(codec.fileExtension)")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(
            forWriting: url, settings: codec.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        for channel in 0..<2 {
            let samples = buffer.floatChannelData![channel]
            for frame in 0..<Int(frameCount) {
                samples[frame] = tone(frame: frame, channel: channel)
            }
        }
        try file.write(from: buffer)
        file.close()
        return try Data(contentsOf: url)
    }

    /// The same tone as a FLAC from the reference `flac` encoder, which writes a SEEKTABLE like
    /// real rips do. Apple's FLAC encoder writes none, and without one Core Audio seeks by
    /// scanning from the start, which needs every byte before the seek point.
    static func referenceFLAC() throws -> Data {
        let fixture = URL(filePath: #filePath).deletingLastPathComponent().appending(
            path: "Fixtures/tone-seektable.flac")
        return try Data(contentsOf: fixture)
    }

    private func decoder(for codec: Codec, stallAfter: Int? = nil) throws -> (StreamDecoder, StreamCache, Data, String)
    {
        let data = codec == .flac && stallAfter != nil ? try Self.referenceFLAC() : try Self.encodedTone(codec)
        let path = "/Audio/\(codec.rawValue)-\(UUID().uuidString)/stream"
        // A gap a seek skips stays empty, so the test sees what the seek itself fetched.
        let url = RangeServer.register(data, path: path, stallAfter: stallAfter, holdsFills: stallAfter != nil)
        let cache = try StreamCache(url: url, configuration: RangeServer.configuration, jumpDistance: 16 * 1024)
        cache.start()
        let decoder = try StreamDecoder(
            cache: cache, typeHint: StreamDecoder.typeHint(forContainer: codec.fileExtension))
        return (decoder, cache, data, path)
    }

    @Test(arguments: Codec.allCases)
    func decodesToTheExactLength(_ codec: Codec) throws {
        let (decoder, _, _, _) = try decoder(for: codec)
        #expect(decoder.processingFormat.sampleRate == Self.sampleRate)
        #expect(decoder.processingFormat.channelCount == 2)
        #expect(decoder.lengthInFrames == AVAudioFramePosition(Self.frameCount))

        var decoded = 0
        var firstSamples: [Float] = []
        while let buffer = try decoder.read() {
            if firstSamples.isEmpty {
                firstSamples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 64))
            }
            decoded += Int(buffer.frameLength)
        }
        #expect(decoded == Int(Self.frameCount))

        // No leading silence or shift: the first samples are the tone's first samples.
        let tolerance: Float = codec.isLossless ? 1e-3 : 0.05
        let expected = (0..<64).map { Self.tone(frame: $0, channel: 0) }
        let worst = zip(firstSamples, expected).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < tolerance, "first samples differ by \(worst)")
    }

    // FLAC and MP3 can't do this through Core Audio alone: it seeks them by reading every byte
    // up to the target. SeekingTests covers their jump path.
    @Test(arguments: [Codec.alac])
    func seekingFetchesTheRangeInsteadOfWaiting(_ codec: Codec) throws {
        // The first request delivers 48 KB and hangs, like a slow connection.
        let (decoder, cache, data, path) = try decoder(for: codec, stallAfter: 48 * 1024)
        let target = AVAudioFramePosition(Double(Self.frameCount) * 0.8)
        try decoder.seek(to: target)
        let buffer = try #require(try decoder.read(maxFrames: 512))

        let decoded = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 64))
        let expected = (0..<64).map { Self.tone(frame: Int(target) + $0, channel: 0) }
        let worst = zip(decoded, expected).map { abs($0 - $1) }.max() ?? 1
        #expect(worst < 1e-3, "samples after the seek differ by \(worst)")

        #expect(RangeServer.requestedOffsets(path).count >= 2, "seeking should start a range request")
        #expect(
            cache.downloadedCount < Int64(data.count), "the bytes between 48 KB and the seek point stay undownloaded")
    }

    @Test func byteRangesMergeAndMeasure() {
        var ranges = ByteRanges()
        ranges.insert(0..<100)
        ranges.insert(200..<300)
        ranges.insert(100..<150)
        #expect(ranges.ranges == [0..<150, 200..<300])
        #expect(ranges.contiguousCount(from: 50) == 100)
        #expect(ranges.contiguousCount(from: 150) == 0)
        ranges.insert(140..<210)
        #expect(ranges.ranges == [0..<300])
        #expect(ranges.totalCount == 300)
    }
}
