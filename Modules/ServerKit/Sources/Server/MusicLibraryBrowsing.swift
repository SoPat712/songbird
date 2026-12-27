import Foundation
import SongbirdModels

/// Server ordering for a decade's album pages.
public enum MusicDecadeAlbumSort: String, CaseIterable, Sendable {
    case newest = "Newest first"
    case oldest = "Oldest first"
    case title = "Title"
}

/// Browses music using app models and zero-based pages. Subsonic exposes music folders as `MusicLibrary`
/// values, uses starred state for favorites, and leaves unavailable metadata such as loudness unset.
public protocol MusicLibraryBrowsing: Sendable {
    /// Optional features that consumers can use to choose which sections to show.
    var capabilities: MusicServerCapabilities { get }
    /// Identity of the connection and active filters, stable across equivalent snapshots.
    var scope: MusicLibraryScope { get }
    /// Discards brief metadata reads after an edit or explicit refresh.
    func invalidateReads()
    /// Returns one album page and its total in the requested order.
    func albums(sort: AlbumSort, startIndex: Int, limit: Int) async throws -> (albums: [AlbumSummary], total: Int)
    /// Loads an album and its songs, optionally including other albums by its artist.
    func album(id: String, includesMoreFromArtist: Bool) async throws -> AlbumDetail
    /// Loads an album artist's other releases.
    func moreFromArtist(ofAlbum id: String) async throws -> [AlbumSummary]
    /// Returns one artist page and its total.
    func artists(sort: ArtistSort, startIndex: Int, limit: Int) async throws -> (artists: [ArtistSummary], total: Int)
    /// Loads the identity and artwork of an artist.
    func artistSummary(id: String) async throws -> ArtistSummary
    /// Loads an artist, their songs and albums.
    func artist(id: String) async throws -> ArtistDetail
    /// Returns one song page and its total.
    func songs(sort: SongSort, startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int)
    /// Loads song metadata, including any available audio properties and credits.
    func songDetail(id: String) async throws -> SongDetail
    /// Returns songs to start a library shuffle and the cursor for its continuation.
    func shuffleStart(
        sort: SongSort, limit: Int
    ) async throws -> (songs: [LibraryTrack], total: Int, nextStartIndex: Int)
    /// Returns an artist's songs in album, disc and track order.
    func artistSongs(id: String, startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int)
    /// Counts title-sorted songs before a letter, or throws `SongOffsetError.unavailable` if unsupported.
    func songOffset(before letter: String) async throws -> Int
    /// Counts songs within title bounds in the chosen music libraries or folders.
    func musicLibrarySongCount(before: String?, atOrAfter: String?) async throws -> Int
    /// Returns matching genre names.
    func musicGenres(matching term: String, limit: Int) async throws -> [String]
    /// Returns songs in a genre.
    func genreSongs(named genre: String, limit: Int) async throws -> [LibraryTrack]
    /// Returns a decade's albums, newest first.
    func albums(in decade: Decade, startIndex: Int, limit: Int) async throws -> (albums: [AlbumSummary], total: Int)
    /// Returns a decade's albums with the ordering selected in its browser.
    func albums(
        in decade: Decade, sort: MusicDecadeAlbumSort, startIndex: Int, limit: Int
    ) async throws -> (albums: [AlbumSummary], total: Int)
    /// Returns selectable music libraries, or music folders on Subsonic, in server order.
    func musicLibraries() async throws -> [MusicLibrary]
    /// Loads overview sections independently; unavailable values remain nil.
    func libraryOverview() async -> LibraryOverviewSections
    /// Loads landing counts and favorites independently.
    func libraryLanding(limit: Int) async -> LibraryLandingSections
    /// Returns the listener's song, album and playlist totals.
    func libraryCounts() async throws -> (songs: Int, albums: Int, playlists: Int)
    /// Loads common collection header state using the caller's known item kind.
    func item(id: String, kind: MusicItemKind) async throws -> MusicLibraryItem
    /// Loads one song using the shared playback contract.
    func playableTrack(id: String) async throws -> PlayableTrack
    /// Builds a ready-to-load artwork URL; absent artwork returns nil. Backends that require URL
    /// authentication include a token and salt rather than the listener's password.
    func artworkURL(itemId: String, tag: String?, width: Int) -> URL?
    /// Resolves album gain, returning nil when unknown and avoiding requests for cached-only reads.
    func albumGain(for track: PlayableTrack, cachedOnly: Bool) async throws -> Float?
    /// Returns similar library songs, or an empty list when unsupported.
    func similarTracks(to itemId: String, limit: Int) async throws -> [PlayableTrack]
    /// Autoplay's songs, drawing also on `seeds` (the listener's last few songs) and never returning `exclude`, where
    /// the server can; others answer as `similarTracks(to:limit:)` and the caller blends and filters itself.
    func autoplayTracks(
        to itemId: String, limit: Int, seeds: [String], exclude: [String]
    ) async throws -> [PlayableTrack]
    /// Songs for an artist's radio, or an empty list when unsupported.
    func artistRadio(id: String, limit: Int) async throws -> [PlayableTrack]
    /// Returns similar library albums, or an empty list when unsupported.
    func similarAlbums(to albumId: String, limit: Int) async throws -> [AlbumSummary]
}

extension MusicLibraryBrowsing {
    /// Returns albums in the default, recently added order.
    public func albums(startIndex: Int, limit: Int) async throws -> (albums: [AlbumSummary], total: Int) {
        try await albums(sort: .recentlyAdded, startIndex: startIndex, limit: limit)
    }

    /// Loads an album including its artist's other albums.
    public func album(id: String) async throws -> AlbumDetail {
        try await album(id: id, includesMoreFromArtist: true)
    }

    /// Returns artists in name order.
    public func artists(startIndex: Int, limit: Int) async throws -> (artists: [ArtistSummary], total: Int) {
        try await artists(sort: .name, startIndex: startIndex, limit: limit)
    }

    /// Returns songs in title order.
    public func songs(startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int) {
        try await songs(sort: .title, startIndex: startIndex, limit: limit)
    }

    /// Starts a library shuffle using the default page size.
    public func shuffleStart(
        sort: SongSort = .title
    ) async throws -> (songs: [LibraryTrack], total: Int, nextStartIndex: Int) {
        try await shuffleStart(sort: sort, limit: 200)
    }

    /// Starts a title-ordered library shuffle with a specified page size.
    public func shuffleStart(limit: Int) async throws -> (songs: [LibraryTrack], total: Int, nextStartIndex: Int) {
        try await shuffleStart(sort: .title, limit: limit)
    }

    /// Returns up to twenty matching genre names.
    public func musicGenres(matching term: String) async throws -> [String] {
        try await musicGenres(matching: term, limit: 20)
    }

    /// Returns up to two hundred songs in a genre.
    public func genreSongs(named genre: String) async throws -> [LibraryTrack] {
        try await genreSongs(named: genre, limit: 200)
    }

    /// Loads landing counts and the two newest favorites.
    public func libraryLanding() async -> LibraryLandingSections {
        await libraryLanding(limit: 2)
    }

    /// Builds artwork at the standard display width.
    public func artworkURL(itemId: String, tag: String?) -> URL? {
        artworkURL(itemId: itemId, tag: tag, width: 600)
    }

    /// Resolves album gain, allowing a request for missing metadata.
    public func albumGain(for track: PlayableTrack) async throws -> Float? {
        try await albumGain(for: track, cachedOnly: false)
    }

    public func autoplayTracks(
        to itemId: String, limit: Int, seeds: [String], exclude: [String]
    ) async throws -> [PlayableTrack] {
        try await similarTracks(to: itemId, limit: limit)
    }

    /// Requests for similar songs start from a song, so one of the artist's stands for them.
    public func artistRadio(id: String, limit: Int) async throws -> [PlayableTrack] {
        guard let song = try await artistSongs(id: id, startIndex: 0, limit: 1).songs.first else { return [] }
        return try await similarTracks(to: song.id, limit: limit)
    }

    /// Returns up to twenty similar songs.
    public func similarTracks(to itemId: String) async throws -> [PlayableTrack] {
        try await similarTracks(to: itemId, limit: 20)
    }

    /// Returns up to twelve similar albums.
    public func similarAlbums(to albumId: String) async throws -> [AlbumSummary] {
        try await similarAlbums(to: albumId, limit: 12)
    }
}
