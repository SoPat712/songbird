import Foundation
import SongbirdModels

/// How well a name on the server fits what was typed, for servers that don't rank their own search.
enum SearchNameMatch {
    /// 0 for the name itself, 1 when it begins with the words, 2 when it holds them, 3 when something else about it
    /// was found, such as a song's artist. Words naming who made it don't count against it: "humble kendrick lamar" is
    /// the song's own name as much as "humble".
    static func tier(of hit: SearchHit, term: String) -> Int {
        switch hit {
        case .artist(let artist): tier(name: artist.name, term: term)
        case .album(let album): tier(name: album.title, term: term, credits: [album.artist])
        case .song(let song): tier(name: song.track.title, term: term, credits: [song.track.artist] + song.featuring)
        case .playlist(let playlist): tier(name: playlist.name, term: term)
        }
    }

    static func tier(name: String, term: String, credits: [String] = []) -> Int {
        let name = words(name).joined(separator: " ")
        let term = words(term)
        return ([term] + titles(in: term, without: credits)).map { tier(name, $0.joined(separator: " ")) }.min() ?? 3
    }

    /// The words of a text without capitals, accents and marks. Nobody types the full stop of "HUMBLE.".
    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .map { word in
                let bare = word.filter { !$0.isPunctuation }
                return String(bare.isEmpty ? String(word) : bare)
            }
    }

    /// Whether every word starts one of the names' words; the ones joining a title and an artist aren't asked about.
    static func credits(_ names: [String], hold typed: [String]) -> Bool {
        let typed = typed.filter { !joining.contains($0) }
        let known = names.flatMap(words)
        return !typed.isEmpty && typed.allSatisfy { word in known.contains { $0.hasPrefix(word) } }
    }

    private static let joining: Set<String> = ["by", "feat", "featuring", "ft", "the", "with"]

    private static func tier(_ name: String, _ term: String) -> Int {
        if name == term { return 0 }
        if name.hasPrefix(term) { return 1 }
        return name.contains(term) ? 2 : 3
    }

    /// What is left of the words wherever the first or the last ones name the artist.
    private static func titles(in term: [String], without names: [String]) -> [[String]] {
        guard term.count > 1, !names.isEmpty else { return [] }
        return (1..<term.count).flatMap { at in
            let (start, end) = (Array(term[..<at]), Array(term[at...]))
            return (credits(names, hold: end) ? [start] : []) + (credits(names, hold: start) ? [end] : [])
        }
    }
}
