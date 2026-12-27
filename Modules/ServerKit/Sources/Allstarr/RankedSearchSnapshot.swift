import SongbirdModels

/// The server's complete relevance order at one revision of a search.
public struct RankedSearchSnapshot: Sendable, Equatable {
    /// The increasing revision number within this search.
    public var revision: Int
    /// Whether the server has finished this search.
    public var done: Bool
    /// The provider IDs included in this search.
    public var providers: [String]
    /// The provider IDs that missed the server's deadline.
    public var late: [String]
    /// The server's current best match.
    public var top: SearchHit?
    /// Every match in the server's relevance order.
    public var items: [SearchHit]
    /// The server's independently ordered matches for each search category.
    public var sections: RankedSearchSections
    /// Where each match comes from, keyed by `SearchHit.id`.
    public var sources: [String: SearchResultSource]
    /// How many hits each service had before the limit cut them, by provider ID. Empty on servers that don't count.
    public var matches: [String: RankedSearchMatches]

    /// Creates a complete replacement snapshot; omitted collections are empty.
    public init(
        revision: Int, done: Bool = false, providers: [String] = [], late: [String] = [],
        top: SearchHit? = nil, items: [SearchHit] = [], sections: RankedSearchSections = .init(),
        sources: [String: SearchResultSource] = [:], matches: [String: RankedSearchMatches] = [:]
    ) {
        self.revision = revision
        self.done = done
        self.providers = providers
        self.late = late
        self.top = top
        self.items = items
        self.sections = sections
        self.sources = sources
        self.matches = matches
    }
}

/// One service's number of hits in each search category; a category the server leaves out has none.
public struct RankedSearchMatches: Sendable, Equatable, Decodable {
    /// The service's songs.
    public var songs: Int?
    /// The service's albums.
    public var albums: Int?
    /// The service's artists.
    public var artists: Int?
    /// The service's playlists.
    public var playlists: Int?

    /// Creates a service's counts, defaulting each category to none.
    public init(songs: Int? = nil, albums: Int? = nil, artists: Int? = nil, playlists: Int? = nil) {
        self.songs = songs
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
    }
}

/// Category-specific relevance orders supplied by the search server.
public struct RankedSearchSections: Sendable, Equatable {
    /// The server's song order.
    public var songs: [SearchHit]
    /// The server's album order.
    public var albums: [SearchHit]
    /// The server's artist order.
    public var artists: [SearchHit]
    /// The server's playlist order.
    public var playlists: [SearchHit]

    /// Creates category orders, defaulting each category to empty.
    public init(
        songs: [SearchHit] = [], albums: [SearchHit] = [], artists: [SearchHit] = [], playlists: [SearchHit] = []
    ) {
        self.songs = songs
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
    }
}

/// Replaces ranked results at increasing revisions. From servers that don't rank their top match, the first chosen one
/// that can stand is retained.
public struct RankedSearchResults: Sendable {
    /// The latest accepted replacement, including its unmodified category orders.
    public private(set) var snapshot: RankedSearchSnapshot?
    /// The pinned top match followed by unique current items in server order.
    public private(set) var results = SearchResults(top: nil, merged: [])
    private var pinnedTop: SearchHit?
    private var sources: [String: SearchResultSource] = [:]

    /// Starts an empty accumulator for one search.
    public init() {}

    /// Accepts a newer revision and removes repeated underlying server item IDs. A top match that `keepsTop` turns down
    /// is never shown, so a later revision's takes its place. A server that `ranksTop` itself names one only once it is
    /// sure and replaces it only by a surer one: the newest stands, and the last revision's is final, also when it has
    /// none.
    @discardableResult
    public mutating func receive(
        _ snapshot: RankedSearchSnapshot, ranksTop: Bool = false, keepsTop: (SearchHit) -> Bool = { _ in true }
    ) -> Bool {
        if let previous = self.snapshot, snapshot.revision <= previous.revision { return false }
        self.snapshot = snapshot
        if ranksTop {
            if snapshot.top != nil || snapshot.done { pinnedTop = snapshot.top }
        } else if let top = snapshot.top, pinnedTop.map({ !keepsTop($0) }) ?? true {
            pinnedTop = top
        }
        // Earlier revisions' sources stay, so a pinned top keeps its icon after it leaves the snapshot.
        sources.merge(snapshot.sources) { _, new in new }
        var seen: Set<String> = []
        let merged = ([pinnedTop].compactMap { $0 } + snapshot.items).filter {
            seen.insert($0.rankedSearchID).inserted
        }
        results = SearchResults(
            top: pinnedTop, merged: merged, sources: sources, topIsRanked: ranksTop && pinnedTop != nil)
        return true
    }
}

extension SearchResults {
    /// These results, with the top match already on screen for the same search while they have none. The server may
    /// name its top match only once enough services have answered; until then the library's stays, where it would
    /// go away and come back.
    public func keepingTop(of shown: SearchResults?) -> SearchResults {
        guard top == nil, let shown, let shownTop = shown.top else { return self }
        var kept = self
        kept.top = shownTop
        kept.topIsRanked = shown.topIsRanked
        if kept.sources[shownTop.id] == nil { kept.sources[shownTop.id] = shown.sources[shownTop.id] }
        return kept
    }
}

extension SearchHit {
    var rankedSearchID: String {
        switch self {
        case .song(let song): song.id
        case .album(let album): album.id
        case .artist(let artist): artist.id
        case .playlist(let playlist): playlist.id
        }
    }
}
