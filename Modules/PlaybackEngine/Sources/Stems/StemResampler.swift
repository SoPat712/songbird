import Accelerate
import Foundation

struct StemResampler: Sendable {
    static let radius = 64

    private static let phaseCount = 2_048

    let inputRadius: Int
    private let tapCount: Int
    private let sourceStep: Double
    private let isIdentity: Bool
    private let kernels: [Float]

    init(inputRate: Double, outputRate: Double) {
        precondition(inputRate.isFinite && inputRate > 0)
        precondition(outputRate.isFinite && outputRate > 0)
        sourceStep = inputRate / outputRate
        isIdentity = inputRate == outputRate
        // Keep the transition band equally sharp when a high-rate route is downsampled.
        inputRadius = isIdentity ? 0 : Int((Double(Self.radius) * max(1, sourceStep)).rounded(.up))
        tapCount = inputRadius * 2
        kernels = isIdentity ? [] : Self.makeKernels(cutoff: min(1, outputRate / inputRate) * 0.94, radius: inputRadius)
    }

    func resample(_ input: StereoStem, inputOrigin: Int = 0, outputRange: Range<Int>) -> StereoStem {
        precondition(input.left.count == input.right.count)
        if isIdentity, inputOrigin == outputRange.lowerBound, input.left.count == outputRange.count {
            return input
        }

        var left = [Float](repeating: 0, count: outputRange.count)
        var right = [Float](repeating: 0, count: outputRange.count)
        guard !outputRange.isEmpty, !input.left.isEmpty else {
            return StereoStem(left: left, right: right)
        }

        if isIdentity {
            for (offset, index) in outputRange.enumerated() {
                let (source, overflow) = index.subtractingReportingOverflow(inputOrigin)
                if !overflow, input.left.indices.contains(source) {
                    left[offset] = input.left[source]
                    right[offset] = input.right[source]
                }
            }
            return StereoStem(left: left, right: right)
        }

        input.left.withUnsafeBufferPointer { leftInput in
            input.right.withUnsafeBufferPointer { rightInput in
                kernels.withUnsafeBufferPointer { coefficients in
                    left.withUnsafeMutableBufferPointer { leftOutput in
                        right.withUnsafeMutableBufferPointer { rightOutput in
                            for (offset, index) in outputRange.enumerated() {
                                // Each position uses the global clock, so separately processed windows share a phase.
                                let position = index == 0 ? 0 : Double(index) * sourceStep
                                guard position.isFinite else { continue }
                                let center = position.rounded(.down)
                                let localCenter = center - Double(inputOrigin)
                                guard localCenter >= -Double(inputRadius),
                                    localCenter < Double(input.left.count) + Double(inputRadius)
                                else { continue }

                                let first = Int(localCenter) - inputRadius + 1
                                let start = max(0, first)
                                let end = min(input.left.count, first + tapCount)
                                guard start < end else { continue }

                                let phase = Int(((position - center) * Double(Self.phaseCount)).rounded())
                                let kernel = coefficients.baseAddress!.advanced(by: phase * tapCount + start - first)
                                let count = vDSP_Length(end - start)
                                var leftSample: Float = 0
                                var rightSample: Float = 0
                                vDSP_dotpr(leftInput.baseAddress!.advanced(by: start), 1, kernel, 1, &leftSample, count)
                                vDSP_dotpr(
                                    rightInput.baseAddress!.advanced(by: start), 1, kernel, 1, &rightSample, count)
                                leftOutput[offset] = leftSample
                                rightOutput[offset] = rightSample
                            }
                        }
                    }
                }
            }
        }
        return StereoStem(left: left, right: right)
    }

    private static func makeKernels(cutoff: Double, radius: Int) -> [Float] {
        let tapCount = radius * 2
        var result = [Float](repeating: 0, count: (phaseCount + 1) * tapCount)
        for phase in 0...phaseCount {
            let fraction = Double(phase) / Double(phaseCount)
            let offset = phase * tapCount
            var sum: Double = 0
            for tap in 0..<tapCount {
                let distance = Double(tap - radius + 1) - fraction
                let angle = Double.pi * distance / Double(radius)
                let window = 0.42 + 0.5 * cos(angle) + 0.08 * cos(2 * angle)
                let argument = Double.pi * cutoff * distance
                let sinc = argument == 0 ? 1 : sin(argument) / argument
                // DC normalization cancels the cutoff scale without underflow at very small rate ratios.
                let coefficient = sinc * window
                result[offset + tap] = Float(coefficient)
                sum += coefficient
            }
            // Give every fractional phase the same DC gain before zero padding.
            let scale = Float(1 / sum)
            for tap in 0..<tapCount {
                result[offset + tap] *= scale
            }
        }
        return result
    }
}
