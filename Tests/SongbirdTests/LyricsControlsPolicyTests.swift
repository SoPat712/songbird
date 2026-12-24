import LyricsKit
import Testing

struct LyricsControlsPolicyTests {
    @Test(arguments: [false, true])
    func scrollingDownHidesControlsAndScrollingUpLeavesThem(initiallyHidden: Bool) {
        #expect(hidden(after: .scroll(.forward), initially: initiallyHidden))
        #expect(hidden(after: .scroll(.forward), initially: initiallyHidden, touching: true, browsing: true))
        #expect(hidden(after: .scroll(.back), initially: initiallyHidden) == initiallyHidden)
        #expect(
            hidden(after: .scroll(.back), initially: initiallyHidden, touching: true, browsing: true) == initiallyHidden
        )
    }

    @Test(arguments: [false, true])
    func followResumeDoesNotChangeControls(initiallyHidden: Bool) {
        #expect(hidden(after: .followResumed, initially: initiallyHidden) == initiallyHidden)
    }

    @Test(arguments: [false, true])
    func emptySpaceTapLeavesControlsUnchanged(initiallyHidden: Bool) {
        #expect(hidden(after: .tap(.emptySpace), initially: initiallyHidden) == initiallyHidden)
        #expect(
            hidden(after: .tap(.emptySpace), initially: initiallyHidden, touching: true, browsing: true)
                == initiallyHidden)
    }

    @Test(arguments: [LyricsControlsPolicy.TapTarget.lyricLine, .button], [false, true])
    func contentTapLeavesControlsUnchanged(target: LyricsControlsPolicy.TapTarget, initiallyHidden: Bool) {
        #expect(
            hidden(after: .tap(target), initially: initiallyHidden, touching: true, browsing: true) == initiallyHidden)
    }

    @Test(arguments: [false, true])
    func followButtonLeavesControlsUnchanged(initiallyHidden: Bool) {
        let afterTap = hidden(after: .tap(.button), initially: initiallyHidden, touching: true, browsing: true)
        let afterFollow = hidden(after: .followResumed, initially: afterTap, touching: true)

        #expect(afterFollow == initiallyHidden)
    }

    @Test func idleHidesAfterThreeSeconds() {
        #expect(!hidden(after: .idleElapsed(.milliseconds(2_999))))
        #expect(hidden(after: .idleElapsed(.seconds(3))))
    }

    @Test func idleDoesNotHideDuringInteraction() {
        for (touching, browsing) in [(true, false), (false, true), (true, true)] {
            #expect(!hidden(after: .idleElapsed(.seconds(30)), touching: touching, browsing: browsing))
        }
    }

    @Test func idleKeepsHiddenControlsHiddenDuringInteraction() {
        for (touching, browsing) in [(true, false), (false, true), (true, true)] {
            #expect(hidden(after: .idleElapsed(.seconds(30)), initially: true, touching: touching, browsing: browsing))
        }
    }

    @Test(arguments: [
        LyricsControlsPolicy.Event.scroll(.forward), .scroll(.back), .followResumed,
        .tap(.emptySpace), .tap(.lyricLine), .tap(.button),
        .idleElapsed(.seconds(30)),
    ])
    func unavailableHidingAlwaysKeepsControlsVisible(event: LyricsControlsPolicy.Event) {
        #expect(!hidden(after: event, initially: true, canHide: false))
    }

    private func hidden(
        after event: LyricsControlsPolicy.Event,
        initially: Bool = false,
        touching: Bool = false,
        browsing: Bool = false,
        canHide: Bool = true
    ) -> Bool {
        LyricsControlsPolicy.controlsAreHidden(
            after: event, currentlyHidden: initially, touching: touching, browsing: browsing, canHide: canHide
        )
    }
}
