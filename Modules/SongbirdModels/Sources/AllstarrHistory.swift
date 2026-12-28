import Foundation

/// One listen from allstarr, including streaming songs and imported plays without a playable item.
public struct AllstarrPlay: Hashable, Sendable {
    public var itemId: String?
    public var title: String
    public var artist: String
    public var artistId: String?
    public var artists: [TrackArtist]?
    public var album: String?
    public var albumId: String?
    public var duration: TimeInterval?
    public var artworkURL: URL?
    public var playedAt: Date
    public var isExternal: Bool
    public var provider: String?
    public var context: AllstarrPlayContext?

    /// Creates a listen, with duration in seconds and the server's original item identity.
    public init(
        itemId: String?, title: String, artist: String, artistId: String? = nil,
        artists: [TrackArtist]? = nil,
        album: String? = nil, albumId: String? = nil, duration: TimeInterval? = nil,
        artworkURL: URL? = nil, playedAt: Date, isExternal: Bool = false,
        provider: String? = nil, context: AllstarrPlayContext? = nil
    ) {
        self.itemId = itemId
        self.title = title
        self.artist = artist
        self.artistId = artistId
        self.artists = artists
        self.album = album
        self.albumId = albumId
        self.duration = duration
        self.artworkURL = artworkURL
        self.playedAt = playedAt
        self.isExternal = isExternal
        self.provider = provider
        self.context = context
    }

    /// The playable song, when this listen is matched to an item on the server.
    public var playableTrack: PlayableTrack? {
        guard let itemId, !itemId.isEmpty else { return nil }
        return PlayableTrack(
            id: itemId, title: title, artist: artist, artistId: artistId, artists: artists,
            album: album, albumId: albumId, duration: duration, artworkURL: artworkURL
        )
    }
}

/// The collection a listener played from, retaining its server identity for navigation.
public struct AllstarrPlayContext: Hashable, Sendable {
    public var kind: Kind
    public var id: String
    public var name: String

    /// Creates a collection context.
    public init(kind: Kind, id: String, name: String) {
        self.kind = kind
        self.id = id
        self.name = name
    }

    /// The collection kinds supported by listening history.
    public enum Kind: String, Hashable, Sendable {
        case album, playlist, mix
    }
}
