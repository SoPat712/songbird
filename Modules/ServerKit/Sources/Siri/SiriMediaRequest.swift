import SongbirdModels
import Foundation
import PlaybackEngine

/// What a Siri media request names, in Songbird's terms. SiriKit's media types don't exist on macOS, so the
/// app copies them in and these rules stay testable.
public struct SiriMediaQuery: Hashable, Sendable {
    /// The kind Siri heard ("the album …", "the playlist …"), if any.
    public enum Kind: Hashable, Sendable {
        case unspecified, song, album, artist, playlist, genre
    }

    /// What to look up, and as which kind.
    public struct Target: Hashable, Sendable {
        public let kind: Kind
        public let term: String

        public init(kind: Kind, term: String) {
            self.kind = kind
            self.term = term
        }
    }

    public var kind: Kind
    public var name: String?
    public var artist: String?
    public var album: String?
    public var genres: [String]
    /// "Play this", "I like this song": the song playing now.
    public var meansNowPlaying: Bool

    public init(
        kind: Kind = .unspecified, name: String? = nil, artist: String? = nil, album: String? = nil,
        genres: [String] = [], meansNowPlaying: Bool = false
    ) {
        self.kind = kind
        self.name = Self.spoken(name)
        self.artist = Self.spoken(artist)
        self.album = Self.spoken(album)
        self.genres = genres.compactMap(Self.spoken)
        self.meansNowPlaying = meansNowPlaying
    }

    /// The name to search for. "Play Radiohead" names an artist, "play songs from OK Computer" an album.
    public var target: Target? {
        switch kind {
        case .genre:
            return (genres.first ?? name).map { Target(kind: .genre, term: $0) }
        case .artist:
            return (artist ?? name).map { Target(kind: .artist, term: $0) }
        case .album:
            return (name ?? album).map { Target(kind: .album, term: $0) }
        case .playlist:
            return name.map { Target(kind: .playlist, term: $0) }
        case .song, .unspecified:
            if let name { return Target(kind: kind, term: name) }
            if let album { return Target(kind: .album, term: album) }
            if let artist { return Target(kind: .artist, term: artist) }
            return genres.first.map { Target(kind: .genre, term: $0) }
        }
    }

    /// Nothing named: "play music", "play something", "resume".
    public var isBare: Bool { target == nil || meansNowPlaying }

    private static func spoken(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// What a bare "play music" plays: the last queue, or the whole library shuffled when nothing is queued.
public enum SiriBarePlay: Hashable, Sendable {
    case resume, shuffleLibrary

    public init(hasQueue: Bool) {
        self = hasQueue ? .resume : .shuffleLibrary
    }
}

/// A resolved item, carried in the identifier Siri hands back, so playing it never searches again.
public enum SiriMediaIdentifier: Hashable, Sendable {
    case song(String)
    case album(String)
    case artist(String)
    case playlist(String)
    /// A genre by its server name, which the library filters songs by.
    case genre(String)
    /// The last queue.
    case resume
    /// The whole library, shuffled.
    case library

    public init?(_ rawValue: String?) {
        guard let rawValue else { return nil }
        switch rawValue {
        case "resume": self = .resume; return
        case "library": self = .library; return
        default: break
        }
        // Server ids can hold colons (allstarr's ext- ids are long), so only the first one separates the kind.
        let parts = rawValue.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        let id = String(parts[1])
        switch parts[0] {
        case "song": self = .song(id)
        case "album": self = .album(id)
        case "artist": self = .artist(id)
        case "playlist": self = .playlist(id)
        case "genre": self = .genre(id)
        default: return nil
        }
    }

    public init(_ hit: SearchHit) {
        switch hit {
        case .song(let song): self = .song(song.id)
        case .album(let album): self = .album(album.id)
        case .artist(let artist): self = .artist(artist.id)
        case .playlist(let playlist): self = .playlist(playlist.id)
        }
    }

    public var rawValue: String {
        switch self {
        case .song(let id): "song:\(id)"
        case .album(let id): "album:\(id)"
        case .artist(let id): "artist:\(id)"
        case .playlist(let id): "playlist:\(id)"
        case .genre(let name): "genre:\(name)"
        case .resume: "resume"
        case .library: "library"
        }
    }
}

/// Where Siri asked the songs to go ("play it next", "add it to the end").
public enum SiriQueueLocation: Hashable, Sendable {
    case unspecified, now, next, later

    /// How the player takes them.
    public var placement: SiriQueuePlacement {
        switch self {
        case .unspecified, .now: .replace
        case .next: .playNext
        case .later: .playLast
        }
    }
}

/// Replace the queue, Play Next or Play Last, as the song menus do.
public enum SiriQueuePlacement: Hashable, Sendable {
    case replace, playNext, playLast
}

/// The repeat Siri asked for; unspecified leaves the listener's setting alone.
public enum SiriRepeat: Hashable, Sendable {
    case unspecified, off, all, one

    public var mode: RepeatMode? {
        switch self {
        case .unspecified: nil
        case .off: .off
        case .all: .all
        case .one: .one
        }
    }
}
