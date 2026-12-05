import Foundation

/// Pure timing queries for lyrics, with independent lead and background intervals.
public struct LyricsTimeline: Sendable {
    /// The lyrics whose array indices are used by timing queries.
    public let lyrics: Lyrics
    private let intervals: [Interval]

    private struct Interval: Sendable {
        let start: TimeInterval?
        let end: TimeInterval?
        let hasText: Bool
    }

    /// Creates a timeline; queries use indices into the supplied lyrics.
    public init(lyrics: Lyrics) {
        self.lyrics = lyrics
        self.intervals = lyrics.lines.map { line in
            var nextSamePart: TimeInterval?
            var nextAnyPart: TimeInterval?
            if let start = line.start, line.end == nil {
                for candidate in lyrics.lines {
                    guard let candidateStart = candidate.start, candidateStart > start else { continue }
                    nextAnyPart = min(nextAnyPart ?? candidateStart, candidateStart)
                    if candidate.part == line.part {
                        nextSamePart = min(nextSamePart ?? candidateStart, candidateStart)
                    }
                }
            }
            return Interval(
                start: line.start,
                end: line.end ?? nextSamePart ?? (line.part == .background ? nextAnyPart : nil),
                hasText: !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        }
    }

    /// Returns the latest active lead line, or a background line when no lead is active.
    /// Intervals include their start and exclude their end; untimed lyrics and silence return nil.
    public func currentLineIndex(at position: TimeInterval) -> Int? {
        guard position.isFinite, lyrics.timing != .plain else { return nil }
        var lead: Int?
        var background: Int?
        for index in lyrics.lines.indices where isLineActive(lineIndex: index, at: position) {
            if lyrics.lines[index].part == .lead {
                if let previous = lead {
                    if (intervals[index].start ?? 0) > (intervals[previous].start ?? 0) { lead = index }
                } else {
                    lead = index
                }
            } else {
                if let previous = background {
                    if (intervals[index].start ?? 0) > (intervals[previous].start ?? 0) { background = index }
                } else {
                    background = index
                }
            }
        }
        return lead ?? background
    }

    /// Whether a nonempty line is active, including while another vocal part overlaps it.
    public func isLineActive(lineIndex: Int, at position: TimeInterval) -> Bool {
        guard lyrics.timing != .plain, position.isFinite, lyrics.lines.indices.contains(lineIndex) else { return false }
        let interval = intervals[lineIndex]
        guard let start = interval.start, start.isFinite, position >= start, interval.hasText else { return false }
        if let end = interval.end { return position < end }
        return true
    }

    /// Returns each word's clamped progress. Zero-duration words complete at their start.
    public func wordProgress(lineIndex: Int, at position: TimeInterval) -> [Double] {
        guard lyrics.lines.indices.contains(lineIndex) else { return [] }
        return lyrics.lines[lineIndex].words.map { Self.progress(start: $0.start, end: $0.end, at: position) }
    }

    /// Returns clamped progress through a line. An open-ended final line completes at its start.
    public func lineProgress(lineIndex: Int, at position: TimeInterval) -> Double {
        guard lyrics.lines.indices.contains(lineIndex), let start = lyrics.lines[lineIndex].start else { return 0 }
        return Self.progress(start: start, end: intervals[lineIndex].end ?? start, at: position)
    }

    private static func progress(start: TimeInterval, end: TimeInterval, at position: TimeInterval) -> Double {
        guard position.isFinite, start.isFinite, end.isFinite, position >= start else { return 0 }
        guard end > start else { return 1 }
        return min(1, max(0, (position - start) / (end - start)))
    }
}
