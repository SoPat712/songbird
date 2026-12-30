import Foundation
import SongbirdModels

/// Matches spoken names against the library's and allstarr's search results.
public enum SiriMediaMatching {
    /// How closely a written name matches a spoken one; lower is closer.
    public enum Closeness: Int, Comparable, Sendable {
        /// The same once case, accents, punctuation, "&" and a leading "the" are folded.
        case exact
        /// The same without bracketed parts ("(Remastered)", "[E]"), featured artists or spaces.
        case core
        /// One starts with the other.
        case prefix
        /// One contains the other.
        case contains
        /// Every spoken word appears, in any order.
        case words
        case none

        public static func < (lhs: Closeness, rhs: Closeness) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// allstarr's own sources carry ext- ids; the library's don't.
    public static func isAllstarrSource(_ itemID: String) -> Bool { itemID.hasPrefix("ext-") }

    /// Folds a name for comparison: "The Beatles" and "beatles", "Beyoncé" and "beyonce", "AC/DC" and "AC DC".
    public static func normalized(_ name: String) -> String {
        let folded = name.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        var text = ""
        text.reserveCapacity(folded.count)
        for character in folded {
            switch character {
            case "&", "+": text += " and "
            // "Don't" and "dont" are the same word.
            case "'", "’", "‘", "`": continue
            default: text.append(character.isLetter || character.isNumber ? character : " ")
            }
        }
        var words = text.split(whereSeparator: \.isWhitespace)
        if words.count > 1, words.first == "the" { words.removeFirst() }
        return words.joined(separator: " ")
    }

    /// The name without bracketed parts, a " - Remastered" style suffix or featured artists.
    public static func core(_ name: String) -> String {
        var result = ""
        var depth = 0
        for character in name {
            switch character {
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth = max(0, depth - 1)
            default: if depth == 0 { result.append(character) }
            }
        }
        if let dash = result.range(of: " - ") { result = String(result[..<dash.lowerBound]) }
        for marker in [" feat. ", " feat ", " ft. ", " featuring "] {
            if let range = result.range(of: marker, options: .caseInsensitive) {
                result = String(result[..<range.lowerBound])
            }
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? name : trimmed
    }

    public static func closeness(of candidate: String, to spoken: String) -> Closeness {
        let written = normalized(candidate)
        let heard = normalized(spoken)
        guard !written.isEmpty, !heard.isEmpty else { return .none }
        if written == heard { return .exact }
        let writtenCore = normalized(core(candidate))
        let heardCore = normalized(core(spoken))
        if writtenCore == heardCore || compact(written) == compact(heard) || compact(writtenCore) == compact(heardCore)
        {
            return .core
        }
        // A short written name inside a long spoken one ("a" in "a day in the life") isn't a match.
        let covers = written.count * 2 >= heard.count
        if written.hasPrefix(heard) || (covers && heard.hasPrefix(written)) { return .prefix }
        if written.contains(heard) || (covers && heard.contains(written)) { return .contains }
        let writtenWords = Set(written.split(separator: " "))
        if heard.split(separator: " ").allSatisfy(writtenWords.contains) { return .words }
        return .none
    }

    /// Orders search results for a request: the asked-for kind, then exact names, then titles with
    /// their artist's name beside them, then results by the named artist or on the named album, then the library before allstarr's sources. Results that don't match the
    /// name are dropped, and allstarr's are dropped entirely without allstarr.
    public static func rank(_ hits: [SearchHit], for query: SiriMediaQuery, allowsAllstarr: Bool) -> [SearchHit] {
        guard let target = query.target, target.kind != .genre else { return [] }
        let ranked = hits.enumerated().compactMap { index, hit -> (key: [Int], hit: SearchHit)? in
            let facts = Candidate(hit)
            let isAllstarr = isAllstarrSource(facts.id)
            guard allowsAllstarr || !isAllstarr else { return nil }
            let closeness = closeness(of: facts.title, to: target.term)
            let namesArtist = namesArtist(of: facts, query: query, target: target)
            guard closeness != .none || namesArtist else { return nil }
            let kindMismatch = target.kind == .unspecified || target.kind == facts.kind ? 0 : 1
            let key = [
                kindMismatch,
                closeness <= .core ? 0 : namesArtist ? 1 : 2,
                contextMismatch(facts, query: query, target: target),
                isAllstarr ? 1 : 0,
                closeness.rawValue,
                facts.kindOrder,
                index,
            ]
            return (key, hit)
        }
        return ranked.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.hit)
    }

    /// Whether a result is what was asked for beyond doubt: the kind, the name, and the artist and album where they were
    /// named. Anything less is only the nearest there is.
    public static func isSure(_ hit: SearchHit, for query: SiriMediaQuery) -> Bool {
        guard let target = query.target else { return false }
        let facts = Candidate(hit)
        return (target.kind == .unspecified || target.kind == facts.kind)
            && (closeness(of: facts.title, to: target.term) <= .core
                || namesArtist(of: facts, query: query, target: target))
            && contextMismatch(facts, query: query, target: target) == 0
    }

    /// What to ask a server for: the words as they were heard, then without "and". Siri writes "and" where a name has "&",
    /// and a server that looks for every word finds none of those names.
    public static func searchTerms(for spoken: String) -> [String] {
        let words = spoken.split(whereSeparator: \.isWhitespace)
        let named = words.filter { $0.lowercased() != "and" }
        guard named.count < words.count, !named.isEmpty else { return [spoken] }
        return [spoken, named.joined(separator: " ")]
    }

    /// The words without their last one, two and three: the title, where the artist's name follows it without a "by". A
    /// server that looks for all the words in a title finds nothing by them.
    public static func titleTerms(for spoken: String) -> [String] {
        let words = spoken.split(whereSeparator: \.isWhitespace)
        return (1...3).filter { $0 < words.count }.map { words.dropLast($0).joined(separator: " ") }
    }

    /// The genre that best matches a spoken one, preferring the server's order among equals.
    public static func bestGenre(_ names: [String], spoken: String) -> String? {
        names.enumerated()
            .map { (closeness: closeness(of: $0.element, to: spoken), index: $0.offset, name: $0.element) }
            .filter { $0.closeness != .none }
            .min { ($0.closeness, $0.index) < ($1.closeness, $1.index) }?
            .name
    }

    private static func compact(_ normalized: String) -> String {
        normalized.replacingOccurrences(of: " ", with: "")
    }

    /// Whether the words are a title and who it is by, in either order and without a "by": "Mary Did You Know
    /// Pentatonix". By its title alone every version of the song fits, and the library's came first whoever sang it.
    private static func namesArtist(of facts: Candidate, query: SiriMediaQuery, target: SiriMediaQuery.Target) -> Bool {
        guard query.artist == nil, facts.kind == .song || facts.kind == .album, let artist = facts.artist else {
            return false
        }
        let heard = normalized(target.term).split(separator: " ")
        let names = Set(normalized(artist).split(separator: " "))
        return [normalized(facts.title), normalized(core(facts.title))].contains { title in
            let words = title.split(separator: " ")
            guard !words.isEmpty, heard.count > words.count else { return false }
            let rest: ArraySlice<Substring>
            if heard.starts(with: words) {
                rest = heard.dropFirst(words.count)
            } else if heard.suffix(words.count).elementsEqual(words) {
                rest = heard.dropLast(words.count)
            } else {
                return false
            }
            let named = rest.filter { $0 != "by" && $0 != "the" }
            return !named.isEmpty && named.allSatisfy(names.contains)
        }
    }

    /// 0 when the result is by the named artist and on the named album, as far as either was named.
    private static func contextMismatch(_ facts: Candidate, query: SiriMediaQuery, target: SiriMediaQuery.Target) -> Int
    {
        if let artist = query.artist, target.kind != .artist {
            guard let written = facts.artist, closeness(of: written, to: artist) != .none else { return 1 }
        }
        if let album = query.album, target.kind != .album, facts.kind == .song {
            guard let written = facts.album, closeness(of: written, to: album) != .none else { return 1 }
        }
        return 0
    }

    private struct Candidate {
        let id: String
        let kind: SiriMediaQuery.Kind
        let title: String
        let artist: String?
        let album: String?
        /// Search's own order for equally good results: artists, albums, songs, playlists.
        let kindOrder: Int

        init(_ hit: SearchHit) {
            switch hit {
            case .song(let song):
                id = song.id
                kind = .song
                title = song.track.title
                artist = song.track.artist
                album = song.track.album
                kindOrder = 2
            case .album(let value):
                id = value.id
                kind = .album
                title = value.title
                artist = value.artist
                album = nil
                kindOrder = 1
            case .artist(let value):
                id = value.id
                kind = .artist
                title = value.name
                artist = value.name
                album = nil
                kindOrder = 0
            case .playlist(let value):
                id = value.id
                kind = .playlist
                title = value.name
                artist = nil
                album = nil
                kindOrder = 3
            }
        }
    }
}

/// The playlist "add this to <name>" means.
public enum SiriPlaylistMatch: Hashable, Sendable {
    case missing
    case one(PlaylistSummary)
    /// Several playlists match equally loosely; Siri asks which.
    case several([PlaylistSummary])

    /// Picks from playlists ordered newest first. A name that matches exactly wins, even over newer near
    /// matches; same-sounding duplicates go to the newest. Looser matches ask Siri to choose.
    public init(spoken: String, playlists: [PlaylistSummary], limit: Int = 4) {
        let matches = playlists.enumerated()
            .map {
                (
                    closeness: SiriMediaMatching.closeness(of: $0.element.name, to: spoken), index: $0.offset,
                    playlist: $0.element
                )
            }
            .filter { $0.closeness != .none }
            .sorted { ($0.closeness, $0.index) < ($1.closeness, $1.index) }
        guard let best = matches.first else {
            self = .missing
            return
        }
        if best.closeness <= .core {
            self = .one(best.playlist)
            return
        }
        var names: Set<String> = []
        let distinct = matches.filter { names.insert(SiriMediaMatching.normalized($0.playlist.name)).inserted }
        self = distinct.count == 1 ? .one(best.playlist) : .several(distinct.prefix(limit).map(\.playlist))
    }
}
