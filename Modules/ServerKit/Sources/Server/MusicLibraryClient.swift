import SongbirdModels

/// The library interfaces used by the app, without tying consumers to a backend implementation.
public typealias MusicLibraryClient = MusicLibraryBrowsing & MusicLibrarySearching & MusicLibraryFavorites
    & MusicLibraryPlaylists & MusicLibraryHome & MusicLibraryLyrics

/// The caller's known item kind, independent of a server's opaque item ID format.
public enum MusicItemKind: Hashable, Sendable {
    case song, album, artist, playlist
}

/// An opaque connection and filter identity used to share reads only within an equivalent library scope.
public struct MusicLibraryScope: Equatable, Sendable {
    private let type: ObjectIdentifier
    private let value: any Sendable
    private let matches: @Sendable (any Sendable) -> Bool

    /// Wraps the backend's immutable identity, including credentials, transport and active library filters.
    public init<Value: Equatable & Sendable>(_ value: Value) {
        type = ObjectIdentifier(Value.self)
        self.value = value
        matches = { candidate in
            guard let candidate = candidate as? Value else { return false }
            return candidate == value
        }
    }

    /// Whether both scopes describe the same backend connection and filters.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.type == rhs.type && lhs.matches(rhs.value)
    }
}

/// Item state used by collection headers, without exposing a server's metadata representation.
public struct MusicLibraryItem: Sendable {
    /// The server's item identity, when supplied.
    public let id: String?
    /// Whether the listener saved the item; Subsonic maps its starred state here.
    public let isFavorite: Bool
    /// The first identified album artist, when supplied.
    public let albumArtist: ArtistSummary?

    /// Creates the common item state used by the app.
    public init(id: String?, isFavorite: Bool, albumArtist: ArtistSummary?) {
        self.id = id
        self.isFavorite = isFavorite
        self.albumArtist = albumArtist
    }
}
