import AVFAudio
import AudioToolbox
import Foundation
import Testing

@testable import PlaybackEngine

@Suite(.patientLimit)
struct SeekingTests {
    enum Codec: String, Sendable, CustomTestStringConvertible {
        case flacWithSeektable, flacWithoutSeektable, mp3, alac

        var testDescription: String { rawValue }
        var container: String {
            switch self {
            case .flacWithSeektable, .flacWithoutSeektable: "flac"
            case .mp3: "mp3"
            case .alac: "m4a"
            }
        }
        var tolerance: Float { self == .mp3 ? 0.05 : 1e-3 }
    }

    private static let jumpCodecs: [Codec] = [.flacWithSeektable, .flacWithoutSeektable, .mp3]
    private static let allCodecs: [Codec] = jumpCodecs + [.alac]

    @Test(arguments: jumpCodecs)
    func firstPlaySeeksWithoutDownloadingTheInterveningBytes(_ codec: Codec) throws {
        let data = try encodedTone(codec)
        try withSource(data: data, container: codec.container, stallAfter: 48 * 1024) { source, cache, path in
            let target = source.lengthInFrames * 4 / 5
            let bytePosition = try targetBytePosition(data: data, codec: codec, frame: target)
            let started = ContinuousClock.now
            try source.seek(to: target)
            #expect(source.position == target)
            let buffer = try #require(try source.read(maxFrames: 512))
            expectTone(buffer, at: target, tolerance: codec.tolerance)
            #expect(ContinuousClock.now - started < .seconds(8))
            #expect(source.position == target + Int64(buffer.frameLength))

            let offsets = RangeServer.requestedOffsets(path)
            #expect(
                offsets.contains {
                    $0 > 0 && Int64($0) <= bytePosition && bytePosition - Int64($0) <= 32 * 1024
                }, "a range should start within 32 KB before the target frame: \(offsets)")
            #expect(cache.downloadedCount < Int64(data.count))

            if codec == .mp3 {
                var frames = Int64(buffer.frameLength)
                while let buffer = try source.read() { frames += Int64(buffer.frameLength) }
                #expect(frames == source.lengthInFrames - target)
                #expect(source.position == source.lengthInFrames)
                #expect(try source.read() == nil)
            }
        }
    }

    @Test(arguments: jumpCodecs)
    func aJumpCanReturnToTheDownloadedPrefixAndToZero(_ codec: Codec) throws {
        let data = try encodedTone(codec)
        try withSource(data: data, container: codec.container, stallAfter: 48 * 1024) { source, _, path in
            try source.seek(to: source.lengthInFrames * 4 / 5)
            _ = try #require(try source.read(maxFrames: 64))
            let reads = readRequests(path)

            try source.seek(to: 4096)
            #expect(source.position == 4096)
            let prefix = try #require(try source.read(maxFrames: 64))
            expectTone(prefix, at: 4096, tolerance: codec.tolerance)
            #expect(readRequests(path) == reads)

            try source.seek(to: 0)
            #expect(source.position == 0)
            let start = try #require(try source.read(maxFrames: 64))
            expectTone(start, at: 0, tolerance: codec.tolerance)
            #expect(readRequests(path) == reads)
        }
    }

    /// Requests made for reads, which run to the end; the gap a seek skipped fills with a bounded one.
    private func readRequests(_ path: String) -> Int {
        RangeServer.requestedRanges(path).filter { $0.hasSuffix("-") }.count
    }

    @Test(arguments: allCodecs)
    func aFullyDownloadedFileSeeksWithoutAnotherRequest(_ codec: Codec) throws {
        let data = try encodedTone(codec)
        try withSource(data: data, container: codec.container) { source, cache, _ in
            var frames: Int64 = 0
            while let buffer = try source.read() { frames += Int64(buffer.frameLength) }
            #expect(frames == source.lengthInFrames)
            #expect(source.knownLengthInFrames == Int64(StreamDecoderTests.frameCount))
            #expect(cache.downloadedCount == Int64(data.count))
            let requests = cache.requestsMade

            let target = source.lengthInFrames * 4 / 5
            try source.seek(to: target)
            let buffer = try #require(try source.read(maxFrames: 64))
            expectTone(buffer, at: target, tolerance: codec.tolerance)
            #expect(cache.requestsMade == requests)
        }
    }

    @Test func alacKeepsItsNativeRangeSeek() throws {
        let data = try encodedTone(.alac)
        try withSource(data: data, container: "m4a", stallAfter: 48 * 1024) { source, cache, path in
            let target = source.lengthInFrames * 4 / 5
            try source.seek(to: target)
            #expect(source.position == target)
            let buffer = try #require(try source.read(maxFrames: 64))
            expectTone(buffer, at: target, tolerance: 1e-3)
            #expect(RangeServer.requestedOffsets(path).count >= 2)
            #expect(cache.downloadedCount < Int64(data.count))
        }
    }

    @Test func formatSniffingFindsFlacAndMP3WithoutAContainerHint() throws {
        for codec in [Codec.flacWithSeektable, .mp3] {
            let data = try encodedTone(codec)
            try withSource(data: data, container: nil, stallAfter: 48 * 1024) { source, _, _ in
                let target = source.lengthInFrames * 4 / 5
                try source.seek(to: target)
                let buffer = try #require(try source.read(maxFrames: 64))
                expectTone(buffer, at: target, tolerance: codec.tolerance)
            }
        }
    }

    @Test func aByteSliceJoinsItsHeaderAndSuffixAcrossOneRead() throws {
        let bytes = MemoryBytes([0, 1, 2, 3, 4, 5])
        let slice = SeekingByteSlice(source: bytes, prefix: [8, 9], start: 3, fileLength: 6)
        #expect(try slice.length() == 5)
        #expect(try seekingBytes(from: slice, offset: 1, count: 10) == [9, 3, 4, 5])
        #expect(try seekingBytes(from: slice, offset: 5, count: 4).isEmpty)
    }

    @Test func mp3MetadataAccountsForTheTagFrameAndGaplessTrim() throws {
        let data = try encodedTone(.mp3)
        let index = try #require(
            try MP3SeekIndex.parse(
                source: MemoryBytes([UInt8](data)), fileLength: Int64(data.count),
                playableLength: Int64(StreamDecoderTests.frameCount)
            ))
        #expect(index.audioStart == 1044)
        #expect(index.samplesPerFrame == 1152)
        #expect(index.encoderDelay == 576)
        #expect(index.encoderPadding == 1311)
        #expect(index.hasGaplessInfo)
        #expect(!index.isVariableBitRate)
    }

    @Test func adtsSyncDoesNotSelectTheMP3JumpPath() {
        #expect(!MP3SeekIndex.hasFrameHeader([0xff, 0xf1, 0x50, 0x80]))
        #expect(MP3SeekIndex.hasFrameHeader([0xff, 0xfb, 0xe0, 0x44]))
    }

    @Test(arguments: [false, true])
    func xingSeeksUseTheTOCOrByteProportion(_ removeTOC: Bool) throws {
        var bytes = [UInt8](try encodedTone(.mp3))
        bytes.replaceSubrange(36..<40, with: Array("Xing".utf8))
        if removeTOC {
            let tag = Array(bytes[156..<192])
            bytes[43] = 3
            bytes.replaceSubrange(52..<88, with: tag)
        }
        let source = MemoryBytes(bytes)
        let index = try #require(
            try MP3SeekIndex.parse(
                source: source, fileLength: Int64(bytes.count), playableLength: Int64(StreamDecoderTests.frameCount)
            ))
        let target = Int64(StreamDecoderTests.frameCount) * 4 / 5
        let jump = try index.jump(to: target, source: source)
        #expect(index.isVariableBitRate)
        #expect(index.encoderDelay == 576)
        #expect(jump.offset > 48 * 1024)
        #expect(jump.encodedSample <= target + index.encoderDelay - 2 * index.samplesPerFrame)
        #expect(abs(jump.offset - index.byteOffset(for: target)) < 8 * 1024)
    }

    @Test func id3v24FooterIsSkippedBeforeTheFirstMPEGFrame() throws {
        let audio = [UInt8](try encodedTone(.mp3))
        let tag: [UInt8] =
            [0x49, 0x44, 0x33, 4, 0, 0x10, 0, 0, 0, 12]
            + [UInt8](repeating: 0, count: 12)
            + [0x33, 0x44, 0x49, 4, 0, 0x10, 0, 0, 0, 12]
        let bytes = tag + audio
        let index = try #require(
            try MP3SeekIndex.parse(
                source: MemoryBytes(bytes), fileLength: Int64(bytes.count),
                playableLength: Int64(StreamDecoderTests.frameCount)
            ))
        #expect(index.audioStart == Int64(tag.count + 1044))
        #expect(index.encoderDelay == 576)
    }

    private func encodedTone(_ codec: Codec) throws -> Data {
        switch codec {
        case .flacWithSeektable:
            return try StreamDecoderTests.referenceFLAC()
        case .flacWithoutSeektable:
            return try StreamDecoderTests.encodedTone(.flac)
        case .alac:
            return try StreamDecoderTests.encodedTone(.alac)
        case .mp3:
            let fixture = URL(filePath: #filePath).deletingLastPathComponent()
                .appending(path: "Fixtures/tone-320.mp3")
            return try Data(contentsOf: fixture)
        }
    }

    private func withSource(
        data: Data, container: String?, stallAfter: Int? = nil,
        perform: (SeekableFileSource, StreamCache, String) throws -> Void
    ) throws {
        let path = "/Audio/seeking-\(UUID().uuidString)/stream"
        // The gap a seek skips would fill in the background; held here, it shows what the seek fetched.
        let url = RangeServer.register(data, path: path, stallAfter: stallAfter, holdsFills: stallAfter != nil)
        let cache = try StreamCache(url: url, configuration: RangeServer.configuration, jumpDistance: 16 * 1024)
        // Cancellation releases a blocking cache read if a regression tries to scan the gap.
        let deadline = Task.detached {
            try await Task.sleep(for: .seconds(10))
            cache.cancel()
        }
        defer {
            deadline.cancel()
            cache.cancel()
        }
        cache.start()
        let source = try SeekableFileSource(cache: cache, container: container)
        #expect(source.processingFormat.sampleRate == StreamDecoderTests.sampleRate)
        #expect(source.processingFormat.channelCount == 2)
        try perform(source, cache, path)
    }

    private func expectTone(_ buffer: AVAudioPCMBuffer, at frame: Int64, tolerance: Float) {
        #expect(buffer.frameLength >= 64)
        guard buffer.frameLength >= 64, let channels = buffer.floatChannelData else { return }
        for channel in 0..<2 {
            let worst =
                (0..<64).map {
                    abs(channels[channel][$0] - StreamDecoderTests.tone(frame: Int(frame) + $0, channel: channel))
                }.max() ?? 1
            #expect(worst < tolerance, "channel \(channel) differs by \(worst) at frame \(frame)")
        }
    }

    private func targetBytePosition(data: Data, codec: Codec, frame: Int64) throws -> Int64 {
        let bytes = [UInt8](data)
        let source = MemoryBytes(bytes)
        if codec == .mp3 {
            let index = try #require(
                try MP3SeekIndex.parse(
                    source: source, fileLength: Int64(bytes.count), playableLength: Int64(StreamDecoderTests.frameCount)
                ))
            return index.byteOffset(for: frame)
        }
        let index = try #require(try FLACSeekIndex.parse(source: source, fileLength: Int64(bytes.count)))
        var best: (sample: Int64, offset: Int64)?
        for offset in Int(index.audioStart)..<(bytes.count - 5) where bytes[offset] == 0xff {
            if let header = index.frameHeader(bytes, at: offset), header.sample <= frame,
                header.sample >= (best?.sample ?? -1)
            {
                best = (header.sample, Int64(offset))
            }
        }
        return try #require(best).offset
    }

    private final class MemoryBytes: ByteSource {
        let bytes: [UInt8]

        init(_ bytes: [UInt8]) { self.bytes = bytes }
        func length() throws -> Int64 { Int64(bytes.count) }

        func read(into buffer: UnsafeMutableRawPointer, offset: Int64, count: Int) throws -> Int {
            guard offset >= 0, count >= 0 else { throw SeekingFailure.invalidData }
            guard offset < Int64(bytes.count), count > 0 else { return 0 }
            let count = min(count, bytes.count - Int(offset))
            bytes.withUnsafeBytes {
                buffer.copyMemory(from: $0.baseAddress!.advanced(by: Int(offset)), byteCount: count)
            }
            return count
        }
    }
}
