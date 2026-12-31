import Foundation
import SongbirdModels
import SubsonicAPI
import Synchronization

/// Browses a Subsonic library and maps its native records into the app's music models.
public struct SubsonicLibrary: MusicLibraryBrowsing, MusicLibrarySearching, MusicLibraryFavorites,
    MusicLibraryPlaylists, MusicLibraryHome, MusicLibraryLyrics
{
    let connection: SubsonicConnection
    var client: SwiftSonicClient { connection.client }
    var writingClient: SwiftSonicClient { connection.writingClient }
    var state: SubsonicLibraryState { connection.state }

    /// Creates a library sharing the connection's transport, discovery and brief catalog reads.
    public init(connection: SubsonicConnection) {
        self.connection = connection
    }

    /// Optional features detected during connection setup or the first library request.
    public var capabilities: MusicServerCapabilities { connection.capabilities }

    /// Identity of the server, credentials, transport and active folder and playlist filters.
    public var scope: MusicLibraryScope { connection.scope }

    /// Discards catalog snapshots after a server edit or an explicit refresh.
    public func invalidateReads() { state.invalidate() }

    /// What the server says about its last scan, which changes when its library does; nil while it scans or when it
    /// doesn't say.
    func libraryMark() async -> String? {
        guard let status = try? await writingClient.getScanStatus(), !status.scanning,
            status.count != nil || status.lastScan != nil
        else { return nil }
        return [status.count.map(String.init), status.lastScan.map { String($0.timeIntervalSince1970) }]
            .map { $0 ?? "" }.joined(separator: ":")
    }

    /// Builds a signed cover-art URL using the server's cover-art ID as the image tag.
    /// Subsonic requires authentication in this URL; the account password is never included.
    public func artworkURL(itemId: String, tag: String?, width: Int = 600) -> URL? {
        guard let tag, !tag.isEmpty, width > 0 else { return nil }
        return state.artwork(id: tag, width: width) {
            try? connection.mediaURL(endpoint: "getCoverArt", parameters: ["id": tag, "size": String(width)])
        }
    }

    /// Loads one song using the shared playback contract.
    public func playableTrack(id: String) async throws -> PlayableTrack {
        try await prepare()
        let song = try await client.getSong(id: id)
        return libraryTrack(song).track
    }

    /// Returns available replay gain without requesting metadata during a cached-only read.
    public func albumGain(for track: PlayableTrack, cachedOnly: Bool = false) async throws -> Float? {
        if let gain = track.albumGain { return gain }
        if let song = state.song(id: track.id) { return Self.gain(Self.replayGain(song)?.albumGain) }
        guard !cachedOnly else { return nil }
        return try await playableTrack(id: track.id).albumGain
    }

    /// Loads favorite state and the album artist from the endpoint for the supplied item kind.
    public func item(id: String, kind: MusicItemKind) async throws -> MusicLibraryItem {
        try await prepare()
        switch kind {
        case .song:
            let song = try await client.getSong(id: id)
            _ = libraryTrack(song)
            let artist =
                song.albumArtists?.first.map(artistSummary)
                ?? song.artistId.map { ArtistSummary(id: $0, name: song.displayAlbumArtist ?? song.artist ?? "") }
            return MusicLibraryItem(id: id, isFavorite: song.starred != nil, albumArtist: artist)
        case .album:
            let album = try await client.getAlbum(id: id)
            let artist = album.artistId.map { ArtistSummary(id: $0, name: album.displayArtist ?? album.artist ?? "") }
            return MusicLibraryItem(id: id, isFavorite: album.starred != nil, albumArtist: artist)
        case .artist:
            let artist = try await client.getArtist(id: id)
            return MusicLibraryItem(id: id, isFavorite: artist.starred != nil, albumArtist: nil)
        case .playlist:
            _ = try await client.getPlaylist(id: id)
            return MusicLibraryItem(id: id, isFavorite: false, albumArtist: nil)
        }
    }

    /// Returns an empty list because Subsonic has no similar-album endpoint.
    public func similarAlbums(to albumId: String, limit: Int = 12) async throws -> [AlbumSummary] { [] }

    func prepare() async throws {
        try Task.checkCancellation()
        try await connection.loadCapabilities()
    }

    func validatePage(startIndex: Int, limit: Int) throws {
        guard startIndex >= 0, limit > 0 else { throw SubsonicLibraryError.invalidPage }
    }

    func page<Element>(_ values: [Element], startIndex: Int, limit: Int) throws -> [Element] {
        try validatePage(startIndex: startIndex, limit: limit)
        return Array(values.dropFirst(startIndex).prefix(limit))
    }

    func libraryTrack(_ song: Song, album: AlbumID3? = nil) -> LibraryTrack {
        state.remember(song)
        let artist =
            Self.nonempty(song.displayArtist) ?? Self.nonempty(song.artist)
            ?? Self.nonempty(song.artists?.map(\.name).joined(separator: ", ")) ?? album?.artist ?? ""
        let coverID = Self.nonempty(song.coverArt) ?? album?.coverArt
        let explicit: Bool?
        switch song.explicitStatus {
        case "explicit": explicit = true
        case "notExplicit", "clean", "edited": explicit = false
        default: explicit = nil
        }
        let primary = song.artists?.first?.name ?? song.artist
        let featuring = (song.artists ?? []).map(\.name).filter { !$0.isEmpty && $0 != primary }
        return LibraryTrack(
            track: PlayableTrack(
                id: song.id, title: song.title, artist: artist,
                artistId: song.artistId ?? song.artists?.first?.id ?? album?.artistId,
                artists: TrackArtist.several((song.artists ?? []).map { ($0.id, $0.name) }),
                album: song.album ?? album?.name, albumId: song.albumId ?? album?.id,
                discNumber: song.discNumber, trackNumber: song.track,
                duration: song.duration.map { TimeInterval(max(0, $0)) },
                artworkURL: artworkURL(itemId: song.id, tag: coverID),
                trackGain: Self.gain(Self.replayGain(song)?.trackGain ?? song.replayGain?.fallbackGain),
                albumGain: Self.gain(Self.replayGain(song)?.albumGain),
                trackPeak: Self.gain(Self.replayGain(song)?.trackPeak),
                albumPeak: Self.gain(Self.replayGain(song)?.albumPeak), container: song.suffix,
                bitrate: Self.bitrate(song.bitRate)
            ),
            playCount: song.playCount ?? 0, isFavorite: song.starred != nil,
            featuring: featuring, genres: Self.genres(song.genres, fallback: song.genre),
            isExplicit: explicit, favoritedAt: song.starred, dateAdded: song.created?.known
        )
    }

    func albumSummary(_ album: AlbumID3) -> AlbumSummary {
        return AlbumSummary(
            id: album.id, title: album.name, artist: album.displayArtist ?? album.artist ?? "",
            year: album.year ?? album.releaseDate?.year,
            artworkURL: artworkURL(itemId: album.id, tag: album.coverArt), dateAdded: album.created?.known,
            songCount: album.songCount > 0 ? album.songCount : album.song?.count
        )
    }

    func artistSummary(_ artist: ArtistID3) -> ArtistSummary {
        return ArtistSummary(
            id: artist.id, name: artist.name,
            artworkURL: artworkURL(itemId: artist.id, tag: artist.coverArt),
            albumCount: artist.albumCount ?? artist.album?.count
        )
    }

    func audioQuality(_ song: Song) -> AudioQuality {
        let codec = song.suffix?.lowercased()
        // Navidrome sends `bitDepth: 0` for a lossy file; shown as it came, the player read "MP3 0/44.1".
        return AudioQuality(
            codec: codec, isLossless: ["flac", "alac", "wav", "aiff", "aif"].contains(codec ?? ""),
            bitDepth: song.bitDepth.flatMap { $0 > 0 ? $0 : nil },
            sampleRate: song.samplingRate.flatMap { $0 > 0 ? $0 : nil }, bitrate: Self.bitrate(song.bitRate)
        )
    }

    static func isNotFound(_ error: any Error) -> Bool {
        guard let error = error as? SwiftSonicError else { return false }
        switch error {
        case .api(let detail): return detail.code == .notFound
        case .httpError(let status, _, _): return status == 404 || status == 405 || status == 501
        default: return false
        }
    }

    static func isUnavailable(_ error: any Error) -> Bool {
        if isNotFound(error) { return true }
        guard let error = error as? SwiftSonicError, case .api(let detail) = error else { return false }
        return detail.code == .serverMustUpgrade
    }

    static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// The song's ReplayGain, or nil when the file has none. Navidrome answers an untagged file with zero gains and
    /// peaks of exactly one; taken as measured, Song details read "0.0 dB gain" for a song nobody measured.
    static func replayGain(_ song: Song) -> ReplayGain? {
        guard let value = song.replayGain else { return nil }
        let isUntagged =
            (value.trackGain ?? 0) == 0 && (value.albumGain ?? 0) == 0
            && (value.trackPeak ?? 1) == 1 && (value.albumPeak ?? 1) == 1
        return isUntagged ? nil : value
    }

    static func gain(_ value: Double?) -> Float? {
        guard let value, value.isFinite, abs(value) <= Double(Float.greatestFiniteMagnitude) else { return nil }
        return Float(value)
    }

    static func bitrate(_ kilobits: Int?) -> Int? {
        guard let kilobits, kilobits > 0, kilobits <= Int.max / 1_000 else { return nil }
        return kilobits * 1_000
    }

    static func date(_ value: ItemDate?) -> Date? {
        guard let year = value?.year, let month = value?.month, let day = value?.day else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    static func unique<Element: Identifiable>(_ values: [Element]) -> [Element] where Element.ID: Hashable {
        var seen: Set<Element.ID> = []
        return values.filter { seen.insert($0.id).inserted }
    }
}

final class SubsonicLibraryState: Sendable {
    private struct Metadata: Sendable {
        var revision = UUID()
        var songs: [String: Song] = [:]
        var artwork: [String: URL] = [:]
    }

    private let metadata = Mutex(Metadata())
    private let playlistOccurrences = Mutex<[String: PlaylistOccurrences]>([:])
    let songs = SubsonicCatalogCache<[Song]>()
    let albums = SubsonicCatalogCache<[AlbumID3]>()
    let artists = SubsonicCatalogCache<[ArtistID3]>()
    let songOrder = SubsonicSongOrder()

    var revision: UUID { metadata.withLock { $0.revision } }

    func invalidate() {
        metadata.withLock {
            $0.revision = UUID()
            $0.songs.removeAll()
        }
    }

    func remember(_ song: Song) {
        metadata.withLock {
            $0.songs[song.id] = song
        }
    }

    /// Records a favorite the server has just taken in everything already read: reading a large library again for
    /// one heart takes a request for each 500 songs.
    func setStarred(_ date: Date?, id: String, kind: MusicItemKind) async {
        switch kind {
        case .song:
            metadata.withLock {
                guard $0.songs[id] != nil else { return }
                $0.songs[id]?.starred = date
            }
            await songs.edit { Self.starring($0, id: id) { $0.starred = date } }
        case .album: await albums.edit { Self.starring($0, id: id) { $0.starred = date } }
        case .artist: await artists.edit { Self.starring($0, id: id) { $0.starred = date } }
        case .playlist: break
        }
    }

    private static func starring<Item: Identifiable>(
        _ items: [Item], id: Item.ID, change: (inout Item) -> Void
    ) -> [Item] {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return items }
        var items = items
        change(&items[index])
        return items
    }

    func song(id: String) -> Song? { metadata.withLock { $0.songs[id] } }
    func artwork(id: String, width: Int, makeURL: () -> URL?) -> URL? {
        let key = "\(width):\(id)"
        return metadata.withLock {
            if let url = $0.artwork[key] { return url }
            let url = makeURL()
            $0.artwork[key] = url
            return url
        }
    }

    func entryIDs(for playlist: PlaylistWithSongs) -> [String] {
        let songs = (playlist.entry ?? []).map(\.id)
        return playlistOccurrences.withLock {
            if let known = $0[playlist.id], known.songs == songs { return known.ids }
            let generation = UUID().uuidString
            let ids = songs.indices.map { "\(generation):\($0)" }
            $0[playlist.id] = PlaylistOccurrences(songs: songs, ids: ids)
            return ids
        }
    }

    func rememberPlaylist(id: String, songs: [String], entryIDs: [String]) {
        playlistOccurrences.withLock { $0[id] = PlaylistOccurrences(songs: songs, ids: entryIDs) }
    }

    func forgetPlaylist(id: String) { playlistOccurrences.withLock { $0[id] = nil } }

    private struct PlaylistOccurrences: Sendable {
        let songs: [String]
        let ids: [String]
    }
}
