import CoreGraphics
import Foundation

/// A progress bar that runs by itself to the end of a short song.
///
/// The player says its position ten times a second. In a song of three minutes each of those steps is under a pixel;
/// in one of seven seconds it is five points, and the bar moved in jerks. There one animation runs from where the bar
/// is to its end, and the positions only check it.
struct NowPlayingBarRun: Equatable {
    let total: TimeInterval
    /// The part played when the run began.
    let start: Double
    let startedAt: TimeInterval

    /// How far the bar may be from the player's position before it is set right: more than a late report, less than a
    /// seek.
    static let tolerance: TimeInterval = 0.25
    private static let reportInterval: TimeInterval = 0.1

    func fraction(at now: TimeInterval) -> Double { min(1, max(0, start + (now - startedAt) / total)) }

    /// How long the run takes from its start.
    var duration: TimeInterval { max(0, (1 - start) * total) }

    func agrees(with fraction: Double, total: TimeInterval, at now: TimeInterval) -> Bool {
        total == self.total && abs(self.fraction(at: now) - fraction) * total <= Self.tolerance
    }

    /// Whether a report moves the bar far enough to be seen as a step. A longer song's bar stays still between them,
    /// which costs nothing.
    static func isNeeded(total: TimeInterval, width: CGFloat, scale: CGFloat) -> Bool {
        total.isFinite && total > 0 && width * scale * reportInterval / total >= 0.75
    }
}
