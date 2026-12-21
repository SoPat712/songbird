import Foundation
import SongbirdModels
import Testing

struct WidgetPlaybackStepsTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func playing(
        progress: TimeInterval, duration: TimeInterval?, written: TimeInterval = 0, isPlaying: Bool = true
    ) -> WidgetSnapshot.NowPlaying {
        WidgetSnapshot.NowPlaying(
            id: "s", title: "Song", artist: "Artist", isPlaying: isPlaying, progress: progress, duration: duration,
            timestamp: now.addingTimeInterval(-written))
    }

    @Test func nothingPlayingAndPausedNeedOneEntry() {
        #expect(WidgetPlaybackSteps.steps(for: nil, now: now).count == 1)
        let paused = WidgetPlaybackSteps.steps(
            for: playing(progress: 20, duration: 200, written: 90_000, isPlaying: false), now: now)
        #expect(paused.count == 1)
        #expect(paused.first?.playing?.progress == 20)
    }

    @Test func aSongMovesEachMinuteThenStopsAfterItsEnd() {
        let steps = WidgetPlaybackSteps.steps(for: playing(progress: 20, duration: 200), now: now)
        #expect(steps.map { $0.date.timeIntervalSince(now) } == [0, 60, 120, 180, 240])
        #expect(steps.map { $0.playing?.isPlaying } == [true, true, true, true, false])
        #expect(steps.last?.playing?.fraction(at: now) == 1)
    }

    @Test func aLongSongStaysPlayingUntilTheNextReload() {
        let steps = WidgetPlaybackSteps.steps(for: playing(progress: 0, duration: 7_200), now: now)
        #expect(steps.count == 15)
        #expect(steps.allSatisfy { $0.playing?.isPlaying == true })
    }

    @Test func aStateLeftBehindShowsPaused() {
        let steps = WidgetPlaybackSteps.steps(for: playing(progress: 20, duration: 200, written: 3_600), now: now)
        #expect(steps.count == 1)
        #expect(steps.first?.playing?.isPlaying == false)
    }

    @Test func anUnknownLengthIsLeftAlone() {
        let steps = WidgetPlaybackSteps.steps(for: playing(progress: 20, duration: nil, written: 3_600), now: now)
        #expect(steps.count == 1)
        #expect(steps.first?.playing?.isPlaying == true)
    }
}
