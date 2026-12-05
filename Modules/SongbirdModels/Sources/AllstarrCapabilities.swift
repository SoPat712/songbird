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

    /// Whether adding goes straight into the library or asks the server's admin first, and what one add covers.
    public struct LibraryAdditions: Hashable, Codable, Sendable {
        public var canAddDirectly: Bool
        public var requiresApproval: Bool
        /// "song" or "album": what a single add takes in by default.
        public var defaultUnit: String
        /// Present while the server would refuse every add because adding isn't set up, with its sentence to show
        /// ("Choose and confirm a naming pattern in library settings before adding songs."); nil once adds can
        /// start (Allstarr 0a274d27, 2026-11-19).
        public var setupNeeded: String?

        public init(canAddDirectly: Bool, requiresApproval: Bool, defaultUnit: String = "song", setupNeeded: String? = nil) {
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

    /// Ranked search snapshots that include the listener's library; without the library flag, the per-provider
    /// stream keeps owned items first.
    public var usesRankedSearch: Bool { supports(.searchStreamRanked) && supports(.searchStreamRankedLibrary) }

    public func supports(_ feature: Feature) -> Bool {
        features[feature.rawValue] ?? false
    }

    public enum Feature: String, CaseIterable, Sendable {
        case titleMarkers
        case itemDetails
        case playback
        case lyricsRich
        case lyricsSources
        case lyricsVersions
        case fixesMatch
        case reports
        case mixes
        case releases
        case follow
        case lyricsSearch
        case searchStream
        /// Full replacement search snapshots in the server's relevance order.
        case searchStreamRanked
        /// Ranked snapshots also hold the listener's library matches. Songbird uses ranked search only with both,
        /// so owned items never drop out of All (the first ranked release held music services only).
        case searchStreamRankedLibrary
        case events
        case appearances
        case similarAlbums
        /// Add to library and Request for library.
        case libraryAdditions
        /// The listener's play stats and yearly Recap.
        case stats
        /// The listener's taste profile and sound.
        case taste
        case history
        case playCounts
        /// Individual recorded plays.
        case playActivity
        /// Listening history import jobs.
        case historyImports
        /// Rechecking unmatched imported plays.
        case historyRecheck
        /// A one-time link into the web dashboard. Still named by v1 servers; the app no longer asks for one.
        case dashboardLink
        /// Listener preferences, such as what hearting a streaming song does.
        case preferences
        /// A verified karaoke model available for an explicit download.
        case karaokeModel
        /// "Same artist" and "Not the same" fixes between a library artist and a service artist.
        case v2ArtistLinks
        /// Server-side lyric translations, with one result per source line.
        case v2LyricsTranslation
        /// Track resources and their optional views.
        case v2Tracks
        /// The listener's event stream with a cursor (`GET /allstarr/v2/events`): what a dropped connection missed
        /// is replayed, and events name a song by all its ids.
        case v2Events
        /// Songs' facts alone (`GET /allstarr/v2/tracks/facts`: saved, keep, match, lyrics, plays, format), built
        /// like v1's item details, which it replaces.
        case v2TracksFacts
        /// Several v2 reads in one round trip.
        case v2Batch
        /// The listener's own choice of music libraries, kept on the server for every app and every generated list.
        case v2MyLibraries
        /// Artist pages for library and service artists by any artist id.
        case v2Artists
        /// Songs that lyrics services find for a lyric line.
        case v2LyricsSearchServices
        /// That search in two answers: the songs found at once (`resolve=false`), then the same list with what
        /// each one plays.
        case v2LyricsSearchServicesResolve
        /// A playback read by the request id on its stream's answer, which keeps answering after the stream closes.
        case v2PlaybackRequestStatus
        /// v2's routes for what v1 already offered, each announced on `/allstarr/v2/session`. The app sends a call to
        /// its v2 route where the key is on (`route(_:v2:v1:)`, `AllstarrV2Routes`).
        case v2Stats
        case v2Taste
        case v2Sound
        case v2HistoryImports
        case v2Preferences
        case v2KaraokeModel
        case v2LyricsSources
        case v2TrackMatch
        case v2Reports
        case v2ProviderIcons
        case v2Mixes
        /// A mix's songs as light rows (`GET /allstarr/v2/mixes/{id}/rows`): what a list row needs and no more.
        case v2MixRows
        /// The release inbox and follows, where a song appears, and albums like another, each naming the ids the
        /// app's pages open by beside v2's own.
        case v2Releases
        case v2ArtistFollow
        case v2Appearances
        case v2SimilarAlbums
        /// The listener's plays as light rows (`GET /allstarr/v2/me/history/rows`), each naming its song, artists and
        /// album by the ids pages open by.
        case v2HistoryRows
        /// A song's lyrics alone (`GET /allstarr/v2/tracks/{id}/lyrics[?sourceId=]`), in the shape v1's
        /// `items/{id}/lyrics` answers: v2's track read with its lyrics view took twice v1's time.
        case v2TrackLyrics
        /// An artist's links also list `candidates`: same-named service artists nothing proves or rules out.
        case v2ArtistCandidates
        /// A service artist says which library artist it is proven to be, or could be (`libraryArtist`, `couldBe`).
        case v2ArtistIdentity
        /// A service album says which library album it is proven to be, or could be, and which of its rows are the
        /// listener's (`libraryAlbum`, `couldBe`, `ownedTracks` on `GET /allstarr/v2/albums/{id}`).
        case v2AlbumIdentity
        /// Search as you type on v2 (`GET /allstarr/v2/search`): ranked snapshots in v2's own shapes.
        case v2Search
        /// The library's lyric search on v2 (`GET /allstarr/v2/search/lyrics`): v1's hits, each with a V2Track.
        case v2LyricsSearch
        /// Checking imported plays again (`GET /allstarr/v2/me/history/imports/recheck`).
        case v2HistoryRecheck
        /// The listener's adds and requests (`/allstarr/v2/library/additions`): v1's rows with ids in v2's spelling,
        /// the older ids beside them as `aliases`, and a cancellation as `DELETE /{id}`.
        case v2LibraryAdditions
        /// A download at a converted quality comes as a file with a length and byte ranges, so it picks up where a
        /// dropped connection left it, and two smaller tiers exist (`POST /allstarr/v2/playback/resolve` with
        /// `purpose: "download"`; session feature `resumableDownloads`).
        case v2ResumableDownloads
        /// How much music the listener's own libraries hold (`GET /allstarr/v2/library/size`; session feature
        /// `librarySize`), for download size estimates.
        case v2LibrarySize
        /// A play heard earlier, such as offline, sent as one play dated when it was heard
        /// (`POST /allstarr/v2/me/plays`; session feature `datedPlays`).
        case v2DatedPlays
    }

    /// `v2` where the server's session announces `feature`, else `v1`: how a call whose two routes answer in the same
    /// shape leaves v1 while an older server keeps working. Test builds launched with `-SongbirdDebugAllstarrV1` keep
    /// every such call on v1, to compare the two.
    public func route(_ feature: Feature, v2: String, v1: String) -> String {
        supports(feature) && !Self.staysOnV1 ? v2 : v1
    }

    #if DEBUG
    public static let staysOnV1 = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugAllstarrV1")
    #else
    public static let staysOnV1 = false
    #endif
}
