import Foundation

/// Layout-independent values shared by lyric words, held letters, and interlude dots.
public struct LyricsMotionValues: Equatable, Sendable {
    /// Fill progress from zero to one.
    public let progress: Double
    /// Visual scale around the unchanged baseline.
    public let scale: Double
    /// Vertical offset as a fraction of the font size; negative values move upward.
    public let height: Double
    /// Glow strength from zero to one.
    public let glow: Double

    /// Creates a set of visual values without changing text layout.
    public init(progress: Double, scale: Double, height: Double, glow: Double) {
        self.progress = progress
        self.scale = scale
        self.height = height
        self.glow = glow
    }

    /// The resting appearance before a word or dot begins.
    public static let unsung = LyricsMotionValues(progress: 0, scale: 0.96, height: 0.01, glow: 0)
}

/// Precise-clock targets whose drawn values follow through springs.
public enum LyricsMotionTargets {
    /// Swells through seventy percent, rises through ninety percent, and glows during the word.
    public static func word(progress: Double) -> LyricsMotionValues {
        let progress = clamped(progress)
        let scale =
            progress <= 0.7
            ? 0.96 + 0.065 * smoothStep(progress / 0.7)
            : 1.025 - 0.025 * smoothStep((progress - 0.7) / 0.3)
        let height = 0.01 - 0.027 * smoothStep(progress / 0.9)
        let glow = smoothStep(progress / 0.15) * (1 - smoothStep((progress - 0.6) / 0.4))
        return LyricsMotionValues(progress: progress, scale: scale, height: height, glow: glow)
    }

    /// Animates letters in words lasting at least one second and containing at most twelve characters.
    public static func heldLetterCount(for word: LyricWord) -> Int {
        guard word.start.isFinite, word.end.isFinite, word.end - word.start >= 1,
            word.text.count <= 12
        else { return 0 }
        return word.text.filter(\.isLetter).count
    }

    /// Advances equal letter slices after applying an ease-out sine to the word's progress.
    public static func letterProgress(wordProgress: Double, index: Int, count: Int) -> Double {
        guard count > 0, (0..<count).contains(index) else { return 0 }
        let eased = sin(clamped(wordProgress) * .pi / 2)
        return clamped(eased * Double(count) - Double(index))
    }

    /// Holds each reached letter's stronger glow until the word ends, with twice the sung height.
    public static func letter(wordProgress: Double, index: Int, count: Int) -> LyricsMotionValues {
        guard count > 0, (0..<count).contains(index) else { return .unsung }
        let wordProgress = clamped(wordProgress)
        let progress = letterProgress(wordProgress: wordProgress, index: index, count: count)
        let target = word(progress: progress)
        return LyricsMotionValues(
            progress: progress,
            scale: target.scale,
            height: 0.01 - 0.044 * smoothStep(progress / 0.9),
            glow: wordProgress < 1 ? smoothStep(progress / 0.15) : 0
        )
    }

    /// Adds the interlude's breath to the size target so breathing also passes through its spring.
    public static func dot(progress: Double, breathingScale: Double = 1) -> LyricsMotionValues {
        let target = word(progress: progress)
        let breath = breathingScale.isFinite ? max(0, breathingScale) : 1
        return LyricsMotionValues(
            progress: target.progress, scale: target.scale * breath, height: target.height, glow: target.glow)
    }

    /// The leading edge of a twenty-percent-wide sweep, expressed as a fraction of the word's width.
    public static func sweepLeadingEdge(progress: Double) -> Double {
        -0.2 + 1.2 * clamped(progress)
    }

    private static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    private static func smoothStep(_ value: Double) -> Double {
        let value = clamped(value)
        return value * value * (3 - 2 * value)
    }
}
