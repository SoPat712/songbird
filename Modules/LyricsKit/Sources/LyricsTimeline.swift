import Foundation

/// Pure timing queries for lyrics, with independent lead and background intervals.
public struct LyricsTimeline: Sendable {
    /// The lyrics whose array indices are used by timing queries.
    public let lyrics: Lyrics
    private let intervals: [Interval]
    /// The lead lines another lead comes in over while they are still sung, as in a duet, with the moment each ends.
    private let sungOver: [Int: TimeInterval]
    /// An end this much past the next line's beginning is loose timing, not a second voice.
    private static let looseEnd: TimeInterval = 0.4
    /// A voice still sung when a later one ends is gone back to only when it has this much left to itself.
    private static let briefReturn: TimeInterval = 2
    /// The lead lines that begin and end while another lead line goes on.
    private let innerLeads: [Int: [Int]]
    /// The moment the voice of each lead line with an end is done.
    private let voiceEnds: [Int: TimeInterval]

    private struct Interval: Sendable {
        let start: TimeInterval?
        let end: TimeInterval?
        let hasText: Bool
    }

    /// Creates a timeline; queries use indices into the supplied lyrics.
    public init(lyrics: Lyrics) {
        self.lyrics = lyrics
        let intervals = lyrics.lines.map { line in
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
        self.intervals = intervals
        let leads = lyrics.lines.indices.filter { lyrics.lines[$0].part == .lead && intervals[$0].hasText }
        var voiceEnds: [Int: TimeInterval] = [:]
        var sungOver: [Int: TimeInterval] = [:]
        for index in leads {
            guard let start = intervals[index].start, let lineEnd = intervals[index].end else { continue }
            // Some sources let a line end well after its last word; the voice is what counts here.
            let end = lyrics.lines[index].words.map(\.end).filter(\.isFinite).max().map { min($0, lineEnd) } ?? lineEnd
            voiceEnds[index] = end
            let isSungOver = leads.contains { other in
                guard other != index, let next = intervals[other].start else { return false }
                return next >= start && end - next > Self.looseEnd
            }
            if isSungOver { sungOver[index] = end }
        }
        var innerLeads: [Int: [Int]] = [:]
        for outer in leads {
            guard let start = intervals[outer].start, let end = intervals[outer].end else { continue }
            let inner = leads.filter { index in
                guard let innerStart = intervals[index].start, let innerEnd = intervals[index].end else { return false }
                return innerStart > start && innerEnd < end
            }
            if !inner.isEmpty { innerLeads[outer] = inner }
        }
        self.innerLeads = innerLeads
        self.voiceEnds = voiceEnds
        self.sungOver = sungOver
    }

    /// Returns the latest active lead line, or a background line when no lead is active. When a voice ends inside a
    /// longer one, its line stays the current one unless the longer one goes on alone for a while: the page went back
    /// and forth between the two.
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
        guard let lead else { return background }
        return laterLeadToStayWith(insteadOf: lead, at: position) ?? lead
    }

    /// The lead that began after `lead` and has ended inside it, while going back to `lead` isn't worth the way.
    private func laterLeadToStayWith(insteadOf lead: Int, at position: TimeInterval) -> Int? {
        let ended = innerLeads[lead]?.filter { (intervals[$0].end ?? .infinity) <= position }
            .max { (intervals[$0].start ?? 0, $0) < (intervals[$1].start ?? 0, $1) }
        guard let ended, let end = intervals[ended].end else { return nil }
        let nextStart = voiceEnds.keys.compactMap { intervals[$0].start }.filter { $0 > position }.min()
        let leftToSing = min(voiceEnds[lead] ?? .infinity, nextStart ?? .infinity) - end
        return leftToSing < Self.briefReturn ? ended : nil
    }

    /// In silence between two lines, the lead line that was the current one until the last voice ended.
    public func lastLeadIndex(at position: TimeInterval) -> Int? {
        let ends = voiceEnds.keys.compactMap { index in
            intervals[index].start.flatMap { $0 <= position ? intervals[index].end : nil }
        }
        guard let end = ends.filter({ $0 <= position }).max(), let last = currentLineIndex(at: end.nextDown),
            lyrics.lines[last].part == .lead
        else { return nil }
        return last
    }

    /// Whether a nonempty line is active, including while another vocal part overlaps it.
    public func isLineActive(lineIndex: Int, at position: TimeInterval) -> Bool {
        guard lyrics.timing != .plain, position.isFinite, lyrics.lines.indices.contains(lineIndex) else { return false }
        let interval = intervals[lineIndex]
        guard let start = interval.start, start.isFinite, position >= start, interval.hasText else { return false }
        if let end = interval.end { return position < end }
        return true
    }

    /// Whether a lead line is still sung although another one has come in: both voices of a duet are lit.
    public func isSungAlong(lineIndex: Int, at position: TimeInterval) -> Bool {
        guard let end = sungOver[lineIndex], position < end else { return false }
        return isLineActive(lineIndex: lineIndex, at: position)
    }

    /// The lead lines sung at this moment beside the current one.
    public func linesSungAlong(at position: TimeInterval) -> [Int] {
        guard !sungOver.isEmpty, let current = currentLineIndex(at: position) else { return [] }
        return sungOver.keys.filter { $0 != current && isSungAlong(lineIndex: $0, at: position) }.sorted()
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
