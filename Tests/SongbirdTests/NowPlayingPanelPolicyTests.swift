import Foundation
import Testing

struct NowPlayingPanelPolicyTests {
    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func everyViewShowsTheThreeOutputControlsWithNoFold(showsLyrics: Bool, showsQueue: Bool) {
        let panel = NowPlayingPanelPolicy(showsLyrics: showsLyrics, showsQueue: showsQueue)

        #expect(panel.buttons == [.playOn, .sleepTimer, .drivingMode])
    }

    /// Lyrics trade places with the cover only; Up next alone behaves like a modal over the lyrics.
    @Test func upNextClosesBackToWhatItWasOpenedOverAndTheLyricsNeverDo() {
        enum Page { case lyrics, queue }
        var trail = NowPlayingPageTrail<Page>()

        // Cover, Up next: closing it shows the cover.
        trail.move(from: nil, to: .queue, overlay: .queue)
        #expect(trail.under == nil)
        // Cover, lyrics, Up next: closing it shows the lyrics.
        trail.move(from: .queue, to: nil, overlay: .queue)
        trail.move(from: nil, to: .lyrics, overlay: .queue)
        #expect(trail.under == nil)
        trail.move(from: .lyrics, to: .queue, overlay: .queue)
        #expect(trail.under == .lyrics)
        // Back on the lyrics, nothing is under them: their button leads to the cover.
        trail.move(from: .queue, to: .lyrics, overlay: .queue)
        #expect(trail.under == nil)
        // Up next over the cover, then the lyrics button: the lyrics are not over Up next.
        trail.move(from: .lyrics, to: nil, overlay: .queue)
        trail.move(from: nil, to: .queue, overlay: .queue)
        trail.move(from: .queue, to: .lyrics, overlay: .queue)
        #expect(trail.under == nil)
        // The cover from Up next forgets what Up next was over.
        trail.move(from: .lyrics, to: .queue, overlay: .queue)
        trail.move(from: .queue, to: nil, overlay: .queue)
        #expect(trail.under == nil)
    }

    /// Pressed in turn, the two buttons always come back to the cover.
    @Test func lyricsOpenedFromUpNextReturnThereOnceAndThenBothLeadToTheCover() {
        enum Page { case lyrics, queue }
        var trail = NowPlayingPageTrail<Page>()

        // Cover, Up next, lyrics: turned off, the lyrics return to Up next, and nothing is under that one.
        trail.move(from: nil, to: .queue, overlay: .queue)
        trail.move(from: .queue, to: .lyrics, overlay: .queue)
        #expect(trail.back == .queue)
        trail.move(from: .lyrics, to: .queue, overlay: .queue, closes: true)
        #expect(trail.under == nil)
        #expect(trail.back == nil)

        // Lyrics, Up next, back to the lyrics by either button: the next one off is the cover.
        trail = NowPlayingPageTrail<Page>()
        trail.move(from: nil, to: .lyrics, overlay: .queue)
        #expect(trail.back == nil)
        trail.move(from: .lyrics, to: .queue, overlay: .queue)
        #expect(trail.under == .lyrics)
        trail.move(from: .queue, to: .lyrics, overlay: .queue)
        #expect(trail.back == nil)

        // The cover from Up next leaves nothing to return to.
        trail.move(from: .lyrics, to: .queue, overlay: .queue)
        trail.move(from: .queue, to: nil, overlay: .queue)
        #expect(trail.back == nil)
    }

    @Test func titleSwipeNeedsSidewaysIntent() {
        #expect(NowPlayingTitleSwipe.step(translation: CGSize(width: -80, height: 10), predicted: .zero) == 1)
        #expect(NowPlayingTitleSwipe.step(translation: CGSize(width: 80, height: -12), predicted: .zero) == -1)
        // A quick flick counts before it has travelled far.
        #expect(
            NowPlayingTitleSwipe.step(
                translation: CGSize(width: -30, height: 4), predicted: CGSize(width: -200, height: 0)) == 1)
        // Short, diagonal and downward drags are not song changes; down still closes the player.
        #expect(NowPlayingTitleSwipe.step(translation: CGSize(width: -30, height: 4), predicted: .zero) == nil)
        #expect(NowPlayingTitleSwipe.step(translation: CGSize(width: -60, height: 50), predicted: .zero) == nil)
        #expect(NowPlayingTitleSwipe.step(translation: CGSize(width: 5, height: 120), predicted: .zero) == nil)
    }

    /// Letting go in a safe area brings the title and cover back with the song still playing.
    @Test func aSwipeLetGoNearTheMiddleSettlesBackAndOneFurtherOutChangesTheSong() {
        // The title follows the finger: a third of the way for a third of its travel.
        #expect(NowPlayingTitleSwipe.progress(translation: -93, travel: 279, hasNeighbour: true) == -1.0 / 3)
        #expect(NowPlayingTitleSwipe.progress(translation: 900, travel: 280, hasNeighbour: true) == 1)
        // With no song on that side it only gives a little.
        #expect(abs(NowPlayingTitleSwipe.progress(translation: 280, travel: 280, hasNeighbour: false)) < 0.2)

        // Let go near the middle: back to the song. Further out: the neighbour.
        #expect(!NowPlayingTitleSwipe.commits(progress: -0.3, predicted: -0.35))
        #expect(NowPlayingTitleSwipe.commits(progress: -0.45, predicted: -0.45))
        // A flick counts from close in, but only toward the side it was dragged to.
        #expect(NowPlayingTitleSwipe.commits(progress: 0.12, predicted: 0.9))
        #expect(!NowPlayingTitleSwipe.commits(progress: 0.12, predicted: -0.9))
        #expect(!NowPlayingTitleSwipe.commits(progress: 0.03, predicted: 0.9))
    }

    @Test func downwardPanelSwipeNeedsThirtyPointsAndVerticalIntent() {
        let panel = NowPlayingPanelPolicy(showsLyrics: true, showsQueue: false)

        #expect(panel.hidesControls(after: CGSize(width: 0, height: 30)))
        #expect(panel.hidesControls(after: CGSize(width: -29, height: 30)))
        #expect(!panel.hidesControls(after: CGSize(width: 0, height: 29)))
        #expect(!panel.hidesControls(after: CGSize(width: 0, height: -50)))
        // A thumb's swipe that curves sideways still counts; one mostly sideways doesn't.
        #expect(panel.hidesControls(after: CGSize(width: 45, height: 30)))
        #expect(!panel.hidesControls(after: CGSize(width: 60, height: 30)))
        #expect(!panel.hidesControls(after: CGSize(width: -80, height: 40)))
    }

    @Test(arguments: [false, true])
    func artworkAndQueueIgnorePanelSwipes(showsQueue: Bool) {
        let panel = NowPlayingPanelPolicy(showsLyrics: false, showsQueue: showsQueue)

        #expect(!panel.hidesControls(after: CGSize(width: 0, height: 100)))
    }

    @Test func queueIgnoresPanelSwipesWithLyricsSelected() {
        let panel = NowPlayingPanelPolicy(showsLyrics: true, showsQueue: true)

        #expect(!panel.hidesControls(after: CGSize(width: 0, height: 100)))
    }
}
