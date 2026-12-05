import CoreGraphics
import Foundation

/// How translated lines arrive and leave on the layer renderer. Each one fades in while it settles down from under its
/// lyric, row after row out from the current line; all of them fade out together. It is played per display frame on
/// each translation's own layer, so showing or hiding translations changes no row's content or blurred copies.
/// Fading them inside the hosted rows replaced every row's content twice per switch, and a blurred row whose copies
/// were remade during the fade jumped to full strength.
struct LyricsTranslationWave: Sendable {
    struct Pose: Equatable, Sendable {
        var opacity: Float
        var offset: CGFloat
        var isAnimating: Bool

        static let hidden = Pose(opacity: 0, offset: 0, isAnimating: false)
    }

    static let fadeIn: TimeInterval = 0.38
    static let fadeOut: TimeInterval = 0.18
    /// Each row further from the current line starts this much later, up to `longestDelay`.
    static let stagger: TimeInterval = 0.04
    static let longestDelay: TimeInterval = 0.28
    /// How far above its place a translation starts, so it comes out from under its line as the rows part.
    static let travel: CGFloat = 7
    /// Reduce Motion: one plain fade for every row, with no travel.
    static let plainFade: TimeInterval = 0.2

    private struct Arrival: Sendable {
        var start: TimeInterval
        var origin: Int
        var reduceMotion: Bool
    }

    private var arrival: Arrival?
    /// Set while leaving and after it, so each row fades from wherever its arrival had reached.
    private var leftAt: TimeInterval?

    var isShown: Bool { arrival != nil && leftAt == nil }

    mutating func show(from origin: Int, at time: TimeInterval, reduceMotion: Bool) {
        arrival = Arrival(start: time, origin: origin, reduceMotion: reduceMotion)
        leftAt = nil
    }

    /// Starts the translations leaving and returns how long that takes; with none shown it takes no time.
    @discardableResult
    mutating func hide(at time: TimeInterval) -> TimeInterval {
        guard isShown else { return 0 }
        leftAt = time
        return Self.fadeOut
    }

    /// Hidden at once, for a new song or a stage that left the screen.
    mutating func reset() {
        arrival = nil
        leftAt = nil
    }

    func pose(row: Int, at time: TimeInterval) -> Pose {
        guard let arrival else { return .hidden }
        let arrived = Self.pose(arrival, row: row, at: min(time, leftAt ?? time))
        guard let leftAt else { return arrived }
        let progress = min(1, max(0, (time - leftAt) / Self.fadeOut))
        return Pose(opacity: arrived.opacity * Float(1 - progress), offset: arrived.offset, isAnimating: progress < 1)
    }

    private static func pose(_ arrival: Arrival, row: Int, at time: TimeInterval) -> Pose {
        if arrival.reduceMotion {
            let progress = min(1, max(0, (time - arrival.start) / plainFade))
            return Pose(opacity: Float(progress), offset: 0, isAnimating: progress < 1)
        }
        let delay = min(longestDelay, Double(abs(row - arrival.origin)) * stagger)
        let progress = min(1, max(0, (time - arrival.start - delay) / fadeIn))
        // Eases out like the rows' own entrance: quick to appear, slow to settle.
        let eased = 1 - pow(1 - progress, 3)
        return Pose(opacity: Float(eased), offset: -travel * CGFloat(1 - eased), isAnimating: progress < 1)
    }
}
