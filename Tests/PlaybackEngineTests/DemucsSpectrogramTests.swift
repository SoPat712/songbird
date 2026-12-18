import Foundation
import Testing

@testable import PlaybackEngine

struct DemucsSpectrogramTests {
    @Test func forwardMatchesPyTorchFixture() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/demucs-stft-fixture.json")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.nfft == DemucsSpectrogram.fftLength)
        #expect(fixture.hop == DemucsSpectrogram.hopLength)
        let left = fixtureSignal(count: fixture.samples, channel: 0)
        let right = fixtureSignal(count: fixture.samples, channel: 1)
        let transform = try DemucsSpectrogram()
        let spectrum = try transform.forward(left: left, right: right)
        #expect(spectrum.count == 4 * fixture.bins * fixture.frames)
        #expect(!fixture.points.isEmpty)
        for point in fixture.points {
            try #require(point.count == 4)
            let channel = Int(point[0])
            let bin = Int(point[1])
            let frame = Int(point[2])
            let index = (channel * fixture.bins + bin) * fixture.frames + frame
            #expect(abs(spectrum[index] - Float(point[3])) <= 1e-4, "channel \(channel), bin \(bin), frame \(frame)")
        }
    }

    @Test func roundTripPreservesTheInterior() throws {
        let length = 100_000
        let left = smoothSignal(count: length, channel: 0)
        let right = smoothSignal(count: length, channel: 1)
        let transform = try DemucsSpectrogram()
        let spectrum = try transform.forward(left: left, right: right)
        let restored = try transform.inverse(spectrum, length: length)
        #expect(restored.left.count == length)
        #expect(restored.right.count == length)
        var maximumError: Float = 0
        for index in 2_048..<(length - 2_048) {
            maximumError = max(maximumError, abs(restored.left[index] - left[index]))
            maximumError = max(maximumError, abs(restored.right[index] - right[index]))
        }
        #expect(maximumError < 1e-4)
    }

    @Test func aSingleSampleIsZeroPaddedBeforeReflection() throws {
        let transform = try DemucsSpectrogram()
        let spectrum = try transform.forward(left: [1], right: [-1])
        #expect(spectrum.count == 4 * 2_048)
        let phase = Float(2 * Double.pi / 4_096)
        let amplitude = (0.5 - 0.5 * cosf(1_536 * phase)) / 64
        for bin in 0..<2_048 {
            let angle = -2 * Double.pi * Double(bin) * 1_536 / 4_096
            let real = amplitude * Float(cos(angle))
            let imaginary = amplitude * Float(sin(angle))
            #expect(abs(spectrum[bin] - real) < 1e-5)
            #expect(abs(spectrum[2_048 + bin] - imaginary) < 1e-5)
            #expect(abs(spectrum[4_096 + bin] + real) < 1e-5)
            #expect(abs(spectrum[6_144 + bin] + imaginary) < 1e-5)
        }
    }

    @Test func buffersCanBeReusedForDifferentLengths() throws {
        let transform = try DemucsSpectrogram()
        for length in [10_000, 1, 0, 5_001] {
            let signal = smoothSignal(count: length, channel: 0)
            let spectrum = try transform.forward(left: signal, right: signal)
            let restored = try transform.inverse(spectrum, length: length)
            #expect(restored.left.count == length)
            #expect(restored.left.allSatisfy { $0.isFinite })
            #expect(restored.left == restored.right)
        }
    }

    private struct Fixture: Decodable {
        let samples: Int
        let nfft: Int
        let hop: Int
        let frames: Int
        let bins: Int
        let points: [[Double]]
    }

    private func fixtureSignal(count: Int, channel: Int) -> [Float] {
        // The fixture was evaluated in float32, including time and each trigonometric argument.
        (0..<count).map { index in
            let time = Float(index) / 44_100
            let first = 0.5 * sinf(Float(2 * Double.pi * 440) * time)
            let second = 0.25 * sinf(Float(2 * Double.pi * 1_234.5) * time + Float(channel))
            let third = 0.05 * sinf(Float(2 * Double.pi * 9_876) * time + Float(2 * channel))
            return first + second + third
        }
    }

    private func smoothSignal(count: Int, channel: Int) -> [Float] {
        (0..<count).map { index in
            let phase = 2 * Double.pi * Double(index) / 44_100
            return Float(0.3 * sin(440 * phase + Double(channel)) + 0.1 * sin(1_234.5 * phase))
        }
    }
}
