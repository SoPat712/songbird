/// Demucs's unshifted segmentation with a quarter-segment overlap.
public struct StemSegmentPlan: Sendable {
    /// Required input sample rate in hertz.
    public static let sampleRate = 44_100
    /// Sample count of a full model input channel.
    public static let segmentLength = 343_980
    /// Truncated three-quarter segment step in samples.
    public static let stride = 257_985

    /// The real samples covered by one zero-padded model input.
    public struct Chunk: Sendable, Equatable {
        /// First input sample included in this chunk.
        public let offset: Int
        /// Sample count before zero padding to the model's segment length.
        public let length: Int
    }

    /// Chunks in increasing input-offset order.
    public let chunks: [Chunk]

    /// Includes every stride offset below `length`, including overlapping tail chunks.
    public init(length: Int) {
        precondition(length >= 0)
        chunks = Swift.stride(from: 0, to: length, by: Self.stride).map {
            Chunk(offset: $0, length: min(Self.segmentLength, length - $0))
        }
    }

    /// A symmetric triangle with two central samples equal to one and positive endpoints.
    public static func triangleWeights() -> [Float] {
        let half = segmentLength / 2
        return (0..<segmentLength).map { Float(min($0 + 1, segmentLength - $0)) / Float(half) }
    }
}
