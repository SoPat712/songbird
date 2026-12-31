import Foundation
import LyricsKit

/// One record of LRCLIB's (https://lrclib.net/docs#lyrics-record-fields). Anyone can publish them, so nothing in it is
/// taken on trust.
struct LrclibRecord: Decodable, Sendable {
    let duration: Double?
    let isInstrumental: Bool
    let plainLyrics: String?
    let syncedLyrics: String?
    /// Only read for a record with word times: without them it says no more than the synced lyrics do.
    let lyricsfile: String?

    private enum CodingKeys: String, CodingKey {
        case duration, instrumental, hasWordSync, plainLyrics, syncedLyrics, lyricsfile
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        duration = try values.decodeIfPresent(Double.self, forKey: .duration)
        isInstrumental = try values.decodeIfPresent(Bool.self, forKey: .instrumental) ?? false
        plainLyrics = try values.decodeIfPresent(String.self, forKey: .plainLyrics)
        syncedLyrics = try values.decodeIfPresent(String.self, forKey: .syncedLyrics)
        let hasWordTimes = try values.decodeIfPresent(Bool.self, forKey: .hasWordSync) ?? false
        lyricsfile = hasWordTimes ? try values.decodeIfPresent(String.self, forKey: .lyricsfile) : nil
    }

    /// How far a record's length may be from the song's before it counts as another edit, whose times would be wrong.
    static let lengthTolerance = 5.0
    private static let maximumTextBytes = 256 * 1024
    private static let maximumLines = 1_500

    /// The best lyrics in the record for a song of this length: word times, then line times, then the words alone. Nil when
    /// it has none, or says the song is instrumental.
    func lyrics(songLength: Int?) -> Lyrics? {
        guard !isInstrumental else { return nil }
        if let songLength, let duration, abs(duration - Double(songLength)) <= Self.lengthTolerance {
            let length = Double(songLength)
            if let lyricsfile,
                let lyrics = LyricsParser.lyricsfile(lyricsfile, length: length, sourceName: Lyrics.lrclibName)
            {
                return lyrics
            }
            if let lyrics = lineTimed(length: length) { return lyrics }
        }
        return plain
    }

    private func lineTimed(length: Double) -> Lyrics? {
        guard var lyrics = Self.parsed(syncedLyrics), lyrics.timing != .plain else { return nil }
        // An empty line past the end only closes the last one. Words there belong to a longer edit.
        let end = length + Self.lengthTolerance
        lyrics.lines.removeAll { ($0.start ?? 0) > end && $0.text.allSatisfy(\.isWhitespace) }
        guard !lyrics.lines.contains(where: { ($0.start ?? 0) > end }) else { return nil }
        return lyrics
    }

    /// The words without any times, also when the record has them only with times.
    private var plain: Lyrics? {
        guard let parsed = Self.parsed(plainLyrics) ?? Self.parsed(syncedLyrics) else { return nil }
        let lines = parsed.lines.filter { !$0.text.allSatisfy(\.isWhitespace) }
            .enumerated().map { LyricLine(id: $0, start: nil, end: nil, text: $1.text) }
        return Lyrics(timing: .plain, lines: lines, sourceName: Lyrics.lrclibName)
    }

    private static func parsed(_ text: String?) -> Lyrics? {
        guard let text, text.utf8.count <= maximumTextBytes else { return nil }
        let lyrics = LyricsParser.lrc(text, sourceName: Lyrics.lrclibName)
        guard lyrics.lines.count <= maximumLines,
            lyrics.lines.contains(where: { !$0.text.allSatisfy(\.isWhitespace) })
        else { return nil }
        return lyrics
    }
}

extension Lyrics {
    /// How the app names LRCLIB wherever it says where lyrics come from.
    public static let lrclibName = "LRCLIB"

    /// Whether LRCLIB gave them to the app itself. An allstarr server names its own source the same way, so this only means
    /// something where allstarr isn't.
    public var isFromLrclib: Bool { sourceName == Self.lrclibName }
}
