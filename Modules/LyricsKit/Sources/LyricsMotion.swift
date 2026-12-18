import Foundation

/// Fill progress through a lyric word; it never affects text layout. The lift, glow and per-letter swell of held
/// words are `LyricsMotionTargets`'s.
public enum LyricsMotion {
    /// Continuous fill, or a switch at the word's start when motion is reduced.
    public static func wordProgress(
        start: TimeInterval, end: TimeInterval, at position: TimeInterval, reduceMotion: Bool = false
    ) -> Double {
        guard start.isFinite, end.isFinite, position.isFinite, position >= start else { return 0 }
        guard !reduceMotion, end > start else { return 1 }
        return min(1, max(0, (position - start) / (end - start)))
    }
}
