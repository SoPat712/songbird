import Foundation
import ServerKit

/// Classifies the media search copied out of SiriKit, without needing a loaded session.
enum SiriPlaySearch: Hashable, Sendable {
    case resume, shuffleLibrary, favorites, specificItem

    init(_ query: SiriMediaQuery, hasPausedQueue: Bool) {
        if query.meansNowPlaying {
            self = .resume
            return
        }
        let isUnqualified = query.artist == nil && query.album == nil && query.genres.isEmpty
        let name = query.name.map(SiriMediaMatching.normalized)
        if isUnqualified, query.kind == .unspecified || query.kind == .song || query.kind == .playlist,
            let name, Self.favoriteNames.contains(name)
        {
            self = .favorites
        } else if query.target == nil
            || (isUnqualified && (query.kind == .unspecified || query.kind == .song)
                && name.map(Self.libraryNames.contains) == true)
        {
            self = hasPausedQueue ? .resume : .shuffleLibrary
        } else {
            self = .specificItem
        }
    }

    private static let libraryNames: Set<String> = [
        "music", "some music", "my music", "your music", "all music", "all my music", "some of my music",
        "songs", "some songs", "my songs", "all songs", "all my songs",
        "library", "my library", "my music library", "something", "anything",
    ]

    private static let favoriteNames: Set<String> = [
        "favorites", "my favorites", "favorite songs", "my favorite songs", "favorite music", "my favorite music",
        "favourites", "my favourites", "favourite songs", "my favourite songs", "favourite music", "my favourite music",
        "liked songs", "my liked songs", "liked music", "my liked music",
        "starred songs", "my starred songs", "saved songs", "my saved songs",
    ]
}

/// Library collections have their own identifiers so Siri can hand them back without a media search.
enum SiriPlayIdentifier: Hashable, Sendable {
    case yourMusic
    case favorites
    case media(SiriMediaIdentifier)

    init?(_ rawValue: String?) {
        switch rawValue {
        case "your-music": self = .yourMusic
        case "favorites": self = .favorites
        default:
            guard let identifier = SiriMediaIdentifier(rawValue) else { return nil }
            self = .media(identifier)
        }
    }

    var rawValue: String {
        switch self {
        case .yourMusic: "your-music"
        case .favorites: "favorites"
        case .media(let identifier): identifier.rawValue
        }
    }

    /// Resuming the current song keeps its queue and position instead of replacing it with that song alone.
    func resumingCurrentSong(_ songID: String?, whenRequested: Bool) -> Self {
        guard whenRequested, let songID, self == .media(.song(songID)) else { return self }
        return .media(.resume)
    }
}
