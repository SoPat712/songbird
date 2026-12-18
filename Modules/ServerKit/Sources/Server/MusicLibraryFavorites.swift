import SongbirdModels

/// Reads and edits saved music. Subsonic maps stars to `isFavorite` and star/unstar operations here;
/// unavailable item kinds are omitted while page cursors still advance over the server's raw records.
public protocol MusicLibraryFavorites: Sendable {
    /// Returns one page of saved songs.
    func favoriteSongs(startIndex: Int, limit: Int) async throws -> (songs: [LibraryTrack], total: Int)
    /// Returns saved songs and collections, with a raw-record continuation cursor.
    func savedItemsPage(
        startIndex: Int, limit: Int
    ) async throws -> (items: [SearchHit], total: Int, nextStartIndex: Int)
    /// Returns saved items in descending addition order.
    func recentlySaved(limit: Int) async throws -> [SearchHit]
    /// Saves or removes the listener's saved state for an item.
    func setFavorite(_ isFavorite: Bool, itemId: String, kind: MusicItemKind) async throws
}

extension MusicLibraryFavorites {
    /// Returns all saved items.
    public func recentlySaved() async throws -> [SearchHit] {
        try await recentlySaved(limit: .max)
    }
}
