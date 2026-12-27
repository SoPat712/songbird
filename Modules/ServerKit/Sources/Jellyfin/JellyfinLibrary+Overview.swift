import Foundation
import JellyfinAPI
import SongbirdModels

/// Independently loaded Library category totals; nil marks an unavailable count.
public struct LibraryCategoryCounts: Sendable {
    /// Total songs on the server.
    public let songs: Int?
    /// Total albums on the server.
    public let albums: Int?
    /// Total playlists visible to the listener.
    public let playlists: Int?
    /// Total album artists, matching the Artists page.
    public let artists: Int?
    /// Total songs marked as favorites by the listener.
    public let savedSongs: Int?

    /// Creates category totals, leaving unavailable categories unset.
    public init(
        songs: Int? = nil, albums: Int? = nil, playlists: Int? = nil, artists: Int? = nil, savedSongs: Int? = nil
    ) {
        self.songs = songs
        self.albums = albums
        self.playlists = playlists
        self.artists = artists
        self.savedSongs = savedSongs
    }

    /// Whether any category count loaded, including an empty category.
    public var hasLoadedCount: Bool {
        songs != nil || albums != nil || playlists != nil || artists != nil || savedSongs != nil
    }
}

/// Independently loaded Library overview data; nil marks an unavailable section.
public struct LibraryOverviewSections: Sendable {
    /// Category totals from successful requests.
    public let counts: LibraryCategoryCounts
    /// The six newest albums in server order, or nil when the request failed.
    public let recentlyAdded: [AlbumSummary]?

    /// Creates an overview from the category totals and newest albums that loaded.
    public init(counts: LibraryCategoryCounts = .init(), recentlyAdded: [AlbumSummary]? = nil) {
        self.counts = counts
        self.recentlyAdded = recentlyAdded
    }

    /// Whether any overview request succeeded, including empty results.
    public var hasLoadedSection: Bool {
        counts.hasLoadedCount || recentlyAdded != nil
    }
}

extension JellyfinLibrary {
    /// Loads five category totals and six newest albums independently.
    public func libraryOverview() async -> LibraryOverviewSections {
        async let songs = try? overviewCount(of: .audio)
        async let albums = try? overviewCount(of: .musicAlbum)
        async let playlists = try? overviewPlaylistCount()
        async let artists = try? overviewArtistCount()
        async let savedSongs = try? overviewCount(of: .audio, isFavorite: true)
        async let recent = try? overviewRecentlyAdded()
        return await LibraryOverviewSections(
            counts: LibraryCategoryCounts(
                songs: songs, albums: albums, playlists: playlists, artists: artists, savedSongs: savedSongs),
            recentlyAdded: recent
        )
    }
}

extension JellyfinLibrary {
    fileprivate func overviewCount(
        of type: Components.Schemas.BaseItemKind, isFavorite: Bool? = nil
    ) async throws -> Int {
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.recursive = true
        query.includeItemTypes = [type]
        query.isFavorite = isFavorite
        query.limit = 0
        query.enableTotalRecordCount = true
        guard let total = try await musicLibraryItems(query).totalRecordCount, total >= 0 else {
            throw JellyfinOverviewError.invalidCount
        }
        return Int(total)
    }

    /// The playlists Library lists, counted by the server while nothing is filtered or hidden.
    fileprivate func overviewPlaylistCount() async throws -> Int {
        guard connection.musicLibraryIds.isEmpty, connection.hiddenPlaylistIds.isEmpty else {
            return try await playlists().count
        }
        return try await overviewCount(of: .playlist)
    }

    fileprivate func overviewArtistCount() async throws -> Int {
        var query = Operations.GetAlbumArtists.Input.Query()
        query.userId = connection.userId
        query.limit = 0
        query.enableTotalRecordCount = true
        guard let total = try await musicLibraryAlbumArtists(query).totalRecordCount, total >= 0 else {
            throw JellyfinOverviewError.invalidCount
        }
        return Int(total)
    }

    /// Albums newly added to the Jellyfin library, from Jellyfin's own latest items. allstarr leaves that list
    /// alone, so songs from synced playlists, dated by their resync, never crowd it. Each chosen music library
    /// is asked on its own and the answers merged, newest first.
    fileprivate func overviewRecentlyAdded() async throws -> [AlbumSummary] {
        let libraries = connection.musicLibraryIds
        // One library keeps the server's own newest-first order.
        guard libraries.count > 1 else {
            return Array(try await latestAlbums(in: libraries.first).prefix(6).map(\.album))
        }
        let parents: [String?] = libraries
        var albums: [(album: AlbumSummary, added: Date?)] = []
        try await withThrowingTaskGroup(of: [(album: AlbumSummary, added: Date?)].self) { group in
            for parent in parents {
                group.addTask { try await latestAlbums(in: parent) }
            }
            for try await batch in group { albums += batch }
        }
        let newestFirst = albums.sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
        return Array(newestFirst.prefix(6).map(\.album))
    }

    fileprivate func latestAlbums(in parentId: String?) async throws -> [(album: AlbumSummary, added: Date?)] {
        var query = Operations.GetLatestMedia.Input.Query()
        query.userId = connection.userId
        query.parentId = parentId
        query.includeItemTypes = [.musicAlbum]
        query.fields = [.dateCreated, .childCount, .primaryImageAspectRatio]
        query.enableImageTypes = [.primary]
        query.limit = 6
        let items = try await client.getLatestMedia(.init(query: query)).ok.body.json
        return items.compactMap { item in
            guard let album = try? albumSummary(from: item) else { return nil }
            return (album, item.dateCreated?.known)
        }
    }
}

private enum JellyfinOverviewError: Error {
    case invalidCount
}
