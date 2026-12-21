import Foundation
import LyricsKit
import ServerKit
import SongbirdModels

enum LyricSearchLine {
    /// A lyrics service's match as a library match with no start time, so its line is found the same way: in the
    /// lyrics Songbird shows for the song it will play. The service's own timing isn't used; it can belong to
    /// another copy of the lyrics. Nil when nothing playable was matched.
    static func lookupHit(for hit: ServiceLyricHit) -> LyricSearchHit? {
        guard let track = hit.track else { return nil }
        return LyricSearchHit(
            itemId: track.id, title: hit.title, artist: hit.artist, album: track.album, albumId: track.albumId,
            isExternal: hit.source != nil, text: hit.text, startMs: nil, endMs: nil, before: nil, after: nil,
            synced: nil, highlights: hit.highlights, score: 0,
            source: .init(id: hit.provider.id, name: hit.provider.name)
        )
    }

    /// How many of the library's matches show before "Show all". Its lyric search returns loose matches after the
    /// good ones, and the services' matches under them are usually the better list.
    static let libraryPreview = 3

    /// How many lyric matches the All tab shows under its top result.
    static let allTabMatches = 2

    /// Whether what was typed reads as a line of a song rather than a name: three words or more. Shorter searches
    /// leave the All tab as it was, and ask nothing extra.
    static func readsAsLine(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).count >= 3
    }

    /// The All tab's Lyrics section: the first songs that really have the typed words together, or none. A song the
    /// server holds twice, once for each service it was streamed from, is listed once.
    static func allTabSection(_ hits: [LyricSearchHit], for query: String) -> [LyricSearchHit] {
        guard readsAsLine(query) else { return [] }
        var seen: Set<String> = []
        return Array(
            hits.filter {
                isStrong($0, for: query) && seen.insert(songKey(title: $0.title, artist: $0.artist)).inserted
            }
            .prefix(allTabMatches)
        )
    }

    /// A song's title and artist without case, accents or extra spaces: equal for two results that are one song.
    static func songKey(title: String, artist: String) -> String {
        normalized(title) + "\n" + normalized(artist)
    }

    /// How many words make a search long enough that the top of the All tab waits for the lyric answer before it
    /// shows a song that is only on a service (`searchLead`). Names are rarely this long; lines usually are.
    static let sentenceWords = 5

    static func readsAsSentence(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).count >= sentenceWords
    }

    /// The matches the server's stored-lyrics search found, sorted into what the screen shows.
    struct Listing {
        /// The large card: the first match, when it is a strong one.
        var card: LyricSearchHit?
        /// Rows for songs of the listener's own library.
        var library: [LyricSearchHit]
        /// Rows for songs that aren't in the library but whose lyrics the server holds (streamed before, say).
        /// They belong with the services' matches: "In your library" over them was untrue.
        var stored: [LyricSearchHit]
        /// Library matches kept back under "Show all", and how many library matches there are in all.
        var hiddenLibrary: Int
        var libraryTotal: Int
        /// Matches from outside the library kept back.
        var hiddenStored: Int

        var cardIsLibrary: Bool { card.map { !$0.isExternal } ?? false }
        var hidden: Int { hiddenLibrary + hiddenStored }
    }

    /// Strong matches lead (the server ranks by score), the library's first. When there are some, the loose ones wait under "Show all";
    /// the first few loose library matches show only when the page would otherwise be empty (`hasOtherMatches`
    /// says the services have, or may yet have, something).
    static func listing(
        _ hits: [LyricSearchHit], for query: String, showsAll: Bool, hasOtherMatches: Bool
    ) -> Listing {
        // A strong match in the listener's own library takes the card ahead of a service's: their own copy is the
        // one they mean, and the services' scores ran a little higher for the same line.
        let cardIndex =
            hits.firstIndex { !$0.isExternal && isStrong($0, for: query) }
            ?? hits.first.flatMap { isStrong($0, for: query) ? 0 : nil }
        let card = cardIndex.map { hits[$0] }
        let rest = hits.enumerated().filter { $0.offset != cardIndex }.map(\.element)
        let library = rest.filter { !$0.isExternal }
        let stored = rest.filter(\.isExternal)
        let libraryTotal = hits.count { !$0.isExternal }
        guard !showsAll else {
            return Listing(
                card: card, library: library, stored: stored, hiddenLibrary: 0, libraryTotal: libraryTotal,
                hiddenStored: 0)
        }
        let room = libraryPreview - (card.map { $0.isExternal ? 0 : 1 } ?? 0)
        var shownLibrary = Array(library.prefix { isStrong($0, for: query) }.prefix(room))
        let shownStored = stored.filter { isStrong($0, for: query) }
        if shownLibrary.isEmpty, card == nil, shownStored.isEmpty, !hasOtherMatches {
            shownLibrary = Array(library.prefix(libraryPreview))
        }
        return Listing(
            card: card, library: shownLibrary, stored: shownStored,
            hiddenLibrary: library.count - shownLibrary.count, libraryTotal: libraryTotal,
            hiddenStored: stored.count - shownStored.count
        )
    }

    /// A match worth the large card: the server scored it as the whole phrase (1 is the whole line or phrase, lower
    /// means only some of the words; allstarr), or the words typed stand together in it.
    static func isStrong(_ hit: LyricSearchHit, for query: String) -> Bool {
        hit.score >= 0.8 || holdsPhrase(query, in: hit)
    }

    /// Whether the words typed stand together in the match, ignoring case, accents and punctuation. A match that
    /// only shares some of the words is a loose one.
    static func holdsPhrase(_ query: String, in hit: LyricSearchHit) -> Bool {
        let phrase = words(query)
        guard !phrase.isEmpty else { return false }
        let text = words([hit.before, hit.text, hit.after].compactMap { $0 }.joined(separator: " "))
        guard text.count >= phrase.count else { return false }
        return (0...(text.count - phrase.count)).contains { Array(text[$0..<($0 + phrase.count)]) == phrase }
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" })
            .map { $0.replacingOccurrences(of: "’", with: "'") }
    }

    static func needsLookup(for hit: LyricSearchHit) -> Bool {
        hit.startMs == nil && hit.synced != false
    }

    static func startMs(for hit: LyricSearchHit, in lyrics: Lyrics?) -> Int64? {
        if let start = hit.startMs { return start }
        guard needsLookup(for: hit) else { return nil }
        guard let lyrics, lyrics.timing != .plain else { return nil }
        let textLength = hit.text.utf16.count
        let highlightRanges = hit.highlights.compactMap { highlight -> Range<String.Index>? in
            guard highlight.location >= 0, highlight.length > 0,
                highlight.location <= textLength, highlight.length <= textLength - highlight.location,
                let range = Range(highlight, in: hit.text)
            else { return nil }
            return range
        }
        let highlights = highlightRanges.map { String(hit.text[$0]) }
        let fragments = (highlights.isEmpty ? [hit.text] : highlights)
            .flatMap { $0.split(whereSeparator: \.isNewline) }
            .map { normalized(String($0)) }
            .filter { !$0.isEmpty }
        guard !fragments.isEmpty else { return nil }

        let candidates = lyrics.lines.filter { line in
            guard let start = line.start, start.isFinite, start >= 0 else { return false }
            let text = normalized(line.text)
            return fragments.contains { text.contains($0) }
        }
        let context = normalized(hit.text)
        // In a multi-line quote, the highlight's position distinguishes repeated words.
        let highlightedLine = candidates.first { line in
            guard let range = hit.text.range(of: line.text, options: [.caseInsensitive, .diacriticInsensitive]) else {
                return false
            }
            return highlightRanges.contains { $0.overlaps(range) }
        }
        let line =
            highlightedLine ?? candidates.first { line in
                let text = normalized(line.text)
                return context.contains(text) || text.contains(context)
            } ?? candidates.first
        guard let start = line?.start else { return nil }
        let milliseconds = (start * 1_000).rounded()
        guard milliseconds.isFinite, milliseconds < Double(Int64.max) else { return nil }
        return Int64(milliseconds)
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
