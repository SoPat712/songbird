import Foundation
import JellyfinAPI
import SongbirdModels

extension JellyfinLibrary: MusicLibraryBrowsing, MusicLibrarySearching, MusicLibraryFavorites,
    MusicLibraryPlaylists, MusicLibraryHome, MusicLibraryLyrics
{}

extension JellyfinLibrary {
    /// The optional library features supported by Jellyfin and its Allstarr-compatible API.
    public var capabilities: MusicServerCapabilities {
        MusicServerCapabilities(
            recentPlays: true, jumpBackIn: true, homeAlbums: true, mixes: true, lyrics: true,
            similarTracks: true, similarAlbums: true, playlistEditing: true,
            playlistPins: true, musicFolders: true
        )
    }

    /// An opaque identity preserving the read scope and both playlist filters.
    public var scope: MusicLibraryScope {
        MusicLibraryScope(
            JellyfinLibraryScope(
                reads: readScope, musicLibraryIds: connection.musicLibraryIds,
                hiddenPlaylistIds: connection.hiddenPlaylistIds
            ))
    }

    /// Reads the collection state used by headers without exposing Jellyfin's generated metadata.
    public func item(id: String, kind: MusicItemKind) async throws -> MusicLibraryItem {
        try await item(id: id)
    }

    /// Reads the collection state from Jellyfin's shared item endpoint.
    public func item(id: String) async throws -> MusicLibraryItem {
        let item = try await jellyfinItem(id: id)
        let artist: ArtistSummary?
        if let albumArtist = item.albumArtists?.first(where: { !($0.id ?? "").isEmpty }),
            let artistID = albumArtist.id
        {
            artist = ArtistSummary(id: artistID, name: albumArtist.name ?? item.albumArtist ?? "")
        } else {
            artist = nil
        }
        return MusicLibraryItem(id: item.id, isFavorite: item.userData?.value1.isFavorite ?? false, albumArtist: artist)
    }

    /// Saves an item through Jellyfin's shared favorite endpoint, regardless of its kind.
    public func setFavorite(_ isFavorite: Bool, itemId: String, kind: MusicItemKind) async throws {
        try await setFavorite(isFavorite, itemId: itemId)
    }

    /// Loads a song using the existing metadata mapping and shared brief read cache.
    public func playableTrack(id: String) async throws -> PlayableTrack {
        let item = try await jellyfinItem(id: id)
        return try playableTrack(from: item)
    }

    /// Returns a decade page with the same query and mapping used by the album viewport.
    public func albums(
        in decade: Decade, sort: MusicDecadeAlbumSort, startIndex: Int, limit: Int
    ) async throws -> (albums: [AlbumSummary], total: Int) {
        guard startIndex >= 0, limit > 0, let start = Int32(exactly: startIndex), let count = Int32(exactly: limit),
            let year = Int32(exactly: decade.startYear), year <= Int32.max - 9
        else { throw URLError(.badURL) }
        let page = try await musicLibraryItems(
            .init(
                userId: connection.userId,
                startIndex: start, limit: count, recursive: true,
                sortOrder: sort == .newest ? [.descending, .ascending] : [.ascending],
                fields: [.dateCreated], includeItemTypes: [.musicAlbum],
                sortBy: sort == .title ? [.sortName] : [.productionYear, .sortName],
                years: (0..<10).map { year + Int32($0) },
                enableImageTypes: [.primary], enableTotalRecordCount: true
            ))
        let albums = try (page.items ?? []).map { item -> AlbumSummary in
            guard let id = item.id, !id.isEmpty else { throw URLError(.cannotParseResponse) }
            return AlbumSummary(
                id: id, title: item.name ?? "",
                artist: item.albumArtist ?? item.albumArtists?.first?.name ?? item.artists?.first ?? "",
                year: item.productionYear.map(Int.init),
                artworkURL: artworkURL(itemId: id, tag: item.imageTags?.additionalProperties["Primary"]),
                dateAdded: item.dateCreated?.known
            )
        }
        return (
            albums, page.totalRecordCount.map(Int.init) ?? (startIndex + albums.count + (albums.count == limit ? 1 : 0))
        )
    }

    /// Counts songs in title bounds, as the title list has them. "[" stands for what comes after the letters.
    public func musicLibrarySongCount(before: String?, atOrAfter: String?) async throws -> Int {
        guard let bound = before ?? atOrAfter else { return try await songs(startIndex: 0, limit: 1).total }
        func places(_ bound: String) async throws -> [(place: Int, total: Int)] {
            try await songPlaces(of: bound == "[" ? SongTitlePositions.afterLetters : bound)
        }
        let first = try await places(bound)
        let total = first.reduce(0) { $0 + $1.total }
        let end = before == nil ? total : first.reduce(0) { $0 + $1.place }
        guard let atOrAfter else { return end }
        let start = before == nil ? first : try await places(atOrAfter)
        return max(0, end - start.reduce(0) { $0 + $1.place })
    }

    /// Loads native collection history without an Allstarr history override.
    public func homeJumpBackIn() async throws -> [JumpBackInItem] {
        try await homeJumpBackIn(history: nil, mixes: [])
    }

    /// Loads native recent songs without an Allstarr history override.
    public func homeRecentPlays() async throws -> [RecentPlay] {
        try await homeRecentPlays(history: nil)
    }
}

private struct JellyfinLibraryScope: Equatable, Sendable {
    let reads: JellyfinReadCache.Scope
    let musicLibraryIds: [String]
    let hiddenPlaylistIds: Set<String>
}
