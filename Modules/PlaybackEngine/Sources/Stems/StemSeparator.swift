import CoreML
import Foundation

/// Runs the Demucs core away from the main actor, serializing access to its reusable model and FFT buffers.
public actor StemSeparator {
    private var buffers: StemModelBuffers?

    /// Loads a compiled `.mlmodelc`; GPU and CPU are the default because the Neural Engine changes this model's output.
    public init(compiledModelURL: URL, computeUnits: MLComputeUnits = .cpuAndGPU) async throws {
        try await prepare(compiledModelURL: compiledModelURL, computeUnits: computeUnits)
    }

    /// Separates raw 44.1 kHz stereo samples with Demucs's unshifted overlap scheme.
    /// Hooks run on this actor after each segment; progress supplies completed and total segment counts.
    /// Cancellation is checked between segments. No audio is rendered or played.
    public func separate(
        left: [Float], right: [Float],
        progress: (@Sendable (Int, Int) -> Void)? = nil,
        timing: (@Sendable (StemSegmentTiming) -> Void)? = nil
    ) async throws -> StemMix {
        guard left.count == right.count else { throw StemSeparationError.channelLengthMismatch }
        try Task.checkCancellation()
        let buffers = try loadedBuffers()
        let plan = StemSegmentPlan(length: left.count)
        let output = StemAccumulator(length: left.count, sources: buffers.sourceCount)
        var weightSums = [Float](repeating: 0, count: left.count)
        for (index, chunk) in plan.chunks.enumerated() {
            try Task.checkCancellation()
            let start = ContinuousClock.now
            try autoreleasepool {
                let prediction = try buffers.predict(left: left, right: right, chunk: chunk)
                buffers.accumulate(prediction, chunk: chunk, into: output, weighted: true)
                for sample in 0..<chunk.length {
                    weightSums[chunk.offset + sample] += buffers.weights[sample]
                }
            }
            timing?(StemSegmentTiming(segmentIndex: index, seconds: Self.seconds(since: start)))
            progress?(index + 1, plan.chunks.count)
        }
        try Task.checkCancellation()
        output.normalize(by: weightSums)
        return output.mix()
    }

    /// Processes exactly one full model segment, without overlapping tail chunks, for timing and diagnostics.
    /// The timing hook includes both transforms and the time-branch addition.
    public func separateSegment(
        left: [Float], right: [Float], timing: (@Sendable (StemSegmentTiming) -> Void)? = nil
    ) throws -> StemMix {
        guard left.count == right.count else { throw StemSeparationError.channelLengthMismatch }
        guard left.count == StemSegmentPlan.segmentLength else { throw StemSeparationError.invalidSegmentLength }
        try Task.checkCancellation()
        let buffers = try loadedBuffers()
        let start = ContinuousClock.now
        let output = StemAccumulator(length: left.count, sources: buffers.sourceCount)
        let chunk = StemSegmentPlan.Chunk(offset: 0, length: left.count)
        try autoreleasepool {
            let prediction = try buffers.predict(left: left, right: right, chunk: chunk)
            buffers.accumulate(prediction, chunk: chunk, into: output, weighted: false)
        }
        try Task.checkCancellation()
        timing?(StemSegmentTiming(segmentIndex: 0, seconds: Self.seconds(since: start)))
        return output.mix()
    }

    /// How many sources the loaded model separates: four, or six for htdemucs_6s.
    public var sourceCount: Int { buffers?.sourceCount ?? 4 }

    private func prepare(compiledModelURL: URL, computeUnits: MLComputeUnits) throws {
        try Task.checkCancellation()
        buffers = try StemModelBuffers(compiledModelURL: compiledModelURL, computeUnits: computeUnits)
    }

    private func loadedBuffers() throws -> StemModelBuffers {
        guard let buffers else { throw StemSeparationError.invalidModelFeature("loaded model") }
        return buffers
    }

    private static func seconds(since start: ContinuousClock.Instant) -> TimeInterval {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
    }
}

// All instances and their mutable storage stay inside the owning StemSeparator actor.
private final class StemModelBuffers {
    private static let frames = 336
    private static let mixShape = [1, 2, StemSegmentPlan.segmentLength]
    private static let magnitudeShape = [1, 4, DemucsSpectrogram.binCount, frames]
    /// Four sources (htdemucs) or six (htdemucs_6s), read from the model.
    let sourceCount: Int
    private let spectralShape: [Int]
    private let waveformShape: [Int]

    private let model: MLModel
    private let transform: DemucsSpectrogram
    private let mix: MLMultiArray
    private let magnitude: MLMultiArray
    private let features: MLDictionaryFeatureProvider
    private let options: MLPredictionOptions
    private let mixStrides: [Int]
    private let magnitudeLayout: StemSpectralLayout
    private var segmentLeft = [Float](repeating: 0, count: StemSegmentPlan.segmentLength)
    private var segmentRight = [Float](repeating: 0, count: StemSegmentPlan.segmentLength)
    private var inverseLeft = [Float](repeating: 0, count: StemSegmentPlan.segmentLength)
    private var inverseRight = [Float](repeating: 0, count: StemSegmentPlan.segmentLength)
    let weights = StemSegmentPlan.triangleWeights()

    init(compiledModelURL: URL, computeUnits: MLComputeUnits) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        let model = try MLModel(contentsOf: compiledModelURL, configuration: configuration)
        for (name, shape) in [("mix", Self.mixShape), ("mag", Self.magnitudeShape)] {
            try Self.validate(model.modelDescription.inputDescriptionsByName[name], name: name, shape: shape)
        }
        let waveDimensions = model.modelDescription.outputDescriptionsByName["wave"]?.multiArrayConstraint?.shape ?? []
        let sources = waveDimensions.count > 1 ? waveDimensions[1].intValue : 4
        guard sources == 4 || sources == 6 else { throw StemSeparationError.invalidModelFeature("wave") }
        let spectralShape = [1, sources, 4, DemucsSpectrogram.binCount, Self.frames]
        let waveformShape = [1, sources, 2, StemSegmentPlan.segmentLength]
        for (name, shape) in [("spec", spectralShape), ("wave", waveformShape)] {
            try Self.validate(model.modelDescription.outputDescriptionsByName[name], name: name, shape: shape)
        }
        let transform = try DemucsSpectrogram()
        let mix = try MLMultiArray(shape: Self.mixShape.map { NSNumber(value: $0) }, dataType: .float32)
        let magnitude = try MLMultiArray(shape: Self.magnitudeShape.map { NSNumber(value: $0) }, dataType: .float32)
        let strides = magnitude.strides.map(\.intValue)
        let features = try MLDictionaryFeatureProvider(dictionary: [
            "mix": MLFeatureValue(multiArray: mix), "mag": MLFeatureValue(multiArray: magnitude),
        ])
        let options = MLPredictionOptions()
        options.outputBackings = [
            "spec": try MLMultiArray(shape: spectralShape.map { NSNumber(value: $0) }, dataType: .float32),
            "wave": try MLMultiArray(shape: waveformShape.map { NSNumber(value: $0) }, dataType: .float32),
        ]
        sourceCount = sources
        self.spectralShape = spectralShape
        self.waveformShape = waveformShape
        self.model = model
        self.transform = transform
        self.mix = mix
        self.magnitude = magnitude
        self.features = features
        self.options = options
        mixStrides = mix.strides.map(\.intValue)
        magnitudeLayout = StemSpectralLayout(channelStride: strides[1], binStride: strides[2], frameStride: strides[3])
    }

    struct Prediction {
        let spectrum: MLMultiArray
        let waveform: MLMultiArray
    }

    func predict(left: [Float], right: [Float], chunk: StemSegmentPlan.Chunk) throws -> Prediction {
        let mixPointer = mix.dataPointer.assumingMemoryBound(to: Float.self)
        for index in 0..<StemSegmentPlan.segmentLength {
            let l = index < chunk.length ? left[chunk.offset + index] : 0
            let r = index < chunk.length ? right[chunk.offset + index] : 0
            segmentLeft[index] = l
            segmentRight[index] = r
            mixPointer[index * mixStrides[2]] = l
            mixPointer[mixStrides[1] + index * mixStrides[2]] = r
        }
        segmentLeft.withUnsafeBufferPointer { left in
            segmentRight.withUnsafeBufferPointer { right in
                transform.forward(
                    left: left, right: right, into: magnitude.dataPointer.assumingMemoryBound(to: Float.self),
                    layout: magnitudeLayout
                )
            }
        }
        // A synchronous prediction keeps the actor's reusable inputs exclusive until inference finishes.
        let result = try model.prediction(from: features, options: options)
        guard let spectrum = result.featureValue(for: "spec")?.multiArrayValue,
            let waveform = result.featureValue(for: "wave")?.multiArrayValue
        else {
            throw StemSeparationError.invalidModelFeature("output")
        }
        try Self.validate(spectrum, name: "spec", shape: spectralShape)
        try Self.validate(waveform, name: "wave", shape: waveformShape)
        return Prediction(spectrum: spectrum, waveform: waveform)
    }

    func accumulate(
        _ prediction: Prediction, chunk: StemSegmentPlan.Chunk, into output: StemAccumulator, weighted: Bool
    ) {
        let spectrum = prediction.spectrum.dataPointer.assumingMemoryBound(to: Float.self)
        let waveform = prediction.waveform.dataPointer.assumingMemoryBound(to: Float.self)
        let spectralStrides = prediction.spectrum.strides.map(\.intValue)
        let waveformStrides = prediction.waveform.strides.map(\.intValue)
        let layout = StemSpectralLayout(
            channelStride: spectralStrides[2], binStride: spectralStrides[3], frameStride: spectralStrides[4]
        )
        for stem in 0..<sourceCount {
            inverseLeft.withUnsafeMutableBufferPointer { left in
                inverseRight.withUnsafeMutableBufferPointer { right in
                    transform.inverse(spectrum + stem * spectralStrides[1], layout: layout, left: left, right: right)
                }
            }
            for sample in 0..<chunk.length {
                let weight: Float = weighted ? weights[sample] : 1
                let waveIndex = stem * waveformStrides[1] + sample * waveformStrides[3]
                output.channels[stem * 2][chunk.offset + sample] += (inverseLeft[sample] + waveform[waveIndex]) * weight
                output.channels[stem * 2 + 1][chunk.offset + sample] +=
                    (inverseRight[sample] + waveform[waveIndex + waveformStrides[2]]) * weight
            }
        }
    }

    private static func validate(_ feature: MLFeatureDescription?, name: String, shape: [Int]) throws {
        guard let constraint = feature?.multiArrayConstraint,
            constraint.dataType == .float32, constraint.shape.map(\.intValue) == shape
        else {
            throw StemSeparationError.invalidModelFeature(name)
        }
    }

    private static func validate(_ array: MLMultiArray, name: String, shape: [Int]) throws {
        guard array.dataType == .float32, array.shape.map(\.intValue) == shape,
            array.strides.allSatisfy({ $0.intValue > 0 })
        else {
            throw StemSeparationError.invalidModelFeature(name)
        }
    }
}

private final class StemAccumulator {
    var channels: [[Float]]

    init(length: Int, sources: Int) {
        channels = (0..<(2 * sources)).map { _ in [Float](repeating: 0, count: length) }
    }

    func normalize(by weights: [Float]) {
        for channel in channels.indices {
            for sample in weights.indices { channels[channel][sample] /= weights[sample] }
        }
    }

    func mix() -> StemMix {
        StemMix(
            sources: stride(from: 0, to: channels.count, by: 2).map {
                StereoStem(left: channels[$0], right: channels[$0 + 1])
            })
    }
}
