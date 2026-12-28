import Foundation
import Observation
import ServerKit
import SongbirdModels

/// The order of the songs on an artist's Songs page.
enum ArtistSongSort: String, CaseIterable {
    case popular, title, album

    static let key = "artist.songs.sort"

    var name: String {
        switch self {
        case .popular: String(localized: "Most popular", comment: "Library sort order.")
        case .title: String(localized: "Title", comment: "Library sort order.")
        case .album: String(localized: "Album", comment: "Library sort order.")
        }
    }

    /// `songs` come most popular first. Songs that compare the same keep that order, and so do those with no album,
    /// after the ones that have one.
    func sorted(_ songs: [LibraryTrack]) -> [LibraryTrack] {
        guard self != .popular else { return songs }
        return songs.enumerated().sorted { left, right in
            let (one, other) = (left.element.track, right.element.track)
            if self == .album {
                switch (MediaTitleFormatting.knownAlbum(one.album), MediaTitleFormatting.knownAlbum(other.album)) {
                case (nil, _?): return false
                case (_?, nil): return true
                case (let album?, let otherAlbum?):
                    let order = album.localizedStandardCompare(otherAlbum)
                    if order != .orderedSame { return order == .orderedAscending }
                    let place = (one.discNumber ?? 1, one.trackNumber ?? .max)
                    let otherPlace = (other.discNumber ?? 1, other.trackNumber ?? .max)
                    if place != otherPlace { return place < otherPlace }
                case (nil, nil): break
                }
            } else {
                let order = MediaTitleFormatting.song(one.title)
                    .localizedStandardCompare(MediaTitleFormatting.song(other.title))
                if order != .orderedSame { return order == .orderedAscending }
            }
            return left.offset < right.offset
        }.map(\.element)
    }
}

/// Whose songs a page is about, and which of a search's songs are the artist's.
struct ArtistSongCredit: Hashable {
    let name: String
    let ids: Set<String>

    /// Names alone never make a song the artist's where it names another artist by id: two artists can share a name. On a
    /// song led by somebody else the artist counts as a guest by name, which is all such a credit gives.
    func holds(_ song: LibraryTrack) -> Bool {
        if let id = song.track.artistId, ids.contains(id) { return true }
        let own = searchWords(name)
        let lead = searchWords(song.track.artist)
        if lead == own { return song.track.artistId == nil }
        let credited = song.track.artist.components(separatedBy: CharacterSet(charactersIn: ",&;")) + song.featuring
        return credited.contains { searchWords($0) == own }
    }
}

/// An artist's Songs page: what "Top songs" opens, and the magnifying glass on the artist's page.
struct ArtistSongsPage: Hashable {
    let artist: ArtistSummary
    /// What the artist's page shows already, so the list has something at once.
    var topSongs: [LibraryTrack]
    var services: [AllstarrArtistPage.Service]
    var credit: ArtistSongCredit
    let source: LibrarySourceID
    /// The one service the songs are of.
    var place: ArtistAtService?
    /// Opened to look for a title: the keyboard comes up with the page.
    var findsAtOnce = false
    /// Opened offline: `topSongs` are the artist's songs on the phone, which say nothing about the most popular ones.
    var isFromPhone = false
    /// The artist's page still waited for the services, or was offline: what they say of the artist is asked for here.
    var awaitsServices = false

    /// The page with what the server has said of the artist since.
    func adding(_ found: AllstarrArtistPage) -> Self {
        var page = self
        if !found.services.isEmpty { page.services = found.services }
        page.credit = ArtistSongCredit(name: credit.name, ids: credit.ids.union(found.artistIDs))
        if !found.topSongs.isEmpty {
            page.topSongs = found.topSongs
            page.isFromPhone = false
        }
        return page
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.artist.id == rhs.artist.id && lhs.source == rhs.source }
    func hash(into hasher: inout Hasher) {
        hasher.combine(artist.id)
        hasher.combine(source)
    }
}

/// An artist's songs, and the ones a search of the artist's services adds to them.
@MainActor
@Observable
final class ArtistSongsModel {
    /// Asks the artist's services for words, and hands over the songs found so far each time more of them answer.
    typealias Search =
        @Sendable (_ words: String, _ found: @escaping @Sendable ([LibraryTrack]) async -> Void) async throws -> Void

    /// Most popular first, as far as the server says so.
    private(set) var songs: [LibraryTrack] = []
    private(set) var isLoading = true
    /// Some of the songs couldn't be read. What is there stays in the list.
    private(set) var hasError = false
    /// The services' songs for the words typed last.
    private(set) var found: [LibraryTrack] = []
    private(set) var isFinding = false
    /// The services didn't answer for the words, which says nothing about whether they have the song.
    private(set) var couldNotFind = false

    private struct Question: Equatable {
        let words: String
        let services: [AllstarrArtistPage.Service]
    }
    private struct Names {
        let song: String
        let title: [String]
        let baseTitle: [String]
        let album: [String]
    }
    private struct Listing {
        let sort: ArtistSongSort
        let words: String
        let revision: Int
        let songs: [LibraryTrack]
    }

    /// What the services were asked last and answered to the end; nil as soon as `found` holds another question's songs.
    @ObservationIgnored private var answered: Question?
    @ObservationIgnored private var findRequest = UUID()
    @ObservationIgnored private var loadedFrom: LibrarySourceID?
    @ObservationIgnored private var own: [LibraryTrack]?
    @ObservationIgnored private var ofService: (artistID: String, songs: [LibraryTrack])?
    @ObservationIgnored private var loadRequest = UUID()
    @ObservationIgnored private var names: [String: Names] = [:]
    @ObservationIgnored private var listing: Listing?
    /// Grows with every change of `songs` and `found`.
    private var revision = 0

    /// Reads the server's songs of the artist to the end, a service's popular ones after the library's own. Called again
    /// it reads only what is missing.
    func load(_ page: ArtistSongsPage, library: (any MusicLibraryClient)?, source: LibrarySourceID) async {
        let request = UUID()
        loadRequest = request
        if songs.isEmpty { show(page.topSongs) }
        guard let library else {
            // Offline there is nothing to try again; what is missing is read once the server answers.
            isLoading = false
            hasError = false
            return
        }
        if loadedFrom?.library != source.library {
            loadedFrom = source
            own = nil
            ofService = nil
        }
        isLoading = true
        hasError = false
        defer { if loadRequest == request { isLoading = false } }
        let service = page.services.first?.artistID
        let isServiceArtist = service == page.artist.id
        func list() {
            var all = own ?? []
            if !isServiceArtist { all.sort { $0.playCount > $1.playCount } }
            let popular = ofService.flatMap { $0.artistID == service ? $0.songs : nil } ?? []
            show(Self.merged([page.isFromPhone ? [] : page.topSongs, all, popular]))
        }
        do {
            if own == nil {
                let all = try await Self.songs(of: page.artist.id, from: library)
                guard loadRequest == request, !Task.isCancelled else { return }
                own = all
            }
            // The library's own songs are there without a service's, which can take its time.
            list()
            if let service, !isServiceArtist, ofService?.artistID != service {
                let popular = try await Self.songs(of: service, from: library)
                guard loadRequest == request, !Task.isCancelled else { return }
                ofService = (service, popular)
                list()
            }
        } catch {
            guard loadRequest == request, !Task.isCancelled else { return }
            hasError = true
        }
    }

    /// Asks the artist's services for a title. The list has only the popular songs of a service, so what is missing from
    /// it is found by its name. `search` is nil where nobody can be asked, as offline: the same words are looked for once
    /// somebody can.
    func find(
        _ words: String, page: ArtistSongsPage, after pause: Duration = .milliseconds(350), search: Search?
    ) async {
        let question = Question(
            words: words.trimmingCharacters(in: .whitespacesAndNewlines), services: page.services)
        // Typing on ends the search before, but not one that Try Again started.
        let request = UUID()
        findRequest = request
        couldNotFind = false
        guard question != answered else {
            isFinding = false
            return
        }
        guard question.words.count > 1, let search, !page.services.isEmpty else {
            show(found: [])
            isFinding = false
            return
        }
        isFinding = true
        // A pause in typing, so a word isn't asked for letter by letter.
        try? await Task.sleep(for: pause)
        guard findRequest == request, !Task.isCancelled else { return }
        let credit = page.credit
        // Until the new answer is there, what was found for the words before stays where it still fits them.
        let answers = Answers()
        do {
            try await search(question.words) { songs in
                await answers.came()
                await self.show(found: songs.filter(credit.holds), for: request)
            }
            guard findRequest == request, !Task.isCancelled else { return }
            if await !answers.any { show(found: []) }
            answered = question
        } catch {
            guard findRequest == request, !Task.isCancelled else { return }
            if await !answers.any { show(found: []) }
            answered = nil
            couldNotFind = true
        }
        isFinding = false
    }

    private actor Answers {
        private(set) var any = false
        func came() { any = true }
    }

    private func show(_ all: [LibraryTrack]) {
        songs = all
        revision += 1
    }

    private func show(found songs: [LibraryTrack], for request: UUID) {
        guard findRequest == request, !Task.isCancelled else { return }
        show(found: songs)
    }

    private func show(found songs: [LibraryTrack]) {
        answered = nil
        guard !(found.isEmpty && songs.isEmpty) else { return }
        found = songs
        revision += 1
    }

    /// The page's rows: the songs in their order, or those that `words` name. Kept until one of them changes: a page of
    /// several hundred songs was sorted, and every name of it taken apart, each time a row was drawn anew.
    func listed(by sort: ArtistSongSort, finding words: String) -> [LibraryTrack] {
        let revision = revision
        if let listing, listing.sort == sort, listing.words == words, listing.revision == revision {
            return listing.songs
        }
        let songs = matches(words, in: sort.sorted(songs))
        listing = Listing(sort: sort, words: words, revision: revision, songs: songs)
        return songs
    }

    /// The songs to list while something is typed: in the services' order once they have answered, then those of the
    /// page they left out. A title that is just the words comes before one that goes on, and both before an album's.
    func matches(_ words: String, in listed: [LibraryTrack]) -> [LibraryTrack] {
        let typed = searchWords(words)
        guard !typed.isEmpty else { return listed }
        func rank(_ song: LibraryTrack) -> Int? {
            let names = names(of: song)
            guard Self.has(typed, in: names.title) else { return Self.has(typed, in: names.album) ? 3 : nil }
            if names.title == typed { return 0 }
            return names.title == names.baseTitle ? 1 : 2
        }
        let own = listed.enumerated().compactMap { index, song in
            rank(song).map { (rank: $0, index: index, song: song) }
        }
        .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map(\.song)
        // What was found for the words before stays only where it still fits them, until the new answer is there.
        return Self.merged([found.filter { rank($0) != nil }, own])
    }

    private func names(of song: LibraryTrack) -> Names {
        if let known = names[song.id], known.song == song.track.title { return known }
        let new = Names(
            song: song.track.title, title: searchWords(song.track.title),
            baseTitle: searchWords(searchBaseTitle(song.track.title)), album: searchWords(song.track.album ?? ""))
        names[song.id] = new
        return new
    }

    /// Every word typed begins a word of the name, as Search reads them.
    private static func has(_ typed: [String], in words: [String]) -> Bool {
        typed.allSatisfy { word in words.contains { $0.hasPrefix(word) } }
    }

    private static func songs(of artist: String, from library: any MusicLibraryClient) async throws -> [LibraryTrack] {
        var all: [LibraryTrack] = []
        while true {
            let page = try await library.artistSongs(id: artist, startIndex: all.count, limit: 500)
            all += page.songs
            guard !page.songs.isEmpty, all.count < page.total else { return all }
        }
    }

    /// One list of several, each song once: by its id, and where a service's copy has another, by its title and length.
    static func merged(_ lists: [[LibraryTrack]]) -> [LibraryTrack] {
        var ids: Set<String> = []
        var lengths: [String: [TimeInterval]] = [:]
        return lists.flatMap { list -> [LibraryTrack] in
            let new = list.filter { song in
                guard !ids.contains(song.id) else { return false }
                guard let length = song.track.duration else { return true }
                let title = searchWords(song.track.title).joined(separator: " ")
                return lengths[title]?.contains { abs($0 - length) <= 2 } != true
            }
            // Two songs of one list are two songs: only another list's copy is left out.
            return new.filter { song in
                guard ids.insert(song.id).inserted else { return false }
                guard let length = song.track.duration else { return true }
                lengths[searchWords(song.track.title).joined(separator: " "), default: []].append(length)
                return true
            }
        }
    }
}
