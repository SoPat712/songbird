import Foundation
import Testing

struct PlaceholderRevealTimingTests {
    private let timing = PlaceholderRevealTiming.standard

    @Test func rowsRiseInTurnUntilTheStaggerRunsOut() {
        #expect(timing.delay(slot: 0, reduceMotion: false) == 0)
        #expect(abs(timing.delay(slot: 1, reduceMotion: false) - 0.03) < 0.000_1)
        #expect(abs(timing.delay(slot: 11, reduceMotion: false) - 0.33) < 0.000_1)
        // A long list's later rows start with the last staggered one instead of trailing behind.
        #expect(timing.delay(slot: 40, reduceMotion: false) == timing.delay(slot: 11, reduceMotion: false))
        #expect(timing.delay(slot: -3, reduceMotion: false) == 0)
        #expect(timing.rise(reduceMotion: false) == 10)
        #expect(timing.duration(reduceMotion: false) == 0.35)
    }

    @Test func reduceMotionCrossfadesEveryRowTogether() {
        #expect(timing.delay(slot: 0, reduceMotion: true) == 0)
        #expect(timing.delay(slot: 9, reduceMotion: true) == 0)
        #expect(timing.rise(reduceMotion: true) == 0)
        #expect(timing.duration(reduceMotion: true) == 0.25)
        #expect(timing.settleDelay(reduceMotion: true) < timing.settleDelay(reduceMotion: false))
    }

    @Test func placeholderStaysUntilTheLastRowHasSettled() {
        let lastRowEnds = timing.delay(slot: timing.lastStaggeredSlot, reduceMotion: false) + timing.rowDuration
        #expect(timing.settleDelay(reduceMotion: false) > lastRowEnds)
        #expect(timing.settleDelay(reduceMotion: false) < 1)
    }

    @Test func onlyAPlaceholderThatWasSeenHandsOverWithMotion() {
        // Content the on-device cache filled in moments later just appears.
        #expect(timing.stage(after: .waiting, isPlaceholder: false, shownFor: 0.02) == .settled)
        #expect(timing.stage(after: .waiting, isPlaceholder: false, shownFor: 0.6) == .revealing)
        // A refresh of content already on screen never replays the reveal.
        #expect(timing.stage(after: .settled, isPlaceholder: false, shownFor: 5) == .settled)
        #expect(timing.stage(after: .revealing, isPlaceholder: false, shownFor: 5) == .revealing)
        // Loading again from nothing brings the placeholder back.
        #expect(timing.stage(after: .settled, isPlaceholder: true, shownFor: 0) == .waiting)
        #expect(timing.stage(after: .revealing, isPlaceholder: true, shownFor: 0) == .waiting)
    }

    @Test func listSlotsFollowTheRowsAndShareTheLastPastTheStagger() {
        let ids = (0..<30).map { "song-\($0)" }
        let slots = timing.slots(for: ids.prefix(timing.lastStaggeredSlot + 1))
        #expect(slots["song-0"] == 0)
        #expect(slots["song-5"] == 5)
        #expect(slots["song-11"] == 11)
        #expect(slots["song-25"] == timing.lastStaggeredSlot)

        // Headings take a slot ahead of their rows, so a lettered list still rises top to bottom.
        let lettered = timing.slots(for: ["heading:A", "aria", "atlas", "heading:B", "bloom"])
        #expect(lettered["heading:A"] == 0)
        #expect(lettered["atlas"] == 2)
        #expect(lettered["heading:B"] == 3)
        #expect(lettered["bloom"] == 4)

        // A repeated row keeps its first place.
        let repeated = timing.slots(for: ["top", "top", "second"])
        #expect(repeated["top"] == 0)
        #expect(repeated["second"] == 2)
    }
}
