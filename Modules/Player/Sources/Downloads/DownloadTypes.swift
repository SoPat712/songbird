import Foundation
import ServerKit
import SongbirdModels

/// The quality of files kept on this device, independent of streaming quality.
///
/// The names are stored with every download and in each account's settings, so a case keeps its spelling.
public enum DownloadQuality: String, CaseIterable, Codable, Sendable {
    case original, high, normal
    /// The two smallest need a server that converts downloads into whole files (`offered(for:)`).
    case small, smallest

    /// The name shown in Downloads settings.
    public var title: String {
        switch self {
        case .original: "Original"
        case .high: "High · 256 kbps"
        case .normal: "Normal · 160 kbps"
        case .small: "Small · 96 kbps"
        case .smallest: "Smallest · 64 kbps"
        }
    }

    /// The bitrate a converted copy is made at, in bits per second, or nil for the file as it is. Size estimates
    /// multiply it by a song's length.
    public var bitrate: Int? {
        switch self {
        case .original: nil
        case .high: 256_000
        case .normal: 160_000
        case .small: 96_000
        case .smallest: 64_000
        }
    }

    /// Whether the server makes a smaller copy for this quality instead of sending the file it has.
    public var converts: Bool { self != .original }

    /// The quality Allstarr's playback resolver is asked for.
    public var allstarrTier: AllstarrPlaybackTier {
        switch self {
        case .original: .original
        case .high: .high
        case .normal: .normal
        case .small: .low
        case .smallest: .lowest
        }
    }

    /// The qualities to offer on an account whose server last announced `capabilities` (nil on plain Jellyfin and
    /// Subsonic). Only Allstarr's converted downloads go below Normal.
    public static func offered(for capabilities: AllstarrCapabilities?) -> [DownloadQuality] {
        capabilities?.resolvesDownloads == true ? allCases : [.original, .high, .normal]
    }

    /// The name on an account whose server last announced `capabilities`. A server that doesn't convert downloads
    /// itself makes its smaller copies with the stream route, as MP3 at other bitrates, and the name says those.
    public func title(for capabilities: AllstarrCapabilities?) -> String {
        guard capabilities?.resolvesDownloads != true, let bitrate = bitrate(for: capabilities) else { return title }
        let name =
            switch self {
            case .original: "Original"
            case .high: "High"
            case .normal: "Normal"
            case .small, .smallest: "Small"
            }
        return "\(name) · \(bitrate / 1_000) kbps"
    }

    /// The bitrate a smaller copy comes at on that account, in bits per second, or nil for the file as it is.
    public func bitrate(for capabilities: AllstarrCapabilities?) -> Int? {
        guard capabilities?.resolvesDownloads != true else { return bitrate }
        return switch self {
        case .original: nil
        case .high: StreamingQuality.high.bitrate
        case .normal: StreamingQuality.normal.bitrate
        case .small, .smallest: StreamingQuality.low.bitrate
        }
    }
}

extension AllstarrCapabilities {
    /// Whether downloads go through Allstarr's playback resolver, which converts a download once into a file that
    /// a dropped connection can pick up again.
    public var resolvesDownloads: Bool { supports(.resumableDownloads) }
}

/// Download preferences belonging to one signed-in account.
public struct DownloadSettings: Codable, Equatable, Sendable {
    /// The format requested for newly queued songs.
    public var quality: DownloadQuality = .original
    /// Whether saving a song also keeps a local copy.
    public var automaticallyDownloadSavedSongs = false
    /// Whether background transfers may use a cellular connection.
    public var allowsCellular = false
    /// The listener's manual offline preference, separate from network availability.
    public var offlineMode = false

    /// Creates the default download preferences.
    public init() {}
}

/// The current state of a song's download.
public enum DownloadState: Equatable, Sendable {
    /// Waiting for an available connection or transfer slot.
    case queued
    /// A fraction from zero to one, or nil while the server's length is unknown.
    case downloading(progress: Double?)
    /// A complete local file and its encoded size.
    case downloaded(bytes: Int64)
    /// Retries were exhausted; downloading the song again retries it.
    case failed
}

/// A song's metadata and its account's download state.
public struct DownloadItem: Identifiable, Equatable, Sendable {
    /// The server's song id within this account.
    public var id: String { track.id }
    /// Metadata retained for browsing without a server.
    public let track: PlayableTrack
    /// The song's current transfer or storage state.
    public let state: DownloadState
    /// The quality used when this song was queued.
    public let quality: DownloadQuality
    /// When the song first entered the account's download queue.
    public let addedAt: Date
    /// The format of the file on the device, which a smaller copy doesn't share with the server's; nil until it's here.
    public let container: String?

    /// Creates a download's presentation snapshot.
    public init(
        track: PlayableTrack, state: DownloadState, quality: DownloadQuality, addedAt: Date, container: String? = nil
    ) {
        self.track = track
        self.state = state
        self.quality = quality
        self.addedAt = addedAt
        self.container = container
    }

    /// Whether the entire file is ready for playback.
    public var isDownloaded: Bool {
        if case .downloaded = state { true } else { false }
    }

    /// The size of the completed file, or zero while it is incomplete.
    public var bytes: Int64 {
        if case .downloaded(let bytes) = state { bytes } else { 0 }
    }
}

/// An album, playlist or saved-song collection kept on this device.
public struct DownloadCollection: Identifiable, Equatable, Sendable {
    /// A collection's origin, used to remove it without affecting overlapping collections.
    public enum Kind: String, Codable, Sendable { case album, playlist, savedSongs, songs }

    /// A presentation identity combining the collection's origin and server id.
    public var id: String { kind.rawValue + ":" + itemId }
    /// The server id, or the local saved-song collection id.
    public let itemId: String
    /// How the songs were added to downloads.
    public let kind: Kind
    /// The collection's display name.
    public let title: String
    /// Its type, artist or song count.
    public let subtitle: String
    /// Artwork supplied by the server.
    public let artworkURL: URL?
    /// Ordered song membership, including incomplete downloads.
    public let itemIds: [String]
    /// Songs resolved from the account's shared metadata store when needed.
    public var tracks: [PlayableTrack] { trackStore.tracks(accountId: accountId, itemIds: itemIds) }
    /// Completed-file bytes; shared songs are counted once within this collection.
    public let bytes: Int64

    /// Whether a playlist of `songCount` songs is the one this download holds. The ids alone can't say: a song that is
    /// in the playlist twice is downloaded once, so the count the playlist had is compared as well.
    public func holdsPlaylist(songCount: Int) -> Bool {
        itemIds.count >= songCount || subtitle == DownloadEngine.playlistSubtitle(songCount: songCount)
    }

    private let accountId: UUID
    private let trackStore: DownloadTrackStore
    private let metadataRevision: UInt64

    /// Creates a collection's presentation snapshot.
    public init(
        itemId: String, kind: Kind, title: String, subtitle: String, artworkURL: URL?, tracks: [PlayableTrack],
        bytes: Int64
    ) {
        let accountId = UUID()
        let store = DownloadTrackStore()
        for track in tracks { store[DownloadTrackKey(accountId: accountId, itemId: track.id)] = track }
        self.init(
            itemId: itemId, kind: kind, title: title, subtitle: subtitle, artworkURL: artworkURL,
            itemIds: tracks.map(\.id), bytes: bytes, accountId: accountId, trackStore: store)
    }

    init(
        itemId: String, kind: Kind, title: String, subtitle: String, artworkURL: URL?, itemIds: [String], bytes: Int64,
        accountId: UUID, trackStore: DownloadTrackStore
    ) {
        self.itemId = itemId
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.itemIds = itemIds
        self.bytes = bytes
        self.accountId = accountId
        self.trackStore = trackStore
        metadataRevision = trackStore.revision(accountId: accountId)
    }

    /// Compares membership, metadata revisions and display summaries.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.itemId == rhs.itemId, lhs.kind == rhs.kind, lhs.title == rhs.title, lhs.subtitle == rhs.subtitle,
            lhs.artworkURL == rhs.artworkURL, lhs.itemIds == rhs.itemIds, lhs.bytes == rhs.bytes
        else { return false }
        if lhs.trackStore === rhs.trackStore, lhs.accountId == rhs.accountId {
            return lhs.metadataRevision == rhs.metadataRevision
        }
        return lhs.tracks == rhs.tracks
    }
}

/// Device-wide disk capacity and download usage for the current account.
public struct DownloadStorage: Equatable, Sendable {
    /// Encoded bytes held or received for the selected account.
    public var accountBytes: Int64 = 0
    /// Encoded bytes held or received across all accounts.
    public var totalBytes: Int64 = 0
    /// Space available for important usage on the download volume.
    public var freeBytes: Int64 = 0
    /// Total capacity of the download volume.
    public var capacityBytes: Int64 = 0

    /// Creates an empty storage snapshot.
    public init() {}
}

/// Why queued songs aren't downloading while the server can be reached.
public enum DownloadHold: Equatable, Sendable {
    /// Only cellular or a metered Wi-Fi is there, and downloads are kept to Wi-Fi.
    case needsWiFi
    /// The device has next to no room left.
    case needsSpace
    /// The server turned the account's saved sign-in down, as after a changed password.
    case needsSignIn
}

/// The download volume's size and what is free on it.
struct DownloadCapacity: Equatable, Sendable {
    var total: Int64
    var free: Int64

    /// What the volume of `directory` says now, or nil when it says nothing.
    static func read(_ directory: URL) -> DownloadCapacity? {
        // A URL keeps the values it was asked for before.
        var directory = directory
        directory.removeAllCachedResourceValues()
        guard
            let values = try? directory.resourceValues(forKeys: [
                .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
            ])
        else { return nil }
        // Some volumes answer 0 for important usage; the plain figure stands in there.
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        return DownloadCapacity(
            total: Int64(values.volumeTotalCapacity ?? 0),
            free: important > 0 ? important : Int64(values.volumeAvailableCapacity ?? 0)
        )
    }
}

struct DownloadSnapshot: Sendable {
    var accountId: UUID?
    var sequence: UInt64 = 0
    var settings = DownloadSettings()
    var items: [DownloadItem] = []
    var itemsRevision = UUID()
    var previousItemsRevision: UUID?
    var itemUpdates: [DownloadItem] = []
    var removedItemIds: [String] = []
    var downloadedItems: [DownloadItem] = []
    var downloadedItemsRevision = UUID()
    var collections: [DownloadCollection] = []
    var collectionsRevision = UUID()
    var progress: DownloadProgressUpdate?
    var storage = DownloadStorage()
    var isOffline = false
    var hold: DownloadHold?
    var error: String?
}

struct DownloadProgressUpdate: Sendable {
    let itemId: String
    let state: DownloadState
}

struct DownloadTaskID: Codable, Hashable, Sendable {
    let accountId: UUID
    let itemId: String
    var attempt = UUID()

    var description: String? {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    init(accountId: UUID, itemId: String) {
        self.accountId = accountId
        self.itemId = itemId
    }

    init?(description: String?) {
        guard let description,
            let value = try? JSONDecoder().decode(Self.self, from: Data(description.utf8))
        else { return nil }
        self = value
    }
}
