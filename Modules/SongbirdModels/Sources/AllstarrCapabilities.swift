import Foundation

/// What the server's allstarr client API supports. Absent when the server is plain Jellyfin
/// or an allstarr whose client API is turned off.
public struct AllstarrCapabilities: Hashable, Codable, Sendable {
    public var serverVersion: String
    public var apiVersion: Int
    public var features: [String: Bool]
    /// The media server allstarr fronts (Jellyfin, Navidrome or another Subsonic server); nil on older servers.
    public var library: LibrarySource?
    /// What this listener may do about adding streaming songs to the library; nil when the server can't.
    public var libraryAdditions: LibraryAdditions?
    /// allstarr's web dashboard, when it has a public address.
    public var dashboard: Dashboard?
    /// The server's build, such as "git-1e4d7ef8", which changes with every release; `serverVersion` is the product's
    /// version and doesn't. Nil on older servers and development builds.
    public var build: String?

    public init(
        serverVersion: String, apiVersion: Int, features: [String: Bool], library: LibrarySource? = nil,
        libraryAdditions: LibraryAdditions? = nil, dashboard: Dashboard? = nil, build: String? = nil
    ) {
        self.serverVersion = serverVersion
        self.apiVersion = apiVersion
        self.features = features
        self.library = library
        self.libraryAdditions = libraryAdditions
        self.dashboard = dashboard
        self.build = build
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        serverVersion = try fields.decode(String.self, forKey: .serverVersion)
        apiVersion = try fields.decode(Int.self, forKey: .apiVersion)
        features = Self.sessionNames(try fields.decode([String: Bool].self, forKey: .features))
        library = try fields.decodeIfPresent(LibrarySource.self, forKey: .library)
        libraryAdditions = try fields.decodeIfPresent(LibraryAdditions.self, forKey: .libraryAdditions)
        dashboard = try fields.decodeIfPresent(Dashboard.self, forKey: .dashboard)
        build = try fields.decodeIfPresent(String.self, forKey: .build)
    }

    /// A saved copy from before the app named features as the session does kept each session feature under "v2" and
    /// its name ("v2MyLibraries" for `myLibraries`). It is read under the session's names, so a phone that starts
    /// offline keeps what its server announced until the session is asked again; a name already there is kept.
    static func sessionNames(_ features: [String: Bool]) -> [String: Bool] {
        var named = features
        for (name, isOn) in features where name.hasPrefix("v2") {
            let rest = name.dropFirst(2)
            guard let first = rest.first, first.isUppercase else { continue }
            named[name] = nil
            let sessionName = first.lowercased() + rest.dropFirst()
            if named[sessionName] == nil { named[sessionName] = isOn }
        }
        return named
    }

    /// Whether adding goes straight into the library or asks the server's admin first, and what one add covers.
    public struct LibraryAdditions: Hashable, Codable, Sendable {
        public var canAddDirectly: Bool
        public var requiresApproval: Bool
        /// "song" or "album": what a single add takes in by default.
        public var defaultUnit: String
        /// Present while the server would refuse every add because adding isn't set up, with its sentence to show
        /// ("Choose and confirm a naming pattern in library settings before adding songs."); nil once adds can
        /// start (Allstarr 0a274d27).
        public var setupNeeded: String?

        public init(
            canAddDirectly: Bool, requiresApproval: Bool, defaultUnit: String = "song", setupNeeded: String? = nil
        ) {
            self.canAddDirectly = canAddDirectly
            self.requiresApproval = requiresApproval
            self.defaultUnit = defaultUnit
            self.setupNeeded = setupNeeded
        }
    }

    public struct Dashboard: Hashable, Codable, Sendable {
        public var url: String

        public init(url: String) {
            self.url = url
        }
    }

    /// The library server's brand, shown as the source of songs from the listener's own library.
    public struct LibrarySource: Hashable, Codable, Sendable {
        public var id: String
        public var name: String
        public var iconUrl: String?
        public var glyphUrl: String?

        public init(id: String, name: String, iconUrl: String?, glyphUrl: String?) {
            self.id = id
            self.name = name
            self.iconUrl = iconUrl
            self.glyphUrl = glyphUrl
        }

        /// The source as a provider; icon bytes are fetched by `id`, so relative URLs are enough.
        public var provider: AllstarrProvider {
            AllstarrProvider(
                id: id, name: name,
                iconURL: iconUrl.flatMap { URL(string: $0) },
                glyphURL: glyphUrl.flatMap { URL(string: $0) }
            )
        }
    }

    public func supports(_ feature: Feature) -> Bool {
        features[feature.rawValue] ?? false
    }

    /// What the server can do, by the names its session announces (`GET /allstarr/v1/session`), and a few older names
    /// the app still asks about, which the session's features answer (`AllstarrSession`). A call is made only where its
    /// feature is on; without it the feature is unavailable, as on a plain Jellyfin server.
    public enum Feature: String, CaseIterable, Sendable {
        /// Older name: always on; the server's titles carry no markers to turn off.
        case titleMarkers
        /// Older name: songs' facts, from `tracksFacts`.
        case itemDetails
        case playback
        /// Older name: rich lyrics, from `trackLyrics` or `lyricsSources`.
        case lyricsRich
        case lyricsSources
        /// Older name: a song's other lyric versions, from `lyricsSources`.
        case lyricsVersions
        /// Older name: a song's match fixes, from `trackMatch`.
        case fixesMatch
        case reports
        case mixes
        /// The release inbox and follows, where a song appears, and albums like another, each naming the ids the
        /// app's pages open by beside the server's own.
        case releases
        /// Older name: following an artist, from `artistFollow`.
        case follow
        /// The library's lyric search (`GET /allstarr/v1/search/lyrics`): the matching lines, each with its track.
        case lyricsSearch
        /// Older name: search as you type, from `search`.
        case searchStream
        /// Older name: full replacement search snapshots in the server's relevance order, from `search`.
        case searchStreamRanked
        /// Older name: ranked snapshots also hold the listener's library matches, from `search`. Songbird uses ranked
        /// search only with both, so owned items never drop out of All (the first ranked release held music services
        /// only).
        case searchStreamRankedLibrary
        /// The listener's event stream with a cursor (`GET /allstarr/v1/events`): what a dropped connection missed
        /// is replayed, and events name a song by all its ids.
        case events
        case appearances
        case similarAlbums
        /// The listener's adds and requests (`/allstarr/v1/library/additions`): Add to library and Request for
        /// library, the older ids beside each row's own as `aliases`, and a cancellation as `DELETE /{id}`.
        case libraryAdditions
        /// The listener's play stats and yearly Recap.
        case stats
        /// The listener's taste profile.
        case taste
        case history
        /// Older name: play counts, from `tracksFacts`.
        case playCounts
        /// Older name: individual recorded plays. It was an admin page and has no listener API, so it is always off.
        case playActivity
        /// Listening history import jobs.
        case historyImports
        /// Checking imported plays again (`GET /allstarr/v1/me/history/imports/recheck`).
        case historyRecheck
        /// Older name: a one-time link into the web dashboard. The server offers only the dashboard's address, so it is
        /// always off.
        case dashboardLink
        /// Listener preferences, such as what hearting a streaming song does.
        case preferences
        /// A verified karaoke model available for an explicit download.
        case karaokeModel
        /// "Same artist" and "Not the same" fixes between a library artist and a service artist.
        case artistLinks
        /// Server-side lyric translations, with one result per source line.
        case lyricsTranslation
        /// Track resources and their optional views.
        case tracks
        /// Songs' facts alone (`GET /allstarr/v1/tracks/facts`: saved, keep, match, lyrics, plays, format).
        case tracksFacts
        /// Several reads in one round trip.
        case batch
        /// The listener's own choice of music libraries, kept on the server for every app and every generated list.
        case myLibraries
        /// Artist pages for library and service artists by any artist id.
        case artists
        /// Songs that lyrics services find for a lyric line.
        case lyricsSearchServices
        /// That search in two answers: the songs found at once (`resolve=false`), then the same list with what
        /// each one plays.
        case lyricsSearchServicesResolve
        /// A playback read by the request id on its stream's answer, which keeps answering after the stream closes.
        case playbackRequestStatus
        /// Which services the server tried for a playback and how each answered, in order (`attempts` on
        /// `GET /allstarr/v1/playback/{id}`), so a song no service could serve says which were busy.
        case playbackAttempts
        /// The listener's sound, beside their taste profile.
        case sound
        case trackMatch
        case providerIcons
        /// A mix's songs as light rows (`GET /allstarr/v1/mixes/{id}/rows`): what a list row needs and no more.
        case mixRows
        case artistFollow
        /// Where a whole album's songs appear (`GET /allstarr/v1/albums/{id}/appearances`), for an album page's
        /// Featured on. The song route answers only for songs.
        case albumAppearances
        /// The listener's plays as light rows (`GET /allstarr/v1/me/history/rows`), each naming its song, artists and
        /// album by the ids pages open by.
        case historyRows
        /// A song's lyrics alone (`GET /allstarr/v1/tracks/{id}/lyrics[?sourceId=]`): the track read with its lyrics
        /// view took twice as long.
        case trackLyrics
        /// An artist's links also list `candidates`: same-named service artists nothing proves or rules out.
        case artistCandidates
        /// A service artist says which library artist it is proven to be, or could be (`libraryArtist`, `couldBe`).
        case artistIdentity
        /// A service album says which library album it is proven to be, or could be, and which of its rows are the
        /// listener's (`libraryAlbum`, `couldBe`, `ownedTracks` on `GET /allstarr/v1/albums/{id}`).
        case albumIdentity
        /// A library album says which service album it is proven to be, with the songs the library lacks, or which
        /// it could be (`serviceAlbum`, `missingSongs`, `couldBe` on `GET /allstarr/v1/albums/{libraryAlbumId}`).
        case albumTwins
        /// A person's answer whether a service album is a library album, given and taken back
        /// (`GET`/`PUT`/`DELETE /allstarr/v1/albums/{libraryAlbumId}/links`).
        case albumLinks
        /// An album read lists every source's release of it, the library's own included, also when the album read is
        /// a service's (`versions` on `GET /allstarr/v1/albums/{id}`).
        case albumVersions
        /// Search as you type (`GET /allstarr/v1/search`): ranked snapshots, each replacing the last.
        case search
        /// A download at a converted quality comes as a file with a length and byte ranges, so it picks up where a
        /// dropped connection left it, and two smaller tiers exist (`POST /allstarr/v1/playback/resolve` with
        /// `purpose: "download"`).
        case resumableDownloads
        /// How much music the listener's own libraries hold (`GET /allstarr/v1/library/size`), for download size
        /// estimates.
        case librarySize
        /// A play heard earlier, such as offline, sent as one play dated when it was heard
        /// (`POST /allstarr/v1/me/plays`).
        case datedPlays
        /// Autoplay takes the listener's last few songs as extra seeds and songs never to return
        /// (`GET /allstarr/v1/tracks/{id}/autoplay?seed=&exclude=`).
        case autoplaySeeds
        /// The artist as one page across the library and the listener's services
        /// (`GET /allstarr/v1/artists/{id}?include=page`).
        case artistPages
        /// A pasted streaming-service link searches for the song, album or artist it names.
        case searchLinks
        /// A search can name the services to ask (`sources` on `GET /allstarr/v1/search`), and each of its snapshots
        /// says how many hits every service had before the limit cut them (`matches`).
        case searchSources
        /// The server settles a search's order and its top match itself: the last snapshot's `top` is final, also when
        /// it is nil, and may correct what was typed.
        case rankedSearch
        /// A link that opens a song for somebody without this server (`GET /allstarr/v1/tracks/{id}/share`).
        case trackShare
        /// "More like this" and "Not for me" on one song (`GET`/`PUT`/`DELETE /allstarr/v1/tracks/{id}/feedback`).
        case trackFeedback
    }
}
