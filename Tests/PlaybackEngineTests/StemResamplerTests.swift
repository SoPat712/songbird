import Foundation
import Testing

@testable import PlaybackEngine

struct StemResamplerTests {
    @Test func identityPreservesSampleBits() {
        let samples = [Float(0), -Float.zero, 0.125, -0.75, Float(bitPattern: 0x7FC0_0123)]
        let input = StereoStem(left: samples, right: Array(samples.reversed()))
        let output = StemResampler(inputRate: 44_100, outputRate: 44_100)
            .resample(input, inputOrigin: 71, outputRange: 71..<76)

        #expect(output.left.map(\.bitPattern) == input.left.map(\.bitPattern))
        #expect(output.right.map(\.bitPattern) == input.right.map(\.bitPattern))
    }

    @Test func identityUsesGlobalIndicesAndZeroPadding() {
        let input = StereoStem(left: [1, 2, 3], right: [-1, -2, -3])
        let output = StemResampler(inputRate: 48_000, outputRate: 48_000)
            .resample(input, inputOrigin: -1, outputRange: -3..<4)

        #expect(output.left == [0, 0, 1, 2, 3, 0, 0])
        #expect(output.right == [0, 0, -1, -2, -3, 0, 0])
    }

    @Test func emptyAndOutOfBoundsInputsProduceRequestedSilence() {
        let resampler = StemResampler(inputRate: 48_000, outputRate: 44_100)
        let empty = resampler.resample(StereoStem(left: [], right: []), outputRange: 100..<107)
        #expect(empty.left == [Float](repeating: 0, count: 7))
        #expect(empty.right == empty.left)

        let input = StereoStem(left: [1], right: [-1])
        let noOutput = resampler.resample(input, outputRange: 10..<10)
        #expect(noOutput.left.isEmpty)
        #expect(noOutput.right.isEmpty)

        let outside = resampler.resample(input, outputRange: 1_000..<1_007)
        #expect(outside.left == empty.left)
        #expect(outside.right == empty.left)
    }

    @Test func arbitraryRatesPreserveInteriorDCAndChannelSeparation() {
        let resampler = StemResampler(inputRate: 37_913, outputRate: 52_007)
        let input = StereoStem(
            left: [Float](repeating: 0.75, count: 2_048),
            right: [Float](repeating: -0.25, count: 2_048)
        )
        let output = resampler.resample(input, outputRange: 200..<2_000)
        #expect(output.left.allSatisfy { abs($0 - 0.75) < 1e-6 })
        #expect(output.right.allSatisfy { abs($0 + 0.25) < 1e-6 })
    }

    @Test func independentlyResampledWindowsKeepGlobalPhase() {
        let inputRate = 48_000.0
        let outputRate = 44_100.0
        let input = music(count: 8_192, sampleRate: inputRate)
        let resampler = StemResampler(inputRate: inputRate, outputRate: outputRate)
        let whole = resampler.resample(input, outputRange: 0..<7_526)
        let boundaries = [0, 137, 409, 1_201, 3_002, 5_543, 7_526]

        for (lower, upper) in zip(boundaries, boundaries.dropFirst()) {
            let range = lower..<upper
            let origin = max(0, Int(floor(Double(lower) * inputRate / outputRate)) - resampler.inputRadius)
            let end = min(
                input.left.count, Int(ceil(Double(upper - 1) * inputRate / outputRate)) + resampler.inputRadius + 1)
            let window = StereoStem(left: Array(input.left[origin..<end]), right: Array(input.right[origin..<end]))
            let output = resampler.resample(window, inputOrigin: origin, outputRange: range)
            #expect(zip(output.left, whole.left[range]).allSatisfy { abs($0 - $1) < 1e-6 })
            #expect(zip(output.right, whole.right[range]).allSatisfy { abs($0 - $1) < 1e-6 })
        }
    }

    @Test(arguments: [48_000.0, 96_000.0, 192_000.0])
    func roundTripHasLowResidualAndZeroLag(sampleRate: Double) {
        let input = music(count: Int(sampleRate), sampleRate: sampleRate)
        let downsample = StemResampler(inputRate: sampleRate, outputRate: 44_100)
        let upsample = StemResampler(inputRate: 44_100, outputRate: sampleRate)
        let downsampled = downsample.resample(input, outputRange: 0..<44_100)
        let restored = upsample.resample(downsampled, outputRange: 0..<input.left.count)
        let padding =
            4 * max(downsample.inputRadius, Int((Double(upsample.inputRadius) * sampleRate / 44_100).rounded(.up)))
        let interior = padding..<(input.left.count - padding)

        for (reference, result) in [(input.left, restored.left), (input.right, restored.right)] {
            var signalPower = 0.0
            var residualPower = 0.0
            for index in interior {
                let sample = Double(reference[index])
                let error = Double(result[index]) - sample
                signalPower += sample * sample
                residualPower += error * error
            }
            #expect(10 * log10(residualPower / signalPower) < -50)

            let correlations = (-2...2).map { lag in
                interior.reduce(0.0) { $0 + Double(reference[$1]) * Double(result[$1 + lag]) }
            }
            #expect(correlations[2] == correlations.max())
        }
    }

    private func music(count: Int, sampleRate: Double) -> StereoStem {
        let frequencies = [30.0, 91, 220, 997, 3_001, 6_173, 10_481, 13_729, 16_000]
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let time = Double(index) / sampleRate
            var leftSample = 0.0
            var rightSample = 0.0
            for (tone, frequency) in frequencies.enumerated() {
                let amplitude = 0.08 * (1 + 0.2 * sin(2 * Double.pi * 3 * time + Double(tone)))
                let phase = 2 * Double.pi * frequency * time
                leftSample += amplitude * sin(phase + 0.31 * Double(tone))
                rightSample += amplitude * cos(phase - 0.47 * Double(tone))
            }
            left[index] = Float(leftSample)
            right[index] = Float(rightSample)
        }
        return StereoStem(left: left, right: right)
    }
}
