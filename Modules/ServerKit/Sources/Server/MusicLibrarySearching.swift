import Foundation
import SongbirdModels

/// Searches songs, albums, artists and playlists using app models. Subsonic merges its separate result
/// groups into `SearchResults`; service-source metadata stays empty on a native server.
public protocol MusicLibrarySearching: Sendable {
    /// Searches the server; `libraryOnly` excludes service results where that distinction exists.
    func search(_ term: String, limit: Int, libraryOnly: Bool, session: URLSession) async throws -> SearchResults
}

extension MusicLibrarySearching {
    /// Searches with the shared API transport and the usual result limit.
    public func search(_ term: String, limit: Int = 40, libraryOnly: Bool = false) async throws -> SearchResults {
        try await search(term, limit: limit, libraryOnly: libraryOnly, session: .api)
    }

    /// Searches with a supplied transport and the default service scope.
    public func search(_ term: String, limit: Int = 40, session: URLSession) async throws -> SearchResults {
        try await search(term, limit: limit, libraryOnly: false, session: session)
    }

    /// Searches with a supplied transport and the usual result limit.
    public func search(_ term: String, libraryOnly: Bool, session: URLSession) async throws -> SearchResults {
        try await search(term, limit: 40, libraryOnly: libraryOnly, session: session)
    }
}
