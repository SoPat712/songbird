import Foundation
import LyricsKit

/// A line of a song as it can be put on a card: what the lead sings, with the background vocals and translations that
/// belong to it.
struct LyricsPictureLine: Identifiable, Equatable, Sendable {
    struct Part: Equatable, Sendable {
        /// Its place in the lyrics, which the translations are kept by.
        let index: Int
        let text: String
        var translation: String?
    }

    var lead: Part
    var backgrounds: [Part] = []
    /// Tells the voices of a duet apart, also where it isn't a name.
    var voice: String?
    var isTrailing = false
    /// An instrumental part or an empty line stands before it in the song.
    var startsStanza = false
    var readsRightToLeft = false

    var id: Int { lead.index }
    var parts: [Part] { [lead] + backgrounds }

    /// The song's lines in order. Empty lines, and those that only hold a note or dots for an instrumental part, are
    /// breaks between stanzas and can't be picked.
    static func lines(of lyrics: Lyrics) -> [LyricsPictureLine] {
        let gaps = Set(LyricInterlude.gaps(in: lyrics).map(\.followingLineIndex))
        var sides = LyricsVoiceSides()
        var lines: [LyricsPictureLine] = []
        var startsStanza = false
        for (index, line) in lyrics.lines.enumerated() {
            let text = line.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else {
                startsStanza = true
                continue
            }
            let part = Part(index: index, text: text)
            if line.part == .background, !gaps.contains(index), !lines.isEmpty {
                lines[lines.count - 1].backgrounds.append(part)
                continue
            }
            lines.append(
                LyricsPictureLine(
                    lead: part, voice: LyricsVoiceSides.voice(line.singer),
                    isTrailing: sides.isTrailing(for: line.singer),
                    startsStanza: !lines.isEmpty && (startsStanza || gaps.contains(index)),
                    readsRightToLeft: line.readsRightToLeft))
            startsStanza = false
        }
        return lines
    }

    /// Where the line at `index` of the lyrics stands in `lines`: a break counts as the line after it.
    static func position(of index: Int, in lines: [LyricsPictureLine]) -> Int? {
        guard !lines.isEmpty else { return nil }
        return lines.lastIndex { line in line.parts.contains { $0.index == index } }
            ?? lines.firstIndex { $0.id > index } ?? lines.count - 1
    }

    /// The last line that has begun by `time`, or the first one before the singing starts.
    static func position(at time: TimeInterval, of lyrics: Lyrics, in lines: [LyricsPictureLine]) -> Int? {
        guard !lines.isEmpty, lyrics.timing != .plain else { return nil }
        return lines.lastIndex { (lyrics.lines[$0.id].start ?? .infinity) <= time } ?? 0
    }

    func translated(by translations: [Int: String]) -> LyricsPictureLine {
        var line = self
        line.lead.translation = translations[lead.index]
        for index in backgrounds.indices {
            line.backgrounds[index].translation = translations[backgrounds[index].index]
        }
        return line
    }
}
