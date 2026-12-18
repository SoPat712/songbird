import Foundation

typealias StemSeparation = @Sendable (StereoStem) async throws -> StemMix

struct StemStreamOutput: Sendable {
    let offset: Int
    let mix: StemMix
    let timing: StemSegmentTiming

    var end: Int { offset + mix.vocals.left.count }
}

enum StemStreamError: Error {
    case noncontiguousInput
    case invalidOutput
}

/// A bounded, in-memory Demucs grid. All sample coordinates are relative to its first graph frame.
actor StemStream {
    let origin: Int
    private let rate: Double
    private let separate: StemSeparation
    private let downsample: StemResampler
    private let upsample: StemResampler
    private let weights = StemSegmentPlan.triangleWeights()
    private var input = StereoStem(left: [], right: [])
    private var inputOrigin = 0
    private var inputEnd = 0
    private var ended = false
    private var segmentIndex = 0
    private var accumulator = StemStreamAccumulator()
    /// Two channels per source; empty until the first segment says whether the model separates four or six.
    private var finalized: [[Float]] = []
    private var finalizedOrigin = 0
    private var finalizedEnd = 0
    private var emittedEnd = 0

    init(sampleRate: Double, origin: Int = 0, separate: @escaping StemSeparation) {
        precondition(sampleRate.isFinite && sampleRate > 0)
        rate = sampleRate
        self.origin = origin
        self.separate = separate
        downsample = StemResampler(inputRate: sampleRate, outputRate: 44_100)
        upsample = StemResampler(inputRate: 44_100, outputRate: sampleRate)
    }

    /// Appends exact deck PCM. EOF is explicit so a short final segment is never padded prematurely.
    func append(_ samples: StereoStem, at frame: Int, endOfInput: Bool = false) async throws -> [StemStreamOutput] {
        try Task.checkCancellation()
        guard !ended, frame == origin + inputEnd else { throw StemStreamError.noncontiguousInput }
        guard samples.left.count == samples.right.count else { throw StemSeparationError.channelLengthMismatch }
        input.left.append(contentsOf: samples.left)
        input.right.append(contentsOf: samples.right)
        inputEnd += samples.left.count
        ended = endOfInput
        return try await process()
    }

    private func process() async throws -> [StemStreamOutput] {
        var result: [StemStreamOutput] = []
        let modelEnd = Int((Double(inputEnd) * 44_100 / rate).rounded(.up))
        while true {
            try Task.checkCancellation()
            let offset = segmentIndex * StemSegmentPlan.stride
            guard !ended || offset < modelEnd else { break }
            let requiredEnd =
                Int((Double(offset + StemSegmentPlan.segmentLength - 1) * rate / 44_100).rounded(.down))
                + downsample.inputRadius + 1
            guard ended || inputEnd >= requiredEnd else { break }
            let length = ended ? min(StemSegmentPlan.segmentLength, modelEnd - offset) : StemSegmentPlan.segmentLength
            let start = ContinuousClock.now
            let real = downsample.resample(input, inputOrigin: inputOrigin, outputRange: offset..<(offset + length))
            var segment = real
            if length < StemSegmentPlan.segmentLength {
                segment.left.append(contentsOf: repeatElement(0, count: StemSegmentPlan.segmentLength - length))
                segment.right.append(contentsOf: repeatElement(0, count: StemSegmentPlan.segmentLength - length))
            }
            let separated = try await separate(segment)
            try Task.checkCancellation()
            try accumulator.add(separated, length: length, weights: weights)
            // The next segment starts at this boundary and can never change samples before it.
            let boundary = min(offset + StemSegmentPlan.stride, ended ? modelEnd : offset + StemSegmentPlan.stride)
            let completed = accumulator.finalize(count: boundary - offset)
            // Four or six sources, known from the first separated segment.
            if finalized.isEmpty { finalized = Array(repeating: [], count: completed.count) }
            for channel in completed.indices { finalized[channel].append(contentsOf: completed[channel]) }
            finalizedEnd = boundary
            let isLast = ended && boundary == modelEnd
            let safeModelEnd = max(0, finalizedEnd - (rate == 44_100 || isLast ? 0 : upsample.inputRadius + 1))
            let graphEnd = isLast ? inputEnd : Int((Double(safeModelEnd) * rate / 44_100).rounded(.down))
            let stems = (0..<(finalized.count / 2)).map { stem in
                upsample.resample(
                    StereoStem(left: finalized[2 * stem], right: finalized[2 * stem + 1]),
                    inputOrigin: finalizedOrigin, outputRange: emittedEnd..<max(emittedEnd, graphEnd)
                )
            }
            let elapsed = start.duration(to: .now).components
            let timing = StemSegmentTiming(
                segmentIndex: segmentIndex,
                seconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            )
            result.append(
                StemStreamOutput(
                    offset: origin + emittedEnd,
                    mix: StemMix(sources: stems), timing: timing
                ))
            emittedEnd = graphEnd
            segmentIndex += 1
            trimHistory(nextSegment: segmentIndex * StemSegmentPlan.stride)
        }
        return result
    }

    private func trimHistory(nextSegment: Int) {
        let keepInput = max(0, Int((Double(nextSegment) * rate / 44_100).rounded(.down)) - downsample.inputRadius)
        let discardInput = min(input.left.count, max(0, keepInput - inputOrigin))
        input.left.removeFirst(discardInput)
        input.right.removeFirst(discardInput)
        inputOrigin += discardInput
        let keepOutput = max(0, Int((Double(emittedEnd) * 44_100 / rate).rounded(.down)) - upsample.inputRadius)
        let discardOutput = min(finalized.first?.count ?? 0, max(0, keepOutput - finalizedOrigin))
        for channel in finalized.indices { finalized[channel].removeFirst(discardOutput) }
        finalizedOrigin += discardOutput
    }
}

private struct StemStreamAccumulator {
    /// Two channels per source; empty until the first segment says whether the model separates four or six.
    private var channels: [[Float]] = []
    private var sums: [Float] = []

    mutating func add(_ mix: StemMix, length: Int, weights: [Float]) throws {
        let sources = mix.sources.flatMap { [$0.left, $0.right] }
        guard sources.allSatisfy({ $0.count == StemSegmentPlan.segmentLength }) else {
            throw StemStreamError.invalidOutput
        }
        if channels.isEmpty { channels = Array(repeating: [], count: sources.count) }
        guard channels.count == sources.count else { throw StemStreamError.invalidOutput }
        if sums.count < length {
            for channel in channels.indices {
                channels[channel].append(contentsOf: repeatElement(0, count: length - sums.count))
            }
            sums.append(contentsOf: repeatElement(0, count: length - sums.count))
        }
        for sample in 0..<length { sums[sample] += weights[sample] }
        for channel in channels.indices {
            for sample in 0..<length {
                let value = sources[channel][sample]
                guard value.isFinite else { throw StemStreamError.invalidOutput }
                channels[channel][sample] += value * weights[sample]
            }
        }
    }

    mutating func finalize(count: Int) -> [[Float]] {
        let result = channels.map { source in (0..<count).map { source[$0] / sums[$0] } }
        for channel in channels.indices { channels[channel].removeFirst(count) }
        sums.removeFirst(count)
        return result
    }
}
