import Foundation

/// The ordering of albums in the library.
public enum AlbumSort: String, CaseIterable, Codable, Sendable {
    case recentlyAdded, title, artist, year
    /// Only the albums that were played, the one played most first. Subsonic servers count an album's plays; Jellyfin
    /// counts a song's alone.
    case mostPlayed
}

/// An album tile and its library metadata.
public struct AlbumSummary: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var artist: String
    public var year: Int?
    public var artworkURL: URL?
    public var dateAdded: Date?
    /// The number of songs, when the server reported it.
    public var songCount: Int?

    /// Creates an album summary.
    public init(
        id: String, title: String, artist: String, year: Int? = nil, artworkURL: URL? = nil, dateAdded: Date? = nil,
        songCount: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.year = year
        self.artworkURL = artworkURL
        self.dateAdded = dateAdded
        self.songCount = songCount
    }
}

/// A playlist that includes songs from an album, and how many.
public struct PlaylistAppearance: Identifiable, Hashable, Sendable {
    public var id: String { playlist.id }
    public let playlist: PlaylistSummary
    public let songCount: Int

    /// Creates an appearance.
    public init(playlist: PlaylistSummary, songCount: Int) {
        self.playlist = playlist
        self.songCount = songCount
    }
}

/// A playable song with the user's library state and contributing artists.
public struct LibraryTrack: Identifiable, Hashable, Sendable {
    public var id: String { track.id }
    public var track: PlayableTrack
    public var playCount: Int
    public var isFavorite: Bool
    public var featuring: [String]
    public var isExplicit: Bool?
    /// When the listener favorited the song, where the server keeps that: a Subsonic server's `starred`, and
    /// allstarr's `AllstarrFavoritedAt` for a star set through it. A plain Jellyfin server keeps none.
    public var favoritedAt: Date?
    /// When the song's file joined the library, on the lists that ask for it (the favorites do).
    public var dateAdded: Date?
    /// The server said that it has lyrics for the song. A Subsonic server's lists never do.
    public var hasLyrics: Bool
    /// The genres as the server spells them. Jellyfin sends them only to the lists that ask (the favorites and
    /// playlists do), and allstarr may have none for a song it streams.
    public var genres: [String]

    /// Creates a library song; explicitness is unknown until supplied by the server.
    public init(
        track: PlayableTrack, playCount: Int = 0, isFavorite: Bool = false, featuring: [String] = [],
        hasLyrics: Bool = false, genres: [String] = [],
        isExplicit: Bool? = nil, favoritedAt: Date? = nil, dateAdded: Date? = nil
    ) {
        self.track = track
        self.playCount = playCount
        self.isFavorite = isFavorite
        self.featuring = featuring
        self.isExplicit = isExplicit
        self.favoritedAt = favoritedAt
        self.dateAdded = dateAdded
        self.hasLyrics = hasLyrics
        self.genres = genres
    }
}

/// The original audio's encoding and resolution.
public struct AudioQuality: Hashable, Sendable {
    public var codec: String?
    public var isLossless: Bool
    public var bitDepth: Int?
    public var sampleRate: Int?
    public var bitrate: Int?

    /// Creates audio quality metadata. Sample rate is in hertz and bitrate in bits per second.
    public init(codec: String?, isLossless: Bool, bitDepth: Int? = nil, sampleRate: Int? = nil, bitrate: Int? = nil) {
        self.codec = codec
        self.isLossless = isLossless
        self.bitDepth = bitDepth
        self.sampleRate = sampleRate
        self.bitrate = bitrate
    }

    /// A lossless quality label, or nil for lossy audio.
    public var badge: String? {
        guard isLossless else { return nil }
        return (bitDepth ?? 0) > 16 || (sampleRate ?? 0) > 48_000 ? "Hi-Res Lossless" : "Lossless"
    }
}

/// Everything needed to display an album and its songs.
public struct AlbumDetail: Identifiable, Hashable, Sendable {
    public var id: String { summary.id }
    public var summary: AlbumSummary
    public var genres: [String]
    public var songCount: Int
    public var totalDuration: TimeInterval
    public var playCount: Int
    public var quality: AudioQuality?
    public var releaseDate: Date?
    public var label: String?
    public var tracks: [LibraryTrack]
    public var moreFromArtist: [AlbumSummary]

    /// Creates a complete album detail.
    public init(
        summary: AlbumSummary,
        genres: [String],
        songCount: Int,
        totalDuration: TimeInterval,
        playCount: Int,
        quality: AudioQuality?,
        releaseDate: Date?,
        label: String?,
        tracks: [LibraryTrack],
        moreFromArtist: [AlbumSummary]
    ) {
        self.summary = summary
        self.genres = genres
        self.songCount = songCount
        self.totalDuration = totalDuration
        self.playCount = playCount
        self.quality = quality
        self.releaseDate = releaseDate
        self.label = label
        self.tracks = tracks
        self.moreFromArtist = moreFromArtist
    }
}
