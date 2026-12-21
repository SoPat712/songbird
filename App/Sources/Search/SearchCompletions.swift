import Foundation
import SongbirdModels

/// Ways to finish what is being typed, from the listener's recent searches and the names in the results so far.
/// Nothing is asked of the server: the results already hold the library's (and the services') names, so this works
/// the same on any server and costs no request per keystroke.
enum SearchCompletions {
    static let limit = 6

    /// Recent searches that begin with what was typed come first, then whole names that do, then the typed words
    /// with the last one finished ("kim pe" → "kim petras").
    static func completions(for query: String, recents: [String], names: [String]) -> [String] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = fold(typed)
        guard folded.count >= 2 else { return [] }
        let words = typed.split(whereSeparator: \.isWhitespace)
        let lastWord = fold(String(words.last ?? ""))
        let lead = words.dropLast().joined(separator: " ")

        var seen: Set<String> = [folded]
        var out: [String] = []
        func add(_ candidate: String) {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = fold(trimmed)
            guard out.count < limit, !trimmed.isEmpty, !seen.contains(key) else { return }
            seen.insert(key)
            out.append(trimmed)
        }

        for recent in recents where fold(recent).hasPrefix(folded) { add(recent) }
        // A title's "(feat. …)", "(Explicit)" or "[Remastered]" isn't a way to search: "Detour (feat. Emmylou
        // Harris)" only repeated the result under it.
        for name in names.map(plain) where name.count <= 40 && fold(name).hasPrefix(folded) { add(name) }
        if !lastWord.isEmpty {
            for name in names.map(plain) {
                for piece in name.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ")" }) {
                    let word = String(piece).trimmingCharacters(in: .punctuationCharacters)
                    guard word.count > lastWord.count, fold(word).hasPrefix(lastWord) else { continue }
                    add(lead.isEmpty ? word.lowercased() : "\(lead) \(word.lowercased())")
                }
            }
        }
        return out
    }

    /// The names a list of results offers: song and album titles, and artists.
    static func names(in hits: [SearchHit]) -> [String] {
        hits.flatMap { hit -> [String] in
            switch hit {
            case .song(let song): [song.track.title, song.track.artist]
            case .album(let album): [album.title, album.artist]
            case .artist(let artist): [artist.name]
            case .playlist(let playlist): [playlist.name]
            }
        }
    }

    /// A name without what stands in brackets or parentheses, or after " - " ("Song - Remastered 2011").
    static func plain(_ name: String) -> String {
        var text = name
        if let dash = text.range(of: " - ") { text = String(text[..<dash.lowerBound]) }
        text = text.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]?"#, with: "", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
