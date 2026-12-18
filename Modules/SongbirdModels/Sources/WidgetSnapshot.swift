import Foundation

/// The credential-free state shared with Home Screen, Lock Screen and control extensions.
public struct WidgetSnapshot: Codable, Hashable, Sendable {
    /// The app and widget extension's shared container.
    public static let appGroupID = "group.me.joshpatra.songbird"
    /// The atomic JSON manifest inside the shared container.
    public static let snapshotFileName = "widget-snapshot.json"
    /// Timeline and control identifiers used when publishing changes.
    public static let nowPlayingKind = "me.joshpatra.songbird.now-playing"
    public static let recentlyPlayedKind = "me.joshpatra.songbird.recently-played"
    public static let playlistsKind = "me.joshpatra.songbird.playlists"
    public static let controlKind = "me.joshpatra.songbird.playback"

    public var updatedAt: Date
    public var accountID: UUID?
    public var nowPlaying: NowPlaying?
    public var recentlyPlayed: [Item]
    public var pinnedPlaylists: [Item]

    /// Creates a snapshot, bounding collection sizes for the extension.
    public init(
        updatedAt: Date = .now, accountID: UUID? = nil, nowPlaying: NowPlaying? = nil,
        recentlyPlayed: [Item] = [], pinnedPlaylists: [Item] = []
    ) {
        self.updatedAt = updatedAt
        self.accountID = accountID
        self.nowPlaying = nowPlaying
        self.recentlyPlayed = Array(recentlyPlayed.prefix(8))
        self.pinnedPlaylists = Array(pinnedPlaylists.prefix(6))
    }

    /// A browsable collection; image paths are relative to the shared container.
    public struct Item: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var subtitle: String
        public var kind: ItemKind
        public var artworkFile: String?
        public var artworkFiles: [String]

        /// Creates a collection without storing authenticated server URLs.
        public init(
            id: String, title: String, subtitle: String, kind: ItemKind,
            artworkFile: String? = nil, artworkFiles: [String] = []
        ) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.kind = kind
            self.artworkFile = artworkFile
            self.artworkFiles = Array(artworkFiles.prefix(4))
        }

        /// Opens this collection in Songbird.
        public var deepLink: URL {
            var components = URLComponents()
            components.scheme = "songbird"
            components.host = kind.rawValue
            components.path = "/\(id)"
            return components.url ?? URL(string: "songbird://nowplaying")!
        }
    }

    /// Collection destinations supported by widget links.
    public enum ItemKind: String, Codable, Hashable, Sendable {
        case album, playlist
    }

    /// A playback position anchored to wall-clock time, for progress between timeline reloads.
    public struct NowPlaying: Codable, Hashable, Sendable {
        public var id: String
        public var title: String
        public var artist: String
        public var albumID: String?
        public var artworkFile: String?
        public var isPlaying: Bool
        public var progress: TimeInterval
        public var duration: TimeInterval?
        public var timestamp: Date

        /// Creates the visible state of the current song.
        public init(
            id: String, title: String, artist: String, albumID: String? = nil,
            artworkFile: String? = nil, isPlaying: Bool, progress: TimeInterval,
            duration: TimeInterval?, timestamp: Date = .now
        ) {
            self.id = id
            self.title = title
            self.artist = artist
            self.albumID = albumID
            self.artworkFile = artworkFile
            self.isPlaying = isPlaying
            self.progress = progress.isFinite ? max(0, progress) : 0
            self.duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            self.timestamp = timestamp
        }

        /// Extrapolates playback while playing, clamped to the known duration.
        public func elapsed(at date: Date) -> TimeInterval {
            let value = max(0, progress + (isPlaying ? max(0, date.timeIntervalSince(timestamp)) : 0))
            return duration.map { min($0, value) } ?? value
        }

        /// Returns progress from zero to one, or zero for an unknown duration.
        public func fraction(at date: Date) -> Double {
            guard let duration, duration > 0 else { return 0 }
            return min(1, max(0, elapsed(at: date) / duration))
        }
    }
}
