import Foundation
import Testing

struct GlidingLineTests {
    @Test func aLineThatFitsStaysWhereItIs() {
        #expect(GlidingLinePlan.fits(text: 180, place: 200, smallest: 1))
        // Half a point is the rounding of the letters, not a letter that is missing.
        #expect(GlidingLinePlan.fits(text: 200.5, place: 200, smallest: 1))
        #expect(!GlidingLinePlan.fits(text: 204, place: 200, smallest: 1))
    }

    @Test func aLineALittleTooLongIsSetSmallerInstead() {
        #expect(GlidingLinePlan.fits(text: 240, place: 200, smallest: 0.8))
        #expect(!GlidingLinePlan.fits(text: 260, place: 200, smallest: 0.8))
    }

    @Test func nothingMovesBeforeThePlaceIsKnown() {
        #expect(GlidingLinePlan.fits(text: 300, place: 0, smallest: 1))
    }

    @Test func theLastLetterComesClearOfTheEdge() {
        #expect(GlidingLinePlan(text: 300, place: 200).distance == 100 + GlidingLinePlan.clearance)
        #expect(GlidingLinePlan(text: 150, place: 200).distance == 0)
    }

    @Test func aLongerWayTakesLongerAndAShortOneIsNoTwitch() {
        #expect(GlidingLinePlan(text: 205, place: 200).duration == 0.9)
        #expect(GlidingLinePlan(text: 540, place: 200).duration > 9)
    }
}
