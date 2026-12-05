import Player
import Testing

struct LoudnessStandInTests {
    /// The stand-in is the middle of the listener's own library, once enough of it has been seen.
    @Test func theStandInIsTheLibraryMedianOnceEnoughSongsAreKnown() {
        var standIn = LoudnessStandIn()
        #expect(standIn.value == LoudnessStandIn.fallback)

        for index in 0..<(LoudnessStandIn.minimumCount - 1) {
            let changed1 = standIn.note(trackID: "song-\(index)", gain: -10)
            #expect(changed1)
        }
        #expect(standIn.value == LoudnessStandIn.fallback)
        let changed2 = standIn.note(trackID: "quiet", gain: -2)
        #expect(changed2)
        #expect(standIn.value == -10)

        // Streamed songs, songs without a correction and repeats teach nothing.
        let changed3 = standIn.note(trackID: "ext-deezer-song-1", gain: -1)
        #expect(!changed3)
        let changed4 = standIn.note(trackID: "unmeasured", gain: nil)
        #expect(!changed4)
        let changed5 = standIn.note(trackID: "quiet", gain: -2)
        #expect(!changed5)
        #expect(standIn.value == -10)
    }

    @Test func aLibraryOfBoostedSongsNeverTurnsStreamedSongsUp() {
        var standIn = LoudnessStandIn()
        for index in 0..<40 { standIn.note(trackID: "song-\(index)", gain: 3) }
        #expect(standIn.value == 0)
    }
}
