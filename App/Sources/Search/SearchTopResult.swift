import Foundation
import ServerKit
import SongbirdModels

/// The top result's rule. Whatever it picks is a sure match for what was typed, a name spelled nearly so, or nothing:
/// a line of lyrics or a jumble of letters has no top result.
///
/// The server proposes one result, and takes any artist called what was typed. Most well-known titles are also the
/// name of an artist hardly anybody knows, so "hotel california" and "as it was" led with a stranger while the song
/// stood second. The rest of the answer tells them apart: of the songs found for an artist people know, most are
/// theirs, and a stranger who shares a song's title has none of them. Albums are told apart in the same way: the
/// artist of a known album is in the answer more than once, with other editions or songs.
func searchTopResult(
    query: String, proposed: SearchHit?, hits: [SearchHit], sources: [String: SearchResultSource] = [:]
) -> SearchHit? {
    // A pasted link names one song, album or artist, and the server answers with it; its words are in no name.
    if searchIsLink(query) { return proposed ?? hits.first }
    var names = SearchTopNames()
    return SearchTopChoice(query: query, proposed: proposed, hits: hits, sources: sources, names: &names).pick()
}

/// Whether what was typed is a well-known title: many artists have recorded a song called that. Nearly every song people
/// know has dozens of covers, while a line out of a song's lyrics is the title of a handful of uploads at most.
func searchTitleIsKnown(query: String, hits: [SearchHit]) -> Bool {
    var names = SearchTopNames()
    return SearchTopChoice(query: query, proposed: nil, hits: hits, sources: [:], names: &names).titleIsKnown
}

/// Keeps the last pick, so a page that is drawn again doesn't compare all the names again.
@MainActor
final class SearchTopResultCache {
    private var query = ""
    private var proposed: SearchHit?
    private var hits: [SearchHit] = []
    private var sources: [String: SearchResultSource] = [:]
    private var top: SearchHit?
    private var names = SearchTopNames()
    /// Whether the search picked for last is a well-known title (`searchTitleIsKnown`).
    private(set) var titleIsKnown = false

    func top(
        query: String, proposed: SearchHit?, hits: [SearchHit], sources: [String: SearchResultSource]
    ) -> SearchHit? {
        if query == self.query, proposed == self.proposed, hits == self.hits, sources == self.sources { return top }
        (self.query, self.proposed, self.hits, self.sources) = (query, proposed, hits, sources)
        if searchIsLink(query) {
            top = searchTopResult(query: query, proposed: proposed, hits: hits, sources: sources)
            titleIsKnown = false
        } else {
            let choice = SearchTopChoice(
                query: query, proposed: proposed, hits: hits, sources: sources, names: &names)
            top = choice.pick()
            titleIsKnown = choice.titleIsKnown
        }
        return top
    }
}

/// A result's names taken apart as the rule compares them.
private struct SearchTopName {
    /// The title or name, and the title without its version note.
    let title: String
    let baseTitle: String
    /// Whether the version note, if there is one, leaves it the same recording: "2013 Remaster", not "Live".
    let isPlainVersion: Bool
    /// Each artist credited, and all of them as written, for "Hall & Oates".
    let artists: [String]
    /// The words of the guests a version note names: "(feat. SZA)".
    let guests: [String]
    /// The version note's other words, but for those the usual release can have too, such as "2013 Remaster".
    let versionWords: Set<String>
    /// Somebody else's take on the song, as its version note says: "(In the Style of …)".
    let isImitation: Bool

    init(title: String, artist: String) {
        let base = searchBaseTitle(title)
        self.title = Self.name(title)
        baseTitle = base == title ? self.title : Self.name(base)
        let note = base == title ? [] : searchWords(String(title.dropFirst(base.count)))
        let guestStart = note.firstIndex(where: Self.guestWords.contains)
        guests = guestStart.map { Array(note[($0 + 1)...]) } ?? []
        let version = Set(note[..<(guestStart ?? note.endIndex)])
        isPlainVersion = version.isDisjoint(with: Self.otherVersions)
        versionWords = version.filter { !Self.usualVersions.contains($0) && Int($0) == nil }
        isImitation = !version.isDisjoint(with: Self.imitations)
        artists = Self.credited(artist)
    }

    /// A name as it is compared: its words, without "and", which is also written "&".
    static func name(_ text: String) -> String {
        let words = searchWords(text)
        let telling = words.filter { $0 != "and" }
        return (telling.isEmpty ? words : telling).joined(separator: " ")
    }

    /// Words that tell another recording from the one a title usually means.
    private static let otherVersions: Set<String> = [
        "remix", "mix", "edit", "live", "karaoke", "cover", "acoustic", "instrumental", "sped", "slowed", "tribute",
        "demo",
    ]

    private static let guestWords: Set<String> = ["feat", "ft", "featuring", "with"]
    private static let usualVersions: Set<String> = [
        "remaster", "remastered", "explicit", "clean", "deluxe", "expanded", "edition", "anniversary", "bonus", "track",
        "album", "single", "version", "original", "mono", "stereo", "from", "the", "motion", "picture", "soundtrack",
    ]
    private static let imitations: Set<String> = [
        "karaoke", "style", "originally", "performed", "popular", "tribute", "rendition", "emulation",
    ]

    private static func credited(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var parts = [text]
        for separator in [",", " & ", " feat. ", "×"] {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        guard parts.count > 1 else { return [name(text)] }
        let names = parts.map(name).filter { !$0.isEmpty }
        let whole = name(text)
        return names.contains(whole) ? names : names + [whole]
    }
}

/// The names of the results so far. A search answers several times in a few seconds, mostly with the same results.
private struct SearchTopNames {
    private var known: [SearchHit.ID: (title: String, artist: String, name: SearchTopName)] = [:]

    mutating func name(of hit: SearchHit, title: String, artist: String) -> SearchTopName {
        if let entry = known[hit.id], entry.title == title, entry.artist == artist { return entry.name }
        if known.count >= 1_000 { known.removeAll(keepingCapacity: true) }
        let name = SearchTopName(title: title, artist: artist)
        known[hit.id] = (title, artist, name)
        return name
    }
}

private struct SearchTopChoice {
    private struct Entry {
        let hit: SearchHit
        let isOwn: Bool
        /// On how many of the listener's services it is.
        let services: Int
        let name: SearchTopName
        let songCount: Int?

        var title: String { name.title }
        var baseTitle: String { name.baseTitle }
        var isPlainVersion: Bool { name.isPlainVersion }
        var artists: [String] { name.artists }
        /// The artist an album or song is by, first of those credited.
        var artist: String { name.artists.first ?? "" }

        init(_ hit: SearchHit, sources: [String: SearchResultSource], names: inout SearchTopNames) {
            self.hit = hit
            isOwn = hit.searchIsLibrary
            services = 1 + (sources[hit.id]?.alsoOn.count ?? 0)
            var length: Int?
            switch hit {
            case .song(let song): name = names.name(of: hit, title: song.track.title, artist: song.track.artist)
            case .album(let album):
                name = names.name(of: hit, title: album.title, artist: album.artist)
                length = album.songCount
            case .artist(let artist): name = names.name(of: hit, title: artist.name, artist: "")
            case .playlist(let playlist): name = names.name(of: hit, title: playlist.name, artist: "")
            }
            songCount = length
        }
    }

    private let query: String
    private let typed: String
    private let proposed: Entry?
    private var songs: [Entry] = []
    private var albums: [Entry] = []
    private var artists: [Entry] = []

    init(
        query: String, proposed: SearchHit?, hits: [SearchHit], sources: [String: SearchResultSource],
        names: inout SearchTopNames
    ) {
        self.query = query
        typed = SearchTopName.name(query)
        self.proposed = proposed.map { Entry($0, sources: sources, names: &names) }
        // The proposed result can stand outside the lists, which each have a limit.
        for hit in ([proposed].compactMap { $0 }.filter { !hits.contains($0) }) + hits {
            let entry = Entry(hit, sources: sources, names: &names)
            switch hit {
            case .song: songs.append(entry)
            case .album: albums.append(entry)
            case .artist: artists.append(entry)
            case .playlist: break
            }
        }
    }

    func pick() -> SearchHit? {
        guard !typed.isEmpty else { return proposed?.hit }
        guard let found = own ?? titleAndMore ?? named ?? nearlyNamed ?? fitting else { return nil }
        return (ownCopy(of: found) ?? found).hit
    }

    /// The library's own copy of a song or album found on a service. The library's album has the songs it lacks joined
    /// in, and the service's page as one of its sources.
    private func ownCopy(of entry: Entry) -> Entry? {
        guard !entry.isOwn, !entry.artist.isEmpty else { return nil }
        let others: [Entry]
        switch entry.hit {
        case .song: others = songs
        case .album: others = albums
        case .artist, .playlist: return nil
        }
        return others.first { other in
            guard other.isOwn, other.artist == entry.artist, other.isPlainVersion, entry.isPlainVersion else {
                return false
            }
            return other.title == entry.title || other.baseTitle == entry.baseTitle
        }
    }

    var titleIsKnown: Bool {
        !typed.isEmpty && Set(songs.filter(isTitled).map(\.artist)).count >= 10
    }

    // MARK: The listener's own, and artists people know

    private var own: Entry? {
        let named = artists.filter(isNamed)
        if let artist = named.first(where: \.isOwn) { return artist }
        let titles =
            songs.first { $0.isOwn && $0.title == typed } ?? albums.first { $0.isOwn && $0.title == typed }
            ?? songs.first { $0.isOwn && isTitled($0) && $0.isPlainVersion }
            ?? albums.first { $0.isOwn && isTitled($0) } ?? songs.first { $0.isOwn && isTitled($0) }
        if let titles { return titles }
        if let known = named.first(where: isKnown) { return known }
        guard let proposed, case .artist = proposed.hit, searchIsSureMatch(proposed.hit, for: query) else { return nil }
        // The listener's artist while the name is still being typed, or one of two names: "hall and oates".
        return proposed.isOwn || isKnown(proposed) ? proposed : nil
    }

    /// Whether at least half of the songs found are this artist's. A name that is also a common title finds songs of
    /// that title instead, so half of a long list of albums will do.
    private func isKnown(_ artist: Entry) -> Bool {
        func share(of entries: [Entry]) -> Double {
            entries.isEmpty
                ? 0 : Double(entries.count { $0.artists.contains(artist.title) }) / Double(entries.count)
        }
        return share(of: songs) >= 0.5 || (albums.count >= 20 && share(of: albums) >= 0.5)
    }

    // MARK: Songs and albums

    /// The song or album found by a title typed with its artist, a guest or a version. The server's own pick is often
    /// what answered first, such as a leak or somebody's upload, so the most widespread one is taken.
    private var titleAndMore: Entry? {
        // "good luck babe" is a title, not a song called Good Luck by Babe, and "black pink" a name.
        guard !titleIsKnown, !artists.contains(where: { isNamed($0) && $0.services > 1 }) else { return nil }
        if let found = best(where: { $0 == .artist }) { return found }
        // Only a version typed: what is titled exactly so is meant unless another is on more services.
        guard let found = best(where: { $0 == .version }) else { return nil }
        let titled = (songs + albums).filter { isTitled($0) }.map(\.services).max() ?? 0
        return found.services > titled ? found : nil
    }

    private func best(where counts: (Match) -> Bool) -> Entry? {
        func best(_ entries: [Entry]) -> Entry? {
            entries.filter { match(of: $0).map(counts) == true }.max { first, second in
                let (a, b) = (rank(first), rank(second))
                // The earlier one stays where they are even.
                return a != b && a.lexicographicallyPrecedes(b)
            }
        }
        let song = best(songs)
        guard let album = best(albums) else { return song }
        guard let song else { return album }
        // A title song is as good a guess as its album, and a single is named after its song. The album was meant when
        // the song is somebody's leak on one service, or when it is a whole album known far more widely.
        let isWhole = album.songCount.map { $0 >= 7 } ?? false
        let isMeant =
            album.services > 1 && song.services == 1 || isWhole && album.services > 2 * song.services
        return isMeant && rank(album)[0] >= rank(song)[0] ? album : song
    }

    /// The version typed or the usual one, then the listener's own, then the most widespread.
    private func rank(_ entry: Entry) -> [Int] {
        let typedWords = Set(searchWords(query))
        let isAsTyped = entry.name.versionWords.isSubset(of: typedWords)
        return [isAsTyped ? 1 : 0, entry.isOwn ? 1 : 0, entry.services]
    }

    private enum Match { case artist, version }

    /// What was typed beside the whole title: nil when a typed word is in none of the names.
    private func match(of entry: Entry) -> Match? {
        guard !isTitled(entry), !entry.name.isImitation else { return nil }
        let title = entry.baseTitle.split(separator: " ").map(String.init)
        let words = searchWords(query)
        guard !title.isEmpty, title.allSatisfy(words.contains) else { return nil }
        let rest = words.filter { !title.contains($0) && !searchJoiningWords.contains($0) }
        guard !rest.isEmpty else { return nil }
        var people = entry.name.guests
        var album: [String] = []
        switch entry.hit {
        case .song(let song):
            people += searchWords(song.track.artist)
            album = searchWords(song.track.album ?? "")
        case .album(let album): people += searchWords(album.artist)
        case .artist, .playlist: return nil
        }
        func holds(_ names: [String], _ word: String) -> Bool {
            names.contains { $0.hasPrefix(word) } || names.joined().contains(word)
        }
        let note = searchWords(String(entry.hit.searchTitle.dropFirst(searchBaseTitle(entry.hit.searchTitle).count)))
        if rest.contains(where: { holds(people, $0) }) {
            return rest.allSatisfy { holds(people, $0) || holds(album, $0) || note.contains($0) } ? .artist : nil
        }
        return rest.allSatisfy(note.contains) ? .version : nil
    }

    private var named: Entry? {
        let song = titledSong
        if let meant = nearArtist, outweighsSameSpelling(meant) { return meant }
        if let album = knownAlbum(over: song) { return album }
        guard let song, song.services == 1 else { return song }
        // On a single service a song called what was typed can be anybody's upload, unless the answer has more by
        // the same artist.
        if (songs + albums).count(where: { $0.artist == song.artist }) > 1 { return song }
        return nearArtist == nil && !artists.contains { isNamed($0) && $0.services > 2 } ? song : nil
    }

    /// Whether the artist was meant, though somebody unknown is called or titled a song exactly what was typed:
    /// "lana del ray" is on fewer than half the services Lana Del Rey is on. "Led Zeppelin IV" is their album.
    private func outweighsSameSpelling(_ artist: Entry) -> Bool {
        !titleIsKnown && !artists.contains { isNamed($0) && $0.services * 2 > artist.services }
            && !hasNamesake(of: artist)
    }

    /// Whether a song or an album of the artist's own is titled what was typed.
    private func hasNamesake(of artist: Entry) -> Bool {
        (songs + albums).contains { isTitled($0) && $0.artists.contains(artist.title) }
    }

    private var titledSong: Entry? {
        if let proposed, case .song = proposed.hit, proposed.title == typed, proposed.services > 1 { return proposed }
        let first = songs.prefix(3)
        return first.first { $0.title == typed || (isTitled($0) && $0.isPlainVersion) } ?? first.first(where: isTitled)
    }

    /// A whole album of that title, at least as widespread as the song, whose artist the answer knows better than from
    /// this one title.
    private func knownAlbum(over song: Entry?) -> Entry? {
        // Not singles and EPs, which are named after their song. A service that doesn't tell the length may stand.
        let whole = albums.prefix(20).filter { isTitled($0) && $0.songCount ?? 7 >= 7 }
        guard !whole.isEmpty else { return nil }
        let everything = songs + albums
        if let song, whole.contains(where: { $0.artist == song.artist }) { return nil }
        let known = whole.filter { album in
            // An album with a title song is what was typed only as much as the song is.
            everything.count { $0.artist == album.artist } >= 2
                && !songs.contains { isTitled($0) && $0.artist == album.artist }
        }
        guard let album = known.max(by: { $0.services < $1.services }) else { return nil }
        let most = everything.map(\.services).max() ?? 1
        guard Double(album.services) >= 0.7 * Double(most) else { return nil }
        guard let song else { return album }
        let singles = albums.filter { isTitled($0) && $0.artist == song.artist && $0.songCount ?? 1 < 5 }
        return album.services >= ([song] + singles).map(\.services).max() ?? 1 ? album : nil
    }

    // MARK: Names spelled nearly as typed

    private var nearlyNamed: Entry? {
        if let nearArtist, !hasNamesake(of: nearArtist) { return nearArtist }
        let artist = artists.first(where: isNamed)
        if let artist, artist.services > 2 { return artist }
        return titledSong ?? albums.prefix(3).first { $0.title == typed } ?? albums.prefix(3).first(where: isTitled)
            ?? artist
    }

    /// "olivia rodrgio" is Olivia Rodrigo: the name is a letter or two away, and either many of the songs found are
    /// theirs or they are on about as many services as any artist found.
    private var nearArtist: Entry? {
        let most = artists.map(\.services).max() ?? 1
        return artists.prefix(5).first { artist in
            guard !isNamed(artist), Self.isNear(artist.title, typed) else { return false }
            let theirs = songs.count { $0.artists.contains(artist.title) }
            return Double(theirs) >= 0.25 * Double(max(songs.count, 1))
                || (artist.services > 2 && Double(artist.services) >= 0.7 * Double(most))
        }
    }

    /// The proposed result when it has every typed word, else the first that has them, else one with a word misspelled.
    private var fitting: Entry? {
        let first = songs.prefix(3) + albums.prefix(3)
        if let proposed, searchIsSureMatch(proposed.hit, for: query) { return proposed }
        // One word is in many names.
        guard searchWords(query).count { !searchJoiningWords.contains($0) } > 1 else { return nil }
        return first.first { searchIsSureMatch($0.hit, for: query) }
            ?? ([proposed].compactMap { $0 } + first).first(where: isNearlyTyped)
    }

    private func isNearlyTyped(_ entry: Entry) -> Bool {
        let names =
            entry.title.split(separator: " ").map(String.init)
            + entry.artists.flatMap { $0.split(separator: " ").map(String.init) }
        return searchWords(query).filter { !searchJoiningWords.contains($0) }.allSatisfy { word in
            names.contains { name in
                name.hasPrefix(word) || (word.count >= 4 && name.count >= 4 && Self.isWithinTypo(word, name))
            }
        }
    }

    // MARK: Names

    private func isNamed(_ artist: Entry) -> Bool {
        // "black pink" is BLACKPINK, and "beatles" The Beatles.
        artist.title == typed || Self.withoutArticle(artist.title) == Self.withoutArticle(typed)
            || artist.title.replacing(" ", with: "") == typed.replacing(" ", with: "")
    }

    private func isTitled(_ entry: Entry) -> Bool {
        Self.withoutArticle(entry.baseTitle) == Self.withoutArticle(typed) || entry.title == typed
    }

    private static func withoutArticle(_ name: String) -> Substring {
        name.hasPrefix("the ") ? name.dropFirst(4) : name[...]
    }

    /// Whether two names are a slip of the finger apart: one letter, or two in a longer name.
    private static func isNear(_ first: String, _ second: String) -> Bool {
        let (first, second) = (first.replacing(" ", with: ""), second.replacing(" ", with: ""))
        guard min(first.count, second.count) >= 5 else { return false }
        return first != second && isWithinTypo(first, second)
    }

    private static func isWithinTypo(_ first: String, _ second: String) -> Bool {
        let (first, second) = (Array(first), Array(second))
        let limit = min(first.count, second.count) < 10 ? 1 : 2
        guard abs(first.count - second.count) <= limit else { return false }
        // Letters changed, left out, added or swapped with their neighbour, row by row.
        var before: [Int] = []
        var last = Array(0...second.count)
        for (row, letter) in first.enumerated() {
            var next = [row + 1]
            for (column, other) in second.enumerated() {
                var steps = min(next[column] + 1, last[column + 1] + 1, last[column] + (letter == other ? 0 : 1))
                if row > 0, column > 0, letter == second[column - 1], first[row - 1] == other {
                    steps = min(steps, before[column - 1] + 1)
                }
                next.append(steps)
            }
            (before, last) = (last, next)
        }
        return last[second.count] <= limit
    }
}
