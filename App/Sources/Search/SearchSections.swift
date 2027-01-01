import Foundation
import ServerKit
import SongbirdModels

/// All and the category tabs use the same canonical category results. The global ranked list can be
/// truncated independently, so it is only a fallback when the server omitted a category's order.
func searchDisplayHits(results: SearchResults?, sections: RankedSearchSections?) -> [SearchHit] {
    let merged = results?.merged ?? []
    guard let sections else { return merged }
    let songs = sections.songs.isEmpty ? merged.filter { if case .song = $0 { true } else { false } } : sections.songs
    let albums =
        sections.albums.isEmpty ? merged.filter { if case .album = $0 { true } else { false } } : sections.albums
    let artists =
        sections.artists.isEmpty ? merged.filter { if case .artist = $0 { true } else { false } } : sections.artists
    let playlists =
        sections.playlists.isEmpty
        ? merged.filter { if case .playlist = $0 { true } else { false } } : sections.playlists
    var seen: Set<String> = []
    return (songs + albums + artists + playlists).filter { seen.insert($0.id).inserted }
}

/// The top result's rule: when the server proposes an album, a song whose title is exactly what
/// was typed wins, first one titled exactly so, then one whose title only adds a version note ("Smooth Criminal -
/// 2012 Remaster", "Smooth Criminal (Radio Edit)"). An album titled exactly as typed stays. Otherwise the server's
/// proposal stands; partial song matches never displace it. Whatever comes out of that is shown only when it is a
/// sure match for what was typed (`searchIsSureMatch`); otherwise there is no top result. None of this applies to a top
/// the server ranked itself (`isRanked`): it may be a name typed with a slip, which no word here would match.
func searchTopResult(query: String, proposed: SearchHit?, isRanked: Bool = false, hits: [SearchHit]) -> SearchHit? {
    if isRanked { return proposed }
    // A pasted link names one song, album or artist, and the server answers with it; its words are in no name.
    if searchIsLink(query) { return proposed ?? hits.first }
    guard let top = searchPreferredResult(query: query, proposed: proposed, hits: hits) else { return nil }
    return searchIsSureMatch(top, for: query) ? top : nil
}

/// Whether the search is one web link. allstarr knows which services' links it can open, and answers one with the song,
/// album or artist it names.
func searchIsLink(_ query: String) -> Bool {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.contains(where: \.isWhitespace), let url = URL(string: text),
        url.scheme == "https" || url.scheme == "http", let host = url.host()
    else { return false }
    return !host.isEmpty
}

/// Whether results found for `previous` may stay on screen while `query` is searched, or after its search failed. While
/// typing they may; around a pasted link they may not, as the first of them would stand as what the link names.
func searchResultsCanStay(from previous: String, for query: String) -> Bool {
    previous == query || (!searchIsLink(previous) && !searchIsLink(query))
}

/// Whether the All tab has nothing under its top. Playlists have no section there, so hits of theirs alone leave it
/// empty, and the page has to say so.
func searchAllIsEmpty(top: SearchHit?, hits: [SearchHit]) -> Bool {
    top == nil && searchAllSections(top: nil, hits: hits).isEmpty
}

/// Whether every word typed is in the result's own names: its title or name, its artist, and for a song its album.
/// A word still being typed counts by its start ("charl" for "Charli"). The server also proposes the nearest thing
/// it has for words that are in no name, such as a line of lyrics, and that was shown as the top result
/// (without a sure match there should be no top result).
func searchIsSureMatch(_ hit: SearchHit, for query: String) -> Bool {
    let typed = searchWords(query)
    // Small words between names ("walk by griff", "hall and oates") are in no name and decide nothing.
    let joining: Set<String> = ["a", "an", "and", "by", "feat", "featuring", "ft", "the", "vs", "with", "x"]
    let telling = typed.filter { !joining.contains($0) }
    let words = telling.isEmpty ? typed : telling
    guard !words.isEmpty else { return true }
    let names: [String] =
        switch hit {
        case .song(let song): [song.track.title, song.track.artist, song.track.album ?? ""]
        case .album(let album): [album.title, album.artist]
        case .artist(let artist): [artist.name]
        case .playlist(let playlist): [playlist.name]
        }
    let named = names.flatMap(searchWords)
    // A name written with signs, "AC/DC" typed as "acdc", matches as one run of letters. The run starts where a word
    // does: "halo" is in the middle of "Alphalove" and says nothing about it.
    let runs = named.indices.map { named[$0...].joined() }
    return words.allSatisfy { word in
        if named.contains(where: { $0.hasPrefix(word) }) { return true }
        guard word.count >= 3 else { return false }
        return searchHasNoWordSpaces(word) ? named.joined().contains(word) : runs.contains { $0.hasPrefix(word) }
    }
}

/// Whether text is in a script that writes its words without spaces between them, such as Japanese, Chinese or Thai.
private func searchHasNoWordSpaces(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.value >= 0x2E80 || (0x0E00...0x0EFF).contains($0.value) }
}

/// What stands at the top of the All tab.
enum SearchLead: Equatable {
    /// The top result's card.
    case result(SearchHit)
    /// The song whose lyrics hold the typed line, with the line.
    case lyric(LyricSearchHit)

    var result: SearchHit? {
        if case .result(let hit) = self { hit } else { nil }
    }

    var lyric: LyricSearchHit? {
        if case .lyric(let hit) = self { hit } else { nil }
    }
}

/// The top of the All tab. A typed line found whole in a song's lyrics leads with that song when
/// no name is a sure match. It also leads over a sure match that is another song and only on a service: a line from
/// "Housewife" brought up a stranger's single titled with that very line, and the song itself was left out.
/// A song of the library, an artist, an album or a playlist that is a sure match stands as before, and so does a song
/// with a well-known title (`searchTitleIsKnown`): somebody else's chorus had "take me out" in it.
///
/// The lyric answer comes a second or more after the names. While it is on its way (`awaitsLyrics`), a search long
/// enough to be a sentence shows no song from a service at the top, so the top doesn't show one song and then
/// another; a shorter search shows its top result at once.
///
/// It can also come first. While the top result may still be named (`awaitsTop`), a search for a name shows no lyric
/// match: for a second it stood where the top result goes, and a tap meant for that played another copy of the song.
func searchLead(
    query: String, top: SearchHit?, titleIsKnown: Bool = false, lyrics: [LyricSearchHit], awaitsLyrics: Bool,
    hits: [SearchHit] = [], awaitsTop: Bool = false
) -> SearchLead? {
    let line = lyrics.first
    guard let top else {
        guard let line else { return nil }
        let waits = awaitsTop && (titleIsKnown || searchReadsAsName(query, line: line, hits: hits))
        return waits ? nil : .lyric(line)
    }
    guard !titleIsKnown, LyricSearchLine.readsAsLine(query), case .song(let song) = top, song.id.hasPrefix("ext-")
    else {
        return .result(top)
    }
    if let line {
        let isSameSong =
            line.itemId == song.id
            || (searchWords(searchBaseTitle(line.title)) == searchWords(searchBaseTitle(song.track.title))
                && searchSharesArtist(line.artist, song.track.artist))
        return isSameSong ? .result(top) : .lyric(line)
    }
    return awaitsLyrics && LyricSearchLine.readsAsSentence(query) ? nil : .result(top)
}

/// Whether what was typed is a name and not a line out of a song: it names the song the lyric match is, or an artist,
/// album, playlist or song of the library is called exactly that. A single doesn't count, nor does a service's song:
/// both are put out under other songs' famous lines.
private func searchReadsAsName(_ query: String, line: LyricSearchHit, hits: [SearchHit]) -> Bool {
    let song = PlayableTrack(id: line.itemId, title: line.title, artist: line.artist, album: line.album)
    if searchIsSureMatch(.song(LibraryTrack(track: song)), for: query) { return true }
    let typed = searchWords(query)
    let isSongTitle = hits.contains {
        if case .song(let song) = $0 { searchWords(song.track.title) == typed } else { false }
    }
    return hits.contains { hit in
        switch hit {
        case .song(let song): !song.id.hasPrefix("ext-") && searchWords(song.track.title) == typed
        case .album(let album): !isSongTitle && searchWords(album.title) == typed
        case .artist(let artist): searchWords(artist.name) == typed
        case .playlist(let playlist): searchWords(playlist.name) == typed
        }
    }
}

/// The version of a lyric match's song that the search itself found: the top result when it is that song, otherwise the
/// first of the results that is. Nil when the match is the one to play. A streamed song's lyrics are kept with the copy
/// that was played, which can be anybody's upload, while the search puts the released version first. The titles have to
/// say the same, so a live version stays the live version.
func searchVersion(of line: LyricSearchHit, top: SearchHit?, hits: [SearchHit]) -> LibraryTrack? {
    guard line.isExternal else { return nil }
    let title = searchWords(searchUncreditedTitle(line.title))
    for case .song(let song) in [top].compactMap({ $0 }) + hits
    where searchWords(searchUncreditedTitle(song.track.title)) == title
        && searchSharesArtist(line.artist, song.track.artist)
    {
        return song.id == line.itemId ? nil : song
    }
    return nil
}

/// Whether two credits start with the same artist. One copy of a song names its guests beside the artist ("Singer,
/// Guest") and another has them in its title.
private func searchSharesArtist(_ first: String, _ second: String) -> Bool {
    let first = searchWords(first)
    let second = searchWords(second)
    guard !first.isEmpty, !second.isEmpty else { return first == second }
    return first.starts(with: second) || second.starts(with: first)
}

/// A title without the guests some services write into it: "Song (feat. Guest) [Live]" gives "Song [Live]".
private func searchUncreditedTitle(_ title: String) -> String {
    title
        .replacingOccurrences(
            of: #"\s*[(\[](feat|ft|featuring)\b[^)\]]*[)\]]"#, with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        .replacingOccurrences(
            of: #"\s(feat\.|ft\.|featuring\s)[^(\[]*"#, with: " ", options: [.regularExpression, .caseInsensitive])
}

private func searchPreferredResult(query: String, proposed: SearchHit?, hits: [SearchHit]) -> SearchHit? {
    guard let proposed, case .album(let album) = proposed else { return proposed }
    let term = searchTitleKey(query)
    guard !term.isEmpty else { return proposed }
    let songs = hits.filter { if case .song = $0 { true } else { false } }
    func song(where matches: (String) -> Bool) -> SearchHit? {
        songs.first {
            guard case .song(let song) = $0 else { return false }
            return matches(song.track.title)
        }
    }
    if let exact = song(where: { searchTitleKey($0) == term }) { return exact }
    if searchTitleKey(album.title) == term { return proposed }
    return song(where: { searchTitleKey(searchBaseTitle($0)) == term }) ?? proposed
}

/// Whether a line's worth of typed words is a well-known title: many artists have recorded a song called that. Nearly
/// every song people know has dozens of covers, while a line out of a song's lyrics is the title of a handful of
/// uploads at most.
func searchTitleIsKnown(query: String, hits: [SearchHit]) -> Bool {
    guard LyricSearchLine.readsAsLine(query) else { return false }
    let typed = searchTitleKey(query)
    var artists: Set<String> = []
    for case .song(let song) in hits {
        let title = song.track.title
        guard searchTitleKey(title) == typed || searchTitleKey(searchBaseTitle(title)) == typed else { continue }
        artists.insert(searchTitleKey(song.track.artist))
        if artists.count >= 10 { return true }
    }
    return false
}

/// A title without a trailing version note: "Song - 2012 Remaster", "Song (Live)" and "Song [Mono]" give "Song".
func searchBaseTitle(_ title: String) -> String {
    var base = title
    for separator in [" - ", " (", " ["] {
        if let range = base.range(of: separator), range.lowerBound > base.startIndex {
            base = String(base[..<range.lowerBound])
        }
    }
    return base
}

/// The words of a name or of what was typed, without case, accents, apostrophes or punctuation. A sign that stands
/// for a letter inside a word reads as the letter: "P!nk" is "pink" and "A$AP" is "asap".
func searchWords(_ text: String) -> [String] {
    var spelled = ""
    var previous: Character?
    let characters = Array(text)
    for (index, character) in characters.enumerated() {
        let next = index + 1 < characters.count ? characters[index + 1] : nil
        let isInsideWord = previous?.isLetter == true && next?.isLetter == true
        switch character {
        case "$" where previous?.isLetter == true || next?.isLetter == true: spelled.append("s")
        case "!" where isInsideWord: spelled.append("i")
        case "@" where isInsideWord: spelled.append("a")
        default: spelled.append(character)
        }
        previous = character
    }
    return spelled.folding(
        options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")
    )
    .replacingOccurrences(of: "\u{2019}", with: "")
    .replacingOccurrences(of: "\u{2018}", with: "")
    .replacingOccurrences(of: "'", with: "")
    .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    .map(String.init)
}

private func searchTitleKey(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .replacingOccurrences(of: "\u{2019}", with: "'")
        .replacingOccurrences(of: "\u{2018}", with: "'")
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

enum SearchSectionKind: String, Identifiable, Sendable {
    case songs, albums, artists

    var id: String { rawValue }
}

struct SearchSection: Identifiable, Equatable, Sendable {
    let kind: SearchSectionKind
    let hits: [SearchHit]

    var id: SearchSectionKind { kind }
}

/// The All tab's sections, with no more than `songLimit` songs: four, or as many as fill four rows of a wide page.
func searchAllSections(top: SearchHit?, hits: [SearchHit], songLimit: Int = 4) -> [SearchSection] {
    var songs: [SearchHit] = []
    var albums: [SearchHit] = []
    var artists: [SearchHit] = []

    for hit in hits where hit.id != top?.id {
        switch hit {
        case .song:
            if songs.count < songLimit { songs.append(hit) }
        case .album:
            albums.append(hit)
        case .artist:
            artists.append(hit)
        case .playlist:
            continue
        }
    }

    return [
        SearchSection(kind: .songs, hits: songs),
        SearchSection(kind: .albums, hits: albums),
        SearchSection(kind: .artists, hits: artists),
    ].filter { !$0.hits.isEmpty }
}
