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
    private(set) var genres: [String] = []
    private(set) var albums: [AlbumSummary] = []
    private(set) var artists: [ArtistSummary] = []
    /// The lists that have arrived for `scopeKey`, empty ones included. One that failed is asked for again by
    /// the next load.
    private var loaded: Set<Shelf> = []
    private var generation = UUID()

    private enum Shelf: CaseIterable {
        case genres, albums, artists
    }

    /// Loads the lists `scopeKey` doesn't have yet, each on its own so one that fails leaves the others. A
    /// different key clears them first.
    func load(library: any MusicLibraryBrowsing, scopeKey: LibrarySourceID) async {
        if self.scopeKey != scopeKey {
            self.scopeKey = scopeKey
            genres = []
            albums = []
            artists = []
            loaded = []
        }
        guard loaded.count < Shelf.allCases.count else { return }
        // A result is kept only while its load is the latest, so one for an earlier account can't land.
        let request = UUID()
        generation = request
        async let genresLoad: Void = loadGenres(from: library, request: request)
        async let albumsLoad: Void = loadAlbums(from: library, request: request)
        async let artistsLoad: Void = loadArtists(from: library, request: request)
        _ = await (genresLoad, albumsLoad, artistsLoad)
    }

    private func loadGenres(from library: any MusicLibraryBrowsing, request: UUID) async {
        guard !loaded.contains(.genres),
            // All of them, as the Genres page has them: the first 80 came from the start of the alphabet.
            let names = try? await library.musicGenres(matching: "", limit: 1_000),
            generation == request
        else { return }
        var generator = SystemRandomNumberGenerator()
        genres = SearchStartSampling.pick(names, count: SearchStartSampling.count, using: &generator)
        loaded.insert(.genres)
        #if DEBUG
        // `-SongbirdDebugGenreTrace`: asks for a song of every genre, so the trace says which genres no song carries.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugGenreTrace") {
            for name in names { _ = try? await library.genreSongs(named: name, limit: 1) }
        }
        #endif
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
