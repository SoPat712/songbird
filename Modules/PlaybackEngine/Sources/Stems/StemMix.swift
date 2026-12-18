import Foundation

/// Stereo samples at 44.1 kHz for one separated source.
public struct StereoStem: Sendable {
    /// Left-channel PCM, without interleaving.
    public var left: [Float]
    /// Right-channel PCM, without interleaving.
    public var right: [Float]

    /// Creates a source from its two PCM channels.
    public init(left: [Float], right: [Float]) {
        self.left = left
        self.right = right
    }
}

/// Demucs's four sources, each with the input's sample count.
public struct StemMix: Sendable {
    /// The separated sources in the model's order: drums, bass, other, vocals, then guitar and piano when the model
    /// separates six (htdemucs_6s). Four sources leave guitar and piano inside `other`.
    public var sources: [StereoStem]

    /// Percussion source, model source index zero.
    public var drums: StereoStem {
        get { sources[0] }
        set { sources[0] = newValue }
    }
    /// Bass source, model source index one.
    public var bass: StereoStem {
        get { sources[1] }
        set { sources[1] = newValue }
    }
    /// Remaining instruments, model source index two.
    public var other: StereoStem {
        get { sources[2] }
        set { sources[2] = newValue }
    }
    /// Vocal source, model source index three.
    public var vocals: StereoStem {
        get { sources[3] }
        set { sources[3] = newValue }
    }
    /// Guitar, model source index four, from a six-source model only.
    public var guitar: StereoStem? { sources.count > 4 ? sources[4] : nil }
    /// Piano, model source index five, from a six-source model only.
    public var piano: StereoStem? { sources.count > 5 ? sources[5] : nil }

    /// Creates a mix with the four sources every model separates.
    public init(drums: StereoStem, bass: StereoStem, other: StereoStem, vocals: StereoStem) {
        sources = [drums, bass, other, vocals]
    }

    /// Creates a mix from four or six sources in the model's order.
    public init(sources: [StereoStem]) {
        precondition(sources.count == 4 || sources.count == 6, "Demucs separates four or six sources")
        self.sources = sources
    }
}

extension StemMix {
    /// Takes the vocals from a vocals-only model (htdemucs_ft's vocals specialist) and gives the difference to
    /// "other", so the four sources still add up to this mix; drums and bass stay this model's. The specialist's own
    /// drums, bass and other are untrained and unused.
    public func withVocals(from specialist: StemMix) -> StemMix {
        func shifted(_ other: [Float], _ vocals: [Float], _ replacement: [Float]) -> [Float] {
            let count = min(other.count, vocals.count, replacement.count)
            return (0..<count).map { other[$0] + vocals[$0] - replacement[$0] }
        }
        let replacement = specialist.vocals
        var combined = self
        combined.other = StereoStem(
            left: shifted(other.left, vocals.left, replacement.left),
            right: shifted(other.right, vocals.right, replacement.right)
        )
        combined.vocals = replacement
        return combined
    }
}

/// Elapsed processing time for a segment, including transforms and overlap accumulation.
public struct StemSegmentTiming: Sendable {
    /// Zero-based position in the separation plan.
    public let segmentIndex: Int
    /// Wall-clock processing duration, excluding model loading.
    public let seconds: TimeInterval
}

/// Invalid input or a model that does not implement the Demucs core contract.
public enum StemSeparationError: Error, LocalizedError, Sendable {
    /// The input channels have different sample counts.
    case channelLengthMismatch
    /// An inverse transform requested a negative sample count.
    case invalidLength
    /// A spectrum does not contain four complete planes for the requested sample count.
    case invalidSpectrum(expected: Int, actual: Int)
    /// A single-segment call does not contain exactly one full model segment.
    case invalidSegmentLength
    /// Accelerate could not allocate its FFT setup.
    case transformSetupFailed
    /// A model feature's name, scalar type, or dimensions differ from the core contract.
    case invalidModelFeature(String)

    /// A description suitable for a diagnostic screen or console.
    public var errorDescription: String? {
        switch self {
        case .channelLengthMismatch: "The stereo channels must have the same sample count."
        case .invalidLength: "The sample count must not be negative."
        case .invalidSpectrum(let expected, let actual): "Expected \(expected) spectrum values, received \(actual)."
        case .invalidSegmentLength: "A single Demucs segment must contain 343980 samples per channel."
        case .transformSetupFailed: "Could not prepare the Demucs Fourier transform."
        case .invalidModelFeature(let name): "The Demucs model has an invalid \(name) feature."
        }
    }
}
