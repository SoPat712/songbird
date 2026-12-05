import Foundation

/// One song as the player needs it.
public struct PlayableTrack: Identifiable, Hashable, Sendable, Codable {
    /// The server's item id. It changes only when a streaming song becomes a library item.
    public var id: String
    public var title: String
    public var artist: String
    /// The main artist's id, for "Go to Artist".
    public var artistId: String?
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
    /// The file's container as the server reports it ("flac", "m4a", "mp3", …).
    public var container: String?
    /// The file's bitrate in bits per second, when known.
    public var bitrate: Int?

    public init(
        id: String,
        title: String,
        artist: String,
        artistId: String? = nil,
        album: String? = nil,
        albumId: String? = nil,
        discNumber: Int? = nil,
        trackNumber: Int? = nil,
        duration: TimeInterval? = nil,
        artworkURL: URL? = nil,
        trackGain: Float? = nil,
        albumGain: Float? = nil,
        container: String? = nil,
        bitrate: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artistId = artistId
        self.album = album
        self.albumId = albumId
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.duration = duration
        self.artworkURL = artworkURL
        self.trackGain = trackGain
        self.albumGain = albumGain
        self.container = container
        self.bitrate = bitrate
    }
}
