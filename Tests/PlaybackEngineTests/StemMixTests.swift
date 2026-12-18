import Testing

@testable import PlaybackEngine

struct StemMixTests {
    private func stem(_ values: [Float]) -> StereoStem {
        StereoStem(left: values, right: values.map { $0 * 2 })
    }

    /// Vocals from the vocals-only model, drums and bass from the main one, and "other" takes the difference.
    @Test func vocalsFromTheSpecialistKeepTheFourStemsAddingUpToTheSameMix() {
        let main = StemMix(
            drums: stem([1, 2]), bass: stem([0.5, 0.5]), other: stem([0.25, 1]), vocals: stem([2, -1])
        )
        let specialist = StemMix(
            drums: stem([9, 9]), bass: stem([9, 9]), other: stem([9, 9]), vocals: stem([1.5, -0.5])
        )

        let combined = main.withVocals(from: specialist)

        #expect(combined.vocals.left == [1.5, -0.5])
        #expect(combined.drums.left == main.drums.left)
        #expect(combined.bass.right == main.bass.right)
        #expect(combined.other.left == [0.75, 0.5])
        for index in 0..<2 {
            let before =
                main.drums.right[index] + main.bass.right[index] + main.other.right[index] + main.vocals.right[index]
            let after =
                combined.drums.right[index] + combined.bass.right[index] + combined.other.right[index]
                + combined.vocals.right[index]
            #expect(after == before)
        }
    }

    @Test func aSixSourceMixKeepsGuitarAndPianoWhenItTakesTheSpecialistsVocals() {
        let main = StemMix(sources: [stem([1]), stem([0.5]), stem([0.25]), stem([2]), stem([0.75]), stem([0.125])])
        let specialist = StemMix(drums: stem([9]), bass: stem([9]), other: stem([9]), vocals: stem([1.5]))

        let combined = main.withVocals(from: specialist)

        #expect(combined.sources.count == 6)
        #expect(combined.guitar?.left == [0.75])
        #expect(combined.piano?.right == [0.25])
        #expect(combined.vocals.left == [1.5])
        let before = main.sources.reduce(Float(0)) { $0 + $1.left[0] }
        let after = combined.sources.reduce(Float(0)) { $0 + $1.left[0] }
        #expect(after == before)
    }

    @Test func fourSourceMixesHaveNoGuitarOrPiano() {
        let mix = StemMix(drums: stem([1]), bass: stem([1]), other: stem([1]), vocals: stem([1]))
        #expect(mix.guitar == nil)
        #expect(mix.piano == nil)
    }

    @Test func karaokeLevelsCancelEverySourceInTheModelsOrder() {
        let levels = KaraokeSettings(vocals: 0.25, drums: 1, bass: 0.5, other: 1, guitar: 0, piano: 0.75)
            .cancellationLevels
        #expect(levels == [0, 0.5, 0, 0.75, 1, 0.25])
    }

    @Test func karaokeMixGainsPutTheResidualInOtherAndAllowAddingStems() {
        let gains = KaraokeMixGains(
            KaraokeSettings(vocals: 0.25, drums: 1, bass: 0.5, other: 0.75, guitar: 0, piano: 0.75))
        #expect(gains.original == 0.75)
        #expect(gains.stems == [-0.25, 0.25, 0, 0.5, 0.75, 0])

        let silent = KaraokeMixGains(KaraokeSettings(vocals: 0, drums: 0, bass: 0, other: 0, guitar: 0, piano: 0))
        #expect(silent.original == 0)
        #expect(silent.stems.allSatisfy { $0 == 0 })
    }

    @Test func karaokeMixGainsClampInvalidLevelsBeforeComputingDifferences() {
        let gains = KaraokeMixGains(
            KaraokeSettings(vocals: .nan, drums: -2, bass: 2, other: -1, guitar: 0.5, piano: .infinity))
        #expect(gains.original == 0)
        #expect(gains.stems == [0, -1, 0, -1, -0.5, -1])
    }

    @Test(arguments: [4, 6])
    func karaokeMixGainsRetainEachStemAndGiveOnlyOtherTheResidual(sourceCount: Int) {
        let sources = (1...sourceCount).map(Float.init)
        let levels: [Float] = [1, 0.5, 0.25, 0, 0.75, 0.5]
        let residual: Float = 7
        let original = sources.reduce(residual, +)
        let gains = KaraokeMixGains(
            KaraokeSettings(vocals: 0, drums: 1, bass: 0.5, other: 0.25, guitar: 0.75, piano: 0.5))
        let cancellation = zip(gains.stems, sources).reduce(Float(0)) { $0 + $1.0 * $1.1 }
        let expected = zip(levels, sources).reduce(levels[2] * residual) { $0 + $1.0 * $1.1 }
        #expect(gains.original * original - cancellation == expected)
    }
}
