import Foundation
import ServerKit
import SongbirdModels

/// Server ordering for a decade's album pages.
public typealias DecadeAlbumSort = MusicDecadeAlbumSort

/// Bounded library requests used by the album viewport and song letter index.
public struct LibraryBrowseRequests: Sendable {
    private let albumPage:
        @Sendable (Decade, DecadeAlbumSort, Int, Int) async throws -> (albums: [AlbumSummary], total: Int)
    private let countSongs: @Sendable (String?, String?) async throws -> Int

    /// Creates library requests with the account's authentication and transport policy.
    public init(connection: JellyfinConnection) {
        self.init(library: connection.musicLibrary)
    }

    /// Creates library requests using the account's native music backend.
    public init(musicConnection: MusicAccountConnection) {
        self.init(library: musicConnection.musicLibrary)
    }

    /// Creates browse requests from any backend's browsing interface.
    public init(library: any MusicLibraryBrowsing) {
        albumPage = { decade, sort, startIndex, limit in
            try await library.albums(in: decade, sort: sort, startIndex: startIndex, limit: limit)
        }
        countSongs = { before, after in
            try await library.musicLibrarySongCount(before: before, atOrAfter: after)
        }
    }

    init(
        albums:
            @escaping @Sendable (Decade, DecadeAlbumSort, Int, Int) async throws -> (albums: [AlbumSummary], total: Int) =
            { _, _, _, _ in throw URLError(.unsupportedURL) },
        songCount: @escaping @Sendable (String?, String?) async throws -> Int = { _, _ in
            throw URLError(.unsupportedURL)
        }
    ) {
        albumPage = albums
        countSongs = songCount
    }

    /// Returns one server-ordered page of albums in the requested decade.
    public func albums(
        in decade: Decade, sort: DecadeAlbumSort, startIndex: Int, limit: Int
    ) async throws -> (albums: [AlbumSummary], total: Int) {
        guard startIndex >= 0, limit > 0, Int32(exactly: startIndex) != nil, Int32(exactly: limit) != nil,
            let year = Int32(exactly: decade.startYear), year <= Int32.max - 9
        else { throw URLError(.badURL) }
        let page = try await albumPage(decade, sort, startIndex, limit)
        guard page.total >= 0 else { throw URLError(.cannotParseResponse) }
        return page
    }

    /// Locates nonalphabetic songs using count-only queries, or returns nil for an empty bucket.
    public func nonletterSongOffset(total: Int) async throws -> Int? {
        guard total >= 0 else { throw SongOffsetError.unavailable }
        let beforeA = try await countSongs("A", nil)
        guard beforeA >= 0 else { throw SongOffsetError.unavailable }
        if beforeA > 0 { return 0 }
        // The bucket can occupy either end of the server's name ordering.
        let afterZ = try await countSongs(nil, "[")
        guard afterZ >= 0 else { throw SongOffsetError.unavailable }
        return afterZ > 0 ? max(0, total - afterZ) : nil
    }
}
