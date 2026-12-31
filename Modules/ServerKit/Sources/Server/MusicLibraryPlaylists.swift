import Foundation
import SongbirdModels

/// Reads and edits playlists by occurrence. Subsonic must synthesize distinct entry IDs for repeated
/// songs and map those IDs back to positions when removing or moving entries; song IDs are not entry IDs.
/// Music-folder filtering and edit permission must be reflected in the returned library and detail models.
public protocol MusicLibraryPlaylists: Sendable {
    /// Lists visible playlists, optionally reporting a preliminary filtered list.
    func playlists(progress: (@Sendable ([PlaylistSummary]) async -> Void)?) async throws -> [PlaylistSummary]
    /// Lists playlists with library filtering, hidden IDs and ownership information.
    func libraryPlaylists(progress: (@Sendable (LibraryPlaylists) async -> Void)?) async throws -> LibraryPlaylists
    /// Lists every playlist offered when adding songs.
    func playlistsForAdding() async throws -> [PlaylistSummary]
    /// Lists every playlist without library or device filters.
    func allPlaylists() async throws -> [PlaylistSummary]
    /// Loads a playlist, optionally limiting its initial entries.
    func playlist(id: String, entryLimit: Int?) async throws -> PlaylistDetail
    /// Loads metadata and the first page together.
    func playlistPresentation(id: String, limit: Int) async throws -> PlaylistPresentation
    /// Loads entries in playlist order, preserving repeated songs.
    func playlistEntries(
        id: String, startIndex: Int, limit: Int
    ) async throws -> (entries: [PlaylistDetail.Entry], total: Int)
    /// Loads occurrence identities, dates and a continuation cursor.
    func playlistEntryPage(id: String, startIndex: Int, limit: Int) async throws -> PlaylistEntryPage
    /// Loads consecutive pages in order with bounded concurrency.
    func playlistEntryPages(
        id: String, from startIndex: Int, through end: Int, total: Int, limit: Int, concurrency: Int
    ) async throws -> [PlaylistEntryPage]
    /// Finds selected songs already in a playlist.
    func playlistMembership(of songIDs: [String], inPlaylist id: String) async throws -> Set<String>
    /// Lists playlists containing songs from an album.
    func playlists(featuringAlbum albumId: String) async throws -> [PlaylistAppearance]
    /// Returns a playlist's latest update date, when available.
    func playlistUpdatedDate(id: String) async throws -> Date?
    /// Adds song identities in order.
    func add(_ itemIds: [String], toPlaylist playlistId: String) async throws
    /// Removes the specified occurrences, preserving other copies of the same songs.
    func remove(entryIds: [String], fromPlaylist playlistId: String) async throws
    /// Moves one occurrence to a zero-based position.
    func move(entryId: String, inPlaylist playlistId: String, to index: Int) async throws
    /// Creates a playlist containing the supplied songs in order.
    func createPlaylist(named name: String, itemIds: [String]) async throws -> PlaylistSummary
    /// Changes a playlist's name while preserving its songs and sharing settings.
    func renamePlaylist(id: String, name: String) async throws
    /// Deletes a playlist the listener has permission to remove.
    func deletePlaylist(id: String) async throws
    /// Reads ordered server pins; unsupported servers return an empty list and advertise no pin capability.
    func pins() async throws -> [PinReference]
    /// Replaces ordered server pins when the server supports them.
    func setPins(_ pins: [PinReference]) async throws
    /// Looks up pinned albums and artists. One the server couldn't be asked about is left out of the answer.
    func pinnedMusic(_ pins: [PinReference]) async -> [PinReference: PinnedMusic]
    /// Whether the server opens streamed albums and artists by their ids.
    var opensStreamedMusic: Bool { get }
}

extension MusicLibraryPlaylists {
    /// Knows no pinned albums or artists, as servers without pins.
    public func pinnedMusic(_ pins: [PinReference]) async -> [PinReference: PinnedMusic] { [:] }

    /// Has only the library's own music.
    public var opensStreamedMusic: Bool { false }

    /// Lists visible playlists without preliminary progress updates.
    public func playlists() async throws -> [PlaylistSummary] {
        try await playlists(progress: nil)
    }

    /// Lists library playlists without preliminary progress updates.
    public func libraryPlaylists() async throws -> LibraryPlaylists {
        try await libraryPlaylists(progress: nil)
    }

    /// Loads every playlist entry.
    public func playlist(id: String) async throws -> PlaylistDetail {
        try await playlist(id: id, entryLimit: nil)
    }

    /// Loads playlist metadata and the standard first page.
    public func playlistPresentation(id: String) async throws -> PlaylistPresentation {
        try await playlistPresentation(id: id, limit: 200)
    }

    /// Loads continuation pages with the standard page size and concurrency.
    public func playlistEntryPages(
        id: String, from startIndex: Int, through end: Int, total: Int
    ) async throws -> [PlaylistEntryPage] {
        try await playlistEntryPages(id: id, from: startIndex, through: end, total: total, limit: 200, concurrency: 3)
    }

    /// Loads continuation pages with a specified page size and standard concurrency.
    public func playlistEntryPages(
        id: String, from startIndex: Int, through end: Int, total: Int, limit: Int
    ) async throws -> [PlaylistEntryPage] {
        try await playlistEntryPages(id: id, from: startIndex, through: end, total: total, limit: limit, concurrency: 3)
    }

    /// Loads continuation pages with standard page sizes and specified concurrency.
    public func playlistEntryPages(
        id: String, from startIndex: Int, through end: Int, total: Int, concurrency: Int
    ) async throws -> [PlaylistEntryPage] {
        try await playlistEntryPages(
            id: id, from: startIndex, through: end, total: total, limit: 200, concurrency: concurrency)
    }
}
