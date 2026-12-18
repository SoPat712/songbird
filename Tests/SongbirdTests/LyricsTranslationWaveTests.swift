import Testing

struct LyricsTranslationWaveTests {
    @Test func nothingShowsBeforeTheFirstArrival() {
        let wave = LyricsTranslationWave()

        #expect(!wave.isShown)
        #expect(wave.pose(row: 3, at: 10) == .hidden)
    }

    @Test func translationsArriveOutFromTheCurrentLineAndSettleInPlace() {
        var wave = LyricsTranslationWave()
        wave.show(from: 4, at: 100, reduceMotion: false)

        let early = 100 + LyricsTranslationWave.stagger * 1.5
        let current = wave.pose(row: 4, at: early)
        let neighbor = wave.pose(row: 5, at: early)
        let further = wave.pose(row: 2, at: early)
        #expect(current.opacity > neighbor.opacity)
        #expect(neighbor.opacity > 0)
        #expect(further.opacity == 0)
        // Each one starts above its place, under its lyric, and comes down.
        #expect(current.offset < 0)
        #expect(current.offset > -LyricsTranslationWave.travel)
        #expect(further.offset == -LyricsTranslationWave.travel)
        #expect(current.isAnimating && further.isAnimating)

        // The furthest rows wait no longer than the longest delay.
        let done = 100 + LyricsTranslationWave.longestDelay + LyricsTranslationWave.fadeIn + 0.001
        for row in [0, 4, 5, 60] {
            #expect(wave.pose(row: row, at: done) == .init(opacity: 1, offset: 0, isAnimating: false))
        }
    }

    @Test func leavingFadesEveryRowTogetherFromWhereItHadReached() {
        var wave = LyricsTranslationWave()
        wave.show(from: 0, at: 0, reduceMotion: false)
        // Row 0 has arrived; row 3 is partway in.
        let leaving = LyricsTranslationWave.stagger * 3 + LyricsTranslationWave.fadeIn * 0.4
        let partway = wave.pose(row: 3, at: leaving)
        #expect(partway.opacity > 0 && partway.opacity < 1)

        #expect(wave.hide(at: leaving) == LyricsTranslationWave.fadeOut)
        #expect(!wave.isShown)
        #expect(
            wave.pose(row: 3, at: leaving) == .init(opacity: partway.opacity, offset: partway.offset, isAnimating: true)
        )
        let half = wave.pose(row: 3, at: leaving + LyricsTranslationWave.fadeOut / 2)
        #expect(abs(half.opacity - partway.opacity / 2) < 0.001)
        let gone = leaving + LyricsTranslationWave.fadeOut + 0.001
        #expect(wave.pose(row: 0, at: gone).opacity == 0)
        #expect(!wave.pose(row: 0, at: gone).isAnimating)
        // Leaving again takes no time, so the stage doesn't wait for nothing.
        #expect(wave.hide(at: leaving + 1) == 0)
    }

    @Test func hidingWithNothingShownTakesNoTime() {
        var wave = LyricsTranslationWave()

        #expect(wave.hide(at: 5) == 0)
        #expect(wave.pose(row: 0, at: 6) == .hidden)
    }

    @Test func reduceMotionFadesEveryRowAtOnceWithoutTravel() {
        var wave = LyricsTranslationWave()
        wave.show(from: 2, at: 50, reduceMotion: true)

        let half = 50 + LyricsTranslationWave.plainFade / 2
        #expect(wave.pose(row: 2, at: half) == wave.pose(row: 40, at: half))
        #expect(wave.pose(row: 40, at: half).offset == 0)
        #expect(abs(wave.pose(row: 40, at: half).opacity - 0.5) < 0.001)
        #expect(
            wave.pose(row: 40, at: 50.001 + LyricsTranslationWave.plainFade)
                == .init(opacity: 1, offset: 0, isAnimating: false))
    }

    @Test func aResetHidesAtOnce() {
        var wave = LyricsTranslationWave()
        wave.show(from: 0, at: 0, reduceMotion: false)
        wave.reset()

        #expect(!wave.isShown)
        #expect(wave.pose(row: 0, at: 10) == .hidden)
    }
}
