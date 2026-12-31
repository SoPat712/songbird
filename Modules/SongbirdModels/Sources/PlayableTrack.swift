import Foundation

/// One song as the player needs it.
public struct PlayableTrack: Identifiable, Hashable, Sendable, Codable {
    /// The server's item id. It changes only when a streaming song becomes a library item.
    public var id: String
    public var title: String
    public var artist: String
    /// The main artist's id, for "Go to Artist".
    public var artistId: String?
    /// Every artist of a song by several, in the server's order. Nil for a song by one, and in what older builds saved.
    public var artists: [TrackArtist]?
    public var album: String?
    public var albumId: String?
    public var discNumber: Int?
    public var trackNumber: Int?
    public var duration: TimeInterval?
    public var artworkURL: URL?
    /// Loudness correction in dB for this song (Jellyfin `NormalizationGain` on the song).
    public var trackGain: Float?
    /// Loudness correction in dB for its album (Jellyfin `NormalizationGain` on the album).
    public var albumGain: Float?
    /// The song's loudest sample, 1 being full scale, when the server knows it.
    public var trackPeak: Float?
    /// The loudest sample of its album.
    public var albumPeak: Float?
    /// The file's container as the server reports it ("flac", "m4a", "mp3", …).
    public var container: String?
    /// The file's bitrate in bits per second, when known.
    public var bitrate: Int?

    public init(
        id: String,
        title: String,
        artist: String,
        artistId: String? = nil,
        artists: [TrackArtist]? = nil,
        album: String? = nil,
        albumId: String? = nil,
        discNumber: Int? = nil,
        trackNumber: Int? = nil,
        duration: TimeInterval? = nil,
        artworkURL: URL? = nil,
        trackGain: Float? = nil,
        albumGain: Float? = nil,
        trackPeak: Float? = nil,
        albumPeak: Float? = nil,
        container: String? = nil,
        bitrate: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artistId = artistId
        self.artists = artists
        self.album = album
        self.albumId = albumId
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.duration = duration
        self.artworkURL = artworkURL
        self.trackGain = trackGain
        self.albumGain = albumGain
        self.trackPeak = trackPeak
        self.albumPeak = albumPeak
        self.container = container
        self.bitrate = bitrate
    }
}

/// One of a song's artists, with the id their page opens by.
public struct TrackArtist: Hashable, Sendable, Codable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// The artists a song's menu offers one by one; nil when there are fewer than two whose page can be opened.
    /// allstarr's own reference (`art_…`) opens none, so a credit that has only that is left out.
    public static func several(_ credits: [(id: String?, name: String?)]) -> [TrackArtist]? {
        var seen: Set<String> = []
        let artists = credits.compactMap { credit -> TrackArtist? in
            guard let id = credit.id, let name = credit.name, !id.isEmpty, !name.isEmpty, !id.hasPrefix("art_"),
                seen.insert(id).inserted
            else { return nil }
            return TrackArtist(id: id, name: name)
        }
        return artists.count > 1 ? artists : nil
    }
}
