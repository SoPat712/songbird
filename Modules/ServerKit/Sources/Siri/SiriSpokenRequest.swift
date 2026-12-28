import Foundation

/// Reads what someone said to Siri into the things it can mean: "Papaoutai by Stromae" is a song and its artist,
/// "the album Multitude" an album. SiriKit sorted the words into a name, an artist and a kind; the music actions of
/// iOS 27 hand over the words alone.
public enum SiriSpokenRequest {
    /// The words as they are first, since names hold every one of these words themselves ("Stand by Me", "Song 2"),
    /// then what they say when read as a sentence, the most exact first. The sentences are English; in other languages
    /// the words are searched for as they are.
    public static func readings(of words: String) -> [SiriMediaQuery] {
        let text = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”„«».,!?"))
        guard !text.isEmpty else { return [] }
        var readings = [SiriMediaQuery(name: text)]
        for reading in sentences(text) where !readings.contains(reading) { readings.append(reading) }
        return readings
    }

    private static func sentences(_ text: String) -> [SiriMediaQuery] {
        // "songs by Stromae", "some music from Multitude"
        let everything =
            /(?:(?:some|all|the|my)\s+)?(?:songs|music|tracks|tunes|something|anything|everything)\s+(by|from)\s+(.+)/
            .ignoresCase()
        if let match = text.wholeMatch(of: everything) {
            let name = String(match.2)
            let artist = SiriMediaQuery(kind: .artist, name: name)
            return match.1.lowercased() == "by" ? [artist] : [split(name, kind: .album), artist]
        }
        // "the album Multitude by Stromae", "my playlist called Gym"
        let kindFirst =
            /(?:(?:the|my|a|an)\s+)?(song|track|single|album|record|EP|artist|band|singer|playlist|genre)\s+(?:(?:called|named|titled)\s+)?(.+)/
            .ignoresCase()
        if let match = text.wholeMatch(of: kindFirst), let kind = kind(String(match.1)) {
            return [split(String(match.2), kind: kind)]
        }
        // "my gym playlist", "the Multitude album"
        let kindLast = /(?:(?:the|my)\s+)?(.+?)\s+(song|album|EP|playlist)(?:\s+by\s+(.+))?/.ignoresCase()
        if let match = text.wholeMatch(of: kindLast), let kind = kind(String(match.2)) {
            return [SiriMediaQuery(kind: kind, name: String(match.1), artist: match.3.map(String.init))]
        }
        // "some jazz", "jazz music", "some Stromae"
        let style = /(?:some\s+(.+?)(?:\s+(?:music|songs|tunes))?|(.+?)\s+(?:music|songs|tunes))/.ignoresCase()
        if let match = text.wholeMatch(of: style), let name = (match.1 ?? match.2).map(String.init) {
            return [SiriMediaQuery(kind: .genre, name: name), SiriMediaQuery(name: name)]
        }
        let named = split(text, kind: .unspecified)
        return named.artist == nil && named.album == nil ? [] : [named]
    }

    /// Takes "by <artist>" and, from a song, "from <album>" off the end of a name.
    private static func split(_ text: String, kind: SiriMediaQuery.Kind) -> SiriMediaQuery {
        guard kind != .artist, kind != .genre, kind != .playlist else { return SiriMediaQuery(kind: kind, name: text) }
        if let by = text.range(of: " by ", options: [.caseInsensitive, .backwards]) {
            return SiriMediaQuery(
                kind: kind, name: String(text[..<by.lowerBound]), artist: String(text[by.upperBound...]))
        }
        if kind != .album, let from = text.range(of: " from ", options: [.caseInsensitive, .backwards]) {
            let album = text[from.upperBound...].replacing(/^(?:the\s+)?album\s+/.ignoresCase(), with: "")
            return SiriMediaQuery(kind: kind, name: String(text[..<from.lowerBound]), album: String(album))
        }
        return SiriMediaQuery(kind: kind, name: text)
    }

    private static func kind(_ word: String) -> SiriMediaQuery.Kind? {
        switch word.lowercased() {
        case "song", "track", "single": .song
        case "album", "record", "ep": .album
        case "artist", "band", "singer": .artist
        case "playlist": .playlist
        case "genre": .genre
        default: nil
        }
    }
}
