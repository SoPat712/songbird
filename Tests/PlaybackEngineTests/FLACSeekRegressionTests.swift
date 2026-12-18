import AVFAudio
import AudioToolbox
import Foundation
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct FLACSeekRegressionTests {
    private static let sampleRate = 44_100.0
    private static let frameCount = 44_100 * 180
    private static let denseStart = frameCount * 2 / 3

    @Test func unevenCompressionWithoutSeekPointsSeeksToExactPCM() throws {
        let data = try Self.encodedUnevenFLAC()
        let bytes = MemoryBytes(data)
        let index = try #require(try FLACSeekIndex.parse(source: bytes, fileLength: Int64(data.count)))
        // The generated file contains STREAMINFO followed immediately by audio.
        #expect(index.audioStart == 42)
        #expect(index.totalSamples == Int64(Self.frameCount))

        for numerator in [2, 5, 9] {
            let target = Int64(Self.frameCount * numerator / 10 + 137)
            let start = try index.jump(to: target, source: bytes)
            #expect(start.sample <= target)
            #expect(target < start.sample + Int64(start.blockSize))

            try withSource(data) { source in
                try source.seek(to: target)
                #expect(source.position == target)
                let buffer = try #require(try source.read(maxFrames: 512))
                #expect(buffer.frameLength == 512)
                let channels = try #require(buffer.floatChannelData)
                for channel in 0..<2 {
                    let worst =
                        (0..<Int(buffer.frameLength)).map {
                            abs(channels[channel][$0] - Self.sample(frame: Int(target) + $0, channel: channel))
                        }.max() ?? 1
                    #expect(worst < 1e-6, "channel \(channel) differs by \(worst) at frame \(target)")
                }
                #expect(source.position == target + Int64(buffer.frameLength))
            }
        }
    }

    @Test func frameSearchPreservesByteSourceFailures() throws {
        let data = try StreamDecoderTests.encodedTone(.flac)
        let index = try #require(
            try FLACSeekIndex.parse(
                source: MemoryBytes(data), fileLength: Int64(data.count)
            ))
        for failure in [StreamCache.Failure.cancelled, .network("interrupted read")] {
            #expect(throws: failure) {
                try index.jump(to: index.totalSamples / 2, source: FailingBytes(failure: failure))
            }
        }
    }

    private func withSource(_ data: Data, perform: (SeekableFileSource) throws -> Void) throws {
        let path = "/Audio/uneven-flac-\(UUID().uuidString)/stream"
        let url = RangeServer.register(data, path: path, stallAfter: 48 * 1024)
        let cache = try StreamCache(url: url, configuration: RangeServer.configuration, jumpDistance: 16 * 1024)
        let deadline = Task.detached {
            try await Task.sleep(for: .seconds(10))
            cache.cancel()
        }
        defer {
            deadline.cancel()
            cache.cancel()
        }
        cache.start()
        let source = try SeekableFileSource(cache: cache, container: "flac")
        try perform(source)
        #expect(RangeServer.requestedOffsets(path).contains { $0 > 48 * 1024 })
    }

    private static func encodedUnevenFLAC() throws -> Data {
        let url = FileManager.default.temporaryDirectory.appending(path: "uneven-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitDepthHintKey: 16,
            ],
            commonFormat: .pcmFormatFloat32, interleaved: false
        )
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192))
        let channels = try #require(buffer.floatChannelData)
        var position = 0
        while position < frameCount {
            let count = min(Int(buffer.frameCapacity), frameCount - position)
            buffer.frameLength = AVAudioFrameCount(count)
            for channel in 0..<2 {
                for frame in 0..<count {
                    channels[channel][frame] = sample(frame: position + frame, channel: channel)
                }
            }
            try file.write(from: buffer)
            position += count
        }
        file.close()
        return try streamInfoOnly(Data(contentsOf: url))
    }

    private static func sample(frame: Int, channel: Int) -> Float {
        if frame < denseStart {
            // Integer ramps compress well while exposing even a one-sample seek error.
            let period = channel == 0 ? 257 : 263
            return Float((frame % period) * 128 - 16_384) / 32_768
        }
        // Independent integer hashes make the final third effectively incompressible.
        var value = UInt32(truncatingIfNeeded: frame) &+ UInt32(channel) &* 0x9e37_79b9
        value = (value ^ (value >> 16)) &* 0x7feb_352d
        value = (value ^ (value >> 15)) &* 0x846c_a68b
        value ^= value >> 16
        return Float(Int16(truncatingIfNeeded: value)) / 32_768
    }

    private static func streamInfoOnly(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        try #require(bytes.count >= 42 && bytes.starts(with: Array("fLaC".utf8)))
        try #require(bytes[4] & 0x7f == 0 && Array(bytes[5..<8]) == [0, 0, 34])
        var offset = 4
        while true {
            try #require(offset <= bytes.count - 4)
            let header = bytes[offset]
            let size = Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            try #require(size <= bytes.count - offset - 4)
            offset += 4 + size
            if header & 0x80 != 0 { break }
        }
        try #require(offset < bytes.count)
        var result = Array(bytes.prefix(42))
        result[4] = 0x80
        result.append(contentsOf: bytes[offset...])
        return Data(result)
    }

    private final class MemoryBytes: ByteSource {
        let data: Data

        init(_ data: Data) { self.data = data }
        func length() throws -> Int64 { Int64(data.count) }

        func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
            guard offset >= 0, count >= 0 else { throw SeekingFailure.invalidData }
            guard offset < Int64(data.count), count > 0 else { return 0 }
            let count = min(count, data.count - Int(offset))
            data.withUnsafeBytes {
                buffer.copyMemory(from: $0.baseAddress!.advanced(by: Int(offset)), byteCount: count)
            }
            return count
        }
    }

    private final class FailingBytes: ByteSource {
        let failure: StreamCache.Failure

        init(failure: StreamCache.Failure) { self.failure = failure }
        func length() throws -> Int64 { throw failure }
        func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int { throw failure }
    }
}
