import Foundation
import LyricsKit
import Testing

struct LyricsMotionTests {
    @Test func wordRisesWithAnEaseOutAndHoldsUntilItsEnd() {
        #expect(LyricsMotion.wordLift(start: 10, end: 12, at: 9.9) == 0)
        #expect(LyricsMotion.wordLift(start: 10, end: 12, at: 10) == 0)
        #expect(abs(LyricsMotion.wordLift(start: 10, end: 12, at: 10.6) - 1.925) < 1e-9)
        #expect(abs(LyricsMotion.wordLift(start: 10, end: 12, at: 11.2) - 2.2) < 1e-9)
        #expect(LyricsMotion.wordLift(start: 10, end: 12, at: 11.9) == 2.2)
        #expect(LyricsMotion.wordLift(start: 10, end: 12, at: 12) == 2.2)
    }

    @Test func shortWordUsesTheMinimumRiseDuration() {
        #expect(abs(LyricsMotion.wordLift(start: 0, end: 0.3, at: 0.175) - 1.925) < 1e-9)
    }

    @Test func wordSettlesSlightlyAboveItsOriginalBaseline() {
        #expect(abs(LyricsMotion.wordLift(start: 10, end: 12, at: 12.2) - 1.85) < 1e-9)
        #expect(LyricsMotion.wordLift(start: 10, end: 12, at: 12.4) == 1.5)
        #expect(LyricsMotion.wordLift(start: 10, end: 12, at: 30) == 1.5)
        var previous = 2.2
        for frame in 0...48 {
            let lift = LyricsMotion.wordLift(start: 10, end: 12, at: 12 + Double(frame) / 120)
            #expect(lift <= previous + 1e-9)
            #expect(lift >= 1.5)
            previous = lift
        }
    }

    @Test(arguments: [0.05, 0.1, 0.3, 0.6, 2, 8])
    func wordEndNeverSnapsEvenForVeryShortWords(duration: Double) {
        let before = LyricsMotion.wordLift(start: 0, end: duration, at: duration - 1e-7)
        let after = LyricsMotion.wordLift(start: 0, end: duration, at: duration + 1e-7)
        #expect(abs(before - after) < 1e-5)
        #expect(after > 0)
        #expect(LyricsMotion.wordLift(start: 0, end: duration, at: duration + 1) == 1.5)
    }

    @Test func glowBelongsToTheActiveWordAndItsShortFade() {
        #expect(LyricsMotion.wordGlow(start: 10, end: 12, at: 9.99) == 0)
        #expect(LyricsMotion.wordGlow(start: 10, end: 12, at: 10) == 1)
        #expect(LyricsMotion.wordGlow(start: 10, end: 12, at: 12) == 1)
        #expect(abs(LyricsMotion.wordGlow(start: 10, end: 12, at: 12.2) - 0.5) < 1e-9)
        #expect(LyricsMotion.wordGlow(start: 10, end: 12, at: 12.4) == 0)
        #expect(LyricsMotion.wordGlow(start: 10, end: 12, at: 30) == 0)
    }

    @Test func reducedMotionSwitchesAtTheWordStart() {
        #expect(LyricsMotion.wordProgress(start: 10, end: 12, at: 9.99, reduceMotion: true) == 0)
        #expect(LyricsMotion.wordProgress(start: 10, end: 12, at: 10, reduceMotion: true) == 1)
        #expect(LyricsMotion.wordProgress(start: 10, end: 12, at: 10.5, reduceMotion: true) == 1)
        #expect(LyricsMotion.wordProgress(start: 10, end: 12, at: 10.5) == 0.25)
        #expect(LyricsMotion.wordProgress(start: 10, end: 10, at: 10) == 1)
    }

    @Test func heldWordsRequireDurationAndAtLeastTwoLetters() {
        #expect(LyricsMotion.heldLetterCount(for: LyricWord(start: 10, end: 11.2, text: "e\u{301}a!")) == 2)
        #expect(LyricsMotion.heldLetterCount(for: LyricWord(start: 10, end: 11.199, text: "stay")) == 0)
        #expect(LyricsMotion.heldLetterCount(for: LyricWord(start: 10, end: 14, text: "I!")) == 0)
        #expect(LyricsMotion.heldLetterCount(for: LyricWord(start: 10, end: 14, text: "🌙🌙")) == 0)
    }

    @Test func heldLettersFillAndSwellOneAtATime() {
        let first = LyricsMotion.letterMotion(start: 10, end: 12, letterIndex: 0, letterCount: 2, at: 10.5)
        #expect(first.progress == 0.5)
        #expect(abs(first.scale - 1.08) < 1e-9)
        #expect(abs(first.lift - 3.525) < 1e-9)
        let unreached = LyricsMotion.letterMotion(start: 10, end: 12, letterIndex: 1, letterCount: 2, at: 10.5)
        #expect(unreached.progress == 0)
        #expect(unreached.lift == 0)
        #expect(unreached.scale == 1)
        let completed = LyricsMotion.letterMotion(start: 10, end: 12, letterIndex: 0, letterCount: 2, at: 11.5)
        #expect(completed.progress == 1)
        #expect(completed.lift == 2.2)
        #expect(completed.scale == 1)
        let second = LyricsMotion.letterMotion(start: 10, end: 12, letterIndex: 1, letterCount: 2, at: 11.5)
        #expect(second.progress == 0.5)
        #expect(abs(second.scale - 1.08) < 1e-9)
    }

    @Test func heldLettersStayRaisedAndSettleTogether() {
        for index in 0..<2 {
            let before = LyricsMotion.letterMotion(start: 10, end: 12, letterIndex: index, letterCount: 2, at: 9)
            #expect(before.lift == 0)
            #expect(before.scale == 1)
            let ending = LyricsMotion.letterMotion(start: 10, end: 12, letterIndex: index, letterCount: 2, at: 12)
            #expect(ending.lift == 2.2)
            #expect(ending.scale == 1)
            let settling = LyricsMotion.letterMotion(start: 10, end: 12, letterIndex: index, letterCount: 2, at: 12.2)
            #expect(abs(settling.lift - 1.85) < 1e-9)
            let resting = LyricsMotion.letterMotion(start: 10, end: 12, letterIndex: index, letterCount: 2, at: 20)
            #expect(resting.lift == 1.5)
            #expect(resting.scale == 1)
        }
    }

    @Test func heldLetterReturnsSmoothlyToItsRaisedRest() {
        let before = LyricsMotion.letterMotion(start: 0, end: 2, letterIndex: 0, letterCount: 2, at: 1 - 1e-6)
        let after = LyricsMotion.letterMotion(start: 0, end: 2, letterIndex: 0, letterCount: 2, at: 1)
        #expect(abs(before.lift - after.lift) < 1e-9)
        #expect(abs(before.scale - after.scale) < 1e-9)
        for frame in 0...120 {
            let letter = LyricsMotion.letterMotion(start: 0, end: 2, letterIndex: 0, letterCount: 2, at: Double(frame) / 120)
            #expect(letter.scale >= 1)
            #expect(letter.scale <= 1.08)
        }
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func invalidTimeCannotProduceInvalidTransforms(position: Double) {
        #expect(LyricsMotion.wordLift(start: 0, end: 2, at: position) == 0)
        #expect(LyricsMotion.wordGlow(start: 0, end: 2, at: position) == 0)
        #expect(LyricsMotion.wordProgress(start: 0, end: 2, at: position) == 0)
        let letter = LyricsMotion.letterMotion(start: 0, end: 2, letterIndex: 0, letterCount: 2, at: position)
        #expect(letter.lift == 0)
        #expect(letter.scale == 1)
    }
}
