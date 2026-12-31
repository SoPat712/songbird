import Foundation
import ServerKit
import SongbirdModels

// Snapshots stay local to the app so the shared playback and browsing contracts remain unchanged.
protocol ResponseCacheable: Sendable {
    associatedtype Snapshot: Codable & Sendable
    var snapshot: Snapshot { get }
    init(snapshot: Snapshot)
}

extension Array: ResponseCacheable where Element: ResponseCacheable {
    typealias Snapshot = [Element.Snapshot]
    var snapshot: Snapshot { map(\.snapshot) }
    init(snapshot: Snapshot) { self = snapshot.map { Element(snapshot: $0) } }
}

@MainActor
enum ScreenResponseCache {
    static func load<Value: ResponseCacheable>(
        _ type: Value.Type, accountID: UUID?, key: String
    ) async -> Value? {
        guard let accountID,
            let snapshot = await ResponseCache.shared.load(Value.Snapshot.self, accountID: accountID, key: key)
        else { return nil }
        return Value(snapshot: snapshot)
    }

    static func save<Value: ResponseCacheable>(_ value: Value, accountID: UUID?, key: String) async {
        guard let accountID, !Task.isCancelled else { return }
        try? await ResponseCache.shared.save(value.snapshot, accountID: accountID, key: key)
    }

    static func loadPage<Value: ResponseCacheable>(
        _ type: Value.Type, accountID: UUID?, key: String
    ) async -> (items: [Value], total: Int, nextStartIndex: Int)? {
        guard let accountID,
            let page = await ResponseCache.shared.load(CachedPage<Value.Snapshot>.self, accountID: accountID, key: key)
        else { return nil }
        return (page.items.map { Value(snapshot: $0) }, page.total, page.nextStartIndex)
    }

    static func savePage<Value: ResponseCacheable>(
        _ items: [Value], total: Int, nextStartIndex: Int, accountID: UUID?, key: String
    ) async {
        guard let accountID, !Task.isCancelled else { return }
        let page = CachedPage(items: items.map(\.snapshot), total: total, nextStartIndex: nextStartIndex)
        try? await ResponseCache.shared.save(page, accountID: accountID, key: key)
    }
}

private struct CachedPage<Item: Codable & Sendable>: Codable, Sendable {
    let items: [Item]
    let total: Int
    let nextStartIndex: Int
}

struct AlbumHeaderSnapshot: Codable, Sendable {
    let isFavorite: Bool?
    let artist: CachedArtist?
}

struct HomeReleasesSnapshot: Codable, Sendable {
    let releases: [CachedRelease]
    let followedArtistCount: Int
}

struct CachedAlbum: Codable, Sendable {
    let id: String
    let title: String
    let artist: String
    let year: Int?
    let artworkURL: URL?
    let dateAdded: Date?
    let songCount: Int?

    init(_ value: AlbumSummary) {
        id = value.id
        title = value.title
        artist = value.artist
        year = value.year
        artworkURL = value.artworkURL
        dateAdded = value.dateAdded
        songCount = value.songCount
    }
}

extension AlbumSummary: ResponseCacheable {
    var snapshot: CachedAlbum { CachedAlbum(self) }

    init(snapshot: CachedAlbum) {
        self.init(
            id: snapshot.id,
            title: snapshot.title,
            artist: snapshot.artist,
            year: snapshot.year,
            artworkURL: snapshot.artworkURL,
            dateAdded: snapshot.dateAdded,
            songCount: snapshot.songCount
        )
    }
}

struct CachedArtist: Codable, Sendable {
    let id: String
    let name: String
    let artworkURL: URL?
    let albumCount: Int?
    let songCount: Int?

    init(_ value: ArtistSummary) {
        id = value.id
        name = value.name
        artworkURL = value.artworkURL
        albumCount = value.albumCount
        songCount = value.songCount
    }
}

extension ArtistSummary: ResponseCacheable {
    var snapshot: CachedArtist { CachedArtist(self) }

    init(snapshot: CachedArtist) {
        self.init(
            id: snapshot.id,
            name: snapshot.name,
            artworkURL: snapshot.artworkURL,
            albumCount: snapshot.albumCount,
            songCount: snapshot.songCount
        )
    }
}

struct CachedPlaylist: Codable, Sendable {
    let id: String
    let name: String
    let songCount: Int
    let duration: TimeInterval
    let artworkURL: URL?
    let dateCreated: Date?
    /// Optional, so snapshots saved before playlist kinds still load.
    let source: PlaylistSource?
    let isKeptByAllstarr: Bool

    init(_ value: PlaylistSummary) {
        id = value.id
        name = value.name
        songCount = value.songCount
        duration = value.duration
        artworkURL = value.artworkURL
        dateCreated = value.dateCreated
        source = value.source
        isKeptByAllstarr = value.isKeptByAllstarr
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        songCount = try values.decode(Int.self, forKey: .songCount)
        duration = try values.decode(TimeInterval.self, forKey: .duration)
        artworkURL = try values.decodeIfPresent(URL.self, forKey: .artworkURL)
        dateCreated = try values.decodeIfPresent(Date.self, forKey: .dateCreated)
        source = try values.decodeIfPresent(PlaylistSource.self, forKey: .source)
        // A page saved before this was told still loads.
        isKeptByAllstarr = try values.decodeIfPresent(Bool.self, forKey: .isKeptByAllstarr) ?? (source != nil)
    }
}

extension PlaylistSummary: ResponseCacheable {
    var snapshot: CachedPlaylist { CachedPlaylist(self) }

    init(snapshot: CachedPlaylist) {
        self.init(
            id: snapshot.id,
            name: snapshot.name,
            songCount: snapshot.songCount,
            duration: snapshot.duration,
            artworkURL: snapshot.artworkURL,
            dateCreated: snapshot.dateCreated,
            source: snapshot.source, isKeptByAllstarr: snapshot.isKeptByAllstarr
        )
    }
}

struct CachedPlaylistAppearance: Codable, Sendable {
    let playlist: CachedPlaylist
    let songCount: Int
}

extension PlaylistAppearance: ResponseCacheable {
    var snapshot: CachedPlaylistAppearance {
        CachedPlaylistAppearance(playlist: playlist.snapshot, songCount: songCount)
    }

    init(snapshot: CachedPlaylistAppearance) {
        self.init(playlist: PlaylistSummary(snapshot: snapshot.playlist), songCount: snapshot.songCount)
    }
}

struct CachedProvider: Codable, Sendable {
    let id: String
    let name: String
    let iconURL: URL?
    let glyphURL: URL?

    init(_ value: AllstarrProvider) {
        id = value.id
        name = value.name
        iconURL = value.iconURL
        glyphURL = value.glyphURL
    }
}

extension AllstarrProvider: ResponseCacheable {
    var snapshot: CachedProvider { CachedProvider(self) }

    init(snapshot: CachedProvider) {
        self.init(id: snapshot.id, name: snapshot.name, iconURL: snapshot.iconURL, glyphURL: snapshot.glyphURL)
    }
}

struct CachedAppearance: Codable, Sendable {
    let kind: String
    let id: String
    let title: String
    let subtitle: String?
    let coverURL: URL?
    let songCount: Int
    let playlistId: String?

    init(_ value: AllstarrAppearance) {
        kind = value.kind.rawValue
        id = value.id
        title = value.title
        subtitle = value.subtitle
        coverURL = value.coverURL
        songCount = value.songCount
        playlistId = value.playlistId
    }
}

extension AllstarrAppearance: ResponseCacheable {
    var snapshot: CachedAppearance { CachedAppearance(self) }

    init(snapshot: CachedAppearance) {
        self.init(
            kind: AllstarrAppearance.Kind(rawValue: snapshot.kind) ?? .playlist,
            id: snapshot.id,
            title: snapshot.title,
            subtitle: snapshot.subtitle,
            coverURL: snapshot.coverURL,
            songCount: snapshot.songCount,
            playlistId: snapshot.playlistId
        )
    }
}

struct CachedSimilarAlbum: Codable, Sendable {
    let album: CachedAlbum
    let artistId: String?
    let source: String
    let isExternal: Bool
    let provider: CachedProvider?

    init(_ value: AllstarrSimilarAlbum) {
        album = value.album.snapshot
        artistId = value.artistId
        source = value.source
        isExternal = value.isExternal
        provider = value.provider?.snapshot
    }
}

extension AllstarrSimilarAlbum: ResponseCacheable {
    var snapshot: CachedSimilarAlbum { CachedSimilarAlbum(self) }

    init(snapshot: CachedSimilarAlbum) {
        self.init(
            album: AlbumSummary(snapshot: snapshot.album),
            artistId: snapshot.artistId,
            source: snapshot.source,
            isExternal: snapshot.isExternal,
            provider: snapshot.provider.map { AllstarrProvider(snapshot: $0) }
        )
    }
}

struct CachedSong: Codable, Sendable {
    let track: PlayableTrack
    let playCount: Int
    let isFavorite: Bool
    let featuring: [String]
    let isExplicit: Bool?
    let favoritedAt: Date?
    let dateAdded: Date?
    // Missing in copies saved before it was known.
    // swiftlint:disable:next discouraged_optional_boolean
    let hasLyrics: Bool?
    let genres: [String]?

    init(_ value: LibraryTrack) {
        track = value.track
        playCount = value.playCount
        isFavorite = value.isFavorite
        featuring = value.featuring
        isExplicit = value.isExplicit
        favoritedAt = value.favoritedAt
        dateAdded = value.dateAdded
        hasLyrics = value.hasLyrics
        genres = value.genres.isEmpty ? nil : value.genres
    }
}

extension LibraryTrack: ResponseCacheable {
    var snapshot: CachedSong { CachedSong(self) }

    init(snapshot: CachedSong) {
        self.init(
            track: snapshot.track,
            playCount: snapshot.playCount,
            isFavorite: snapshot.isFavorite,
            featuring: snapshot.featuring,
            hasLyrics: snapshot.hasLyrics ?? false,
            genres: snapshot.genres ?? [],
            isExplicit: snapshot.isExplicit,
            favoritedAt: snapshot.favoritedAt,
            dateAdded: snapshot.dateAdded
        )
    }
}

struct CachedQuality: Codable, Sendable {
    let codec: String?
    let isLossless: Bool
    let bitDepth: Int?
    let sampleRate: Int?
    let bitrate: Int?

    init(_ value: AudioQuality) {
        codec = value.codec
        isLossless = value.isLossless
        bitDepth = value.bitDepth
        sampleRate = value.sampleRate
        bitrate = value.bitrate
    }
}

extension AudioQuality: ResponseCacheable {
    var snapshot: CachedQuality { CachedQuality(self) }

    init(snapshot: CachedQuality) {
        self.init(
            codec: snapshot.codec,
            isLossless: snapshot.isLossless,
            bitDepth: snapshot.bitDepth,
            sampleRate: snapshot.sampleRate,
            bitrate: snapshot.bitrate
        )
    }
}

struct CachedAlbumDetail: Codable, Sendable {
    let summary: CachedAlbum
    let genres: [String]
    let songCount: Int
    let totalDuration: TimeInterval
    let playCount: Int
    let quality: CachedQuality?
    let releaseDate: Date?
    let label: String?
    let tracks: [CachedSong]
    let moreFromArtist: [CachedAlbum]

    init(_ value: AlbumDetail) {
        summary = value.summary.snapshot
        genres = value.genres
        songCount = value.songCount
        totalDuration = value.totalDuration
        playCount = value.playCount
        quality = value.quality?.snapshot
        releaseDate = value.releaseDate
        label = value.label
        tracks = value.tracks.snapshot
        moreFromArtist = value.moreFromArtist.snapshot
    }
}

extension AlbumDetail: ResponseCacheable {
    var snapshot: CachedAlbumDetail { CachedAlbumDetail(self) }

    init(snapshot: CachedAlbumDetail) {
        self.init(
            summary: AlbumSummary(snapshot: snapshot.summary),
            genres: snapshot.genres,
            songCount: snapshot.songCount,
            totalDuration: snapshot.totalDuration,
            playCount: snapshot.playCount,
            quality: snapshot.quality.map { AudioQuality(snapshot: $0) },
            releaseDate: snapshot.releaseDate,
            label: snapshot.label,
            tracks: [LibraryTrack](snapshot: snapshot.tracks),
            moreFromArtist: [AlbumSummary](snapshot: snapshot.moreFromArtist)
        )
    }
}

struct CachedArtistDetail: Codable, Sendable {
    let summary: CachedArtist
    let genres: [String]
    let playCount: Int
    let latestRelease: CachedAlbum?
    let topSongs: [CachedSong]
    let albums: [CachedAlbum]
    let isFavorite: Bool

    init(_ value: ArtistDetail) {
        summary = value.summary.snapshot
        genres = value.genres
        playCount = value.playCount
        latestRelease = value.latestRelease?.snapshot
        topSongs = value.topSongs.snapshot
        albums = value.albums.snapshot
        isFavorite = value.isFavorite
    }
}

extension ArtistDetail: ResponseCacheable {
    var snapshot: CachedArtistDetail { CachedArtistDetail(self) }

    init(snapshot: CachedArtistDetail) {
        self.init(
            summary: ArtistSummary(snapshot: snapshot.summary),
            genres: snapshot.genres,
            playCount: snapshot.playCount,
            latestRelease: snapshot.latestRelease.map { AlbumSummary(snapshot: $0) },
            topSongs: [LibraryTrack](snapshot: snapshot.topSongs),
            albums: [AlbumSummary](snapshot: snapshot.albums),
            isFavorite: snapshot.isFavorite
        )
    }
}

struct CachedPlaylistEntry: Codable, Sendable {
    let id: String
    let song: CachedSong

    init(_ value: PlaylistDetail.Entry) {
        id = value.id
        song = value.song.snapshot
    }
}

extension PlaylistDetail.Entry: ResponseCacheable {
    var snapshot: CachedPlaylistEntry { CachedPlaylistEntry(self) }

    init(snapshot: CachedPlaylistEntry) {
        self.init(
            id: snapshot.id,
            song: LibraryTrack(snapshot: snapshot.song)
        )
    }
}

struct CachedPlaylistDetail: Codable, Sendable {
    let summary: CachedPlaylist
    let entries: [CachedPlaylistEntry]
    let canEdit: Bool
    let canDelete: Bool

    init(_ value: PlaylistDetail) {
        summary = value.summary.snapshot
        entries = value.entries.snapshot
        canEdit = value.canEdit
        canDelete = value.canDelete
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        summary = try values.decode(CachedPlaylist.self, forKey: .summary)
        entries = try values.decode([CachedPlaylistEntry].self, forKey: .entries)
        canEdit = try values.decode(Bool.self, forKey: .canEdit)
        // Playlists saved before the two were told apart.
        canDelete = try values.decodeIfPresent(Bool.self, forKey: .canDelete) ?? canEdit
    }
}

extension PlaylistDetail: ResponseCacheable {
    var snapshot: CachedPlaylistDetail { CachedPlaylistDetail(self) }

    init(snapshot: CachedPlaylistDetail) {
        self.init(
            summary: PlaylistSummary(snapshot: snapshot.summary),
            entries: [PlaylistDetail.Entry](snapshot: snapshot.entries),
            canEdit: snapshot.canEdit, canDelete: snapshot.canDelete
        )
    }
}

struct CachedMix: Codable, Sendable {
    let id: String
    let title: String
    let reason: String
    let tracks: [PlayableTrack]
    let coverURLs: [URL]

    init(_ value: Mix) {
        id = value.id
        title = value.title
        reason = value.reason
        tracks = value.tracks
        coverURLs = value.coverURLs
    }
}

extension Mix: ResponseCacheable {
    var snapshot: CachedMix { CachedMix(self) }

    init(snapshot: CachedMix) {
        self.init(
            id: snapshot.id,
            title: snapshot.title,
            reason: snapshot.reason,
            tracks: snapshot.tracks,
            coverURLs: snapshot.coverURLs
        )
    }
}

struct CachedRecentPlay: Codable, Sendable {
    let song: CachedSong
    let playedAt: Date

    init(_ value: RecentPlay) {
        song = value.song.snapshot
        playedAt = value.playedAt
    }
}

extension RecentPlay: ResponseCacheable {
    var snapshot: CachedRecentPlay { CachedRecentPlay(self) }

    init(snapshot: CachedRecentPlay) {
        self.init(
            song: LibraryTrack(snapshot: snapshot.song),
            playedAt: snapshot.playedAt
        )
    }
}

struct CachedStoredMixSummary: Codable, Sendable {
    let id: String
    let kind: String
    let name: String
    let description: String
    let state: String
    let itemCount: Int
    let duration: TimeInterval
    let updatedAt: Date?
    let coverURL: URL?
    let inApps: Bool
    let playlistId: String?
    let artworkURLs: [URL]?
    let section: String?
    let source: String?
    let sourcePlaylistId: String?

    init(_ value: AllstarrMix) {
        id = value.id
        kind = value.kind
        name = value.name
        description = value.description
        state = value.state.rawValue
        itemCount = value.itemCount
        duration = value.duration
        updatedAt = value.updatedAt
        coverURL = value.coverURL
        inApps = value.inApps
        playlistId = value.playlistId
        artworkURLs = value.artworkURLs
        section = value.section
        source = value.source
        sourcePlaylistId = value.sourcePlaylistId
    }
}

extension AllstarrMix: ResponseCacheable {
    var snapshot: CachedStoredMixSummary { CachedStoredMixSummary(self) }

    init(snapshot: CachedStoredMixSummary) {
        self.init(
            id: snapshot.id,
            kind: snapshot.kind,
            name: snapshot.name,
            description: snapshot.description,
            state: AllstarrMix.State(rawValue: snapshot.state) ?? .empty,
            itemCount: snapshot.itemCount,
            duration: snapshot.duration,
            updatedAt: snapshot.updatedAt,
            coverURL: snapshot.coverURL,
            inApps: snapshot.inApps,
            playlistId: snapshot.playlistId,
            artworkURLs: snapshot.artworkURLs,
            section: snapshot.section,
            source: snapshot.source,
            sourcePlaylistId: snapshot.sourcePlaylistId
        )
    }
}

struct CachedStoredMix: Codable, Sendable {
    let summary: CachedStoredMixSummary
    let coverURLs: [URL]

    init(_ value: HomeStoredMix) {
        summary = value.summary.snapshot
        coverURLs = value.coverURLs
    }
}

extension HomeStoredMix: ResponseCacheable {
    var snapshot: CachedStoredMix { CachedStoredMix(self) }

    init(snapshot: CachedStoredMix) {
        self.init(
            summary: AllstarrMix(snapshot: snapshot.summary),
            coverURLs: snapshot.coverURLs
        )
    }
}

struct CachedReleaseArtist: Codable, Sendable {
    let artistId: String?
    let name: String
    let imageURL: URL?

    init(_ value: AllstarrReleaseArtist) {
        artistId = value.artistId
        name = value.name
        imageURL = value.imageURL
    }
}

extension AllstarrReleaseArtist: ResponseCacheable {
    var snapshot: CachedReleaseArtist { CachedReleaseArtist(self) }

    init(snapshot: CachedReleaseArtist) {
        self.init(
            artistId: snapshot.artistId,
            name: snapshot.name,
            imageURL: snapshot.imageURL
        )
    }
}

struct CachedRelease: Codable, Sendable {
    let id: String
    let title: String
    let kind: String
    let date: String?
    let artist: CachedReleaseArtist
    let albumId: String
    let coverURL: URL?

    init(_ value: AllstarrRelease) {
        id = value.id
        title = value.title
        kind = value.kind
        date = value.date
        artist = value.artist.snapshot
        albumId = value.albumId
        coverURL = value.coverURL
    }
}

extension AllstarrRelease: ResponseCacheable {
    var snapshot: CachedRelease { CachedRelease(self) }

    init(snapshot: CachedRelease) {
        self.init(
            id: snapshot.id,
            title: snapshot.title,
            kind: snapshot.kind,
            date: snapshot.date,
            artist: AllstarrReleaseArtist(snapshot: snapshot.artist),
            albumId: snapshot.albumId,
            coverURL: snapshot.coverURL
        )
    }
}

enum CachedSearchHit: Codable, Sendable {
    case song(CachedSong)
    case album(CachedAlbum)
    case artist(CachedArtist)
    case playlist(CachedPlaylist)
}

extension SearchHit: ResponseCacheable {
    var snapshot: CachedSearchHit {
        switch self {
        case .song(let value): .song(value.snapshot)
        case .album(let value): .album(value.snapshot)
        case .artist(let value): .artist(value.snapshot)
        case .playlist(let value): .playlist(value.snapshot)
        }
    }

    init(snapshot: CachedSearchHit) {
        self =
            switch snapshot {
            case .song(let value): .song(LibraryTrack(snapshot: value))
            case .album(let value): .album(AlbumSummary(snapshot: value))
            case .artist(let value): .artist(ArtistSummary(snapshot: value))
            case .playlist(let value): .playlist(PlaylistSummary(snapshot: value))
            }
    }
}

enum CachedJumpBackIn: Codable, Sendable {
    case album(CachedAlbum, Date)
    case artist(CachedArtist, Date)
    case playlist(CachedPlaylist, Date)
}

extension JumpBackInItem: ResponseCacheable {
    var snapshot: CachedJumpBackIn {
        switch self {
        case .album(let value, let date): .album(value.snapshot, date)
        case .artist(let value, let date): .artist(value.snapshot, date)
        case .playlist(let value, let date): .playlist(value.snapshot, date)
        }
    }

    init(snapshot: CachedJumpBackIn) {
        self =
            switch snapshot {
            case .album(let value, let date): .album(AlbumSummary(snapshot: value), playedAt: date)
            case .artist(let value, let date): .artist(ArtistSummary(snapshot: value), playedAt: date)
            case .playlist(let value, let date): .playlist(PlaylistSummary(snapshot: value), playedAt: date)
            }
    }
}
