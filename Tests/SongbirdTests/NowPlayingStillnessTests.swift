import Testing

@MainActor
struct NowPlayingStillnessTests {
    /// Rows out of sight are built once the player has been left alone: a press of the Up next button holds them
    /// for the switch's own motion and a little more, and every further press holds them again.
    @Test func aMoveHoldsHiddenWorkUntilTheScreenHasRested() {
        let stillness = NowPlayingStillness()
        let start = ContinuousClock.now
        #expect(stillness.isStill(at: start))

        stillness.moved(at: start)
        #expect(!stillness.isStill(at: start))
        #expect(!stillness.isStill(at: start.advanced(by: .milliseconds(650))))
        #expect(stillness.isStill(at: start.advanced(by: NowPlayingStillness.rest)))

        stillness.moved(at: start.advanced(by: .milliseconds(600)))
        #expect(!stillness.isStill(at: start.advanced(by: .milliseconds(1200))))
        #expect(stillness.isStill(at: start.advanced(by: .milliseconds(1300))))
    }
}
