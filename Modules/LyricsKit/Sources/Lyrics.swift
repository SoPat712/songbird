import Foundation

// Server-neutral lyrics model for Now Playing's karaoke view (lines with start/end,
// words with timing, lead/background parts, singer). Parsers (Jellyfin cues, LRC, allstarr rich
// lyrics) and the timing model are implemented elsewhere; keep these declarations.

public struct Lyrics: Hashable, Sendable, Codable {
    public enum Timing: String, Hashable, Sendable, Codable {
        /// Every word has its own timing.
        case word
        /// Lines have start times only.
        case line
        /// No timing.
        case plain
    }

    public var timing: Timing
    public var lines: [LyricLine]
    /// Where the lyrics came from ("lrc.red", "Library", "your server").
    public var sourceName: String?

    public init(timing: Timing, lines: [LyricLine], sourceName: String? = nil) {
        self.timing = timing
        self.lines = lines
        self.sourceName = sourceName
    }
}

public struct LyricLine: Hashable, Sendable, Identifiable, Codable {
    public enum Part: String, Hashable, Sendable, Codable {
        case lead
        /// Background vocals, shown smaller under the lead line.
        case background
    }

    public let id: Int
    /// Seconds; nil when untimed.
    public var start: TimeInterval?
    public var end: TimeInterval?
    public var text: String
    public var part: Part
    /// Duets: who sings this line.
    public var singer: String?
    public var words: [LyricWord]

    public init(
        id: Int, start: TimeInterval?, end: TimeInterval?, text: String, part: Part = .lead, singer: String? = nil,
        words: [LyricWord] = []
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.part = part
        self.singer = singer
        self.words = words
    }

    /// Whether the line has Arabic or Hebrew letters. The word sweep runs from left to right, against their reading
    /// direction, so such a line lights up whole.
    public var readsRightToLeft: Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFC: true
            default: false
            }
        }
    }
}

public struct LyricWord: Hashable, Sendable, Codable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String

    public init(start: TimeInterval, end: TimeInterval, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}
