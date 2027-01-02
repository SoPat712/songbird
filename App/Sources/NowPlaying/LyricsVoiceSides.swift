import Foundation
import LyricsKit

/// Which side of the page each voice of a duet stands on: the first singer's lines at the leading edge, the second's at
/// the trailing one, and so on in turns.
struct LyricsVoiceSides {
    private var sides: [String: Bool] = [:]
    private var isTrailing = false

    /// A line without a singer stays on the side of the one before it, and a part of the song on the first singer's.
    mutating func isTrailing(for singer: String?) -> Bool {
        guard let singer else { return isTrailing }
        guard let singer = Self.voice(singer) else {
            isTrailing = false
            return false
        }
        if let side = sides[singer] {
            isTrailing = side
        } else {
            isTrailing = !sides.count.isMultiple(of: 2)
            sides[singer] = isTrailing
        }
        return isTrailing
    }

    /// Whether somebody takes turns with somebody else, so that a name says something.
    static func areSeveral(in lyrics: Lyrics) -> Bool {
        Set(lyrics.lines.compactMap { voice($0.singer) }).count > 1
    }

    /// Whose line it is. Some lyrics name the part of the song in the singer's place, "Chorus" or "Verse 2", and nobody
    /// else sings there.
    static func voice(_ singer: String?) -> String? {
        let part = #"^\W*((pre|post)[- ]?chorus|chorus|verse|bridge|refrain|hook|intro|interlude|outro)\s*\d*\W*$"#
        guard let singer, singer.range(of: part, options: [.regularExpression, .caseInsensitive]) == nil else {
            return nil
        }
        return singer
    }

    /// The singer's name, or nil for what only tells the voices apart ("v1", "Voice 2") or the parts of the song.
    static func name(of singer: String?) -> String? {
        guard let singer = voice(singer)?.trimmingCharacters(in: .whitespacesAndNewlines), singer.count > 2,
            singer.range(of: #"^(v|voice|singer)?\s*\d+$"#, options: [.regularExpression, .caseInsensitive]) == nil
        else {
            return nil
        }
        return singer
    }
}
