import Foundation
import Testing

struct NowPlayingScrubberTouchTests {
    private let label = CGRect(x: 40, y: 39, width: 200, height: 14)

    @Test func cleanSourceTapOpensDetailsWithoutScrubbing() {
        var touch = NowPlayingScrubberTouch(startLocation: CGPoint(x: 100, y: 40), label: label)
        touch.update(translation: CGSize(width: 2, height: 1))

        #expect(!touch.isScrubbing)
        #expect(touch.pressesLabel(label, endLocation: CGPoint(x: 102, y: 41)))
    }

    @Test(arguments: [CGFloat(0), 16, 22, 34])
    func barBandGrabsImmediatelyAndNeverOpensDetails(y: CGFloat) {
        let point = CGPoint(x: 100, y: y)
        let touch = NowPlayingScrubberTouch(startLocation: point, label: label)

        #expect(touch.isScrubbing)
        #expect(!touch.pressesLabel(label, endLocation: point))
    }

    /// Sideways the service's logo reaches up into the band that grabs the bar.
    @Test func aTouchOnTheLabelNeverGrabsTheBar() {
        let logo = CGRect(x: 40, y: 26, width: 200, height: 20)
        let point = CGPoint(x: 100, y: 28)
        var touch = NowPlayingScrubberTouch(startLocation: point, label: logo)
        #expect(!touch.isScrubbing)
        #expect(touch.pressesLabel(logo, endLocation: point))
        // Above it the band is the bar's alone.
        let above = CGPoint(x: 100, y: 22)
        let onBar = NowPlayingScrubberTouch(startLocation: above, label: logo)
        #expect(onBar.isScrubbing)
        #expect(!onBar.pressesLabel(logo, endLocation: above))

        touch.update(translation: CGSize(width: 5, height: 0))
        #expect(touch.isScrubbing)
        #expect(!touch.pressesLabel(logo, endLocation: point))
    }

    @Test func touchStartingOnBarAndEndingOnSourceNeverOpensDetails() {
        var touch = NowPlayingScrubberTouch(startLocation: CGPoint(x: 100, y: 20), label: label)
        touch.update(translation: CGSize(width: 0, height: 20))

        #expect(!touch.isScrubbing)
        #expect(!touch.pressesLabel(label, endLocation: CGPoint(x: 100, y: 40)))
    }

    @Test func downwardSwipeOnTheBarBelongsToThePanelAndNeverSeeks() {
        var touch = NowPlayingScrubberTouch(startLocation: CGPoint(x: 100, y: 20), label: label)
        #expect(touch.isScrubbing)
        touch.update(translation: CGSize(width: 2, height: 8))
        #expect(touch.isScrubbing && !touch.isPanelSwipe)

        touch.update(translation: CGSize(width: 3, height: 9))
        #expect(touch.isPanelSwipe)
        #expect(!touch.isScrubbing)

        // A swipe stays a swipe even if it then wanders sideways.
        touch.update(translation: CGSize(width: 40, height: 30))
        #expect(touch.isPanelSwipe && !touch.isScrubbing)
    }

    @Test func sidewaysFirstStaysAScrubWhenTheFingerDriftsDown() {
        var touch = NowPlayingScrubberTouch(startLocation: CGPoint(x: 100, y: 20), label: label)
        touch.update(translation: CGSize(width: 5, height: 0))
        touch.update(translation: CGSize(width: 5, height: 60))

        #expect(touch.isScrubbing)
        #expect(!touch.isPanelSwipe)
    }

    @Test func upwardOrSidewaysDominantMovementIsNeverAPanelSwipe() {
        var upward = NowPlayingScrubberTouch(startLocation: CGPoint(x: 100, y: 20), label: label)
        upward.update(translation: CGSize(width: 0, height: -30))
        #expect(!upward.isPanelSwipe)

        var diagonal = NowPlayingScrubberTouch(startLocation: CGPoint(x: 100, y: 40), label: label)
        diagonal.update(translation: CGSize(width: 4, height: 3))
        diagonal.update(translation: CGSize(width: 12, height: 10))
        #expect(!diagonal.isPanelSwipe)
        #expect(diagonal.isScrubbing)
    }

    @Test func touchBelowBarBandWaitsForSidewaysMovement() {
        var touch = NowPlayingScrubberTouch(startLocation: CGPoint(x: 100, y: 35), label: label)
        touch.update(translation: CGSize(width: 4, height: 0))
        #expect(!touch.isScrubbing)

        touch.update(translation: CGSize(width: 4.1, height: 0))
        #expect(touch.isScrubbing)
    }

    @Test(arguments: [CGFloat(-12), 12])
    func sidewaysDragReturningToSourceNeverOpensDetails(translation: CGFloat) {
        let start = CGPoint(x: 100, y: 40)
        var touch = NowPlayingScrubberTouch(startLocation: start, label: label)
        touch.update(translation: CGSize(width: translation, height: 0))
        touch.update(translation: .zero)

        #expect(touch.isScrubbing)
        #expect(!touch.pressesLabel(label, endLocation: start))
    }

    @Test(arguments: [CGSize(width: 0, height: 4), CGSize(width: 0, height: -12), CGSize(width: 3, height: 3)])
    func movementBeyondTapToleranceStaysRejectedAfterReturning(translation: CGSize) {
        let start = CGPoint(x: 100, y: 40)
        var touch = NowPlayingScrubberTouch(startLocation: start, label: label)
        touch.update(translation: translation)
        touch.update(translation: .zero)

        #expect(!touch.isScrubbing)
        #expect(!touch.pressesLabel(label, endLocation: start))
    }

    @Test func tapMustStartAndEndInsideSource() {
        var entering = NowPlayingScrubberTouch(startLocation: CGPoint(x: 39, y: 40), label: label)
        entering.update(translation: CGSize(width: 2, height: 0))
        #expect(!entering.pressesLabel(label, endLocation: CGPoint(x: 41, y: 40)))

        var leaving = NowPlayingScrubberTouch(startLocation: CGPoint(x: 41, y: 40), label: label)
        leaving.update(translation: CGSize(width: -2, height: 0))
        #expect(!leaving.pressesLabel(label, endLocation: CGPoint(x: 39, y: 40)))
    }

    @Test func aNewCleanTapWorksAfterScrubbing() {
        let start = CGPoint(x: 100, y: 40)
        var touch = NowPlayingScrubberTouch(startLocation: start, label: label)
        touch.update(translation: CGSize(width: 20, height: 0))
        #expect(!touch.pressesLabel(label, endLocation: CGPoint(x: 120, y: 40)))

        touch = NowPlayingScrubberTouch(startLocation: start, label: label)
        #expect(touch.pressesLabel(label, endLocation: start))
        #expect(!touch.pressesLabel(.zero, endLocation: start))
    }
}
