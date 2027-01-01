import Foundation

// Browsing types for Home, Library, Artist, Playlist, Search and Song Details. Server-neutral:
// ServerKit maps Jellyfin items into them.

public struct ArtistSummary: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var artworkURL: URL?
    public var albumCount: Int?
    public var songCount: Int?

    public init(id: String, name: String, artworkURL: URL? = nil, albumCount: Int? = nil, songCount: Int? = nil) {
        self.id = id
        self.name = name
        self.artworkURL = artworkURL
        self.albumCount = albumCount
        self.songCount = songCount
    }
}

public struct ArtistDetail: Hashable, Sendable {
    public var summary: ArtistSummary
    public var genres: [String]
    /// The listener's plays across the artist's songs ("you've played her 211×").
    public var playCount: Int
    /// The newest album or single.
    public var latestRelease: AlbumSummary?
    /// The listener's most played songs by this artist, then the rest by community rating.
    public var topSongs: [LibraryTrack]
    /// Newest first.
    public var albums: [AlbumSummary]
    public var isFavorite: Bool

    public init(
        summary: ArtistSummary, genres: [String], playCount: Int, latestRelease: AlbumSummary?,
        topSongs: [LibraryTrack], albums: [AlbumSummary], isFavorite: Bool
    ) {
        self.summary = summary
        self.genres = genres
        self.playCount = playCount
        self.latestRelease = latestRelease
        self.topSongs = topSongs
        self.albums = albums
        self.isFavorite = isFavorite
    }
}

public struct PlaylistSummary: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var songCount: Int
    public var duration: TimeInterval
    public var artworkURL: URL?
    public var dateCreated: Date?
    /// Where allstarr says a synced playlist comes from; nil for the listener's own and on plain Jellyfin.
    public var source: PlaylistSource?
    /// Whether allstarr keeps the playlist, such as one it brings in from a service and holds in step with it. False for
    /// one that is only on the media server.
    public var isKeptByAllstarr: Bool

    public init(
        id: String, name: String, songCount: Int, duration: TimeInterval, artworkURL: URL? = nil,
        dateCreated: Date? = nil,
        source: PlaylistSource? = nil, isKeptByAllstarr: Bool = false
    ) {
        self.id = id
        self.name = name
        self.songCount = songCount
        self.duration = duration
        self.artworkURL = artworkURL
        self.dateCreated = dateCreated
        self.source = source
        self.isKeptByAllstarr = isKeptByAllstarr
    }
}

/// What allstarr's playlist kind says about a synced playlist the listener didn't build.
public enum PlaylistSource: String, Codable, Hashable, Sendable {
    /// Made by a service for the listener: Discover Weekly, Release Radar, Daily Mixes, charts, ListenBrainz and
    /// Last.fm mixes.
    case feed
    /// Someone else's playlist the listener follows.
    case followed
    /// One of allstarr's own mixes added to apps; For You is its place in Songbird.
    case mix

    /// Reads allstarr's `AllstarrPlaylistKind`; "Yours" and anything unknown are the listener's own.
    public init?(allstarrKind: String?) {
        switch allstarrKind?.lowercased() {
        case "feed": self = .feed
        case "followed": self = .followed
        case "mix": self = .mix
        default: return nil
        }
    }
}

public struct PlaylistDetail: Hashable, Sendable {
    public var summary: PlaylistSummary
    /// In playlist order.
    public var entries: [Entry]
    public var canEdit: Bool
    /// Apart from `canEdit`: someone a playlist is shared with may change its songs and not delete it.
    public var canDelete: Bool

    public init(summary: PlaylistSummary, entries: [Entry], canEdit: Bool, canDelete: Bool) {
        self.summary = summary
        self.entries = entries
        self.canEdit = canEdit
        self.canDelete = canDelete
    }

    /// A playlist whose server ties the two together.
    public init(summary: PlaylistSummary, entries: [Entry], canEdit: Bool) {
        self.init(summary: summary, entries: entries, canEdit: canEdit, canDelete: canEdit)
    }

    public struct Entry: Identifiable, Hashable, Sendable {
        /// The playlist entry id (removing needs it; a song can be in a playlist twice).
        public let id: String
        public var song: LibraryTrack

        public init(id: String, song: LibraryTrack) {
            self.id = id
            self.song = song
        }
    }
}

/// A generated collection of songs for Home's "Made for you" (e.g. Heavy Rotation, Long Lost).
public struct Mix: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    /// "Your most played, last 30 days".
    public var reason: String
    public var tracks: [PlayableTrack]
    /// Up to four distinct album covers for the mosaic.
    public var coverURLs: [URL]

    public init(id: String, title: String, reason: String, tracks: [PlayableTrack], coverURLs: [URL]) {
        self.id = id
        self.title = title
        self.reason = reason
        self.tracks = tracks
        self.coverURLs = coverURLs
    }

    public var duration: TimeInterval { tracks.reduce(0) { $0 + ($1.duration ?? 0) } }
}

/// One tile in Home's "Jump back in" grid.
public enum JumpBackInItem: Identifiable, Hashable, Sendable {
    case album(AlbumSummary, playedAt: Date)
    case playlist(PlaylistSummary, playedAt: Date)
    case artist(ArtistSummary, playedAt: Date)

    public var id: String {
        switch self {
        case .album(let album, _): "album-\(album.id)"
        case .playlist(let playlist, _): "playlist-\(playlist.id)"
        case .artist(let artist, _): "artist-\(artist.id)"
        }
    }

    public var playedAt: Date {
        switch self {
        case .album(_, let date), .playlist(_, let date), .artist(_, let date): date
        }
    }
}

public struct RecentPlay: Identifiable, Hashable, Sendable {
    public var song: LibraryTrack
    public var playedAt: Date
    public var id: String { song.id }

    public init(song: LibraryTrack, playedAt: Date) {
        self.song = song
        self.playedAt = playedAt
    }
}

/// Everything Home shows from the server (allstarr sections are added on top later).
public struct HomeFeed: Hashable, Sendable {
    public var madeForYou: [Mix]
    public var jumpBackIn: [JumpBackInItem]
    public var recentlyPlayed: [RecentPlay]
    public var albums: HomeAlbums

    public init(
        madeForYou: [Mix], jumpBackIn: [JumpBackInItem], recentlyPlayed: [RecentPlay], albums: HomeAlbums = HomeAlbums()
    ) {
        self.madeForYou = madeForYou
        self.jumpBackIn = jumpBackIn
        self.recentlyPlayed = recentlyPlayed
        self.albums = albums
    }
}

/// The album lists a server keeps by itself, for Home on a server that has little else to show there.
public struct HomeAlbums: Hashable, Sendable {
    public var recentlyAdded: [AlbumSummary]
    public var mostPlayed: [AlbumSummary]

    public init(recentlyAdded: [AlbumSummary] = [], mostPlayed: [AlbumSummary] = []) {
        self.recentlyAdded = recentlyAdded
        self.mostPlayed = mostPlayed
    }

    public var isEmpty: Bool { recentlyAdded.isEmpty && mostPlayed.isEmpty }
}

/// What Home's Play now cards can start. A part the server has nothing for, or can't say, is nil.
public struct HomePlayNow: Codable, Hashable, Sendable {
    /// A song played longer ago than this hasn't been heard lately.
    public static let notHeardAfter: TimeInterval = 30 * 24 * 60 * 60

    public struct Favorites: Codable, Hashable, Sendable {
        public var count: Int
        public var artworkURL: URL?

        public init(count: Int, artworkURL: URL? = nil) {
            self.count = count
            self.artworkURL = artworkURL
        }
    }

    /// Music the listener has played, but not for a while.
    public struct NotHeard: Codable, Hashable, Sendable {
        /// The song played longest ago first.
        public var songs: [PlayableTrack]
        /// From a server that lists plays by album: the albums played longest ago, whose songs are read when they're
        /// wanted. `songs` is empty then.
        public var albumIDs: [String]
        public var artworkURL: URL?

        public init(songs: [PlayableTrack] = [], albumIDs: [String] = [], artworkURL: URL? = nil) {
            self.songs = songs
            self.albumIDs = albumIDs
            self.artworkURL = artworkURL
        }
    }

    /// The state of the library an answer was worked out from, where that takes the server's whole album list.
    public struct Catalog: Codable, Hashable, Sendable {
        /// What the server says about its last scan, when it does.
        public var mark: String?
        public var readAt: Date

        public init(mark: String?, readAt: Date) {
            self.mark = mark
            self.readAt = readAt
        }
    }

    public var songTotal: Int?
    public var favorites: Favorites?
    public var notHeardLately: NotHeard?
    public var catalog: Catalog?

    public init(
        songTotal: Int? = nil, favorites: Favorites? = nil, notHeardLately: NotHeard? = nil, catalog: Catalog? = nil
    ) {
        self.songTotal = songTotal
        self.favorites = favorites
        self.notHeardLately = notHeardLately
        self.catalog = catalog
    }
}

/// One row of the merged search list.
public enum SearchHit: Identifiable, Hashable, Sendable {
    case song(LibraryTrack)
    case album(AlbumSummary)
    case artist(ArtistSummary)
    case playlist(PlaylistSummary)

    public var id: String {
        switch self {
        case .song(let song): "song-\(song.id)"
        case .album(let album): "album-\(album.id)"
        case .artist(let artist): "artist-\(artist.id)"
        case .playlist(let playlist): "playlist-\(playlist.id)"
        }
    }
}

public struct SearchResults: Hashable, Sendable {
    /// The single best match ("TOP RESULT"), also present in `merged`.
    public var top: SearchHit?
    /// Whether the server settled on that match with everything it knows, so nothing here may second-guess it.
    public var topIsRanked: Bool
    /// Every hit in one relevance order, for the "All" chip.
    public var merged: [SearchHit]
    /// Where each hit comes from, keyed by `SearchHit.id`; empty on plain Jellyfin.
    public var sources: [String: SearchResultSource]

    public init(
        top: SearchHit?, merged: [SearchHit], sources: [String: SearchResultSource] = [:], topIsRanked: Bool = false
    ) {
        self.top = top
        self.topIsRanked = topIsRanked
        self.merged = merged
        self.sources = sources
    }
}

/// The library or service an allstarr search result comes from, so same-named results can be told apart.
public struct SearchResultSource: Hashable, Sendable {
    /// The lowercase provider id, the same as the search stream's and capabilities'.
    public var id: String
    /// The server's display name, when it sends one.
    public var name: String?
    /// Other services the server linked to this result by matching songs, such as a library artist that Deezer and
    /// Apple Music also have; empty when nothing is linked.
    public var alsoOn: [SearchResultSource]
    /// On an `alsoOn` entry, the linked item's id on that service, such as `ext-deezer-artist-…`.
    public var itemID: String?
    /// Library artists with the same name that the server couldn't join to this service artist, so the listener
    /// can say they are the same.
    public var namesakes: [SearchNamesake]

    public init(
        id: String, name: String? = nil, alsoOn: [SearchResultSource] = [], itemID: String? = nil,
        namesakes: [SearchNamesake] = []
    ) {
        self.id = id
        self.name = name
        self.alsoOn = alsoOn
        self.itemID = itemID
        self.namesakes = namesakes
    }
}

/// A library artist sharing a service artist's name.
public struct SearchNamesake: Hashable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// A person credited on a song ("Written by", "Produced by").
public struct Credit: Hashable, Sendable {
    public var role: String
    public var names: [String]

    public init(role: String, names: [String]) {
        self.role = role
        self.names = names
    }
}

/// What the server knows about one song, for the Song Details sheet.
public struct SongDetail: Hashable, Sendable {
    public var song: LibraryTrack
    public var albumTitle: String?
    public var year: Int?
    public var quality: AudioQuality
    public var lastPlayed: Date?
    public var credits: [Credit]
    public var genres: [String]
    public var tags: [String]
    /// The recording's release date, when the server supplies more than a year.
    public var releaseDate: Date?
    /// Record labels reported as studios by the server.
    public var labels: [String]
    /// The song's position within its album or disc.
    public var trackNumber: Int?
    /// The album's track total, when known without another request.
    public var trackCount: Int?
    /// The song's disc number.
    public var discNumber: Int?
    /// The album's disc total, when known without another request.
    public var discCount: Int?
    /// The song's length in seconds.
    public var duration: TimeInterval?
    /// The original media's bitrate in bits per second.
    public var bitrate: Int?
    /// The original media's size in bytes.
    public var fileSize: Int64?
    /// The audio stream's channel count.
    public var channels: Int?
    /// Measured loudness or normalization gain.
    public var loudness: Loudness?
    /// When the song was added to the library.
    public var dateAdded: Date?
    /// The recording's International Standard Recording Code.
    public var isrc: String?
    /// Every artist the song is credited to, in the server's order; empty when the server doesn't list them.
    public var artists: [ArtistSummary]

    /// The same artists as a song in the player carries them.
    public var trackArtists: [TrackArtist] { artists.map { TrackArtist(id: $0.id, name: $0.name) } }

    /// Creates song metadata, leaving unavailable detail fields empty.
    public init(
        song: LibraryTrack, albumTitle: String?, year: Int?, quality: AudioQuality, lastPlayed: Date?,
        credits: [Credit], genres: [String], tags: [String], releaseDate: Date? = nil,
        labels: [String] = [], trackNumber: Int? = nil, trackCount: Int? = nil,
        discNumber: Int? = nil, discCount: Int? = nil, duration: TimeInterval? = nil,
        bitrate: Int? = nil, fileSize: Int64? = nil, channels: Int? = nil,
        loudness: Loudness? = nil, dateAdded: Date? = nil, isrc: String? = nil, artists: [ArtistSummary] = []
    ) {
        self.song = song
        self.albumTitle = albumTitle
        self.year = year
        self.quality = quality
        self.lastPlayed = lastPlayed
        self.credits = credits
        self.genres = genres
        self.tags = tags
        self.releaseDate = releaseDate
        self.labels = labels
        self.trackNumber = trackNumber
        self.trackCount = trackCount
        self.discNumber = discNumber
        self.discCount = discCount
        self.duration = duration
        self.bitrate = bitrate
        self.fileSize = fileSize
        self.channels = channels
        self.loudness = loudness
        self.dateAdded = dateAdded
        self.isrc = isrc
        self.artists = artists
    }

    /// A loudness measurement with an explicit unit.
    public enum Loudness: Hashable, Sendable {
        /// Playback normalization gain in decibels.
        case gain(Float)
        /// Integrated loudness in LUFS.
        case lufs(Float)
    }

    /// Credits combined by readable role, excluding artists already shown in the header.
    public var groupedCredits: [Credit] {
        var groups: [Credit] = []
        for credit in credits {
            let role = credit.role.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = role.lowercased().filter(\.isLetter)
            let label: String
            switch key {
            case "artist", "albumartist": continue
            case "composer", "lyricist", "writer", "writtenby", "lyricsby": label = String(localized: "Written by")
            case "producer", "producedby": label = String(localized: "Produced by")
            case "mixer", "mixedby": label = String(localized: "Mixed by")
            case "engineer", "engineeredby": label = String(localized: "Engineered by")
            default:
                label =
                    role
                    .replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
                    .replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
                    .capitalized
            }
            guard !label.isEmpty else { continue }
            let index = groups.firstIndex { $0.role == label } ?? groups.endIndex
            if index == groups.endIndex { groups.append(Credit(role: label, names: [])) }
            for name in credit.names {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty,
                    !groups[index].names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
                else { continue }
                groups[index].names.append(name)
            }
        }
        let priority = [
            String(localized: "Written by"), String(localized: "Produced by"),
            String(localized: "Mixed by"), String(localized: "Engineered by"),
        ]
        let populated = groups.filter { !$0.names.isEmpty }
        return priority.compactMap { label in populated.first { $0.role == label } }
            + populated.filter { !priority.contains($0.role) }
    }
}
