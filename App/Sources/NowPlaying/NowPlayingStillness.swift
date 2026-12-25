import SwiftUI

/// When Now Playing last moved: a switch between the lyrics and Up next, a change of song, or its pieces on their way
/// to another size, under a finger or as the phone turns. Work that is out of sight waits until the screen has been
/// left alone for a moment, so it never lands on a motion.
///
/// The lyric rows of a pane that isn't showing are that work: built in batches, they cost the phone 14–42 ms a
/// batch, and they were built whenever their song arrived, under whatever the listener was pressing.
@MainActor
final class NowPlayingStillness {
    /// How long after a move the screen counts as still: the move's own motion and a little more.
    static let rest: Duration = .milliseconds(700)
    private var movedAt: ContinuousClock.Instant?
    /// The pieces are travelling, for as long as that takes.
    private(set) var isMoving = false
    #if canImport(UIKit)
    /// Where the lyrics leave the last song's rows, so they don't go in the skip's own turn.
    weak var retiredRows: LyricsRetiredRows?
    #endif

    func setMoving(_ moves: Bool, at instant: ContinuousClock.Instant = .now) {
        guard moves != isMoving else { return }
        isMoving = moves
        moved(at: instant)
    }

    func moved(at instant: ContinuousClock.Instant = .now) { movedAt = instant }

    func isStill(at instant: ContinuousClock.Instant = .now) -> Bool {
        guard !isMoving else { return false }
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
