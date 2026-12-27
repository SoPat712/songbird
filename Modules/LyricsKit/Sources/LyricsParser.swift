import Foundation

/// Parses server lyric data without depending on a particular generated client.
public enum LyricsParser {
    /// A Jellyfin cue; character offsets are UTF-16 indices with an exclusive end.
    public struct JellyfinCue: Sendable {
        /// The cue's first UTF-16 character offset.
        public var position: Int?
        /// The exclusive UTF-16 character offset after the cue.
        public var endPosition: Int?
        /// The absolute start in 100-nanosecond ticks.
        public var startTicks: Int64?
        /// The absolute end in 100-nanosecond ticks.
        public var endTicks: Int64?

        /// Creates a cue from the server's character range and absolute timestamps.
        public init(position: Int?, endPosition: Int?, startTicks: Int64?, endTicks: Int64?) {
            self.position = position
            self.endPosition = endPosition
            self.startTicks = startTicks
            self.endTicks = endTicks
        }
    }

    /// A Jellyfin line before tick conversion and cue extraction.
    public struct JellyfinLine: Sendable {
        /// The line's complete text, including whitespace between cues.
        public var text: String
        /// The absolute start in 100-nanosecond ticks.
        public var startTicks: Int64?
        /// Timed character ranges within the line.
        public var cues: [JellyfinCue]

        /// Creates a line from a Jellyfin lyric response.
        public init(text: String, startTicks: Int64? = nil, cues: [JellyfinCue] = []) {
            self.text = text
            self.startTicks = startTicks
            self.cues = cues
        }
    }

    /// A rich lyric word with millisecond timing.
    public struct RichWord: Sendable {
        /// The absolute start in milliseconds.
        public var startMs: Int64
        /// The optional absolute end in milliseconds.
        public var endMs: Int64?
        /// The text of this timed word or syllable.
        public var text: String

        /// Creates a rich word, whose missing end is inferred from the following word or line.
        public init(startMs: Int64, endMs: Int64? = nil, text: String) {
            self.startMs = startMs
            self.endMs = endMs
            self.text = text
        }
    }

    /// A rich lyric line with optional background vocals and a singer identity.
    public struct RichLine: Sendable {
        /// The optional absolute start in milliseconds.
        public var startMs: Int64?
        /// The optional absolute end in milliseconds.
        public var endMs: Int64?
        /// The line's complete text.
        public var text: String
        /// Whether the line is a lead or background vocal.
        public var part: LyricLine.Part
        /// The singer's display name, when available.
        public var singer: String?
        /// Word or syllable timing within the line.
        public var words: [RichWord]

        /// Creates a line from a rich lyrics response.
        public init(
            startMs: Int64? = nil, endMs: Int64? = nil, text: String, part: LyricLine.Part = .lead,
            singer: String? = nil, words: [RichWord] = []
        ) {
            self.startMs = startMs
            self.endMs = endMs
            self.text = text
            self.part = part
            self.singer = singer
            self.words = words
        }
    }

    /// Maps Jellyfin's absolute ticks and UTF-16 cue ranges; also accepts raw LRC in untimed text.
    public static func jellyfin(lines: [JellyfinLine], offsetTicks: Int64 = 0, sourceName: String? = nil) -> Lyrics {
        let offset = seconds(ticks: offsetTicks)
        if !lines.contains(where: { $0.startTicks != nil || !$0.cues.isEmpty }) {
            return lrc(lines.map(\.text).joined(separator: "\n"), sourceName: sourceName, offset: offset)
        }
        let parsed = lines.enumerated().map { index, line in
            let cues = line.cues.sorted { ($0.position ?? Int.max) < ($1.position ?? Int.max) }
            let words = cues.enumerated().compactMap { cueIndex, cue -> PendingWord? in
                guard let position = cue.position, let start = cue.startTicks,
                    position >= 0, position < line.text.utf16.count
                else { return nil }
                let nextPosition = cues.dropFirst(cueIndex + 1).compactMap(\.position).first {
                    $0 > position && $0 <= line.text.utf16.count
                }
                let endPosition = cue.endPosition ?? nextPosition ?? line.text.utf16.count
                guard endPosition > position, endPosition <= line.text.utf16.count,
                    let range = Range(NSRange(location: position, length: endPosition - position), in: line.text)
                else { return nil }
                let text = String(line.text[range])
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return PendingWord(
                    start: max(0, seconds(ticks: start) + offset),
                    end: cue.endTicks.map { max(0, seconds(ticks: $0) + offset) }, text: text)
            }
            return PendingLine(
                order: index,
                start: line.startTicks.map { max(0, seconds(ticks: $0) + offset) } ?? words.first?.start,
                text: line.text,
                words: words
            )
        }
        return finish(parsed, sourceName: sourceName)
    }

    /// Parses plain, LRC, or enhanced LRC text, including repeated timestamps and offset metadata.
    public static func lrc(_ text: String, sourceName: String? = nil) -> Lyrics {
        lrc(text, sourceName: sourceName, offset: 0)
    }

    /// Maps rich millisecond timestamps and infers missing ends independently for each vocal part.
    public static func rich(lines: [RichLine], timing: Lyrics.Timing, sourceName: String? = nil) -> Lyrics {
        let parsed = lines.enumerated().map { index, line in
            let words =
                timing == .word
                ? line.words.map {
                    PendingWord(
                        start: max(0, Double($0.startMs) / 1_000), end: $0.endMs.map { max(0, Double($0) / 1_000) },
                        text: $0.text)
                } : []
            return PendingLine(
                order: index,
                start: timing == .plain ? nil : line.startMs.map { max(0, Double($0) / 1_000) } ?? words.first?.start,
                end: timing == .plain ? nil : line.endMs.map { max(0, Double($0) / 1_000) },
                text: line.text,
                part: line.part,
                singer: line.singer,
                words: words
            )
        }
        return finish(parsed, sourceName: sourceName)
    }

    private struct PendingWord {
        var start: TimeInterval
        var end: TimeInterval?
        var text: String
    }

    private struct PendingLine {
        var order: Int
        var start: TimeInterval?
        var end: TimeInterval?
        var text: String
        var part: LyricLine.Part = .lead
        var singer: String?
        var words: [PendingWord] = []
    }

    private static func seconds(ticks: Int64) -> TimeInterval {
        Double(ticks) / 10_000_000
    }

    /// The lines with the spaces a server may have trimmed or replaced.
    private static func spaced(_ lines: [PendingLine]) -> [PendingLine] {
        // The braille blank stands for a space in files made to survive Jellyfin's trimming; it is far too wide as text.
        var lines = lines.map { line in
            guard line.text.contains("\u{2800}") || line.words.contains(where: { $0.text.contains("\u{2800}") }) else {
                return line
            }
            var line = line
            line.text = line.text.replacing("\u{2800}", with: " ")
            line.words = line.words.map { word in
                PendingWord(start: word.start, end: word.end, text: word.text.replacing("\u{2800}", with: " "))
            }
            return line
        }
        guard let restored = LyricsWordSpacing.restored(lines.map { $0.words.map(\.text) }) else { return lines }
        for (index, words) in restored.enumerated() where words.count > 1 {
            let line = lines[index]
            guard let text = LyricsWordSpacing.text(line.text, words: line.words.map(\.text), spaced: words) else {
                continue
            }
            lines[index].text = text
            lines[index].words = zip(line.words, words).map { PendingWord(start: $0.start, end: $0.end, text: $1) }
        }
        return lines
    }

    private static func finish(_ pending: [PendingLine], sourceName: String?) -> Lyrics {
        let sorted = spaced(pending).filter {
            $0.start != nil || !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.sorted {
            let left = $0.start ?? .infinity
            let right = $1.start ?? .infinity
            return left == right ? $0.order < $1.order : left < right
        }
        let lines = sorted.enumerated().map { index, line in
            // Background vocals may begin before the lead has finished.
            let next = line.start.flatMap { start in
                let following = sorted.dropFirst(index + 1)
                let samePart = following.first { $0.part == line.part && ($0.start ?? -.infinity) > start }?.start
                return samePart
                    ?? (line.part == .background ? following.first { ($0.start ?? -.infinity) > start }?.start : nil)
            }
            let end = line.end ?? next
            let words = line.words.sorted { $0.start < $1.start }
            return LyricLine(
                id: index,
                start: line.start,
                end: end.map { max(line.start ?? 0, $0) },
                text: line.text,
                part: line.part,
                singer: line.singer,
                words: words.enumerated().map { wordIndex, word in
                    let nextStart = words.dropFirst(wordIndex + 1).first?.start
                    return LyricWord(
                        start: word.start, end: max(word.start, word.end ?? nextStart ?? end ?? word.start),
                        text: word.text)
                }
            )
        }
        let timing: Lyrics.Timing =
            lines.contains { !$0.words.isEmpty } ? .word : (lines.contains { $0.start != nil } ? .line : .plain)
        return Lyrics(timing: timing, lines: lines, sourceName: sourceName)
    }

    private static func lrc(_ text: String, sourceName: String?, offset: TimeInterval) -> Lyrics {
        let rawLines = text.replacingOccurrences(of: "\u{feff}", with: "").components(separatedBy: .newlines)
        let baseOffset = offset
        var offset = offset
        for raw in rawLines {
            let value = raw.trimmingCharacters(in: .whitespaces)
            if value.lowercased().hasPrefix("[offset:"), let close = value.firstIndex(of: "]"),
                let milliseconds = Double(value[value.index(value.startIndex, offsetBy: 8)..<close]),
                milliseconds.isFinite
            {
                offset = baseOffset + milliseconds / 1_000
            }
        }
        var parsed: [PendingLine] = []
        for raw in rawLines {
            var content = raw[...]
            var starts: [TimeInterval] = []
            while content.first == "[", let close = content.firstIndex(of: "]"),
                let time = timestamp(content[content.index(after: content.startIndex)..<close])
            {
                starts.append(time)
                content = content[content.index(after: close)...]
            }
            if starts.isEmpty {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("["), value.hasSuffix("]"), value.contains(":") { continue }
                if !value.isEmpty { parsed.append(PendingLine(order: parsed.count, text: raw)) }
                continue
            }
            let enhanced = enhancedWords(content)
            for start in starts {
                let shift = start - (starts.first ?? start) + offset
                parsed.append(
                    PendingLine(
                        order: parsed.count,
                        start: max(0, start + offset),
                        end: enhanced.end.map { max(0, $0 + shift) },
                        text: enhanced.text,
                        words: enhanced.words.map { word in
                            PendingWord(
                                start: max(0, word.start + shift), end: word.end.map { max(0, $0 + shift) },
                                text: word.text)
                        }
                    ))
            }
        }
        return finish(parsed, sourceName: sourceName)
    }

    private static func timestamp(_ value: Substring) -> TimeInterval? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0,
            let seconds = Double(parts[1]), seconds.isFinite, seconds >= 0, seconds < 60
        else { return nil }
        return Double(minutes) * 60 + seconds
    }

    private static func enhancedWords(_ content: Substring) -> (text: String, words: [PendingWord], end: TimeInterval?)
    {
        var text = ""
        var words: [PendingWord] = []
        var segment = ""
        var start: TimeInterval?
        var cursor = content.startIndex
        while cursor < content.endIndex {
            if content[cursor] == "<", let close = content[cursor...].firstIndex(of: ">"),
                let time = timestamp(content[content.index(after: cursor)..<close])
            {
                if let start, !segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    words.append(PendingWord(start: start, end: time, text: segment))
                }
                text += segment
                segment = ""
                start = time
                cursor = content.index(after: close)
            } else {
                segment.append(content[cursor])
                cursor = content.index(after: cursor)
            }
        }
        text += segment
        if let start, !segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            words.append(PendingWord(start: start, text: segment))
        }
        let end = segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? start : nil
        return (text, words, end)
    }
}
