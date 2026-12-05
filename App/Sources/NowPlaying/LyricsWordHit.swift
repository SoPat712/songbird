import Foundation

/// Maps a text-local tap to a timed word, falling back to the line's start.
enum LyricsWordHit {
    struct Frame: Equatable, Sendable {
        let start: TimeInterval
        let rect: CGRect
    }

    static func start(at point: CGPoint, frames: [Frame], lineStart: TimeInterval) -> TimeInterval {
        var nearestStart = lineStart
        var nearestDistance = CGFloat.infinity
        for frame in frames where frame.rect.insetBy(dx: -6, dy: -6).contains(point) {
            let dx = max(0, max(frame.rect.minX - point.x, point.x - frame.rect.maxX))
            let dy = max(0, max(frame.rect.minY - point.y, point.y - frame.rect.maxY))
            let distance = dx * dx + dy * dy
            if distance < nearestDistance {
                nearestStart = frame.start
                nearestDistance = distance
            }
        }
        return nearestStart
    }

    /// Where a tap on a line seeks to. On the line being sung, or one still to come, a tap on a word seeks to that
    /// word. A line already sung starts over from its beginning wherever in it the tap fell: its last words are
    /// the ones nearest the line being sung, and a tap there brought the line back for a split second before the
    /// next one took over again, which read as no move at all, and as a hang and a late snap when tapped again
    /// while the rows were still moving.
    static func seekTime(
        at point: CGPoint, frames: [Frame], lineStart: TimeInterval, playingLineStart: TimeInterval?
    ) -> TimeInterval {
        if let playingLineStart, lineStart < playingLineStart { return lineStart }
        return start(at: point, frames: frames, lineStart: lineStart)
    }
}
