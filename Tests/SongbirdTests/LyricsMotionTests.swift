import Foundation
import LyricsKit
import Testing

struct LyricsMotionTests {
    @Test func reducedMotionSwitchesAtTheWordStart() {
        #expect(LyricsMotion.wordProgress(start: 10, end: 12, at: 9.99, reduceMotion: true) == 0)
        #expect(LyricsMotion.wordProgress(start: 10, end: 12, at: 10, reduceMotion: true) == 1)
        #expect(LyricsMotion.wordProgress(start: 10, end: 12, at: 10.5, reduceMotion: true) == 1)
        #expect(LyricsMotion.wordProgress(start: 10, end: 12, at: 10.5) == 0.25)
        #expect(LyricsMotion.wordProgress(start: 10, end: 10, at: 10) == 1)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func invalidTimeCannotProduceInvalidProgress(position: Double) {
        #expect(LyricsMotion.wordProgress(start: 0, end: 2, at: position) == 0)
    }
}
