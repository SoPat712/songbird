import Foundation
import LyricsKit
import Testing

struct LyricsStyleTests {
    @Test func collapsedFinalWordGetsASweepWithoutChangingGoodWords() {
        let words = [LyricWord(start: 10, end: 10.6, text: "for"), LyricWord(start: 10.7, end: 10.7, text: "you?")]
        let line = LyricLine(id: 0, start: 10, end: 11.2, text: "for you?", words: words)
        let repaired = LyricsSoftMotion.presentationWords(in: line)
        // The good word keeps its onset and only runs on across the tenth of a second before the next one.
        #expect(repaired[0] == LyricWord(start: 10, end: 10.7, text: "for"))
        #expect(repaired[1].start == 10.7)
        #expect(repaired[1].end > 10.85 && repaired[1].end <= 11.02)
        #expect(line.words == words)
        let segment = LyricsSweepSegment(
            start: repaired[1].start, end: repaired[1].end, lowerBound: 50, upperBound: 100)
        let mask = LyricsSoftMotion.sourceMask(at: 10.76, segment: segment, edgeWidth: 20, smoothing: 0.12)
        #expect(mask.upperBound > 50 && mask.lowerBound < 100)
    }

    @Test func duplicateWordStampsAreDistributedWithinTheirKnownInterval() {
        let line = LyricLine(
            id: 0, start: 1, end: 2, text: "spell it out",
            words: [
                LyricWord(start: 1, end: 2, text: "spell"), LyricWord(start: 1, end: 2, text: "it"),
                LyricWord(start: 1, end: 2, text: "out"),
            ])
        let words = LyricsSoftMotion.presentationWords(in: line)
        #expect(words[0].start == 1 && words[2].end == 2)
        #expect(words[0].end == words[1].start && words[1].end == words[2].start)
        #expect(abs(words[0].end - 1.5) < 1e-9)
    }

    /// A source that times words as short bursts with gaps (one test song: every word 12 to 300 ms long, then
    /// 25 to 450 ms of nothing) made the edge race and wait at every word.
    @Test func aWordRunsOnToTheNextOnsetAcrossAGapShorterThanAPause() {
        let line = LyricLine(
            id: 0, start: 11.287, end: 14.462, text: "Two weeks and I wait",
            words: [
                LyricWord(start: 11.287, end: 11.387, text: "Two "),
                LyricWord(start: 11.637, end: 11.962, text: "weeks "),
                LyricWord(start: 12.087, end: 12.175, text: "and "), LyricWord(start: 12.8, end: 12.9, text: "I "),
                LyricWord(start: 12.9, end: 13.4, text: "wait"),
            ])
        let words = LyricsSoftMotion.presentationWords(in: line)
        #expect(words.map(\.start) == line.words.map(\.start))
        #expect(words[0].end == 11.637)
        #expect(words[1].end == 12.087)
        // 625 ms of silence is a rest: the word keeps its own end and the edge waits.
        #expect(words[2].end == 12.175)
        // Already touching, and the line's last word: unchanged.
        #expect(words[3].end == 12.9)
        #expect(words[4].end == 13.4)
        #expect(LyricsSoftMotion.presentationWords(in: line) == words)

        // With one edge for the line, the lit part then never stands still between the first two words.
        var advance = 0.0
        let segments = words.map { word -> LyricsSweepSegment in
            defer { advance += Double(word.text.count) * 15 }
            return LyricsSweepSegment(
                start: word.start, end: word.end, lowerBound: advance,
                upperBound: advance + Double(word.text.count) * 15)
        }
        var previous = -Double.infinity
        for step in 0...40 {
            let time = 11.3 + Double(step) * 0.0195
            let left = LyricsSoftMotion.lineMask(
                at: time, segments: segments, lineWidth: advance, edgeWidth: 18, smoothing: 0.12
            ).lowerBound
            #expect(left > previous)
            previous = left
        }
    }

    @Test func timingRepairPreservesOverlapsPausesAndNextOnsets() {
        let line = LyricLine(
            id: 0, start: 1, end: 6, text: "One two three four",
            words: [
                LyricWord(start: 1, end: 2, text: "One"), LyricWord(start: 1.8, end: 2.2, text: "two"),
                LyricWord(start: 4, end: 3.9, text: "three"), LyricWord(start: 4.1, end: 5, text: "four"),
            ])
        let words = LyricsSoftMotion.presentationWords(in: line)
        #expect(words[0] == line.words[0] && words[1] == line.words[1])
        #expect(words[2].start == 4 && words[2].end == 4.1)
        #expect(words[3] == line.words[3])
        #expect(LyricsSoftMotion.presentationWords(in: line) == words)
    }

    @Test func lightWordSmoothingReducesAbruptVelocityChangesWithoutMovingSteadyTiming() {
        let word = LyricsSweepSegment(start: 1, end: 1.08, lowerBound: 0, upperBound: 80)
        let window = LyricsStyle.softSweepSmoothing
        var rawSteps: [Double] = []
        var smoothSteps: [Double] = []
        var previousRaw = LyricsSoftMotion.sourceMask(at: 0.8, segment: word, edgeWidth: 20).lowerBound
        var previousSmooth = LyricsSoftMotion.sourceMask(at: 0.8, segment: word, edgeWidth: 20, smoothing: window)
            .lowerBound
        for frame in 1...72 {
            let time = 0.8 + Double(frame) / 120
            let raw = LyricsSoftMotion.sourceMask(at: time, segment: word, edgeWidth: 20).lowerBound
            let smooth = LyricsSoftMotion.sourceMask(at: time, segment: word, edgeWidth: 20, smoothing: window)
                .lowerBound
            #expect(smooth >= previousSmooth - 1e-9)
            rawSteps.append(raw - previousRaw)
            smoothSteps.append(smooth - previousSmooth)
            previousRaw = raw
            previousSmooth = smooth
        }
        let rawJump = zip(rawSteps, rawSteps.dropFirst()).map { abs($0.1 - $0.0) }.max() ?? 0
        let smoothJump = zip(smoothSteps, smoothSteps.dropFirst()).map { abs($0.1 - $0.0) }.max() ?? 0
        #expect(smoothJump < rawJump / 4)
        let steady = LyricsSweepSegment(start: 10, end: 12, lowerBound: 0, upperBound: 200)
        let raw = LyricsSoftMotion.sourceMask(at: 11, segment: steady, edgeWidth: 20)
        let smooth = LyricsSoftMotion.sourceMask(at: 11, segment: steady, edgeWidth: 20, smoothing: window)
        #expect(abs(raw.lowerBound - smooth.lowerBound) < 1e-9)
    }

    @Test func smoothingSoftensInstantWordsButDoesNotFillRealPauses() {
        let instant = LyricsSweepSegment(start: 2, end: 2, lowerBound: 90, upperBound: 110)
        let half = LyricsStyle.softSweepSmoothing / 2
        let before = LyricsSoftMotion.sourceMask(
            at: 2 - half - 0.001, segment: instant, edgeWidth: 20, smoothing: half * 2)
        let middle = LyricsSoftMotion.sourceMask(at: 2, segment: instant, edgeWidth: 20, smoothing: half * 2)
        let after = LyricsSoftMotion.sourceMask(
            at: 2 + half + 0.001, segment: instant, edgeWidth: 20, smoothing: half * 2)
        #expect(before.upperBound == instant.lowerBound)
        #expect(middle.lowerBound > before.lowerBound && middle.lowerBound < after.lowerBound)
        #expect(after.lowerBound == instant.upperBound)
        let following = LyricsSweepSegment(start: 4, end: 5, lowerBound: 120, upperBound: 240)
        for time in [2.2, 3, 3.9] {
            let paused = LyricsSoftMotion.sourceMask(at: time, segment: following, edgeWidth: 20, smoothing: half * 2)
            #expect(paused.upperBound == following.lowerBound)
        }
    }

    @Test func smoothedWordsKeepOverlapsAndSeeksIndependent() {
        let first = LyricsSweepSegment(start: 1, end: 3, lowerBound: 0, upperBound: 200)
        let second = LyricsSweepSegment(start: 2, end: 4, lowerBound: 210, upperBound: 310)
        let firstMask = LyricsSoftMotion.sourceMask(at: 2.5, segment: first, edgeWidth: 20, smoothing: 0.12)
        let secondMask = LyricsSoftMotion.sourceMask(at: 2.5, segment: second, edgeWidth: 20, smoothing: 0.12)
        #expect(firstMask.lowerBound > 100 && firstMask.lowerBound < 200)
        #expect(secondMask.upperBound > 210 && secondMask.upperBound < 310)
        let seekBack = LyricsSoftMotion.sourceMask(at: 1, segment: second, edgeWidth: 20, smoothing: 0.12)
        #expect(seekBack.upperBound == second.lowerBound)
        let raw = LyricsSoftMotion.sourceMask(at: 2.01, segment: second, edgeWidth: 20)
        #expect(LyricsSoftMotion.sourceMask(at: 2.01, segment: second, edgeWidth: 20, smoothing: 0) == raw)
    }

    @Test func sourceHighlightWaitsForEveryWordAndFinishesOnItsTimestamp() {
        let words = [
            LyricsSweepSegment(start: 10, end: 11, lowerBound: 0, upperBound: 80),
            LyricsSweepSegment(start: 11, end: 11.1, lowerBound: 90, upperBound: 110),
            LyricsSweepSegment(start: 13, end: 15, lowerBound: 120, upperBound: 240, isHeld: true),
        ]
        for word in words {
            for time in [word.start - 1, word.start - 0.001, word.start] {
                #expect(
                    LyricsSoftMotion.sourceMask(at: time, segment: word, edgeWidth: 20).upperBound <= word.lowerBound)
            }
            #expect(
                LyricsSoftMotion.sourceMask(at: word.end, segment: word, edgeWidth: 20).lowerBound >= word.upperBound)
            let middle = LyricsSoftMotion.sourceMask(at: (word.start + word.end) / 2, segment: word, edgeWidth: 20)
            #expect(abs((middle.lowerBound + middle.upperBound) / 2 - (word.lowerBound + word.upperBound) / 2) < 1e-9)
        }
    }

    @Test func overlappingSourceWordsAndWrappedFragmentsKeepIndependentTiming() {
        let words = [
            LyricsSweepSegment(start: 1, end: 3, lowerBound: 0, upperBound: 200),
            LyricsSweepSegment(start: 2, end: 4, lowerBound: 210, upperBound: 310),
        ]
        #expect(LyricsSoftMotion.sourceSegment(at: 150, segments: words)?.start == 1)
        #expect(LyricsSoftMotion.sourceSegment(at: 210, segments: words)?.start == 2)
        let first = LyricsSoftMotion.sourceMask(at: 2.5, segment: words[0], edgeWidth: 20)
        let second = LyricsSoftMotion.sourceMask(at: 2.5, segment: words[1], edgeWidth: 20)
        #expect(first.lowerBound > 100 && first.lowerBound < 200)
        #expect(second.upperBound > 210 && second.upperBound < 310)
        // Seeking backwards has no cached progress to leak into the new frame.
        #expect(LyricsSoftMotion.sourceMask(at: 1.99, segment: words[1], edgeWidth: 20).upperBound == 210)
        #expect(LyricsSoftMotion.sourceSegment(at: 0, segments: []) == nil)
    }

    @Test func sourceHighlightHandlesInstantWordsAndInvalidTimesWithoutEarlyLight() {
        let word = LyricsSweepSegment(start: 2, end: 2, lowerBound: 0, upperBound: 10)
        #expect(LyricsSoftMotion.sourceMask(at: 1.99, segment: word, edgeWidth: 50).upperBound == 0)
        #expect(LyricsSoftMotion.sourceMask(at: 2, segment: word, edgeWidth: 50).lowerBound == 10)
        #expect(LyricsSoftMotion.sourceMask(at: .nan, segment: word, edgeWidth: 50).upperBound == 0)
        #expect(LyricsSoftMotion.sourceMask(at: 1, segment: word, edgeWidth: .nan).upperBound == 0)
    }

    /// In a real pause the feather stops at the next word; between words sung back to back it still runs ahead.
    @Test func theFeatherWaitsAtTheNextWordOnlyDuringARealPause() {
        let paused = [
            LyricsSweepSegment(start: 10, end: 11, lowerBound: 0, upperBound: 80),
            LyricsSweepSegment(start: 12, end: 14, lowerBound: 100, upperBound: 200),
        ]
        // The bound holds from before the pause, while the feather is still behind it, so it never pops back.
        #expect(LyricsSoftMotion.featherLimit(at: 10.5, segments: paused)?.bound == 100)
        #expect(LyricsSoftMotion.featherLimit(at: 11.2, segments: paused)?.opening == 0)
        // In the last `pauseApproach` before the word the feather opens again, fully as the word starts.
        let opening = LyricsSoftMotion.featherLimit(at: 11.9, segments: paused)?.opening ?? 0
        #expect(opening > 0 && opening < 1)
        #expect(LyricsSoftMotion.featherLimit(at: 11.9999, segments: paused)?.opening ?? 0 > 0.99)
        #expect(LyricsSoftMotion.featherLimit(at: 12.5, segments: paused) == nil)
        let backToBack = [
            LyricsSweepSegment(start: 10, end: 11, lowerBound: 0, upperBound: 80),
            LyricsSweepSegment(start: 11.25, end: 12, lowerBound: 100, upperBound: 200),
        ]
        #expect(LyricsSoftMotion.featherLimit(at: 11.02, segments: backToBack) == nil)
        #expect(LyricsSoftMotion.featherLimit(at: 10.5, segments: backToBack) == nil)
    }

    #if DEBUG
    @Test func standardStyleRequiresItsExactLaunchArgument() {
        #expect(LyricsStyle.launchStyle(arguments: []) == .soft)
        #expect(LyricsStyle.launchStyle(arguments: ["-SongbirdLyricStyle"]) == .soft)
        #expect(LyricsStyle.launchStyle(arguments: ["-SongbirdLyricStyle", "other"]) == .soft)
        #expect(
            LyricsStyle.launchStyle(arguments: [
                "-SongbirdDebugRoute", "fixture-duet:96", "-SongbirdLyricStyle", "standard",
            ]) == .standard)
    }
    #else
    @Test func releaseAlwaysUsesTheSoftStyle() {
        #expect(LyricsStyle.current == .soft)
    }
    #endif

    @Test func ordinaryWordsRiseFromTheBaselineOverAtLeastOneSecond() {
        #expect(LyricsSoftMotion.wordHeight(start: 10, end: 10.2, at: 9) == 0)
        #expect(LyricsSoftMotion.wordHeight(start: 10, end: 10.2, at: 10) == 0)
        #expect(abs(LyricsSoftMotion.wordHeight(start: 10, end: 10.2, at: 10.5) + 0.04375) < 1e-9)
        #expect(LyricsSoftMotion.wordHeight(start: 10, end: 10.2, at: 11) == -0.05)
        #expect(abs(LyricsSoftMotion.wordHeight(start: 10, end: 12, at: 11) + 0.04375) < 1e-9)
        #expect(LyricsSoftMotion.wordHeight(start: 10, end: 12, at: 12) == -0.05)
    }

    @Test func ordinaryWordLiftIsMonotonicAndRejectsInvalidTimes() {
        var previous = 0.0
        for frame in 0...120 {
            let height = LyricsSoftMotion.wordHeight(start: 0, end: 0.2, at: Double(frame) / 60)
            #expect(height <= previous)
            #expect(height >= -0.05)
            previous = height
        }
        #expect(LyricsSoftMotion.wordHeight(start: .nan, end: 1, at: 0) == 0)
        #expect(LyricsSoftMotion.wordHeight(start: 2, end: 1, at: 3) == 0)
    }

    @Test func brightEdgeIsOnTheSungMomentAcrossWordsAndWhitespace() {
        let segments = [
            LyricsSweepSegment(start: 10, end: 11, lowerBound: 0, upperBound: 80),
            LyricsSweepSegment(start: 12, end: 14, lowerBound: 100, upperBound: 200),
        ]
        let edge = 20.0
        #expect(LyricsSoftMotion.brightEdge(at: 9, segments: segments, lineWidth: 200, edgeWidth: edge) == -20)
        #expect(LyricsSoftMotion.brightEdge(at: 10, segments: segments, lineWidth: 200, edgeWidth: edge) == 0)
        #expect(LyricsSoftMotion.brightEdge(at: 10.5, segments: segments, lineWidth: 200, edgeWidth: edge) == 40)
        #expect(LyricsSoftMotion.brightEdge(at: 11, segments: segments, lineWidth: 200, edgeWidth: edge) == 80)
        // In the pause the edge waits at the finished word, then crosses the space just before the next.
        #expect(LyricsSoftMotion.brightEdge(at: 11.5, segments: segments, lineWidth: 200, edgeWidth: edge) == 80)
        #expect(
            abs(LyricsSoftMotion.brightEdge(at: 11.9, segments: segments, lineWidth: 200, edgeWidth: edge) - 90) < 1e-9)
        #expect(LyricsSoftMotion.brightEdge(at: 12, segments: segments, lineWidth: 200, edgeWidth: edge) == 100)
        #expect(LyricsSoftMotion.brightEdge(at: 13, segments: segments, lineWidth: 200, edgeWidth: edge) == 150)
        #expect(LyricsSoftMotion.brightEdge(at: 14, segments: segments, lineWidth: 200, edgeWidth: edge) == 200)
    }

    @Test func featherSlidesInJustBeforeTheFirstWord() {
        let segments = [LyricsSweepSegment(start: 10, end: 11, lowerBound: 0, upperBound: 80)]
        let early = LyricsSoftMotion.brightEdge(at: 10 - 0.13, segments: segments, lineWidth: 80, edgeWidth: 20)
        #expect(early == -20)
        let halfway = LyricsSoftMotion.brightEdge(at: 10 - 0.06, segments: segments, lineWidth: 80, edgeWidth: 20)
        #expect(abs(halfway + 10) < 1e-9)
        let noPreroll = LyricsSoftMotion.brightEdge(
            at: 9.99, segments: segments, lineWidth: 80, edgeWidth: 20, preroll: 0)
        #expect(noPreroll == -20)
    }

    @Test func wrappedTextKeepsOneLogicalSweepAndFinishesFullyLit() {
        let segments = [
            LyricsSweepSegment(start: 0, end: 1, lowerBound: 0, upperBound: 240),
            LyricsSweepSegment(start: 1, end: 3, lowerBound: 250, upperBound: 480),
        ]
        let boundary = LyricsSoftMotion.brightEdge(at: 1, segments: segments, lineWidth: 480, edgeWidth: 18)
        #expect(boundary == 250)
        let ending = LyricsSoftMotion.brightEdge(at: 3, segments: segments, lineWidth: 480, edgeWidth: 18)
        #expect(ending == 480)
        var previous = -Double.infinity
        for frame in -12...180 {
            let edge = LyricsSoftMotion.brightEdge(
                at: Double(frame) / 60, segments: segments, lineWidth: 480, edgeWidth: 18)
            #expect(edge >= previous)
            previous = edge
        }
    }

    @Test func heldNotesKeepTheirEaseOutAndSeekingHasNoState() {
        let segments = [LyricsSweepSegment(start: 10, end: 12, lowerBound: 0, upperBound: 100, isHeld: true)]
        let middle = LyricsSoftMotion.brightEdge(at: 11, segments: segments, lineWidth: 100, edgeWidth: 20)
        #expect(abs(middle - 100 * sin(.pi / 4)) < 1e-9)
        #expect(LyricsSoftMotion.brightEdge(at: 12, segments: segments, lineWidth: 100, edgeWidth: 20) == 100)
        #expect(LyricsSoftMotion.brightEdge(at: 10, segments: segments, lineWidth: 100, edgeWidth: 20) == 0)
        #expect(LyricsSoftMotion.brightEdge(at: 11, segments: segments, lineWidth: 100, edgeWidth: 20) == middle)
    }

    @Test func smoothedEdgeIsTheBrightEdgeAveragedOverItsWindow() {
        let segments = [
            LyricsSweepSegment(start: 10, end: 10.15, lowerBound: 0, upperBound: 30),
            LyricsSweepSegment(start: 10.4, end: 11, lowerBound: 40, upperBound: 140),
            LyricsSweepSegment(start: 11, end: 13, lowerBound: 150, upperBound: 220, isHeld: true),
        ]
        for position in stride(from: 9.5, through: 13.5, by: 0.137) {
            let samples = 3000
            var sum = 0.0
            for sample in 0..<samples {
                let time = position - 0.15 + 0.3 * (Double(sample) + 0.5) / Double(samples)
                sum += LyricsSoftMotion.brightEdge(at: time, segments: segments, lineWidth: 220, edgeWidth: 20)
            }
            let smoothed = LyricsSoftMotion.smoothedBrightEdge(
                at: position, segments: segments, lineWidth: 220, edgeWidth: 20, window: 0.3)
            #expect(abs(smoothed - sum / Double(samples)) < 0.01)
        }
    }

    @Test func smoothingLeavesSteadySweepsAndTheEndsAlone() {
        let steady = [LyricsSweepSegment(start: 10, end: 12, lowerBound: 0, upperBound: 200)]
        let middle = LyricsSoftMotion.smoothedBrightEdge(
            at: 11, segments: steady, lineWidth: 200, edgeWidth: 20, window: 0.3)
        #expect(abs(middle - 100) < 1e-9)
        let before = LyricsSoftMotion.smoothedBrightEdge(
            at: 9.7, segments: steady, lineWidth: 200, edgeWidth: 20, window: 0.3)
        #expect(abs(before + 20) < 1e-9)
        let after = LyricsSoftMotion.smoothedBrightEdge(
            at: 12.15, segments: steady, lineWidth: 200, edgeWidth: 20, window: 0.3)
        #expect(abs(after - 200) < 1e-9)
        for position in [9.0, 10.05, 11.5, 12.5] {
            let raw = LyricsSoftMotion.brightEdge(at: position, segments: steady, lineWidth: 200, edgeWidth: 20)
            #expect(
                LyricsSoftMotion.smoothedBrightEdge(
                    at: position, segments: steady, lineWidth: 200, edgeWidth: 20, window: 0) == raw)
        }
    }

    @Test func smoothingEasesBetweenWordSpeedsWithoutGoingBack() {
        let segments = [
            LyricsSweepSegment(start: 0, end: 1, lowerBound: 0, upperBound: 100),
            LyricsSweepSegment(start: 1, end: 1.25, lowerBound: 100, upperBound: 200),
            LyricsSweepSegment(start: 1.25, end: 3, lowerBound: 200, upperBound: 300),
        ]
        #expect(
            abs(
                LyricsSoftMotion.smoothedBrightEdge(
                    at: 1, segments: segments, lineWidth: 300, edgeWidth: 20, window: 0.3) - 111.25) < 1e-9)
        var previous = -Double.infinity
        var previousStep: Double?
        var largestRawChange = 0.0
        var largestSmoothedChange = 0.0
        var previousRaw = LyricsSoftMotion.brightEdge(at: -0.5, segments: segments, lineWidth: 300, edgeWidth: 20)
        var previousRawStep: Double?
        for frame in -60...480 {
            let time = Double(frame) / 120
            let edge = LyricsSoftMotion.smoothedBrightEdge(
                at: time, segments: segments, lineWidth: 300, edgeWidth: 20, window: 0.3)
            #expect(edge >= previous - 1e-9)
            if previous.isFinite {
                let step = edge - previous
                if let previousStep { largestSmoothedChange = max(largestSmoothedChange, abs(step - previousStep)) }
                previousStep = step
            }
            previous = edge
            let raw = LyricsSoftMotion.brightEdge(at: time, segments: segments, lineWidth: 300, edgeWidth: 20)
            let rawStep = raw - previousRaw
            if let previousRawStep { largestRawChange = max(largestRawChange, abs(rawStep - previousRawStep)) }
            previousRawStep = rawStep
            previousRaw = raw
        }
        #expect(largestSmoothedChange < largestRawChange / 10)
    }

    /// Per-word edges lit each word late and jittered between words; the old single edge was too early.
    @Test func theLineMaskIsOneCenteredEdgeWithNoLeadThatRestsOnPausesAndEndsFullyLit() {
        let segments = [
            LyricsSweepSegment(start: 1, end: 1.5, lowerBound: 0, upperBound: 100),
            LyricsSweepSegment(start: 1.5, end: 1.6, lowerBound: 110, upperBound: 150),
            // A real pause before the last word.
            LyricsSweepSegment(start: 3, end: 4, lowerBound: 160, upperBound: 300),
        ]
        func mask(_ time: Double, smoothing: Double = 0) -> ClosedRange<Double> {
            LyricsSoftMotion.lineMask(at: time, segments: segments, lineWidth: 300, edgeWidth: 20, smoothing: smoothing)
        }
        // Nothing is lit well before the line; the feather is centered on the first letter as the word starts.
        #expect(mask(0).upperBound <= 0)
        #expect(abs(mask(1).lowerBound + 10) < 1e-9)
        #expect(abs(mask(1).upperBound - 10) < 1e-9)
        // Half way through a word the edge is half way across it: no lead.
        #expect(abs((mask(1.25).lowerBound + mask(1.25).upperBound) / 2 - 50) < 1e-9)
        // In the pause the finished word is fully lit and the next word stays dark until just before it is sung.
        #expect(mask(2).lowerBound >= 150 - 1e-9)
        #expect(mask(2).upperBound <= 160 + 1e-9)
        #expect(mask(2.7).upperBound <= 160 + 1e-9)
        #expect(abs(mask(3).lowerBound - 150) < 1e-9)
        // After the last word the whole line is lit.
        #expect(mask(4.2).lowerBound >= 300 - 1e-9)
        // The fully lit side never runs backwards while words are being sung, and with smoothing its speed changes
        // far less from frame to frame than without.
        var largest = (raw: 0.0, smoothed: 0.0)
        var previous: (raw: Double, smoothed: Double, rawStep: Double?, smoothedStep: Double?) = (
            mask(0.9).lowerBound, mask(0.9, smoothing: 0.12).lowerBound, nil, nil
        )
        for frame in 109...190 {
            let time = Double(frame) / 120
            let raw = mask(time).lowerBound
            let smoothed = mask(time, smoothing: 0.12).lowerBound
            #expect(raw >= previous.raw - 1e-9)
            #expect(smoothed >= previous.smoothed - 1e-9)
            let rawStep = raw - previous.raw
            let smoothedStep = smoothed - previous.smoothed
            if let last = previous.rawStep { largest.raw = max(largest.raw, abs(rawStep - last)) }
            if let last = previous.smoothedStep { largest.smoothed = max(largest.smoothed, abs(smoothedStep - last)) }
            previous = (raw, smoothed, rawStep, smoothedStep)
        }
        #expect(largest.smoothed < largest.raw / 2)
    }
}
