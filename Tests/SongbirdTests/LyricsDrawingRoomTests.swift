import Foundation
import Testing

struct LyricsDrawingRoomTests {
    @Test func canvasHasRoomForTheLargestHeldLetterGlowOnEverySide() {
        let largestGlowRadius: CGFloat = 4 + 6

        for room in [
            LyricsDrawingRoom.top, LyricsDrawingRoom.leading, LyricsDrawingRoom.bottom, LyricsDrawingRoom.trailing,
        ] {
            #expect(room >= 24)
            #expect(room > largestGlowRadius * 2)
        }
    }
}
