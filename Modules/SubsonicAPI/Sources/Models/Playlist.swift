// Playlist.swift — SwiftSonic
//
// Models for playlist-related endpoints: getPlaylists, getPlaylist,
// createPlaylist, updatePlaylist, deletePlaylist.

import Foundation

// MARK: - Playlist

/// A Subsonic playlist.
public struct Playlist: Decodable, Sendable, Identifiable, Equatable, Hashable {

    // MARK: Core fields

    public let id: String
    public let name: String
    public let comment: String?
    public let owner: String?
    /// Whether the playlist is publicly visible. JSON key is `"public"`.
    public let isPublic: Bool?
    public let songCount: Int
    /// Total duration of the playlist in seconds.
    public let duration: Int
    public let created: Date?
    public let changed: Date?
    public let coverArt: String?
    /// OpenSubsonic: the playlist's songs can't be changed (a server's smart playlist). Absent on older servers.
    public let readonly: Bool?

    // MARK: Public initializer

    public init(
        id: String,
        name: String,
        songCount: Int,
        duration: Int,
        comment: String? = nil,
        owner: String? = nil,
        isPublic: Bool? = nil,
        created: Date? = nil,
        changed: Date? = nil,
        coverArt: String? = nil,
        readonly: Bool? = nil
    ) {
        self.id        = id
        self.name      = name
        self.songCount = songCount
        self.duration  = duration
        self.comment   = comment
        self.owner     = owner
        self.isPublic  = isPublic
        self.created   = created
        self.changed   = changed
        self.coverArt  = coverArt
        self.readonly  = readonly
    }

    // MARK: CodingKeys

    enum CodingKeys: String, CodingKey {
        case id, name, comment, owner
        case isPublic = "public"
        case songCount, duration, created, changed, coverArt, readonly
    }

    public static func == (lhs: Playlist, rhs: Playlist) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - PlaylistWithSongs

/// A playlist that includes its track list (returned by `getPlaylist`).
public struct PlaylistWithSongs: Decodable, Sendable, Identifiable, Equatable, Hashable {

    public let id: String
    public let name: String
    public let comment: String?
    public let owner: String?
    public let isPublic: Bool?
    public let songCount: Int
    public let duration: Int
    public let created: Date?
    public let changed: Date?
    public let coverArt: String?
    /// OpenSubsonic: the playlist's songs can't be changed (a server's smart playlist). Absent on older servers.
    public let readonly: Bool?
    /// The ordered list of tracks in this playlist.
    public let entry: [Song]?
    /// Entries the server sent that couldn't be read. While there are any, a position in ``entry`` isn't the
    /// server's, and writing the list back would drop them.
    public let unreadableEntries: Int

    // MARK: Public initializer

    public init(
        id: String,
        name: String,
        songCount: Int,
        duration: Int,
        comment: String? = nil,
        owner: String? = nil,
        isPublic: Bool? = nil,
        created: Date? = nil,
        changed: Date? = nil,
        coverArt: String? = nil,
        readonly: Bool? = nil,
        entry: [Song]? = nil
    ) {
        self.id        = id
        self.name      = name
        self.songCount = songCount
        self.duration  = duration
        self.comment   = comment
        self.owner     = owner
        self.isPublic  = isPublic
        self.created   = created
        self.changed   = changed
        self.coverArt  = coverArt
        self.readonly  = readonly
        self.entry     = entry
        self.unreadableEntries = 0
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        comment = try c.decodeIfPresent(String.self, forKey: .comment)
        owner = try c.decodeIfPresent(String.self, forKey: .owner)
        isPublic = try c.decodeIfPresent(Bool.self, forKey: .isPublic)
        songCount = try c.decode(Int.self, forKey: .songCount)
        duration = try c.decode(Int.self, forKey: .duration)
        created = try c.decodeIfPresent(Date.self, forKey: .created)
        changed = try c.decodeIfPresent(Date.self, forKey: .changed)
        coverArt = try c.decodeIfPresent(String.self, forKey: .coverArt)
        readonly = try c.decodeIfPresent(Bool.self, forKey: .readonly)
        let entries = try c.decodeList(of: Song.self, forKey: .entry)
        entry = entries?.elements
        unreadableEntries = entries.map { $0.received - $0.elements.count } ?? 0
    }

    enum CodingKeys: String, CodingKey {
        case id, name, comment, owner
        case isPublic = "public"
        case songCount, duration, created, changed, coverArt, readonly, entry
    }

    public static func == (lhs: PlaylistWithSongs, rhs: PlaylistWithSongs) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
