import Foundation
import LyricsKit
import Testing

struct LyricsLineTransitionTests {
    @Test func openingSelectionArrivesSixTenthsBeforeTheFirstWord() {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(
                    id: 0, start: 10, end: 12, text: "Stay",
                    words: [
                        LyricWord(start: 10, end: 12, text: "Stay")
                    ])
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let transition = LyricsLineTransition(lyrics: lyrics)

        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.39)) == nil)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.4)) == 0)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.9)) == 0)
        #expect(timeline.wordProgress(lineIndex: 0, at: 9.9) == [0])
        #expect(timeline.wordProgress(lineIndex: 0, at: 10) == [0])
        #expect(timeline.wordProgress(lineIndex: 0, at: 11) == [0.5])
    }

    @Test func aShortLineAfterAGapNeverLeadsPastItself() {
        // "Calling" (lrc.red): "Hey" is 380 ms after a 1.3 s gap and takes over about a second early, which led past
        // its end into the next line; the lyrics went to "Ooh", back to "Hey", then on.
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(
                    id: 0, start: 10.406, end: 11.825, text: "I give my all",
                    words: [
                        LyricWord(start: 10.406, end: 11.825, text: "I give my all")
                    ]),
                LyricLine(
                    id: 1, start: 13.135, end: 13.515, text: "Hey",
                    words: [
                        LyricWord(start: 13.135, end: 13.515, text: "Hey")
                    ]),
                LyricLine(
                    id: 2, start: 13.640, end: 17.976, text: "Ooh, just to save you",
                    words: [
                        LyricWord(start: 13.640, end: 14.473, text: "Ooh,")
                    ]),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let transition = LyricsLineTransition(lyrics: lyrics)
        var latest = 0
        for step in 0...400 {
            let position = 11.0 + Double(step) * 0.01
            guard let current = timeline.currentLineIndex(at: transition.selectionPosition(at: position)) else {
                continue
            }
            #expect(current >= latest, "went back to line \(current) at \(position)")
            latest = max(latest, current)
            if position < 13.4 { #expect(current != 2, "reached the line after \"Hey\" at \(position)") }
        }
        #expect(latest == 2)
    }

    @Test func backToBackLinesHandOffAFifthOfASecondEarly() {
        let lyrics = Lyrics(
            timing: .word,
            lines: [
                LyricLine(
                    id: 0, start: 0, end: 10, text: "Stay",
                    words: [
                        LyricWord(start: 9, end: 10, text: "Stay")
                    ]),
                LyricLine(id: 1, start: 10, end: 14, text: "Here"),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let transition = LyricsLineTransition(lyrics: lyrics)

        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.6)) == 0)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.79)) == 0)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.81)) == 1)
        #expect(timeline.wordProgress(lineIndex: 0, at: 9.75) == [0.75])
        #expect(timeline.wordProgress(lineIndex: 0, at: 10) == [1])
    }

    @Test func threeTenthsGapHandsOffAtThePreviousLeadEnd() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: 9.7, text: "Before"),
                LyricLine(id: 1, start: 10, end: 14, text: "After"),
            ])
        let transition = LyricsLineTransition(lyrics: lyrics)
        #expect(transition.selectionPosition(at: 9.699) < 10)
        #expect(transition.selectionPosition(at: 9.7) == 10)
        #expect(abs(transition.selectionPosition(at: 9.8) - 10.1) < 1e-9)
    }

    @Test func gapShorterThanAnInterludeHandsOffSoonAfterTheLastWord() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: 8, text: "Before"),
                LyricLine(id: 1, start: 10, end: 14, text: "After"),
            ])
        let transition = LyricsLineTransition(lyrics: lyrics)
        #expect(transition.selectionPosition(at: 8.249) < 10)
        #expect(transition.selectionPosition(at: 8.25) == 10)
    }

    @Test func gapBarelyLongerThanTheLeadStillUsesTheLead() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: 9.3, text: "Before"),
                LyricLine(id: 1, start: 10, end: 14, text: "After"),
            ])
        let transition = LyricsLineTransition(lyrics: lyrics)
        #expect(transition.selectionPosition(at: 9.399) < 10)
        #expect(transition.selectionPosition(at: 9.4) == 10)
    }

    @Test func missingEndsHandOffEarlyLikeBackToBackLines() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: nil, text: "Before"),
                LyricLine(id: 1, start: 10, end: 14, text: "After"),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let transition = LyricsLineTransition(lyrics: lyrics)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.79)) == 0)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.81)) == 1)
    }

    @Test func overlappingLeadsDoNotAdvance() {
        let transition = LyricsLineTransition(
            lyrics: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 0, end: 12, text: "Before"),
                    LyricLine(id: 1, start: 10, end: 14, text: "After"),
                ]))
        #expect(transition.selectionPosition(at: 9.8) == 9.8)
    }

    @Test func aShortLineStaysCurrentForHalfItsLength() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: 10, text: "Before"),
                LyricLine(id: 1, start: 10, end: 10.2, text: "Oh"),
                LyricLine(id: 2, start: 10.2, end: 14, text: "After"),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let transition = LyricsLineTransition(lyrics: lyrics)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 10.05)) == 1)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 10.11)) == 2)
    }

    @Test func backgroundVocalsDoNotReplaceThePreviousLeadBoundary() {
        let transition = LyricsLineTransition(
            lyrics: Lyrics(
                timing: .word,
                lines: [
                    LyricLine(id: 0, start: 0, end: 9.7, text: "Before"),
                    LyricLine(id: 1, start: 8, end: 12, text: "Echo", part: .background),
                    LyricLine(id: 2, start: 10, end: 14, text: "After"),
                ]))
        #expect(transition.selectionPosition(at: 9.699) < 10)
        #expect(transition.selectionPosition(at: 9.7) == 10)
    }

    @Test func interludeEntersOnTheRealGapAndHandsOffEarly() throws {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: 4, text: "Before"),
                LyricLine(id: 1, start: 10, end: 14, text: "After"),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let gaps = LyricInterlude.gaps(in: lyrics)
        let gap = try #require(gaps.first)
        let transition = LyricsLineTransition(lyrics: lyrics)

        #expect(!gap.contains(transition.selectionPosition(at: 3.9)))
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 3.9)) == 0)
        #expect(gap.contains(transition.selectionPosition(at: 4)))
        #expect(gap.contains(transition.selectionPosition(at: 9.39)))
        #expect(!gap.contains(transition.selectionPosition(at: 9.4)))
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.4)) == 1)
        #expect(gap.contains(9.9))
        #expect(gap.displayOpacity(at: 10) == 0)
    }

    @Test func repeatedQueriesAfterASeekDoNotCarrySelectionState() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 0, end: 4, text: "Before"),
                LyricLine(id: 1, start: 10, end: 14, text: "After"),
            ])
        let timeline = LyricsTimeline(lyrics: lyrics)
        let transition = LyricsLineTransition(lyrics: lyrics)

        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 10)) == 1)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 3.9)) == 0)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 6)) == nil)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 9.4)) == 1)
        #expect(transition.selectionPosition(at: .infinity) == .infinity)
        #expect(transition.selectionPosition(at: .nan).isNaN)
    }

    @Test func handoffLookupMatchesTheFirstLeadAtEachStart() {
        let lyrics = Lyrics(
            timing: .line,
            lines: [
                LyricLine(id: 0, start: 2, end: 8, text: "Opening"),
                LyricLine(id: 1, start: 9, end: 12, text: "After a short gap"),
                LyricLine(id: 2, start: 12, end: 15, text: "Back to back"),
                LyricLine(id: 3, start: 12, end: 16, text: "Duet partner"),
                LyricLine(id: 4, start: 13, end: 14, text: "(echo)", part: .background),
                LyricLine(id: 5, start: 30, end: 34, text: "After an interlude"),
            ])
        let transition = LyricsLineTransition(lyrics: lyrics)
        // The lead starts in order, paired with their handoffs; the first lead at a start decides, as the old
        // linear search did. The two duet lines at 12 hand off at different times, so order matters.
        let starts: [TimeInterval] = [2, 9, 12, 12, 30]
        let times = transition.handoffTimes
        #expect(times.count == starts.count)
        #expect(times[2] != times[3])
        for start in Set(starts) {
            #expect(transition.handoffTime(forLineStartingAt: start) == zip(starts, times).first { $0.0 == start }?.1)
        }
        #expect(transition.handoffTime(forLineStartingAt: 13) == nil)
        #expect(transition.handoffTime(forLineStartingAt: .nan) == nil)
        #expect(
            LyricsLineTransition(lyrics: Lyrics(timing: .plain, lines: lyrics.lines))
                .handoffTime(forLineStartingAt: 2) == nil)
    }

    @Test func plainLyricsNeverSelectATimedLine() {
        let timeline = LyricsTimeline(
            lyrics: Lyrics(
                timing: .plain,
                lines: [
                    LyricLine(id: 0, start: nil, end: nil, text: "Untimed")
                ]))
        let transition = LyricsLineTransition(lyrics: timeline.lyrics)
        #expect(transition.selectionPosition(at: 10) == 10)
        #expect(timeline.currentLineIndex(at: transition.selectionPosition(at: 10)) == nil)
    }

    @Test func rippleStartsAboveTheCurrentRowThenTravelsDown() {
        #expect(LyricsLineTransition.delay(forRow: 2, currentRow: 4, firstVisibleRow: 2) == 0)
        #expect(abs(LyricsLineTransition.delay(forRow: 3, currentRow: 4, firstVisibleRow: 2) - 0.035) < 1e-9)
        #expect(abs(LyricsLineTransition.delay(forRow: 4, currentRow: 4, firstVisibleRow: 2) - 0.07) < 1e-9)
        #expect(abs(LyricsLineTransition.delay(forRow: 5, currentRow: 4, firstVisibleRow: 2) - 0.105) < 1e-9)
        #expect(abs(LyricsLineTransition.delay(forRow: 6, currentRow: 4, firstVisibleRow: 2) - 0.13825) < 1e-9)
        #expect(abs(LyricsLineTransition.delay(forRow: 7, currentRow: 4, firstVisibleRow: 2) - 0.1698375) < 1e-9)
    }

    @Test func rippleHasNoRowCapAndRestartsAtTheTopVisibleRow() {
        for row in 3...40 {
            let previous = LyricsLineTransition.delay(forRow: row - 1, currentRow: 4, firstVisibleRow: 2)
            #expect(LyricsLineTransition.delay(forRow: row, currentRow: 4, firstVisibleRow: 2) > previous)
        }
        #expect(LyricsLineTransition.delay(forRow: 20, currentRow: 4, firstVisibleRow: 20) == 0)
        #expect(LyricsLineTransition.delay(forRow: 0, currentRow: 4, firstVisibleRow: 2) == 0)
    }

    @Test func rapidLineChangesUseTheQuickerCriticallyDampedSpring() {
        #expect(LyricsLineTransition.springResponse(after: nil) == 0.40)
        #expect(LyricsLineTransition.springResponse(after: 0.49) == 0.34)
        #expect(LyricsLineTransition.springResponse(after: 0.5) == 0.40)
        #expect(LyricsLineTransition.springResponse(after: -1) == 0.40)
        #expect(LyricsLineTransition.dampingFraction == 1)
    }
}
