import CoreGraphics
import Testing

struct LyricsLoadingPillTests {
    private let pill = LyricsLoadingPill(dotSize: 10, origin: CGPoint(x: 24, y: 32))

    @Test func itBeginsAsTheDotsAndEndsAsTheLine() {
        let line = CGRect(x: 24, y: 12, width: 260, height: 40)
        #expect(pill.frame(stretchedTo: line, by: 0) == CGRect(x: 24, y: 27, width: 28, height: 10))
        #expect(pill.frame(stretchedTo: line, by: 1) == CGRect(x: 24, y: 15, width: 260, height: 34))
    }

    @Test func withoutALineItStaysShort() {
        #expect(pill.frame(stretchedTo: nil, by: 1) == pill.frame(stretchedTo: nil, by: 0))
        #expect(pill.frame(stretchedTo: nil, by: 1).height == 10)
    }

    /// "I" is narrower than its line is high.
    @Test(arguments: [0, 0.25, 0.5, 0.75, 1.0]) func itNeverStandsUpright(stretch: Double) {
        let frame = pill.frame(stretchedTo: CGRect(x: 24, y: 12, width: 14, height: 40), by: stretch)
        #expect(frame.height <= frame.width)
    }
}
