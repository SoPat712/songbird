import Foundation
import LyricsKit
import WatchLink

/// Turns the phone's lyrics into the Watch's: the lead lines with each word's sweep, and the schedule of what the
/// sung-line row shows, read off the mini player's own timeline so the Watch and the phone always agree.
enum WatchLyricsExport {
    /// The schedule changes only at the timeline's boundaries; each stretch between two is sampled in its middle,
    /// clear of the rounding at its ends.
    static func lyrics(_ lyrics: Lyrics, songID: String, wordTiming: Bool = true) -> WatchLyrics {
        guard lyrics.timing != .plain else {
            let lines = lyrics.lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map { WatchLyrics.Line(start: nil, pieces: [WatchLyrics.Piece($0.text)]) }
            return WatchLyrics(songID: songID, timing: .plain, lines: lines)
        }
        let timeline = MiniPlayerLyricsTimeline(lyrics: lyrics)
        // The same lead lines, in the same order, as the timeline keeps.
        let leads = lyrics.lines.enumerated().filter { _, line in
            line.part == .lead && line.start?.isFinite == true
                && !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.sorted {
            let left = $0.element.start ?? 0
            let right = $1.element.start ?? 0
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
        var indices: [LyricLine: Int] = [:]
        for (index, line) in leads.enumerated() where indices[line] == nil { indices[line] = index }
        let isWordTimed = wordTiming && lyrics.timing == .word
        let lines = leads.map { line in
            WatchLyrics.Line(
                start: line.start,
                pieces: isWordTimed && !line.readsRightToLeft
                    ? pieces(of: line, sweepEnd: timeline.sweepEnd(of: line)) : [WatchLyrics.Piece(line.text)]
            )
        }
        let bounds = [0] + timeline.boundaries.filter { $0 > 0 }
        var cues: [WatchLyrics.Cue] = []
        for (offset, start) in bounds.enumerated() {
            let end = offset + 1 < bounds.count ? bounds[offset + 1] : start + 2
            let probe = (start + end) / 2
            var cue = WatchLyrics.Cue(at: start)
            if let current = timeline.lines(at: probe)?.current, let index = indices[current] {
                cue.line = index
            } else if let gap = timeline.gap(at: probe), let next = indices[gap.next] {
                cue.gap = WatchLyrics.Gap(next: next, start: gap.start, end: gap.end)
            }
            if let last = cues.last, last.line == cue.line, last.gap == cue.gap { continue }
            cues.append(cue)
        }
        return WatchLyrics(songID: songID, timing: isWordTimed ? .word : .line, lines: lines, cues: cues)
    }

    /// The line split into its words and the text between them, each word tagged with its sweep, as the mini
    /// player's sweep tags them.
    private static func pieces(of line: LyricLine, sweepEnd: TimeInterval?) -> [WatchLyrics.Piece] {
        guard !line.words.isEmpty else { return [WatchLyrics.Piece(line.text)] }
        var pieces: [WatchLyrics.Piece] = []
        var cursor = line.text.startIndex
        for word in line.words {
            guard !word.text.isEmpty,
                let range = line.text.range(of: word.text, range: cursor..<line.text.endIndex)
            else { continue }
            if cursor < range.lowerBound {
                pieces.append(WatchLyrics.Piece(String(line.text[cursor..<range.lowerBound])))
            }
            let timing = sweepTiming(of: word, sweepEnd: sweepEnd)
            pieces.append(WatchLyrics.Piece(String(line.text[range]), start: timing.start, end: timing.end))
            cursor = range.upperBound
        }
        if cursor < line.text.endIndex { pieces.append(WatchLyrics.Piece(String(line.text[cursor...]))) }
        return pieces
    }

    /// When a word's sweep runs; a word still being sung when the next line takes over hurries to finish just
    /// before then, since the row leaves with the line as it stands (the mini player's rule).
    private static func sweepTiming(
        of word: LyricWord, sweepEnd: TimeInterval?
    ) -> (start: TimeInterval, end: TimeInterval) {
        guard let sweepEnd, sweepEnd - 0.04 < word.end else {
            return (word.start, word.start + max(0.12, word.end - word.start))
        }
        let finish = sweepEnd - 0.04
        return (min(word.start, finish - 0.08), finish)
    }
}
