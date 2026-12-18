import Testing

@testable import PlaybackEngine

struct StemSegmentPlanTests {
    @Test func offsetsAndTailLengthsMatchDemucs() {
        let one = StemSegmentPlan(length: 1)
        #expect(one.chunks.map(\.offset) == [0])
        #expect(one.chunks.map(\.length) == [1])

        let full = StemSegmentPlan(length: 343_980)
        #expect(full.chunks.map(\.offset) == [0, 257_985])
        #expect(full.chunks.map(\.length) == [343_980, 85_995])

        let over = StemSegmentPlan(length: 343_981)
        #expect(over.chunks.map(\.offset) == [0, 257_985])
        #expect(over.chunks.map(\.length) == [343_980, 85_996])

        let million = StemSegmentPlan(length: 1_000_000)
        #expect(million.chunks.map(\.offset) == [0, 257_985, 515_970, 773_955])
        #expect(million.chunks.map(\.length) == [343_980, 343_980, 343_980, 226_045])
        #expect(StemSegmentPlan(length: 0).chunks.isEmpty)
    }

    @Test(arguments: [1, 343_980, 343_981, 1_000_000])
    func everySampleHasPositiveAccumulatedWeight(length: Int) {
        let plan = StemSegmentPlan(length: length)
        let weights = StemSegmentPlan.triangleWeights()
        var sums = [Float](repeating: 0, count: length)
        for chunk in plan.chunks {
            for index in 0..<chunk.length { sums[chunk.offset + index] += weights[index] }
        }
        #expect(sums.allSatisfy { $0 > 0 })
    }

    @Test func triangleIsSymmetricAndNormalized() throws {
        let weights = StemSegmentPlan.triangleWeights()
        #expect(weights.count == StemSegmentPlan.segmentLength)
        #expect(weights == Array(weights.reversed()))
        let maximum = try #require(weights.max())
        #expect(maximum == 1)
        #expect(weights[171_989] == 1)
        #expect(weights[171_990] == 1)
        #expect(weights[0] == 1 / Float(171_990))
        #expect(weights.allSatisfy { $0 > 0 && $0 <= 1 })
    }
}
