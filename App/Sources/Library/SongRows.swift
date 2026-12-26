import Foundation
import SongbirdModels

struct SongLetterSection: Identifiable, Equatable {
    let id: String
    let songs: [LibraryTrack]
    static let index = LetterIndexNavigation.letters

    static func group(_ songs: [LibraryTrack]) -> [Self] {
        let grouped = Dictionary(grouping: zip(letters(of: songs.map(\.track.title)), songs), by: \.0)
        return index.compactMap { key in
            grouped[key].map { Self(id: key, songs: $0.map(\.1)) }
        }
    }

    /// The letters that titles in the server's order file under. A server may pass over a leading bracket or quote, so
    /// that "(Just One) Touch" comes among the J's. Its row goes there too when the song before or after it is one;
    /// where the server has such titles in a place of their own, they stay under "#".
    static func letters(of titles: [String], after previous: String? = nil, before next: String? = nil) -> [String] {
        var letters = titles.map(LetterIndexNavigation.letter)
        func settle(_ index: Int, beside neighbour: String?) {
            guard letters[index] == "#", let neighbour, neighbour != "#",
                let first = titles[index].first(where: { $0.isLetter || $0.isNumber }),
                LetterIndexNavigation.letter(of: String(first)) == neighbour
            else { return }
            letters[index] = neighbour
        }
        for index in titles.indices { settle(index, beside: index == 0 ? previous : letters[index - 1]) }
        for index in titles.indices.reversed() {
            settle(index, beside: index == titles.count - 1 ? next : letters[index + 1])
        }
        return letters
    }
}

/// The stretch of the song list that is loaded, and the rows it makes.
///
/// By title the rows stand under their letters, and what has none stands under "#" at the end. Servers sort most of
/// those before A, so they come with the first page, which would put "#" below the letters loaded so far, with every
/// further page adding its rows above. Their rows wait until the letters are complete.
struct SongRows: Equatable {
    static let pageSize = 200

    let isByTitle: Bool
    /// The loaded songs as the server sorts them.
    private(set) var songs: [LibraryTrack] = []
    private(set) var sections: [SongLetterSection] = []
    /// The loaded songs that have a row, in the rows' order. What plays after a song follows it.
    private(set) var listed: [LibraryTrack] = []
    private(set) var total: Int?
    /// Which part of the server's list is loaded.
    private(set) var start: Int
    private(set) var end: Int
    /// How many songs the server sorts before the letters, once that's asked for. Such a list is loaded from its
    /// letters on, and these come last.
    private(set) var openingCount: Int?
    private(set) var openingLoaded = 0
    private var hasPagesAhead = true
    private var isPastLetters = false
    private var grouped: [String: [LibraryTrack]] = [:]
    private var seen: Set<String> = []
    private var firstLetter: String?
    private var lastLetter: String?

    init(isByTitle: Bool, start: Int = 0, openingCount: Int? = nil, total: Int? = nil) {
        self.isByTitle = isByTitle
        self.start = start
        self.end = start
        self.openingCount = openingCount
        self.total = total
    }

    /// Whether the server's list is loaded to its end, so that only the songs before the letters can be missing.
    var reachesEnd: Bool { !hasPagesAhead }
    var hasMore: Bool { hasPagesAhead || lacksOpening }
    var hasEarlier: Bool { start > (openingCount ?? 0) }
    private var lacksOpening: Bool { isByTitle && start > 0 && openingLoaded < (openingCount ?? .max) }

    /// The songs before the letters that aren't loaded: from which place on, and to which, nil where that was never asked.
    struct Opening: Equatable {
        let loaded: Int
        let count: Int?
    }
    var missingOpening: Opening? {
        lacksOpening ? Opening(loaded: openingLoaded, count: openingCount) : nil
    }

    /// The loaded songs whose rows wait for the letters.
    var waiting: [LibraryTrack] {
        isByTitle && listed.count < songs.count ? grouped["#"] ?? [] : []
    }

    func holds(_ letter: String) -> Bool { sections.contains { $0.id == letter } }

    /// Whether a row is among the last ones, where the next page is asked for.
    func isNearEnd(_ id: String) -> Bool { listed.suffix(20).contains { $0.id == id } }

    /// Adds the page after the loaded ones. `count` is how many songs the server counts for it, where the page was kept
    /// without its repeats. `isPastLetters` says that no letter follows this page.
    mutating func append(_ page: [LibraryTrack], count: Int? = nil, total: Int, isPastLetters: Bool = false) {
        end += count ?? page.count
        self.total = total
        hasPagesAhead = !page.isEmpty && end < total
        let letters = add(page, atStart: false)
        // A whole page without a letter, after some that had them, begins the end of the list.
        let hasNoLetters = !page.isEmpty && letters.allSatisfy { $0 == "#" }
        if isPastLetters || !hasPagesAhead || (hasNoLetters && (start > 0 || grouped.keys.contains { $0 != "#" })) {
            self.isPastLetters = true
        }
        arrange()
    }

    /// Adds the page before the loaded ones, which begins at `start`.
    mutating func prepend(_ page: [LibraryTrack], from start: Int, total: Int) {
        self.start = page.isEmpty ? 0 : start
        self.total = total
        add(page, atStart: true)
        arrange()
    }

    /// Adds the next of the songs the server sorts before the letters, of which there are `count`.
    mutating func appendOpening(_ page: [LibraryTrack], of count: Int) {
        openingLoaded += page.count
        openingCount = page.isEmpty ? openingLoaded : count
        let added = page.filter { seen.insert($0.id).inserted }
        songs += added
        // Whatever their first letters, they came apart from that letter's songs.
        grouped["#", default: []] += added
        if grouped["#"]?.isEmpty == true { grouped["#"] = nil }
        arrange()
    }

    /// Nothing more will be asked for: every row there is shows.
    mutating func finish() {
        hasPagesAhead = false
        openingCount = openingLoaded
        isPastLetters = true
        arrange()
    }

    @discardableResult
    private mutating func add(_ page: [LibraryTrack], atStart: Bool) -> [String] {
        guard isByTitle else {
            let added = page.filter { seen.insert($0.id).inserted }
            songs.insert(contentsOf: added, at: atStart ? 0 : songs.count)
            return []
        }
        let letters = SongLetterSection.letters(
            of: page.map(\.track.title), after: atStart ? nil : lastLetter, before: atStart ? firstLetter : nil)
        if atStart || firstLetter == nil { firstLetter = letters.first ?? firstLetter }
        if !atStart || lastLetter == nil { lastLetter = letters.last ?? lastLetter }
        let added = zip(letters, page).filter { seen.insert($0.1.id).inserted }
        songs.insert(contentsOf: added.map(\.1), at: atStart ? 0 : songs.count)
        for (letter, songs) in Dictionary(grouping: added, by: \.0) {
            grouped[letter, default: []].insert(
                contentsOf: songs.map(\.1), at: atStart ? 0 : grouped[letter]?.count ?? 0)
        }
        return letters
    }

    private mutating func arrange() {
        guard isByTitle else {
            listed = songs
            return
        }
        let showsRest = isPastLetters || grouped.count == 1
        sections = SongLetterSection.index.compactMap { key in
            guard key != "#" || showsRest else { return nil }
            return grouped[key].map { SongLetterSection(id: key, songs: $0) }
        }
        listed = sections.flatMap(\.songs)
    }
}
