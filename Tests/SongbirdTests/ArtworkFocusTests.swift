import CoreGraphics
import Testing

@testable import DesignSystem

/// Where a photo goes in a frame that shows only a part of it.
struct ArtworkFocusTests {
    private let circle = CGSize(width: 200, height: 200)

    private func offset(_ x: CGFloat, _ y: CGFloat, width: CGFloat, height: CGFloat) -> CGSize {
        ArtworkFocus.offset(
            to: CGPoint(x: x, y: y), of: CGSize(width: width, height: height), in: circle)
    }

    /// Drawn 200 wide and 400 high, with the head a little under the top quarter.
    @Test func aTallPhotoMovesDownToItsHead() {
        #expect(offset(0.5, 0.3, width: 500, height: 1_000) == CGSize(width: 0, height: 80))
    }

    @Test func aPhotoNeverLeavesAGap() {
        #expect(offset(0.5, 0.1, width: 500, height: 1_000) == CGSize(width: 0, height: 100))
        #expect(offset(0.95, 0.5, width: 1_000, height: 500) == CGSize(width: -100, height: 0))
    }

    @Test func aWidePhotoMovesToTheSideThePersonIsOn() {
        #expect(offset(0.375, 0.2, width: 1_000, height: 500) == CGSize(width: 50, height: 0))
    }

    @Test func aSquareOneStays() {
        #expect(offset(0.2, 0.2, width: 640, height: 640) == .zero)
    }
}
