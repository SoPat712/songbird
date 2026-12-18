import Foundation
import LyricsKit
import Testing

struct LyricsMotionTargetsTests {
    @Test func wordTargetsUseTheRequestedSwellRiseAndGlowEnvelope() {
        let unsung = LyricsMotionTargets.word(progress: 0)
        #expect(unsung == .unsung)
        #expect(abs(LyricsMotionTargets.word(progress: 0.7).scale - 1.025) < 1e-12)
        #expect(abs(LyricsMotionTargets.word(progress: 0.9).height + 0.017) < 1e-12)
        #expect(LyricsMotionTargets.word(progress: 0.15).glow == 1)
        #expect(LyricsMotionTargets.word(progress: 0.6).glow == 1)
        #expect(abs(LyricsMotionTargets.word(progress: 0.8).glow - 0.5) < 1e-12)
        let sung = LyricsMotionTargets.word(progress: 1)
        #expect(abs(sung.scale - 1) < 1e-12)
        #expect(abs(sung.height + 0.017) < 1e-12)
        #expect(sung.glow == 0)
    }

    @Test func heightTargetOnlyRisesAndHoldsItsSungPosition() {
        var previous = LyricsMotionValues.unsung.height
        for frame in 0...120 {
            let value = LyricsMotionTargets.word(progress: Double(frame) / 100)
            #expect(value.height <= previous + 1e-12)
            #expect(value.height >= -0.017 - 1e-12)
            previous = value.height
        }
    }

    @Test func sizeRisesToSeventyPercentAndReturnsToRest() {
        var previous = LyricsMotionValues.unsung.scale
        for step in 0...70 {
            let value = LyricsMotionTargets.word(progress: Double(step) / 100)
            #expect(value.scale >= previous - 1e-12)
            previous = value.scale
        }
        for step in 71...100 {
            let value = LyricsMotionTargets.word(progress: Double(step) / 100)
            #expect(value.scale <= previous + 1e-12)
            previous = value.scale
        }
    }

    @Test func heldNotesUseOneSecondAndTwelveGraphemeLimits() {
        #expect(LyricsMotionTargets.heldLetterCount(for: LyricWord(start: 10, end: 11, text: "Stay")) == 4)
        #expect(LyricsMotionTargets.heldLetterCount(for: LyricWord(start: 10, end: 10.999, text: "Stay")) == 0)
        #expect(LyricsMotionTargets.heldLetterCount(for: LyricWord(start: 0, end: 2, text: "abcdefghijkl")) == 12)
        #expect(LyricsMotionTargets.heldLetterCount(for: LyricWord(start: 0, end: 2, text: "abcdefghijklm")) == 0)
        #expect(LyricsMotionTargets.heldLetterCount(for: LyricWord(start: 0, end: 2, text: "e\u{301}a!")) == 2)
        #expect(LyricsMotionTargets.heldLetterCount(for: LyricWord(start: 0, end: 2, text: "I")) == 1)
        #expect(LyricsMotionTargets.heldLetterCount(for: LyricWord(start: 0, end: 2, text: "🌙🌙")) == 0)
        #expect(LyricsMotionTargets.heldLetterCount(for: LyricWord(start: .nan, end: 2, text: "Stay")) == 0)
    }

    @Test func letterSlicesFollowEaseOutSineAndLeaveUnreachedLettersUnsung() {
        let progress = LyricsMotionTargets.letterProgress(wordProgress: 0.25, index: 1, count: 4)
        #expect(abs(progress - (sin(.pi / 8) * 4 - 1)) < 1e-12)
        #expect(progress > 0.5)
        let unreached = LyricsMotionTargets.letter(wordProgress: 0.25, index: 2, count: 4)
        #expect(unreached == .unsung)
        let first = LyricsMotionTargets.letter(wordProgress: 0.5, index: 0, count: 4)
        #expect(first.progress == 1)
        #expect(abs(first.height + 0.034) < 1e-12)
        #expect(abs(first.scale - 1) < 1e-12)
        #expect(first.glow == 1)
    }

    @Test func reachedLetterGlowLastsUntilTheWordEnds() {
        let holding = LyricsMotionTargets.letter(wordProgress: 0.99, index: 0, count: 4)
        #expect(holding.glow == 1)
        for index in 0..<4 {
            let ended = LyricsMotionTargets.letter(wordProgress: 1, index: index, count: 4)
            #expect(ended.progress == 1)
            #expect(ended.glow == 0)
            #expect(abs(ended.height + 0.034) < 1e-12)
        }
        #expect(LyricsMotionTargets.letter(wordProgress: 0.5, index: -1, count: 4) == .unsung)
        #expect(LyricsMotionTargets.letter(wordProgress: 0.5, index: 4, count: 4) == .unsung)
        #expect(LyricsMotionTargets.letterProgress(wordProgress: 0.5, index: 0, count: 0) == 0)
    }

    @Test func sweepTravelsFromOutsideTheWordToItsFarEdge() {
        #expect(LyricsMotionTargets.sweepLeadingEdge(progress: 0) == -0.2)
        #expect(abs(LyricsMotionTargets.sweepLeadingEdge(progress: 0.5) - 0.4) < 1e-12)
        #expect(LyricsMotionTargets.sweepLeadingEdge(progress: 1) == 1)
    }

    @Test func lineTimedLyricsUseTheWholeInferredLineDuration() {
        let timeline = LyricsTimeline(
            lyrics: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 10, end: nil, text: "Stay with me"),
                    LyricLine(id: 1, start: 14, end: 18, text: "Until the morning"),
                ]))
        let halfway = LyricsMotionTargets.word(progress: timeline.lineProgress(lineIndex: 0, at: 12))
        #expect(halfway == LyricsMotionTargets.word(progress: 0.5))
        let ending = LyricsMotionTargets.word(progress: timeline.lineProgress(lineIndex: 0, at: 14))
        #expect(ending == LyricsMotionTargets.word(progress: 1))
        #expect(LyricsMotion.wordProgress(start: 10, end: 14, at: 10, reduceMotion: true) == 1)
    }

    @Test func interludeDotsUseEqualThirdsAndSpringTheBreathingTarget() throws {
        let gaps = LyricInterlude.gaps(
            in: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 6, end: 8, text: "Begin")
                ]))
        let gap = try #require(gaps.first)
        let values = (0..<3).map {
            LyricsMotionTargets.dot(progress: gap.dotProgress($0, at: 3), breathingScale: 1.12)
        }
        #expect(values.map(\.progress) == [1, 0.5, 0])
        #expect(abs(values[2].scale - 0.96 * 1.12) < 1e-12)
        #expect(abs((0.3 + 0.7 * values[0].progress) - 1) < 1e-12)
        #expect(abs((0.3 + 0.7 * values[2].progress) - 0.3) < 1e-12)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func invalidProgressCannotProduceInvalidTargets(progress: Double) {
        #expect(LyricsMotionTargets.word(progress: progress) == .unsung)
        #expect(LyricsMotionTargets.letter(wordProgress: progress, index: 0, count: 4) == .unsung)
        #expect(LyricsMotionTargets.dot(progress: progress, breathingScale: .nan) == .unsung)
        #expect(LyricsMotionTargets.sweepLeadingEdge(progress: progress) == -0.2)
    }
}
