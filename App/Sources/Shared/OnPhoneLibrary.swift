import Foundation
import Player
import ServerKit
import SongbirdModels

/// The current account's `OnPhoneIndex`, made from its downloads and the songs kept from listening, and made again
/// only when those change. A page reads it once in its body and hands it to its rows through the environment.
@MainActor
final class OnPhoneLibrary {
    static let shared = OnPhoneLibrary()

    private struct Key: Equatable {
        let accountID: UUID
        let downloads: UUID
        let collections: Int
        let kept: Int
        let newestKept: String?
        let oldestKept: String?
    }

    private var key: Key?
    private var revision = UUID()
    private var index = OnPhoneIndex()
    private var songs: [PlayableTrack] = []
    private var listed: [PlayableTrack] = []
    private var photos: (accountID: UUID, urls: [String: String])?

    /// The kept photos of the artists with downloaded songs, by the artist's id.
    func show(photos urls: [String: String], accountID: UUID) {
        guard photos?.accountID != accountID || photos?.urls != urls else { return }
        photos = (accountID, urls)
        revision = UUID()
    }

    private func photo(of artist: String, accountID: UUID?) -> URL? {
        guard let photos, photos.accountID == accountID else { return nil }
        return photos.urls[artist].flatMap(URL.init)
    }

    /// What is on the phone for `accountID`.
    func index(
        accountID: UUID?, downloads: DownloadManager = .shared, cachedSongs: CachedSongsIndex = .shared
    ) -> OnPhoneIndex {
        update(accountID: accountID, downloads: downloads, cachedSongs: cachedSongs)
        return index
    }

    /// Another value each time what is on the phone for `accountID` changes. Read in an observation, it is followed.
    func revision(
        accountID: UUID?, downloads: DownloadManager = .shared, cachedSongs: CachedSongsIndex = .shared
    ) -> UUID {
        update(accountID: accountID, downloads: downloads, cachedSongs: cachedSongs)
        return revision
    }

    /// The songs on the phone as a list shows and Shuffle plays them: one of each, though a song can be stored under
    /// two of the server's ids.
    func listedTracks(
        accountID: UUID?, downloads: DownloadManager = .shared, cachedSongs: CachedSongsIndex = .shared
    ) -> [PlayableTrack] {
        update(accountID: accountID, downloads: downloads, cachedSongs: cachedSongs)
        return listed
    }

    /// Every song on the phone under every id it is stored by, downloads first, then the songs kept from listening:
    /// what an album or an artist is found in.
    func tracks(
        accountID: UUID?, downloads: DownloadManager = .shared, cachedSongs: CachedSongsIndex = .shared
    ) -> [PlayableTrack] {
        update(accountID: accountID, downloads: downloads, cachedSongs: cachedSongs)
        return songs
    }

    /// An album's page made from its songs on this iPhone, in the album's order: what the page shows offline when
    /// nothing was saved for it, as for an album downloaded from a list without ever being opened.
    func album(id: String, accountID: UUID?) -> AlbumDetail? {
        let songs = tracks(accountID: accountID).filter { $0.albumId == id }.sorted {
            ($0.discNumber ?? 1, $0.trackNumber ?? .max, $0.title) < (
                $1.discNumber ?? 1, $1.trackNumber ?? .max, $1.title
            )
        }
        guard let first = songs.first else { return nil }
        let summary = AlbumSummary(
            id: id, title: first.album ?? "", artist: AlbumCredit.artist(of: songs), artworkURL: first.artworkURL,
            songCount: songs.count
        )
        return AlbumDetail(
            summary: summary, genres: [], songCount: songs.count,
            totalDuration: songs.reduce(0) { $0 + ($1.duration ?? 0) }, playCount: 0, quality: nil, releaseDate: nil,
            label: nil, tracks: songs.map { LibraryTrack(track: $0) }, moreFromArtist: []
        )
    }

    /// The albums with songs on this iPhone, by title: what Albums shows offline when it never saved its list, as
    /// after signing in and going offline without opening it, where it showed only empty places.
    func albums(accountID: UUID?) -> [AlbumSummary] {
        Dictionary(grouping: tracks(accountID: accountID)) { $0.albumId ?? "" }.compactMap { id, songs in
            guard !id.isEmpty, let first = songs.first else { return nil }
            return AlbumSummary(
                id: id, title: first.album ?? "", artist: AlbumCredit.artist(of: songs), artworkURL: first.artworkURL,
                songCount: songs.count
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// An artist's songs on this iPhone, grouped by album, then in each album's order.
    func songs(by artist: ArtistSummary, accountID: UUID?) -> [PlayableTrack] {
        OnPhoneIndex.songs(by: artist, in: tracks(accountID: accountID)).sorted {
            ($0.album ?? "", $0.discNumber ?? 1, $0.trackNumber ?? .max, $0.title)
                < ($1.album ?? "", $1.discNumber ?? 1, $1.trackNumber ?? .max, $1.title)
        }
    }

    /// An artist's page made from the artist's songs on this iPhone: what the page shows offline when nothing was
    /// saved for it. The songs stand where the top songs do, and their albums are the albums.
    func artist(_ summary: ArtistSummary, accountID: UUID?) -> ArtistDetail? {
        let songs = songs(by: summary, accountID: accountID)
        guard !songs.isEmpty else { return nil }
        var summary = summary
        if summary.artworkURL == nil { summary.artworkURL = photo(of: summary.id, accountID: accountID) }
        var seen: Set<String> = []
        let everySong = tracks(accountID: accountID)
        let albums = songs.compactMap { song -> AlbumSummary? in
            guard let id = song.albumId, seen.insert(id).inserted else { return nil }
            return AlbumSummary(
                id: id, title: song.album ?? "",
                artist: AlbumCredit.artist(of: everySong.filter { $0.albumId == id }), artworkURL: song.artworkURL,
                songCount: songs.count(where: { $0.albumId == id })
            )
        }
        return ArtistDetail(
            summary: summary, genres: [], playCount: 0, latestRelease: nil,
            topSongs: songs.map { LibraryTrack(track: $0) }, albums: albums, isFavorite: false
        )
    }

    /// The artists with songs on this iPhone, by name: what Artists shows offline when it never saved its list.
    /// A song keeps only its whole credit ("Hoodie Allen & Connor Price") beside its main artist's id, so the
    /// shortest credit of an artist's songs names it: splitting on "&" would cut names like "Simon & Garfunkel".
    func artists(accountID: UUID?) -> [ArtistSummary] {
        var seen: [String: ArtistSummary] = [:]
        for song in tracks(accountID: accountID) {
            guard let id = song.artistId, !id.isEmpty else { continue }
            if var artist = seen[id] {
                artist.songCount = (artist.songCount ?? 0) + 1
                if song.artist.count < artist.name.count { artist.name = song.artist }
                seen[id] = artist
            } else {
                seen[id] = ArtistSummary(
                    id: id, name: song.artist, artworkURL: photo(of: id, accountID: accountID), songCount: 1)
            }
        }
        return seen.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The playlists downloaded whole, by name: what Playlists shows offline when it never saved its list.
    func playlists(accountID: UUID?, downloads: DownloadManager = .shared) -> [PlaylistSummary] {
        guard let accountID, downloads.accountId == accountID else { return [] }
        return downloads.collections.filter { $0.kind == .playlist && !$0.tracks.isEmpty }.map { collection in
            PlaylistSummary(
                id: collection.itemId, name: collection.title, songCount: collection.tracks.count,
                duration: collection.tracks.reduce(0) { $0 + ($1.duration ?? 0) }, artworkURL: collection.artworkURL
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A playlist that was downloaded whole, as its page: every song it was downloaded with, in the playlist's
    /// order. `summary` is the page's own, when it has one; a download keeps only the name and the cover.
    func playlist(
        id: String, summary: PlaylistSummary?, accountID: UUID?, downloads: DownloadManager = .shared
    ) -> PlaylistDetail? {
        guard let accountID, downloads.accountId == accountID,
            let collection = downloads.collections.first(where: { $0.kind == .playlist && $0.itemId == id })
        else {
            return nil
        }
        let songs = collection.tracks
        guard !songs.isEmpty else { return nil }
        let summary =
            summary
            ?? PlaylistSummary(
                id: id, name: collection.title, songCount: songs.count,
                duration: songs.reduce(0) { $0 + ($1.duration ?? 0) }, artworkURL: collection.artworkURL
            )
        // A download doesn't keep each entry's own id. The song's place stands in for it: nothing is moved or
        // removed offline, and the same song may be in a playlist twice.
        let entries = songs.enumerated().map {
            PlaylistDetail.Entry(id: "\($0.offset):\($0.element.id)", song: LibraryTrack(track: $0.element))
        }
        return PlaylistDetail(summary: summary, entries: entries, canEdit: false)
    }

    private func update(accountID: UUID?, downloads: DownloadManager, cachedSongs: CachedSongsIndex) {
        guard let accountID else {
            if key != nil { revision = UUID() }
            key = nil
            index = OnPhoneIndex()
            songs = []
            listed = []
            return
        }
        let downloaded = downloads.accountId == accountID ? downloads.downloadedItems : []
        let collections = downloads.accountId == accountID ? downloads.collections : []
        let kept = cachedSongs.accountId == accountID ? cachedSongs.songs : []
        let next = Key(
            accountID: accountID, downloads: downloads.downloadedItemsRevision, collections: collections.count,
            kept: kept.count, newestKept: kept.first?.track.id, oldestKept: kept.last?.track.id
        )
        guard next != key else { return }
        key = next
        revision = UUID()
        var seen: Set<String> = []
        let own = downloaded.map(\.track).filter { seen.insert($0.id).inserted }
        let others = kept.map(\.track).filter { seen.insert($0.id).inserted }
        songs = own + others
        listed = ListedSongs.oneOfEach(downloads: own, kept: others)
        let whole = collections.compactMap { collection -> OnPhoneCollection? in
            switch collection.kind {
            case .album: return OnPhoneCollection(kind: .album, id: collection.itemId, songIDs: collection.itemIds)
            case .playlist:
                return OnPhoneCollection(kind: .playlist, id: collection.itemId, songIDs: collection.itemIds)
            // Loose songs and favorites are counted song by song.
            default: return nil
            }
        }
        index = OnPhoneIndex(tracks: songs, collections: whole)
    }
}
