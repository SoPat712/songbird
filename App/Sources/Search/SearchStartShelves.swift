import Foundation
import Observation
import ServerKit
import SongbirdModels

/// The empty Search page's picks from the library: genres, albums and artists drawn at random. They stay as
/// drawn while the app runs, so the page is the same on every visit, and are drawn again when the account or
/// its music libraries change.
@MainActor
@Observable
final class SearchStartShelves {
    static let shared = SearchStartShelves()

    /// The account and music libraries the lists below belong to.
    private(set) var scopeKey: LibrarySourceID?
    private(set) var genres: [LibraryGenre] = []
    /// The first years of the decades with albums in the library, the newest first.
    private(set) var decades: [Int] = []
    private(set) var albums: [AlbumSummary] = []
    private(set) var artists: [ArtistSummary] = []
    /// The lists that have arrived for `scopeKey`, empty ones included. One that failed is asked for again by
    /// the next load.
    private var loaded: Set<Shelf> = []
    private var generation = UUID()

    private enum Shelf: CaseIterable {
        case genres, decades, albums, artists
    }

    /// The lists asked for so far, answered or not.
    private var asked: Set<Shelf> = []
    /// One of a page's requests can take a slow server as long as it likes; what has come by then is shown without it.
    private var isTiredOfWaiting = false
    /// Browse's genres and decades come in together, so neither pushes the other down.
    var knowsBrowse: Bool {
        asked.isSuperset(of: [.genres, .decades]) || (isTiredOfWaiting && !(genres.isEmpty && decades.isEmpty))
    }

    /// Loads the lists `scopeKey` doesn't have yet, each on its own so one that fails leaves the others. A
    /// different key clears them first.
    func load(library: any MusicLibraryBrowsing, scopeKey: LibrarySourceID) async {
        if self.scopeKey != scopeKey {
            self.scopeKey = scopeKey
            genres = []
            decades = []
            albums = []
            artists = []
            loaded = []
            asked = []
        }
        guard loaded.count < Shelf.allCases.count else { return }
        // A result is kept only while its load is the latest, so one for an earlier account can't land.
        let request = UUID()
        generation = request
        isTiredOfWaiting = false
        let patience = Task {
            try await Task.sleep(for: .seconds(4))
            if generation == request { isTiredOfWaiting = true }
        }
        defer { patience.cancel() }
        async let genresLoad: Void = loadGenres(from: library, request: request)
        async let decadesLoad: Void = loadDecades(from: library, request: request)
        async let albumsLoad: Void = loadAlbums(from: library, request: request)
        async let artistsLoad: Void = loadArtists(from: library, request: request)
        _ = await (genresLoad, decadesLoad, albumsLoad, artistsLoad)
    }

    private func loadGenres(from library: any MusicLibraryBrowsing, request: UUID) async {
        defer { if generation == request { asked.insert(.genres) } }
        guard !loaded.contains(.genres),
            // All of them, as the Genres page has them: the first 80 came from the start of the alphabet.
            let names = try? await library.musicGenres(matching: "", limit: 1_000)
        else { return }
        // Hundreds of names to take apart and look up, away from the page that is being opened.
        let picks = await Task.detached {
            var generator = SystemRandomNumberGenerator()
            return GenreArt.picks(
                from: GenreArt.tiles(for: names), count: SearchStartSampling.genreCount, using: &generator)
        }.value
        // The tiles come up with their pictures.
        await InstrumentPictures.shared.load(picks.compactMap(\.look.instrument))
        guard generation == request else { return }
        genres = picks
        loaded.insert(.genres)
        #if DEBUG
        // `-SongbirdDebugGenreTrace`: asks for a song of every genre, so the trace says which genres no song carries.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugGenreTrace") {
            for name in names { _ = try? await library.genreSongs(named: name, limit: 1) }
        }
        #endif
    }

    private func loadDecades(from library: any MusicLibraryBrowsing, request: UUID) async {
        defer { if generation == request { asked.insert(.decades) } }
        guard !loaded.contains(.decades) else { return }
        let years = SearchStartSampling.decades(until: Calendar.current.component(.year, from: .now))
        // Each asks for one album, for the count that comes with it. A decade that couldn't be asked for stays out
        // until the next visit asks again.
        let counts = await withTaskGroup(of: (year: Int, albums: Int?).self) { group in
            for year in years {
                group.addTask {
                    let page = try? await library.albums(in: Decade(startYear: year), startIndex: 0, limit: 1)
                    return (year, page.map { max($0.total, $0.albums.count) })
                }
            }
            var counts: [Int: Int] = [:]
            for await answer in group { counts[answer.year] = answer.albums }
            return counts
        }
        guard generation == request else { return }
        decades = years.filter { counts[$0, default: 0] > 0 }
        if counts.count == years.count { loaded.insert(.decades) }
    }

    private func loadAlbums(from library: any MusicLibraryBrowsing, request: UUID) async {
        guard !loaded.contains(.albums) else { return }
        let found = try? await SearchStartSampling.items(
            page: { startIndex, limit -> (items: [AlbumSummary], total: Int) in
                let page = try await library.albums(sort: .title, startIndex: startIndex, limit: limit)
                return (page.albums, page.total)
            },
            // Subsonic's album pages count one past what they hold while more follow; its library counts say
            // how many albums there are.
            counted: { try await library.libraryCounts().albums }
        )
        guard let found, generation == request else { return }
        albums = found
        loaded.insert(.albums)
    }

    private func loadArtists(from library: any MusicLibraryBrowsing, request: UUID) async {
        guard !loaded.contains(.artists) else { return }
        let found = try? await SearchStartSampling.items(
            page: { startIndex, limit -> (items: [ArtistSummary], total: Int) in
                let page = try await library.artists(sort: .name, startIndex: startIndex, limit: limit)
                return (page.artists, page.total)
            }
        )
        guard let found, generation == request else { return }
        artists = found
        loaded.insert(.artists)
    }
}
