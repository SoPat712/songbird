import AVFAudio
import Foundation
import Testing

@testable import PlaybackEngine

/// Core Audio gives up at the first FLAC frame it can't decode and reports the end of the file. The song has to go
/// on where its audio is good again.
@Suite(.patientLimit)
struct DamagedFileTests {
    private static let rate = 44_100.0
    private static let frameCount = 44_100 * 12
    private static let flac = Result { try encoded() }

    /// Core Audio drops a bad frame by itself or stops at it, depending on where the bytes are wrong.
    @Test(arguments: [1, 12])
    func wrongBytesCostTheirFramesNotTheRestOfTheSong(count: Int) throws {
        var data = try Self.flac.get()
        for index in 1...count { data[data.count * index / (count + 1)] ^= 0x55 }
        try withSource(data, container: "flac") { source in
            let audio = try readAll(source)
            #expect(audio.count <= Self.frameCount && audio.count >= Self.frameCount - count * 2 * 4_608)
            // The song still ends with its own last half second, once.
            let last = (Self.frameCount - 22_050..<Self.frameCount).map(Self.sample)
            #expect(zip(audio.suffix(22_050), last).allSatisfy { abs($0 - $1) < 1e-4 })
        }
    }

    @Test func aHoleShorterThanASecondIsSilence() throws {
        let data = try Self.damaged(Self.flac.get(), from: 0.5, to: 0.55)
        try withSource(data, container: "flac") { source in
            let audio = try readAll(source)
            #expect(audio.count == Self.frameCount)
            let wrong = differing(audio, from: 0)
            #expect(wrong.count > Int(Self.rate / 4) && wrong.count < Int(Self.rate))
            #expect(wrong.allSatisfy { audio[$0] == 0 })
        }
    }

    @Test(arguments: [false, true])
    func aLongHoleIsReportedWithWhereTheAudioGoesOn(random: Bool) throws {
        let data = try Self.damaged(Self.flac.get(), from: 0.4, to: 0.7, random: random)
        try withSource(data, container: "flac") { source in
            var played: [Float] = []
            var gap: UnreadableAudio?
            do { while let buffer = try source.read(maxFrames: 8_192) { played += samples(buffer) } } catch {
                gap = error as? UnreadableAudio
            }
            let hole = try #require(gap)
            #expect(differing(played, from: 0).isEmpty)
            #expect(abs(hole.start - 0.4 * 12) < 0.4)
            #expect(abs(hole.end - 0.7 * 12) < 0.4)
            #expect(played.count == Int((hole.start * Self.rate).rounded()))
            // Asked again it says the same, and a seek there plays the rest exactly.
            #expect(throws: hole) { try source.read(maxFrames: 8_192) }
            let start = Int((hole.end * Self.rate).rounded())
            try source.seek(to: Int64(start))
            let rest = try readAll(source)
            #expect(rest.count == Self.frameCount - start)
            #expect(differing(rest, from: start).isEmpty)
        }
    }

    @Test func seekingInsideAndPastAHoleWorks() throws {
        let data = try Self.damaged(Self.flac.get(), from: 0.4, to: 0.7)
        try withSource(data, container: "flac") { source in
            // Straight past the damage, before anything met it.
            let after = Self.frameCount * 8 / 10
            try source.seek(to: Int64(after))
            #expect(differing(samples(try #require(try source.read(maxFrames: 4_096))), from: after).isEmpty)
            // Into it.
            try source.seek(to: Int64(Self.frameCount / 2))
            #expect(throws: UnreadableAudio.self) { try source.read(maxFrames: 4_096) }
            // And back before it.
            try source.seek(to: 44_100)
            #expect(differing(samples(try #require(try source.read(maxFrames: 4_096))), from: 44_100).isEmpty)
        }
    }

    @Test func aFileWithNothingMoreToReadFailsInsteadOfEnding() throws {
        let data = try Self.damaged(Self.flac.get(), from: 0.5, to: 1)
        try withSource(data, container: "flac") { source in
            #expect(throws: StreamDecoder.Failure.self) { try readAll(source) }
        }
    }

    @Test func damageInTheLastSecondEndsTheSong() throws {
        let data = try Self.damaged(Self.flac.get(), from: 0.95, to: 1)
        try withSource(data, container: "flac") { source in
            let audio = try readAll(source)
            #expect(audio.count < Self.frameCount && audio.count > Self.frameCount * 9 / 10)
        }
    }

    @Test func aFileCutOffHalfWayFailsInsteadOfEnding() throws {
        let data = try Self.flac.get()
        try withSource(data.prefix(data.count / 2), container: "flac") { source in
            #expect(throws: StreamDecoder.Failure.self) { try readAll(source) }
        }
    }

    // MARK: - Helpers

    private func readAll(_ source: SeekableFileSource) throws -> [Float] {
        var result: [Float] = []
        while let buffer = try source.read(maxFrames: 8_192) { result += samples(buffer) }
        return result
    }

    private func samples(_ buffer: AVAudioPCMBuffer) -> [Float] {
        Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)))
    }

    private func differing(_ audio: [Float], from start: Int) -> [Int] {
        audio.indices.filter { abs(audio[$0] - Self.sample(start + $0)) > 1e-4 }
    }

    private func withSource(_ data: Data, container: String, perform: (SeekableFileSource) throws -> Void) throws {
        let url = RangeServer.register(data, path: "/Audio/damaged-\(UUID().uuidString)/stream")
        let cache = try StreamCache(url: url, configuration: RangeServer.configuration)
        defer { cache.cancel() }
        cache.start()
        try perform(SeekableFileSource(cache: cache, container: container))
    }

    /// Bytes overwritten between two fractions of the file.
    private static func damaged(_ data: Data, from: Double, to: Double, random: Bool = false) -> Data {
        var data = data
        var generator = SystemRandomNumberGenerator()
        for index in Int(Double(data.count) * from)..<Int(Double(data.count) * to) {
            data[index] = random ? UInt8.random(in: 0...255, using: &generator) : 0
        }
        return data
    }

    /// Never silent for longer than a sample, so silence in its place shows, and even enough that a byte's place in
    /// the file tells its time.
    private static func sample(_ frame: Int) -> Float {
        var value = UInt32(truncatingIfNeeded: frame) &* 0x9e37_79b9
        value = (value ^ (value >> 15)) &* 0x846c_a68b
        value ^= value >> 16
        return Float(Int(value % 16_000) + 4_000) / 32_768
    }

    private static func encoded() throws -> Data {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "damaged-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(
            forWriting: url, settings: StreamDecoderTests.Codec.flac.settings, commonFormat: .pcmFormatFloat32,
            interleaved: false)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frameCount)))
        buffer.frameLength = AVAudioFrameCount(frameCount)
        for channel in 0..<Int(file.processingFormat.channelCount) {
            for frame in 0..<frameCount { buffer.floatChannelData?[channel][frame] = sample(frame) }
        }
        try file.write(from: buffer)
        file.close()
        return try Data(contentsOf: url)
    }
}
