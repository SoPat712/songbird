import Foundation
import JellyfinAPI
import SongbirdModels

/// Independently loaded Library landing data; nil marks a failed request.
public struct LibraryLandingSections: Sendable {
    /// Total songs, when available.
    public let songs: Int?
    /// Total albums, when available.
    public let albums: Int?
    /// Total playlists, when available.
    public let playlists: Int?
    /// The newest favorites from successful item types, or nil when none could load.
    public let saved: [SearchHit]?
    /// Whether a primary favorites request needs a retry. Playlists are optional.
    public let hasSavedError: Bool

    /// Creates independently loaded counts and favorites.
    public init(songs: Int?, albums: Int?, playlists: Int?, saved: [SearchHit]?, hasSavedError: Bool) {
        self.songs = songs
        self.albums = albums
        self.playlists = playlists
        self.saved = saved
        self.hasSavedError = hasSavedError
    }

    /// Whether any landing request succeeded, including empty favorites.
    public var hasLoadedSection: Bool {
        songs != nil || albums != nil || playlists != nil || saved != nil
    }
}

extension JellyfinLibrary {
    /// Loads counts and each favorite item type independently, preserving successful sections.
    public func libraryLanding(limit: Int = 2) async -> LibraryLandingSections {
        async let songs = try? landingCount(of: .audio)
        async let albums = try? landingCount(of: .musicAlbum)
        async let playlists = try? landingCount(of: .playlist)
        async let savedSongs = try? landingSaved(types: [.audio], limit: limit)
        async let savedAlbums = try? landingSaved(types: [.musicAlbum], limit: limit)
        async let savedArtists = try? landingSaved(types: [.musicArtist], limit: limit)
        async let savedPlaylists = try? landingSaved(types: [.playlist], limit: limit)
        let favorites = await (savedSongs, savedAlbums, savedArtists, savedPlaylists)
        let loaded = [favorites.0, favorites.1, favorites.2, favorites.3].compactMap { $0 }
        let saved =
            loaded.isEmpty
            ? nil
            : Array(
                loaded.flatMap { $0 }.sorted {
                    if $0.date != $1.date { return ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                    return $0.hit.id < $1.hit.id
                }.prefix(max(0, limit))
            ).map(\.hit)
        return await LibraryLandingSections(
            songs: songs, albums: albums, playlists: playlists, saved: saved,
            hasSavedError: favorites.0 == nil || favorites.1 == nil || favorites.2 == nil
        )
    }

    /// Returns the listener's total song, album and playlist counts.
    public func libraryCounts() async throws -> (songs: Int, albums: Int, playlists: Int) {
        async let songs = landingCount(of: .audio)
        async let albums = landingCount(of: .musicAlbum)
        async let playlists = landingCount(of: .playlist)
        return try await (songs, albums, playlists)
    }

    /// Returns favorites by item creation date, newest first; omitting `limit` loads every favorite.
    public func recentlySaved(limit: Int = .max) async throws -> [SearchHit] {
        try await landingSaved(types: [.audio, .musicAlbum, .musicArtist, .playlist], limit: limit).map(\.hit)
    }
}

private struct LandingSavedItem: Sendable {
    let hit: SearchHit
    let date: Date?
}

extension JellyfinLibrary {
    fileprivate func landingSaved(
        types: [Components.Schemas.BaseItemKind], limit: Int
    ) async throws -> [LandingSavedItem] {
        guard limit > 0 else { throw JellyfinLandingError.invalidLimit }
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.recursive = true
        query.includeItemTypes = types
        query.isFavorite = true
        query.sortBy = [.dateCreated]
        query.sortOrder = [.descending]
        query.fields = [.childCount, .cumulativeRunTimeTicks, .dateCreated, .itemCounts]
        query.enableUserData = true
        query.enableImageTypes = [.primary]
        query.enableTotalRecordCount = true

        var hits: [LandingSavedItem] = []
        var offset = 0
        while offset < limit {
            try Task.checkCancellation()
            guard let start = Int32(exactly: offset) else { throw JellyfinLandingError.invalidPage }
            let count = min(200, limit - offset)
            query.startIndex = start
            query.limit = Int32(count)
            let page = try await musicLibraryItems(query)
            try Task.checkCancellation()
            let batch = Array((page.items ?? []).prefix(count))
            hits += try batch.compactMap { item in
                try landingSearchHit(from: item).map { LandingSavedItem(hit: $0, date: item.dateCreated?.known) }
            }
            offset += batch.count
            if batch.isEmpty { break }
            if let total = page.totalRecordCount {
                if offset >= Int(total) { break }
            } else if batch.count < count {
                break
            }
        }
        return hits
    }

    fileprivate func landingCount(of type: Components.Schemas.BaseItemKind) async throws -> Int {
        var query = Operations.GetItems.Input.Query()
        query.userId = connection.userId
        query.recursive = true
        query.includeItemTypes = [type]
        query.limit = 0
        query.enableTotalRecordCount = true
        return try await musicLibraryItems(query).totalRecordCount.map(Int.init) ?? 0
    }

    fileprivate func landingSearchHit(from item: Components.Schemas.BaseItemDto) throws -> SearchHit? {
        guard let id = item.id, !id.isEmpty else { throw JellyfinLandingError.missingItemId }
        let cover = artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"])
        switch item._type?.value1 {
        case .audio:
            let albumArtists = (item.albumArtists ?? []).compactMap(\.name) + [item.albumArtist].compactMap { $0 }
            let primaryArtists = albumArtists.isEmpty ? Array((item.artists ?? []).prefix(1)) : albumArtists
            var seen = Set(primaryArtists.map { $0.lowercased() })
            let featuring = (item.artists ?? []).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            return .song(
                LibraryTrack(
                    track: try playableTrack(from: item),
                    playCount: item.userData?.value1.playCount.map(Int.init) ?? 0,
                    isFavorite: item.userData?.value1.isFavorite ?? false,
                    featuring: featuring, hasLyrics: item.hasLyrics ?? false
                ))
        case .musicAlbum:
            return .album(
                AlbumSummary(
                    id: id,
                    title: item.name ?? "",
                    artist: item.albumArtist ?? item.albumArtists?.first?.name ?? item.artists?.first ?? "",
                    year: item.productionYear.map(Int.init),
                    artworkURL: cover,
                    dateAdded: item.dateCreated?.known
                ))
        case .musicArtist:
            return .artist(
                ArtistSummary(
                    id: id,
                    name: item.name ?? "",
                    artworkURL: cover,
                    albumCount: (item.albumCount ?? item.childCount).map(Int.init),
                    songCount: item.songCount.map(Int.init)
                ))
        case .playlist:
            return .playlist(
                PlaylistSummary(
                    id: id,
                    name: item.name ?? "",
                    songCount: item.childCount.map(Int.init) ?? item.songCount.map(Int.init) ?? 0,
                    duration: (item.runTimeTicks ?? item.cumulativeRunTimeTicks).map { Double($0) / 10_000_000 } ?? 0,
                    artworkURL: cover,
                    dateCreated: item.dateCreated?.known
                ))
        default:
            return nil
        }
    }
}

private enum JellyfinLandingError: Error {
    case invalidLimit
    case invalidPage
    case missingItemId
}
