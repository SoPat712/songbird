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

/// One row of the Lyrics tab's single list: a match the server holds (the library's, or a song streamed before), or
/// one a lyrics service found.
enum LyricSearchEntry: Identifiable, Hashable {
    case match(LyricSearchHit)
    case service(ServiceLyricHit)

    var id: String {
        switch self {
        case .match(let hit): "match-\(hit.id)"
        case .service(let hit): "service-\(hit.id)"
        }
    }
}

extension LyricSearchLine {
    struct MergedListing {
        var card: LyricSearchEntry?
        var rows: [LyricSearchEntry]
        /// Loose matches the server holds, behind "Show more".
        var hidden: Int
    }

    /// How well a match holds what was typed: 3 the whole line is it, 2 its words stand together in the line, 1 only
    /// some of them are there.
    static func quality(of text: String, context: [String?] = [], score: Double? = nil, for query: String) -> Int {
        let phrase = words(query)
        guard !phrase.isEmpty else { return 1 }
        if words(text) == phrase { return 3 }
        let pieces: [String] = context.compactMap { $0 } + [text]
        let around: [String] = words(pieces.joined(separator: " "))
        if contains(phrase, in: around) { return 2 }
        return (score ?? 0) >= 0.8 ? 2 : 1
    }

    private static func contains(_ phrase: [String], in words: [String]) -> Bool {
        guard words.count >= phrase.count else { return false }
        let count = phrase.count
        for start in 0...(words.count - count) where Array(words[start..<(start + count)]) == phrase {
            return true
        }
        return false
    }

    /// Every source in one list, best match first. Whoever found it, a song whose line is what was typed leads one
    /// that only has the words in it, and that one leads a song with only some of them. Between two as good, the
    /// listener's own copy comes first, then each source keeps its own order (the services rank by how well and how
    /// widely a song is known). The card keeps its song once shown, so a service's answer coming in never swaps it.
    static func merged(
        _ hits: [LyricSearchHit], services: [ServiceLyricHit], for query: String, showsAll: Bool,
        hasOtherMatches: Bool, keepingCard cardID: String? = nil
    ) -> MergedListing {
        struct Ranked {
            var entry: LyricSearchEntry
            var quality: Int
            var isOwn: Bool
            var order: (Int, Int)
        }
        let rankedHits = hits.enumerated().map { index, hit in
            Ranked(
                entry: .match(hit),
                quality: quality(of: hit.text, context: [hit.before, hit.after], score: hit.score, for: query),
                isOwn: !hit.isExternal, order: (0, index))
        }
        var shownHits = rankedHits.filter { $0.quality >= 2 || showsAll }
        if shownHits.isEmpty, services.isEmpty, !hasOtherMatches {
            shownHits = Array(rankedHits.prefix(libraryPreview))
        }
        let shownLibrary = shownHits.compactMap { ranked -> LyricSearchHit? in
            if case .match(let hit) = ranked.entry { hit } else { nil }
        }
        let rankedServices = services.excluding(shownLibrary).enumerated().map { index, hit in
            Ranked(
                entry: .service(hit), quality: quality(of: hit.text, for: query),
                isOwn: hit.track != nil && hit.source == nil, order: (1, index))
        }
        var rows = (shownHits + rankedServices).sorted { lhs, rhs in
            if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
            if lhs.isOwn != rhs.isOwn { return lhs.isOwn }
            return lhs.order < rhs.order
        }
        func canLead(_ ranked: Ranked) -> Bool {
            guard ranked.quality >= 2 else { return false }
            if case .service(let hit) = ranked.entry { return hit.track != nil }
            return true
        }
        let cardIndex = rows.firstIndex { $0.entry.id == cardID } ?? rows.firstIndex(where: canLead)
        let card = cardIndex.map { rows.remove(at: $0).entry }
        return MergedListing(card: card, rows: rows.map(\.entry), hidden: rankedHits.count - shownHits.count)
    }
}
