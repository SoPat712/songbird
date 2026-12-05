import SwiftUI

/// When Now Playing last moved: a switch between the cover, the lyrics and Up next, or a change of song. Work that
/// is out of sight waits until the screen has been left alone for a moment, so it never lands on a switch.
///
/// The lyric rows of a pane that isn't showing are that work: built in batches, they cost the phone 14–42 ms a
/// batch (2026-11-19), and they were built whenever their song arrived, under whatever the listener was pressing.
@MainActor
final class NowPlayingStillness {
    /// How long after a move the screen counts as still: the move's own motion and a little more.
    static let rest: Duration = .milliseconds(700)
    private var movedAt: ContinuousClock.Instant?

    func moved(at instant: ContinuousClock.Instant = .now) { movedAt = instant }

    func isStill(at instant: ContinuousClock.Instant = .now) -> Bool {
        guard let movedAt else { return true }
        return movedAt.duration(to: instant) >= Self.rest
    }
}

private struct NowPlayingStillnessKey: EnvironmentKey {
    static let defaultValue: NowPlayingStillness? = nil
}

extension EnvironmentValues {
    /// Now Playing's own; nil anywhere else, where nothing waits.
    var nowPlayingStillness: NowPlayingStillness? {
        get { self[NowPlayingStillnessKey.self] }
        set { self[NowPlayingStillnessKey.self] = newValue }
    }
}
