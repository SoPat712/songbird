import Foundation
import LyricsKit

/// What one row of the mini player shows.
enum MiniPlayerRow: String, CaseIterable, Sendable {
    case currentLyric, nextLyric, title, artist, titleAndArtist, album

    /// The row's name in Settings.
    var name: String {
        switch self {
        case .currentLyric: String(localized: "Current lyric")
        case .nextLyric: String(localized: "Next lyric")
        case .title: String(localized: "Song title")
        case .artist: String(localized: "Artist")
        case .titleAndArtist: String(localized: "Title · Artist")
        case .album: String(localized: "Album")
        }
    }

    var isLyric: Bool { self == .currentLyric || self == .nextLyric }
}

/// The mini player's two rows as chosen in Settings. Whenever there's no timed line to show, both rows fall
/// back to `standard`.
struct MiniPlayerRows: Hashable, Sendable {
    enum Position: Sendable {
        case top, bottom

        var other: Position { self == .top ? .bottom : .top }
    }

    static let topKey = "miniPlayer.topRow"
    static let bottomKey = "miniPlayer.bottomRow"
    /// The single lyrics setting the two rows replaced; read only to seed them.
    static let legacyKey = "miniPlayerLyrics"

    /// Song title over artist.
    static let standard = MiniPlayerRows(top: .title, bottom: .artist)

    /// The rows to assume while neither has been saved, seeded from the old setting the first time.
    static let initial = migrate(UserDefaults.standard)

    var top: MiniPlayerRow
    var bottom: MiniPlayerRow

    init(top: MiniPlayerRow, bottom: MiniPlayerRow) {
        self.top = top
        self.bottom = bottom
    }

    /// The rows matching the old setting's value: off, the current line, or the current and next lines.
    init(legacyValue: String?) {
        switch legacyValue {
        case "current"?: self = MiniPlayerRows(top: .currentLyric, bottom: .titleAndArtist)
        case "currentAndNext"?: self = MiniPlayerRows(top: .currentLyric, bottom: .nextLyric)
        default: self = .standard
        }
    }

    subscript(position: Position) -> MiniPlayerRow {
        get { position == .top ? top : bottom }
        set {
            switch position {
            case .top: top = newValue
            case .bottom: bottom = newValue
            }
        }
    }

    /// The rows as shown: the next lyric only beside the current one, and each lyric at most once.
    var resolved: MiniPlayerRows {
        var rows = self
        if rows.top == rows.bottom, rows.top.isLyric { rows.bottom = .titleAndArtist }
        if rows.top == .nextLyric, rows.bottom != .currentLyric { rows.top = .titleAndArtist }
        if rows.bottom == .nextLyric, rows.top != .currentLyric { rows.bottom = .titleAndArtist }
        return rows
    }

    /// With neither row a lyric, the mini player never loads lyrics.
    var needsLyrics: Bool {
        let rows = resolved
        return rows.top == .currentLyric || rows.bottom == .currentLyric
    }

    /// The current line over the next, where a line slides up from the bottom row as it starts.
    var stacksLyrics: Bool {
        let rows = resolved
        return rows.top == .currentLyric && rows.bottom == .nextLyric
    }

    /// What one row can show: the next lyric only while the other row shows the current one.
    func choices(for position: Position) -> [MiniPlayerRow] {
        let other = resolved[position.other]
        return MiniPlayerRow.allCases.filter { $0 != .nextLyric || other == .currentLyric }
    }

    /// The rows after choosing one. The other row becomes Title · Artist when the pair stops making sense:
    /// it showed the current lyric that just moved here, or the next lyric with the current one gone.
    func choosing(_ row: MiniPlayerRow, for position: Position) -> MiniPlayerRows {
        var rows = resolved
        rows[position] = row
        let other = rows[position.other]
        if (other == row && row.isLyric) || (other == .nextLyric && row != .currentLyric) {
            rows[position.other] = .titleAndArtist
        }
        return rows.resolved
    }

    /// Saves rows matching the old setting, once, and returns the rows to assume while none are saved.
    static func migrate(_ defaults: UserDefaults) -> MiniPlayerRows {
        guard let legacy = defaults.string(forKey: legacyKey) else { return .standard }
        let rows = MiniPlayerRows(legacyValue: legacy)
        if defaults.object(forKey: topKey) == nil, defaults.object(forKey: bottomKey) == nil {
            defaults.set(rows.top.rawValue, forKey: topKey)
            defaults.set(rows.bottom.rawValue, forKey: bottomKey)
        }
        defaults.removeObject(forKey: legacyKey)
        return rows
    }
}

/// The lead vocals and boundaries needed by the mini player's display clock.
struct MiniPlayerLyricsTimeline: Sendable {
    private let lines: [LyricLine]
    private let interludes: [LyricInterlude]
    private let transition: LyricsLineTransition
    private let lastEnd: TimeInterval?
    /// When the next line takes over from each line, by line id.
    private let takeovers: [Int: TimeInterval]
    let timing: Lyrics.Timing
    let boundaries: [TimeInterval]

    /// Before a silence (an interlude or the end of the song), the line stays this long fully sung before the
    /// title returns, so its last word is seen complete.
    static let finishHold: TimeInterval = 0.35

    init(lyrics: Lyrics) {
        timing = lyrics.timing
        lines = lyrics.lines.enumerated().filter { _, line in
            line.part == .lead && line.start?.isFinite == true
                && !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.sorted {
            let left = $0.element.start ?? 0
            let right = $1.element.start ?? 0
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
        interludes = LyricInterlude.gaps(in: Lyrics(timing: lyrics.timing, lines: lines))
        transition = LyricsLineTransition(lyrics: Lyrics(timing: lyrics.timing, lines: lines))
        lastEnd = lines.last.flatMap { line in
            line.end.flatMap { $0.isFinite ? $0 : nil }
                ?? line.words.map(\.end).filter(\.isFinite).max()
        }
        var takeovers: [Int: TimeInterval] = [:]
        for (line, next) in zip(lines, lines.dropFirst()) {
            if let start = next.start, let time = transition.handoffTime(forLineStartingAt: start) {
                takeovers[line.id] = time
            }
        }
        self.takeovers = takeovers
        let hold = Self.finishHold
        boundaries = Set(
            lines.flatMap { [$0.start, $0.end].compactMap { $0 } }
                + interludes.flatMap { [$0.start + hold, $0.end] }
                + transition.handoffTimes
                + [lastEnd.map { $0 + hold }].compactMap { $0 }
        ).filter(\.isFinite).sorted()
    }

    /// When the line's sweep must be done: the moment the next line takes over, if that comes before its last
    /// word ends (back-to-back lines hand over early), so the line leaves the row fully sung.
    func sweepEnd(of line: LyricLine) -> TimeInterval? {
        takeovers[line.id]
    }

    /// Whether an interlude's dots come between this line and the next one, as Now Playing shows them.
    func breakFollows(_ line: LyricLine) -> Bool {
        guard let start = line.start else { return false }
        let nextStart = lines.first(where: { ($0.start ?? -.infinity) > start })?.start ?? .infinity
        return interludes.contains { $0.start >= start && $0.end <= nextStart + 0.001 }
    }

    /// An intro or interlude, where the dots stand in for the line with the line to come beneath them;
    /// nil while a line is sung, after the last line and for untimed lyrics.
    func gap(at position: TimeInterval) -> MiniPlayerLyricsGap? {
        guard timing != .plain, position.isFinite, lines(at: position) == nil,
            let first = lines.first, let firstStart = first.start
        else { return nil }
        if position < firstStart { return MiniPlayerLyricsGap(next: first, start: 0, end: firstStart) }
        guard let interlude = interludes.first(where: { position >= $0.start && position < $0.end }),
            let next = lines.first(where: { ($0.start ?? -.infinity) >= interlude.end })
        else { return nil }
        return MiniPlayerLyricsGap(next: next, start: interlude.start, end: interlude.end)
    }

    func lines(at position: TimeInterval) -> (current: LyricLine, next: LyricLine?)? {
        guard timing != .plain, position.isFinite,
            !interludes.contains(where: { position >= $0.start + Self.finishHold && position < $0.end }),
            lastEnd.map({ position < $0 + Self.finishHold }) ?? true,
            case let selected = transition.selectionPosition(at: position),
            let index = lines.lastIndex(where: { ($0.start ?? .infinity) <= selected })
        else { return nil }
        let nextIndex = lines.index(after: index)
        return (lines[index], nextIndex < lines.endIndex ? lines[nextIndex] : nil)
    }
}

/// An intro or interlude in the mini player: the dots fill across it, with the line to come.
struct MiniPlayerLyricsGap: Equatable, Sendable {
    let next: LyricLine
    let start: TimeInterval
    let end: TimeInterval

    func progress(at position: TimeInterval) -> Double {
        guard end > start else { return 1 }
        return min(1, max(0, (position - start) / (end - start)))
    }
}

/// Builds the mini player's timeline once per lyrics. Building measures every gap between lines, and the mini player
/// redraws on every play, pause and buffering change.
@MainActor
final class MiniPlayerLyricsTimelineCache {
    private var lyrics: Lyrics?
    private var timeline: MiniPlayerLyricsTimeline?

    func timeline(for lyrics: Lyrics) -> MiniPlayerLyricsTimeline {
        if let timeline, lyrics == self.lyrics { return timeline }
        let timeline = MiniPlayerLyricsTimeline(lyrics: lyrics)
        self.lyrics = lyrics
        self.timeline = timeline
        return timeline
    }
}

/// Hands off to the next lead line soon after a short gap begins, as Now Playing does; nil during silence.
func miniPlayerLyricsLines(in lyrics: Lyrics, at position: TimeInterval) -> (current: LyricLine, next: LyricLine?)? {
    MiniPlayerLyricsTimeline(lyrics: lyrics).lines(at: position)
}
