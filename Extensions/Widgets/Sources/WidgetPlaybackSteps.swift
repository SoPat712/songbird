import Foundation
import SongbirdModels

/// The playback states a timeline shows after the app last wrote one.
enum WidgetPlaybackSteps {
    /// How long past a song's end its state is still believed. The app writes a new one within a second of the next
    /// song, so later than this it isn't running any more.
    static let grace: TimeInterval = 60

    /// Each date the ring moves, and the state from then on; the first is `now`. A song that ended with nothing
    /// written after it shows paused at its end, where it kept a pause button until the app was next opened.
    static func steps(
        for playing: WidgetSnapshot.NowPlaying?, now: Date, minutes: Int = 15
    ) -> [(date: Date, playing: WidgetSnapshot.NowPlaying?)] {
        guard let playing, playing.isPlaying, let duration = playing.duration else { return [(now, playing)] }
        let end = playing.timestamp.addingTimeInterval(max(0, duration - playing.progress))
        let stops = end.addingTimeInterval(grace)
        var stopped = playing
        stopped.isPlaying = false
        stopped.progress = duration
        guard now < stops else { return [(now, stopped)] }
        var steps: [(date: Date, playing: WidgetSnapshot.NowPlaying?)] = [(now, playing)]
        for minute in 1..<max(1, minutes) {
            let date = now.addingTimeInterval(TimeInterval(minute * 60))
            guard date < stops else { break }
            steps.append((date, playing))
            if date >= end { break }
        }
        if stops < now.addingTimeInterval(TimeInterval(minutes * 60)) { steps.append((stops, stopped)) }
        return steps
    }
}
