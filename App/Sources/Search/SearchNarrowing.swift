import Foundation
import ServerKit
import SongbirdModels

/// Where a search's results are: the listener's library, or one service. A service reached two ways (its own account and a
/// relay) has two ids and one name, and is one place to the listener.
struct SearchPlace: Identifiable, Sendable {
    let id: String
    /// As the result rows name it.
    let name: String
    /// What its mark is drawn from, nil where the server describes none.
    let provider: AllstarrProvider?
    /// The ids the server knows it by, to search it alone.
    private(set) var sourceIDs: Set<String> = []

    private static let libraryID = "library"
    var isLibrary: Bool { id == Self.libraryID }

    static func library(_ provider: AllstarrProvider? = nil) -> SearchPlace {
        SearchPlace(
            id: libraryID, name: String(localized: "Your library"), provider: provider,
            sourceIDs: provider.map { [$0.id] } ?? [])
    }

    static func service(
        named name: String, provider: AllstarrProvider? = nil, sourceIDs: Set<String> = []
    ) -> SearchPlace {
        SearchPlace(id: serviceID(named: name), name: name, provider: provider, sourceIDs: sourceIDs)
    }

    private static func serviceID(named name: String) -> String { "service \(name.lowercased())" }

    /// The id of the place a result comes from, nil for a streamed result the server names no service for.
    static func id(isLibrary: Bool, source: SearchResultSource?) -> String? {
        if isLibrary { return libraryID }
        // allstarr is where services' results are joined, not one more place they come from.
        guard let source, !source.id.isEmpty, source.id != "allstarr" else { return nil }
        return serviceID(named: source.searchName)
    }

    /// Whether a result is found here. The server joins a song's proven copies into one result, which is in each of
    /// their places: the listener's own copy leads, and the song is on the services it is linked to all the same.
    func holds(isLibrary: Bool, source: SearchResultSource?) -> Bool {
        if Self.id(isLibrary: isLibrary, source: source) == id { return true }
        return source?.alsoOn.contains { Self.id(isLibrary: $0.isLibraryCopy, source: $0) == id } ?? false
    }

    /// The same place with every id that `places` knows it by. A service's second one can answer after it was chosen.
    func joining(_ places: [SearchPlace]) -> SearchPlace {
        var place = self
        for other in places where other == self { place.sourceIDs.formUnion(other.sourceIDs) }
        return place
    }

    /// Every place a search's results are, each once: the library first, then the services by name, so the order
    /// stays while more of them answer. Playlists are listed on no tab and add none. `matches` counts what each service
    /// found, which names the ones whose results are all behind the others' and didn't make the list.
    static func places(
        of hits: [SearchHit], lyrics: [LyricSearchHit] = [], sources: [String: SearchResultSource],
        matches: [String: RankedSearchMatches] = [:], library: AllstarrProvider?
    ) -> [SearchPlace] {
        var found: [String: SearchPlace] = [:]
        func add(isLibrary: Bool, source: SearchResultSource?) {
            guard let id = id(isLibrary: isLibrary, source: source) else { return }
            if found[id] == nil, isLibrary {
                found[id] = .library(library)
            } else if found[id] == nil, let source {
                found[id] = .service(named: source.searchName, provider: source.searchProvider(library: library))
            }
            if !isLibrary, let source { found[id]?.sourceIDs.insert(source.id) }
        }
        func addAll(isLibrary: Bool, source: SearchResultSource?) {
            add(isLibrary: isLibrary, source: source)
            for copy in source?.alsoOn ?? [] { add(isLibrary: copy.isLibraryCopy, source: copy) }
        }
        for hit in hits where !hit.isPlaylist { addAll(isLibrary: hit.searchIsLibrary, source: sources[hit.id]) }
        for hit in lyrics { addAll(isLibrary: !hit.isExternal, source: sources[hit.songHitID]) }
        // In the ids' order, so a service with two of them keeps its mark from one answer to the next.
        for (id, count) in matches.sorted(by: { $0.key < $1.key }) where count.listed > 0 {
            add(isLibrary: id == library?.id, source: SearchResultSource(id: id))
        }
        return found.values.sorted { first, second in
            if (first.id == libraryID) != (second.id == libraryID) { return first.id == libraryID }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }
}

extension RankedSearchMatches {
    /// The hits that a tab can list.
    fileprivate var listed: Int { (songs ?? 0) + (albums ?? 0) + (artists ?? 0) }
}

/// What one place alone has for a search. The first results of everything hold only a few of each service's, and none
/// of one that ranks behind the others.
struct SearchPlaceAnswer: Equatable {
    let place: SearchPlace
    let query: String
    let source: LibrarySourceID
    let results: SearchResults
    let sections: RankedSearchSections
    /// Every service asked has answered in time.
    var isWhole = false

    var count: Int { searchDisplayHits(results: results, sections: sections).count }

    /// Whether it belongs to this question, also where the place has been found to have one more id since.
    func isAbout(_ place: SearchPlace, query: String, source: LibrarySourceID) -> Bool {
        self.place == place && self.query == query && self.source == source
    }

    /// Whether there is nothing left to ask this place.
    func covers(_ place: SearchPlace) -> Bool { isWhole && self.place.sourceIDs.isSuperset(of: place.sourceIDs) }
}

extension SearchPlace: Hashable {
    // One place by its id alone: which of a service's two ids comes first can change as results arrive, and a chosen
    // place has to stay chosen.
    static func == (first: SearchPlace, second: SearchPlace) -> Bool { first.id == second.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// What the listener narrows a search's results with: words and a place. It only looks through what the search has
/// found and asks the server nothing.
struct SearchNarrowing: Equatable, Sendable {
    /// The row with the field shows under the tabs. Closing it takes the words and the place with it.
    var isOpen = false
    var words = ""
    var place: SearchPlace?

    /// What one tab lists while it is narrowed.
    struct Listing: Equatable {
        var hits: [SearchHit]
        var lyrics: [LyricSearchHit]
        /// How many of the tab's results are listed, of how many the search found for it.
        var shown: Int
        var found: Int
    }

    /// Whether anything typed or chosen narrows the results. Signs alone are in no name and narrow nothing.
    var isActive: Bool { place != nil || hasWords }
    var hasWords: Bool { !searchWords(words).isEmpty }

    /// For a new search: the row stays as it is, but what was typed in it was about the results before.
    mutating func clear() {
        words = ""
        place = nil
    }

    /// The results left of a tab's. `top` is the tab's top result, which has no card while the results are narrowed:
    /// it is listed with the others, also where the server left it out of its category.
    @MainActor
    func listing(
        of hits: [SearchHit], top: SearchHit? = nil, lyrics: [LyricSearchHit] = [],
        sources: [String: SearchResultSource], names: SearchNameIndex
    ) -> Listing {
        let all = top.map { top in hits.contains { $0.id == top.id } ? hits : [top] + hits } ?? hits
        let typed = searchWords(words)
        func isLeft(_ name: SearchNameIndex.Names, isLibrary: Bool, source: SearchResultSource?) -> Bool {
            if let place, !place.holds(isLibrary: isLibrary, source: source) { return false }
            return typed.allSatisfy(name.contains)
        }
        let left = all.filter {
            isLeft(names.names(of: $0), isLibrary: $0.searchIsLibrary, source: sources[$0.id])
        }
        let leftLyrics = lyrics.filter {
            isLeft(names.names(of: $0), isLibrary: !$0.isExternal, source: sources[$0.songHitID])
        }
        return Listing(
            hits: left, lyrics: leftLyrics, shown: Self.count(left, lyrics: leftLyrics),
            found: Self.count(all, lyrics: lyrics))
    }

    /// How many results a tab lists. A song found by its name and by its lyrics is one; playlists have no section.
    private static func count(_ hits: [SearchHit], lyrics: [LyricSearchHit]) -> Int {
        let listed = Set(hits.lazy.filter { !$0.isPlaylist }.map(\.id))
        return listed.union(lyrics.map(\.songHitID)).count
    }
}

/// The words in each result's title and artist, split once. Splitting a page of names takes most of a frame, and the
/// list is gone through again with every letter typed and whenever it starts or stops scrolling.
@MainActor
final class SearchNameIndex {
    struct Names: Sendable {
        fileprivate let title: String
        fileprivate let artist: String
        private let words: [String]
        /// The words run together from each one on: "AC/DC" typed as "acdc" is in no single word.
        private let runs: [String]

        fileprivate init(title: String, artist: String) {
            self.title = title
            self.artist = artist
            let words = searchWords(title) + searchWords(artist)
            self.words = words
            runs = words.indices.map { words[$0...].joined() }
        }

        func contains(_ word: String) -> Bool {
            words.contains { $0.contains(word) } || runs.contains { $0.hasPrefix(word) }
        }
    }

    private var known: [String: Names] = [:]

    func names(of hit: SearchHit) -> Names {
        switch hit {
        case .song(let song): names(id: hit.id, title: song.track.title, artist: song.track.artist)
        case .album(let album): names(id: hit.id, title: album.title, artist: album.artist)
        case .artist(let artist): names(id: hit.id, title: artist.name, artist: "")
        case .playlist(let playlist): names(id: hit.id, title: playlist.name, artist: "")
        }
    }

    func names(of hit: LyricSearchHit) -> Names {
        names(id: hit.songHitID, title: hit.title, artist: hit.artist)
    }

    private func names(id: String, title: String, artist: String) -> Names {
        if let names = known[id], names.title == title, names.artist == artist { return names }
        // Many searches' worth: the ones before are over.
        if known.count >= 2_000 { known.removeAll(keepingCapacity: true) }
        let names = Names(title: title, artist: artist)
        known[id] = names
        return names
    }
}

extension LyricSearchHit {
    /// The id the same song has among the other results.
    fileprivate var songHitID: String { "song-\(itemId)" }
}

extension SearchHit {
    fileprivate var isPlaylist: Bool {
        if case .playlist = self { true } else { false }
    }

    var searchIsLibrary: Bool {
        switch self {
        case .song(let song): !song.id.hasPrefix("ext-")
        case .album(let album): !album.id.hasPrefix("ext-")
        case .artist(let artist): !artist.id.hasPrefix("ext-")
        case .playlist(let playlist): !playlist.id.hasPrefix("ext-")
        }
    }
}

extension SearchResultSource {
    /// Of a joined result's copies, the one in the listener's library; a service's copy has a service's id.
    fileprivate var isLibraryCopy: Bool { itemID.map { !$0.hasPrefix("ext-") } ?? false }

    /// The name the server gave, else the one the app knows the service by.
    var searchName: String { name ?? ForYouFormatting.serviceProvider(id)?.name ?? id }

    func searchProvider(library: AllstarrProvider?) -> AllstarrProvider {
        if let library, library.id == id { return library }
        let icon = URL(string: "allstarr/v1/providers")?.appendingPathComponent(id).appendingPathComponent("icon")
        return AllstarrProvider(
            id: id, name: searchName,
            iconURL: icon, glyphURL: icon?.appending(queryItems: [URLQueryItem(name: "variant", value: "glyph")]),
            isNamedByServer: false)
    }
}

/// Where one search result was found, and the services it is also on.
struct SearchResultOrigin: Equatable {
    let provider: AllstarrProvider
    var alsoOn: [AllstarrProvider] = []
    let source: SearchResultSource
    /// The media server the library is on.
    var library: AllstarrProvider?

    private static let allstarr = SearchResultSource(id: "allstarr", name: "allstarr").searchProvider(library: nil)

    /// The services that have it. One reached two ways (its own account and a relay) is one service to the listener.
    /// The library and allstarr aren't any: allstarr is named as the source of what it brought together.
    private func services(isStreamed: Bool) -> [AllstarrProvider] {
        var seen: Set<String> = [Self.allstarr.name.lowercased()]
        if let library { seen.insert(library.name.lowercased()) }
        let named = isStreamed || library != nil ? [provider] + alsoOn : alsoOn.filter { $0.name != provider.name }
        return named.filter { seen.insert($0.name.lowercased()).inserted }
    }

    /// Found on several services and not in the library: no single service's, so it carries allstarr's mark, as the page
    /// it opens does, with the services' logos small beside it.
    func isJoined(_ hit: SearchHit) -> Bool { !hit.searchIsLibrary && services(isStreamed: true).count > 1 }

    /// The one mark of a result: the library's for what the listener owns, whoever found it, allstarr's for what several
    /// services have, otherwise the service's.
    func mark(for hit: SearchHit) -> AllstarrProvider {
        if hit.searchIsLibrary { return library ?? provider }
        return isJoined(hit) ? Self.allstarr : services(isStreamed: true).first ?? provider
    }

    /// The small logos beside that mark.
    func logos(for hit: SearchHit) -> [AllstarrProvider] { logos(isStreamed: !hit.searchIsLibrary) }

    /// Beside a streamed result's own mark only where that is allstarr's, which names no service.
    func logos(isStreamed: Bool) -> [AllstarrProvider] {
        let services = services(isStreamed: isStreamed)
        return isStreamed && services.count < 2 ? [] : services
    }

    /// What VoiceOver says for those logos.
    func alsoOnLabel(for hit: SearchHit) -> String? {
        let services = logos(for: hit)
        guard !services.isEmpty else { return nil }
        return String(localized: "also on \(ListFormatter.localizedString(byJoining: services.map(\.name)))")
    }
}
