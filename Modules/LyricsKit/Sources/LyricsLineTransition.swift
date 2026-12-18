import Foundation

/// Timing shared by line emphasis and automatic lyric following.
public struct LyricsLineTransition: Sendable {
    /// Maximum preparation time before a line's first word after an interlude.
    public static let lead: TimeInterval = 0.6
    /// In a gap too short for interlude dots, the next line takes over this long after the last word ends.
    public static let handoffHold: TimeInterval = 0.25
    /// With no gap, the next line takes over this long before its first word; the outgoing last word keeps
    /// filling as it fades (a fifth of a second to get ready for the new line).
    public static let backToBackLead: TimeInterval = 0.2
    /// Duration of the default line-emphasis transition.
    public static let duration: TimeInterval = 0.4
    /// Response of the critically damped vertical following spring.
    public static let response: TimeInterval = 0.40
    /// Response when consecutive line changes are less than half a second apart.
    public static let rapidResponse: TimeInterval = 0.34
    /// Maximum interval between line changes that uses the quicker spring.
    public static let rapidChangeInterval: TimeInterval = 0.5
    /// Critical damping keeps the following ripple from overshooting.
    public static let dampingFraction = 1.0
    /// Step between visible rows in the following ripple (was 0.05 s; the wave came back a little faster).
    public static let rowDelay: TimeInterval = 0.035
    /// Each step after the current row is five percent shorter.
    public static let rowDelayDecay = 0.95

    private struct Handoff: Sendable {
        let start: TimeInterval
        let advance: TimeInterval
    }

    private let handoffs: [Handoff]
    /// Each line start's handoff time, for lookups by start; the first line at a start wins, as in `handoffs`.
    private let handoffTimesByStart: [TimeInterval: TimeInterval]
    private let interludes: [LyricInterlude]

    /// Caches lead-line boundaries; missing ends imply continuous vocals until the next lead.
    public init(lyrics: Lyrics) {
        let interludes = LyricInterlude.gaps(in: lyrics)
        self.interludes = interludes
        let timed = lyrics.lines.filter {
            guard let start = $0.start, start.isFinite, start >= 0 else { return false }
            return !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let leads = timed.filter { $0.part == .lead }
        let lines = (leads.isEmpty ? timed : leads).sorted { ($0.start ?? 0) < ($1.start ?? 0) }
        handoffs =
            lyrics.timing == .plain
            ? []
            : lines.enumerated().compactMap { index, line in
                guard let start = line.start else { return nil }
                let previousEnd: TimeInterval
                var previousStart = start
                if index > 0 {
                    let previous = lines[index - 1]
                    previousStart = min(start, previous.start ?? start)
                    let wordEnd = previous.words.filter {
                        !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                    .map(\.end).filter { $0.isFinite && $0 >= (previous.start ?? 0) }.max()
                    previousEnd =
                        previous.end.flatMap { $0.isFinite && $0 >= (previous.start ?? 0) ? $0 : nil } ?? wordEnd
                        ?? start
                } else {
                    previousEnd = 0
                }
                let gap = max(0, start - previousEnd)
                // After an interlude the dots own the gap; otherwise the next line is big soon after the last word.
                let followsInterlude = interludes.contains { $0.end == start }
                // Overlapping leads (a duet) keep their real start; a line stays current for at least half its length.
                let early = previousEnd <= start ? min(Self.backToBackLead, (start - previousStart) / 2) : 0
                let advance =
                    followsInterlude
                    ? min(Self.lead, gap) : max(early, min(Self.lead, gap), gap - Self.handoffHold)
                return Handoff(start: start, advance: advance)
            }
        handoffTimesByStart = Dictionary(handoffs.map { ($0.start, $0.start - $0.advance) }) { first, _ in first }
    }

    /// The playback positions at which each lead line takes over.
    public var handoffTimes: [TimeInterval] { handoffs.map { $0.start - $0.advance } }

    /// When the lead line starting at `start` takes over from the line before it.
    public func handoffTime(forLineStartingAt start: TimeInterval) -> TimeInterval? {
        handoffTimesByStart[start]
    }

    /// Advances only the upcoming lead, preserving the real beginning of every interlude.
    public func selectionPosition(at position: TimeInterval) -> TimeInterval {
        guard position.isFinite, let nextIndex = handoffs.firstIndex(where: { $0.start > position }) else {
            return position
        }
        let next = handoffs[nextIndex]
        var ledPosition = position + next.advance
        // Never past the line after the upcoming one. A short line after a gap ("Hey", 380 ms, taking over a second
        // early) led past its own end into the next line, so the lyrics went to "Ooh", back to "Hey", then on to
        // "Ooh" again.
        if let following = handoffs[(nextIndex + 1)...].first(where: { $0.start > next.start }) {
            ledPosition = min(ledPosition, following.start.nextDown)
        }
        if let nextGap = interludes.first(where: { position < $0.start && ledPosition >= $0.start }) {
            return nextGap.start.nextDown
        }
        return ledPosition
    }

    /// Starts at the top visible row, with constant steps above the current row and decaying steps below it.
    public static func delay(forRow row: Int, currentRow: Int, firstVisibleRow: Int) -> TimeInterval {
        guard row > firstVisibleRow else { return 0 }
        let constantSteps = max(0, min(row, currentRow) - firstVisibleRow)
        let decayingSteps = max(0, row - max(currentRow, firstVisibleRow))
        let firstStep = pow(rowDelayDecay, Double(max(0, firstVisibleRow - currentRow)))
        let decayingDelay = firstStep * (1 - pow(rowDelayDecay, Double(decayingSteps))) / (1 - rowDelayDecay)
        return rowDelay * (Double(constantSteps) + decayingDelay)
    }

    /// Chooses the following response from monotonic elapsed time between line changes.
    public static func springResponse(after interval: TimeInterval?) -> TimeInterval {
        guard let interval, interval.isFinite, interval >= 0, interval < rapidChangeInterval else { return response }
        return rapidResponse
    }
}
