import Foundation

/// The playing song's lyrics as the Watch shows them: the lead lines, each word's sweep, and a schedule of what
/// the sung-line row shows, worked out on the iPhone with the mini player's own rules so the two always agree.
public struct WatchLyrics: Codable, Hashable, Sendable {
    public enum Timing: String, Codable, Sendable {
        case word, line, plain
    }

    /// A word, or the text between words.
    public struct Piece: Codable, Hashable, Sendable {
        public var text: String
        /// When the sweep starts and finishes crossing this word; nil for spaces, punctuation and untimed lines.
        public var start: TimeInterval?
        public var end: TimeInterval?

        public init(_ text: String, start: TimeInterval? = nil, end: TimeInterval? = nil) {
            self.text = text
            self.start = start
            self.end = end
        }

        /// How far the sweep has crossed this word, from 0 to 1; nil for untimed text.
        public func progress(at position: TimeInterval) -> Double? {
            guard let start, let end else { return nil }
            guard end > start else { return position >= start ? 1 : 0 }
            return min(1, max(0, (position - start) / (end - start)))
        }
    }

    public struct Line: Codable, Hashable, Sendable {
        /// Where tapping the line seeks; nil when untimed.
        public var start: TimeInterval?
        public var pieces: [Piece]

        public init(start: TimeInterval?, pieces: [Piece]) {
            self.start = start
            self.pieces = pieces
        }

        public var text: String { pieces.map(\.text).joined() }

        public var isWordTimed: Bool { pieces.contains { $0.start != nil } }

        /// The share of the line's characters the sweep has crossed, as the mini player measures it. Once the
        /// last word is sung the whole line counts, including punctuation after it.
        public func sungFraction(at position: TimeInterval) -> Double {
            let total = pieces.reduce(0) { $0 + $1.text.count }
            guard total > 0, position.isFinite else { return 0 }
            if let last = pieces.last(where: { $0.start != nil }), last.progress(at: position) == 1 { return 1 }
            var offset = 0
            var sung = 0.0
            for piece in pieces {
                if let progress = piece.progress(at: position) {
                    guard progress > 0 else { break }
                    sung = Double(offset) + Double(piece.text.count) * progress
                }
                offset += piece.text.count
            }
            return sung / Double(total)
        }
    }

    /// An intro or interlude: the dots fill across it, with line `next` beneath them.
    public struct Gap: Codable, Hashable, Sendable {
        public var next: Int
        public var start: TimeInterval
        public var end: TimeInterval

        public init(next: Int, start: TimeInterval, end: TimeInterval) {
            self.next = next
            self.start = start
            self.end = end
        }

        public func progress(at position: TimeInterval) -> Double {
            guard end > start else { return 1 }
            return min(1, max(0, (position - start) / (end - start)))
        }
    }

    /// From `at` until the next cue the sung-line row shows `line` (with the line after it beneath), the dots of
    /// `gap`, or, with neither, the song's title.
    public struct Cue: Codable, Hashable, Sendable {
        public var at: TimeInterval
        public var line: Int?
        public var gap: Gap?

        public init(at: TimeInterval, line: Int? = nil, gap: Gap? = nil) {
            self.at = at
            self.line = line
            self.gap = gap
        }
    }

    /// What the sung-line row shows at one position.
    public enum Moment: Hashable, Sendable {
        /// The index of the line being sung.
        case line(Int)
        case gap(Gap)
        /// Before or after the lyrics, or untimed: the song's title instead.
        case silent
    }

    public var songID: String
    public var timing: Timing
    public var lines: [Line]
    /// In time order; empty for untimed lyrics.
    public var cues: [Cue]

    public init(songID: String, timing: Timing, lines: [Line], cues: [Cue] = []) {
        self.songID = songID
        self.timing = timing
        self.lines = lines
        self.cues = cues
    }

    public func moment(at position: TimeInterval) -> Moment {
        guard position.isFinite, let index = cueIndex(atOrBefore: position) else { return .silent }
        let cue = cues[index]
        if let line = cue.line, lines.indices.contains(line) { return .line(line) }
        if let gap = cue.gap, lines.indices.contains(gap.next) { return .gap(gap) }
        return .silent
    }

    /// The line after `line`, if there is one.
    public func line(after line: Int) -> Int? {
        lines.indices.contains(line + 1) ? line + 1 : nil
    }

    /// How many lines are behind the playhead, which the lyrics page dims: every line before the one being
    /// sung, or before the line a gap leads to.
    public func finishedCount(at position: TimeInterval) -> Int {
        switch moment(at: position) {
        case .line(let index): index
        case .gap(let gap): gap.next
        case .silent: timing == .plain ? 0 : lines.prefix { ($0.start ?? .infinity) <= position }.count
        }
    }

    /// When the moment next changes after `position`, for a timeline that wakes only then.
    public func changes(after position: TimeInterval, limit: Int = 16) -> [TimeInterval] {
        guard position.isFinite else { return [] }
        let first = (cueIndex(atOrBefore: position) ?? -1) + 1
        return cues[min(first, cues.count)...].prefix(limit).map(\.at)
    }

    /// `date`, then each time the moment changes after it, for a timeline that redraws only then; just `date` while
    /// paused. A date holds less than the position it stands for, so half of them fell a hair short of their line, and
    /// the line before stayed lit until the next one: each is a millisecond late instead.
    public func changeDates(from date: Date, anchor: WatchPlaybackAnchor) -> [Date] {
        guard anchor.rate > 0 else { return [date] }
        return [date]
            + changes(after: anchor.position(at: date), limit: .max).compactMap { anchor.date(reaching: $0 + 0.001) }
    }

    /// The last cue at or before `position`; nil before the first.
    private func cueIndex(atOrBefore position: TimeInterval) -> Int? {
        var low = 0
        var high = cues.count
        while low < high {
            let middle = (low + high) / 2
            if cues[middle].at <= position { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }
}
