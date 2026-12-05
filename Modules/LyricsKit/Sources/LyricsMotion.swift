import Foundation

/// Visual transforms and fill progress for one letter of a held lyric word.
public struct LyricsLetterMotion: Sendable {
    /// Clamped progress through this letter's share of the word.
    public let progress: Double
    /// Distance above the unchanged text baseline, in points.
    public let lift: Double
    /// Visual scale around the letter's baseline.
    public let scale: Double
}

/// Pure display-time curves for lyric words; none of these values affect text layout.
public enum LyricsMotion {
    /// Continuous fill, or a switch at the word's start when motion is reduced.
    public static func wordProgress(start: TimeInterval, end: TimeInterval, at position: TimeInterval, reduceMotion: Bool = false) -> Double {
        guard start.isFinite, end.isFinite, position.isFinite, position >= start else { return 0 }
        guard !reduceMotion, end > start else { return 1 }
        return clamped((position - start) / (end - start))
    }

    /// Rises 2.2 points with an ease-out, then settles to 1.5 points over 0.4 seconds.
    public static func wordLift(start: TimeInterval, end: TimeInterval, at position: TimeInterval) -> Double {
        guard start.isFinite, end.isFinite, position.isFinite, end > start, position >= start else { return 0 }
        let riseDuration = max(0.35, (end - start) * 0.6)
        let lift = 2.2 * easeOut((position - start) / riseDuration)
        // Very short words finish their minimum glide while the slight settle eases in.
        return lift - (2.2 - 1.5) * smoothStep((position - end) / 0.4)
    }

    /// Full glow during the word, fading to zero in the 0.4 seconds after it ends.
    public static func wordGlow(start: TimeInterval, end: TimeInterval, at position: TimeInterval) -> Double {
        guard start.isFinite, end.isFinite, position.isFinite, end > start, position >= start else { return 0 }
        return 1 - smoothStep((position - end) / 0.4)
    }

    /// The number of letters to animate, or zero unless a word lasts at least 1.2 seconds and has two letters.
    public static func heldLetterCount(for word: LyricWord) -> Int {
        guard word.start.isFinite, word.end.isFinite, word.end >= word.start + 1.2 else { return 0 }
        let count = word.text.filter(\.isLetter).count
        return count >= 2 ? count : 0
    }

    /// Gives each letter an equal share of a held word, leaving unreached letters at the baseline.
    public static func letterMotion(
        start: TimeInterval, end: TimeInterval, letterIndex: Int, letterCount: Int, at position: TimeInterval
    ) -> LyricsLetterMotion {
        guard start.isFinite, end.isFinite, position.isFinite, end > start,
              letterCount > 0, (0..<letterCount).contains(letterIndex) else {
            return LyricsLetterMotion(progress: 0, lift: 0, scale: 1)
        }
        let duration = (end - start) / Double(letterCount)
        let letterStart = start + Double(letterIndex) * duration
        let progress = wordProgress(start: letterStart, end: letterStart + duration, at: position)
        guard position >= letterStart else { return LyricsLetterMotion(progress: 0, lift: 0, scale: 1) }
        if progress >= 1 {
            let lift = 2.2 + (1.5 - 2.2) * smoothStep((position - end) / 0.4)
            return LyricsLetterMotion(progress: 1, lift: lift, scale: 1)
        }
        let swell = pow(sin(.pi * progress), 2)
        return LyricsLetterMotion(progress: progress, lift: 2.2 * easeOut(progress) + 1.6 * swell, scale: 1 + 0.08 * swell)
    }

    private static func clamped(_ value: Double) -> Double { min(1, max(0, value)) }

    private static func easeOut(_ value: Double) -> Double {
        1 - pow(1 - clamped(value), 3)
    }

    private static func smoothStep(_ value: Double) -> Double {
        let value = clamped(value)
        return value * value * (3 - 2 * value)
    }
}
