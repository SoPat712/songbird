import LyricsKit
import Testing

struct LyricInterludeTests {
    @Test func openingAndInternalGapsUseTheThreeSecondThreshold() {
        let gaps = LyricInterlude.gaps(
            in: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 99, start: 3, end: 5, text: "One"),
                    LyricLine(id: 42, start: 8, end: 10, text: "Two"),
                    LyricLine(id: 12, start: 12.99, end: 14, text: "Three"),
                ]))
        #expect(gaps.map(\.followingLineIndex) == [0, 1])
        #expect(gaps.map(\.start) == [0, 5])
        #expect(gaps.map(\.end) == [3, 8])
    }

    @Test func overlappingVocalsDoNotCreateFalseSilence() {
        let gaps = LyricInterlude.gaps(
            in: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 0, end: 6, text: "Lead"),
                    LyricLine(id: 1, start: 4, end: 10, text: "Echo", part: .background),
                    LyricLine(id: 2, start: 8, end: 9, text: "Short lead"),
                    LyricLine(id: 3, start: 13, end: 14, text: "Next"),
                ]))
        #expect(gaps.count == 1)
        #expect(gaps.first?.start == 10)
        #expect(gaps.first?.end == 13)
        #expect(gaps.first?.followingLineIndex == 3)
    }

    @Test func wordEndsRevealSilenceWithinAnInferredLineEnd() {
        let gaps = LyricInterlude.gaps(
            in: Lyrics(
                timing: .word,
                lines: [
                    LyricLine(
                        id: 0, start: 0, end: 10, text: "Stay", words: [LyricWord(start: 0, end: 2, text: "Stay")]),
                    LyricLine(id: 1, start: 10, end: 11, text: "Here"),
                ]))
        #expect(gaps.count == 1)
        #expect(gaps.first?.start == 2)
        #expect(gaps.first?.end == 10)
    }

    @Test func detectionSortsTimeButPreservesOriginalArrayIndices() {
        let gaps = LyricInterlude.gaps(
            in: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 90, start: 10, end: 11, text: "Later"),
                    LyricLine(id: 80, start: 1, end: 4, text: "Earlier"),
                ]))
        #expect(gaps.count == 1)
        #expect(gaps.first?.followingLineIndex == 0)
        #expect(gaps.first?.start == 4)
        #expect(gaps.first?.end == 10)
    }

    @Test func missingEndsAndPlainLyricsDoNotInventGaps() {
        let lines = [
            LyricLine(id: 0, start: 0, end: nil, text: "One"),
            LyricLine(id: 1, start: 10, end: nil, text: "Two"),
        ]
        #expect(LyricInterlude.gaps(in: Lyrics(timing: .line, lines: lines)).isEmpty)
        #expect(LyricInterlude.gaps(in: Lyrics(timing: .plain, lines: lines)).isEmpty)
        #expect(LyricInterlude.gaps(in: Lyrics(timing: .line, lines: [])).isEmpty)
    }

    @Test func emptyAndInvalidLinesDoNotCoverVocals() {
        let gaps = LyricInterlude.gaps(
            in: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 0, start: 0, end: 30, text: " \n "),
                    LyricLine(id: 1, start: .nan, end: 30, text: "Invalid"),
                    LyricLine(id: 2, start: -2, end: 30, text: "Invalid"),
                    LyricLine(id: 3, start: 5, end: 6, text: "One"),
                    LyricLine(id: 4, start: 9, end: 10, text: "Two"),
                ]))
        #expect(gaps.map(\.followingLineIndex) == [3, 4])
        #expect(gaps.map(\.start) == [0, 6])
        #expect(gaps.map(\.end) == [5, 9])
    }

    @Test func dotsFillSequentiallyAndTheNextLineOwnsTheEnd() throws {
        let gaps = LyricInterlude.gaps(
            in: Lyrics(timing: .line, lines: [LyricLine(id: 0, start: 6, end: 8, text: "Begin")]))
        let gap = try #require(gaps.first)
        #expect(gap.contains(0))
        #expect(gap.contains(5.999))
        #expect(!gap.contains(6))
        #expect(!gap.contains(-1))
        #expect(!gap.contains(.nan))
        #expect(gap.dotProgress(0, at: 1) == 0.5)
        #expect(gap.dotProgress(1, at: 1) == 0)
        #expect(gap.dotProgress(0, at: 2) == 1)
        #expect(gap.dotProgress(1, at: 3) == 0.5)
        #expect(gap.dotProgress(2, at: 3) == 0)
        #expect(gap.dotProgress(2, at: 5) == 0.5)
        for index in 0..<3 {
            #expect(gap.dotProgress(index, at: -1) == 0)
            #expect(gap.dotProgress(index, at: 6) == 1)
        }
    }

    @Test func appearanceWaitsHalfASecondThenFadesIn() throws {
        let gap = try makeGap(duration: 6, start: 10)
        #expect(LyricInterlude.appearanceDelay == 0.5)
        #expect(gap.displayOpacity(at: 9) == 0)
        #expect(gap.displayOpacity(at: 10) == 0)
        #expect(gap.displayOpacity(at: 10.499) == 0)
        #expect(gap.displayOpacity(at: 10.5) == 0)
        let fadeMidpoint = gap.start + LyricInterlude.appearanceDelay + LyricInterlude.appearanceFadeDuration / 2
        #expect(abs(gap.displayOpacity(at: fadeMidpoint) - 0.5) < 1e-9)
        #expect(
            gap.displayOpacity(at: gap.start + LyricInterlude.appearanceDelay + LyricInterlude.appearanceFadeDuration)
                == 1)
        #expect(gap.displayOpacity(at: gap.end) == 0)
    }

    @Test(arguments: [3.0, 3.5, 4, 6, 8, 8.01, 12, 16, 17, 24, 60, 120])
    func breathingCompletesWholeSlowCycles(duration: Double) throws {
        let gap = try makeGap(duration: duration, start: 10)
        #expect(gap.breathingCycleCount >= 1)
        #expect(abs(gap.breathingPeriod * Double(gap.breathingCycleCount) - duration) < 1e-9)
        if duration >= 4 {
            #expect(gap.breathingPeriod >= 4)
            #expect(gap.breathingPeriod <= 8)
        } else {
            #expect(gap.breathingCycleCount == 1)
            #expect(gap.breathingPeriod == duration)
        }
        for cycle in 0..<gap.breathingCycleCount {
            let cycleStart = gap.start + Double(cycle) * gap.breathingPeriod
            #expect(abs(gap.breathingScale(at: cycleStart) - 1) < 1e-9)
            #expect(abs(gap.breathingScale(at: cycleStart + gap.breathingPeriod / 4) - 1.125) < 1e-9)
            #expect(abs(gap.breathingScale(at: cycleStart + gap.breathingPeriod / 2) - 1.25) < 1e-9)
            #expect(abs(gap.breathingScale(at: cycleStart + gap.breathingPeriod * 3 / 4) - 1.125) < 1e-9)
        }
        for sample in 0...1_000 {
            let scale = gap.breathingScale(at: gap.start + duration * Double(sample) / 1_000)
            #expect(scale >= 1 && scale <= 1.25)
        }
        #expect(abs(gap.breathingScale(at: gap.end - 0.000001) - 1) < 1e-9)
        #expect(gap.breathingScale(at: gap.end) == 1)
    }

    @Test func lightingUsesFullGapThirdsDespiteAppearanceDelay() throws {
        let gap = try makeGap(duration: 6)
        #expect(gap.displayOpacity(at: 0.5) == 0)
        #expect(gap.dotProgress(0, at: 0.5) == 0.25)
        #expect(abs(gap.dotOpacity(0, at: 0.5) - 0.375) < 1e-9)
        for index in 0..<3 {
            let thirdStart = Double(index) * 2
            #expect(gap.dotProgress(index, at: thirdStart) == 0)
            #expect(gap.dotOpacity(index, at: thirdStart) == 0.2)
            #expect(gap.dotProgress(index, at: thirdStart + 1) == 0.5)
            #expect(abs(gap.dotOpacity(index, at: thirdStart + 1) - 0.55) < 1e-9)
            #expect(gap.dotProgress(index, at: thirdStart + 2) == 1)
            #expect(abs(gap.dotOpacity(index, at: thirdStart + 2) - 0.9) < 1e-9)
        }
    }

    @Test func exitSwellsThenCollapsesAndFadesAtTheNextLyric() throws {
        let gap = try makeGap(duration: 6, start: 10)
        #expect(LyricInterlude.exitDuration == 1)
        let exitStart = gap.end - LyricInterlude.exitDuration
        let swellEnd = exitStart + LyricInterlude.exitSwellDuration
        #expect(gap.displayScale(at: exitStart) == gap.breathingScale(at: exitStart))
        #expect(gap.displayOpacity(at: exitStart) == 1)
        #expect(abs(gap.displayScale(at: swellEnd) - 1.25) < 1e-9)
        let collapseMidpoint = (swellEnd + gap.end) / 2
        #expect(abs(gap.displayScale(at: collapseMidpoint) - 0.825) < 1e-9)
        #expect(abs(gap.displayOpacity(at: gap.end - 0.5) - 0.5) < 1e-9)
        #expect(abs(gap.displayScale(at: gap.end - 0.000001) - 0.4) < 1e-9)
        #expect(gap.displayScale(at: gap.end) == 0.4)
        #expect(gap.displayOpacity(at: gap.end) == 0)
        #expect(gap.displayOpacity(at: gap.end + 1) == 0)
        #expect(!gap.contains(gap.end))
        for boundary in [exitStart, swellEnd] {
            #expect(
                abs(gap.displayScale(at: boundary - 0.000001) - gap.displayScale(at: boundary + 0.000001)) < 0.00001)
        }
    }

    @Test func reducedMotionOnlyFadesWithoutChangingScale() throws {
        let gap = try makeGap(duration: 6)
        for sample in 0...120 {
            let position = Double(sample) / 20
            #expect(gap.displayScale(at: position, reduceMotion: true) == 1)
        }
        #expect(gap.displayOpacity(at: 0.5) == 0)
        #expect(gap.displayOpacity(at: 1) == 1)
        #expect(abs(gap.displayOpacity(at: 5.5) - 0.5) < 1e-9)
        #expect(gap.displayOpacity(at: 6) == 0)
    }

    @Test func curvesAreBoundedFiniteAndIndependentOfSeekHistory() throws {
        let gap = try makeGap(duration: 6)
        let positions: [Double] = [5.8, 0.6, 4.2, 1, 6, -1, 2.5, 5.8, .nan, .infinity, -.infinity]
        let expectedScale = gap.displayScale(at: 5.8)
        let expectedOpacity = gap.displayOpacity(at: 5.8)
        for position in positions {
            let scale = gap.displayScale(at: position)
            let opacity = gap.displayOpacity(at: position)
            #expect(scale.isFinite && scale >= 0.4 && scale <= 1.25)
            #expect(opacity.isFinite && opacity >= 0 && opacity <= 1)
            #expect(gap.breathingScale(at: position).isFinite)
            for index in -1...3 {
                let lighting = gap.dotOpacity(index, at: position)
                #expect(lighting.isFinite && lighting >= 0.2 && lighting <= 0.9)
            }
        }
        #expect(gap.displayScale(at: 5.8) == expectedScale)
        #expect(gap.displayOpacity(at: 5.8) == expectedOpacity)
        let nonfinitePositions: [Double] = [.nan, .infinity, -.infinity]
        for position in nonfinitePositions {
            #expect(gap.displayScale(at: position) == 1)
            #expect(gap.displayOpacity(at: position) == 0)
            #expect(gap.dotProgress(0, at: position) == 0)
        }
    }

    private func makeGap(duration: Double, start: Double = 0) throws -> LyricInterlude {
        var lines: [LyricLine] = []
        if start > 0 {
            lines.append(LyricLine(id: 0, start: 0, end: start, text: "Before"))
        }
        lines.append(LyricLine(id: 1, start: start + duration, end: start + duration + 1, text: "After"))
        return try #require(LyricInterlude.gaps(in: Lyrics(timing: .line, lines: lines)).first)
    }
}
