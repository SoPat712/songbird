import DesignSystem
import Persistence
import Player
import ServerKit
import SongbirdModels
import SwiftUI

private enum SearchPreviewData {
    static let artist = SearchHit.artist(ArtistSummary(id: "juno", name: "Juno Reyes"))
    static let album = SearchHit.album(
        AlbumSummary(id: "paper-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes", year: 2026))
    static let hits: [SearchHit] = [
        album,
        .song(
            LibraryTrack(
                track: PlayableTrack(id: "ext-moonrise", title: "Moonrise", artist: "Juno Reyes", duration: 182),
                isExplicit: true)),
        .song(
            LibraryTrack(
                track: PlayableTrack(id: "paper-boats", title: "Paper Boats", artist: "Juno Reyes", duration: 201),
                isFavorite: true)),
        .song(
            LibraryTrack(
                track: PlayableTrack(
                    id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren", duration: 252))),
        .song(
            LibraryTrack(
                track: PlayableTrack(
                    id: "moon-over-water", title: "Moon Over Water", artist: "Harbor & Vale", duration: 244))),
        .album(AlbumSummary(id: "harbor-lights", title: "Harbor Lights", artist: "The Lanterns", year: 2024)),
        .album(AlbumSummary(id: "ext-static", title: "Static", artist: "Ada Mirren", year: 2025)),
        .album(AlbumSummary(id: "ext-moonrise", title: "Moonrise (Deluxe)", artist: "Juno Reyes", year: 2026)),
        artist,
        .artist(ArtistSummary(id: "ext-juno", name: "Juno Reyes")),
        .artist(ArtistSummary(id: "ada-mirren", name: "Ada Mirren")),
        .artist(ArtistSummary(id: "moonfolk", name: "The Moonfolk")),
        .song(
            LibraryTrack(
                track: PlayableTrack(
                    id: "half-moon-bay", title: "Half Moon Bay", artist: "The Tidelines", duration: 192))),
        .song(
            LibraryTrack(
                track: PlayableTrack(id: "moonwalker", title: "Moonwalker", artist: "Marlowe Kane", duration: 260))),
    ]
    static let sources: [String: SearchResultSource] = [
        artist.id: .init(
            id: "jellyfin", name: "Jellyfin",
            alsoOn: [
                .init(id: "comet", name: "Comet", itemID: "ext-comet-juno"),
                .init(id: "orbit", name: "Orbit", itemID: "ext-orbit-juno"),
            ]),
        "artist-ext-juno": .init(id: "comet", name: "Comet", namesakes: [.init(id: "juno", name: "Juno Reyes")]),
        album.id: .init(id: "jellyfin", name: "Jellyfin"),
        "album-harbor-lights": .init(id: "orbit", name: "Orbit"),
        "album-ext-static": .init(id: "comet", name: "Comet"),
        "album-ext-moonrise": .init(id: "comet", name: "Comet", alsoOn: [.init(id: "orbit", name: "Orbit")]),
        "song-ext-moonrise": .init(id: "comet", name: "Comet", alsoOn: [.init(id: "orbit", name: "Orbit")]),
    ]
    static let results = SearchResults(top: artist, merged: hits, sources: sources)
    static let snapshot = RankedSearchSnapshot(
        revision: 3, done: true, top: artist, items: hits,
        sections: RankedSearchSections(
            songs: hits.filter(SearchFilter.songs.includes), albums: hits.filter(SearchFilter.albums.includes),
            artists: hits.filter(SearchFilter.artists.includes)
        ), sources: sources
    )
    static let recent: [SearchRecent] = [
        SearchRecent(hit: .artist(ArtistSummary(id: "ada-mirren", name: "Ada Mirren"))),
        SearchRecent(hit: .album(AlbumSummary(id: "fields", title: "Fields", artist: "Paper Harbor"))),
        SearchRecent(query: "moon"),
    ]
    static let genres = ["Ambient", "Folk", "Soundtrack", "Jazz", "Electronic", "Indie rock"]
    static let shelfAlbums = [
        AlbumSummary(id: "paper-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes", year: 2026),
        AlbumSummary(id: "harbor-lights", title: "Harbor Lights", artist: "The Lanterns", year: 2024),
        AlbumSummary(id: "fields", title: "Fields", artist: "Paper Harbor"),
        AlbumSummary(id: "halcyon-days", title: "Halcyon Days", artist: "Marlowe Kane"),
    ]
    static let shelfArtists = [
        ArtistSummary(id: "ada-mirren", name: "Ada Mirren"),
        ArtistSummary(id: "moonfolk", name: "The Moonfolk"),
        ArtistSummary(id: "tidelines", name: "The Tidelines"),
        ArtistSummary(id: "lantern-choir", name: "The Lantern Choir"),
    ]
    static let lyricHits: [LyricSearchHit] = [
        lyricHit(
            id: "ember-season", title: "Ember Season", artist: "The Lantern Choir",
            text: "And the night is burning slow", startMs: 111_000),
        lyricHit(
            id: "slow-weather", title: "Slow Weather", artist: "Marlowe Kane",
            text: "…the candle's burning slow tonight…", startMs: 64_000),
        lyricHit(
            id: "kindling", title: "Kindling", artist: "Paper Harbor", text: "…keep it burning, slow and low…",
            startMs: nil),
    ]

    private static func lyricHit(
        id: String, title: String, artist: String, text: String, startMs: Int64?
    ) -> LyricSearchHit {
        let range = text.range(of: "burning slow") ?? text.range(of: "burning, slow")
        return LyricSearchHit(
            itemId: id, title: title, artist: artist, album: nil, albumId: nil, isExternal: false,
            text: text, startMs: startMs, endMs: nil, before: nil, after: nil,
            highlights: range.map { [NSRange($0, in: text)] } ?? [], score: 1,
            source: .init(id: "stored", name: "Stored lyrics")
        )
    }
}

#if DEBUG
/// `fixture-search`: Search before anything is typed, without a server. `:tiles` has a genre for every instrument, and
/// `:names` long names and names that say nothing about the music.
struct SearchStartFixtureScreen: View {
    let query: String

    var body: some View {
        if query == "results" {
            SearchTabPreview(filter: .all, narrowing: SearchNarrowing(isOpen: true))
        } else {
            start
        }
    }

    private var start: some View {
        NavigationStack {
            SearchStartContent(
                recent: query == "tiles" ? [] : SearchPreviewData.recent,
                decades: SearchStartSampling.decades(until: 2026),
                genres: GenreArt.tiles(for: genres),
                albums: SearchPreviewData.shelfAlbums,
                artists: SearchPreviewData.shelfArtists,
                supportsLyricsSearch: query == "tip",
                clear: {},
                openRecent: { _ in },
                openDecade: { _ in },
                openGenre: { _ in },
                openLyrics: {}
            )
            .navigationTitle("Search")
            .hiddenNavigationTitle()
            .searchable(
                text: .constant(""), placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Songs, artists, albums")
        }
    }

    private var genres: [String] {
        switch query {
        case "tiles":
            [
                "Rock", "Electronic", "Hip-Hop", "Jazz", "Pop", "R&B", "Folk", "Classical", "Blues", "Latin", "Funk",
                "Indie", "Singer-Songwriter", "Country", "Dance", "Reggae", "Chanson", "Swing", "Piano", "Lo-Fi",
                "Ambient", "Mariachi", "Disco", "Bollywood", "Tango", "Baroque", "Medieval", "Chinese", "Enka",
                "Hawaiian", "Afrobeats", "March", "Gospel", "Celtic", "Russian", "Soundtrack", "Oldies", "World",
            ]
        case "names":
            [
                "Contemporary R&B", "Electronic Dance Music", "Alternative Rock", "Other", "Neoclassical Darkwave",
                "Instrumental Hip-Hop", "Música Popular Brasileira", "Miscellaneous",
            ]
        default: ["Rock", "Electronic", "Hip-Hop", "Jazz", "Pop", "R&B", "Folk", "Classical"]
        }
    }
}
#endif

#Preview("Search · Start") {
    NavigationStack {
        SearchStartContent(
            recent: SearchPreviewData.recent,
            decades: [2020, 2010, 2000, 1990, 1980],
            genres: GenreArt.tiles(for: SearchPreviewData.genres),
            albums: SearchPreviewData.shelfAlbums,
            artists: SearchPreviewData.shelfArtists,
            supportsLyricsSearch: false,
            clear: {},
            openRecent: { _ in },
            openDecade: { _ in },
            openGenre: { _ in },
            openLyrics: {}
        )
        .navigationTitle("Search")
        .hiddenNavigationTitle()
        .searchable(text: .constant(""), prompt: "Songs, artists, albums")
    }
}

#Preview("Search · Start · Accessibility") {
    NavigationStack {
        SearchStartContent(
            recent: [],
            decades: [2020, 2010, 2000, 1990, 1980],
            genres: GenreArt.tiles(for: SearchPreviewData.genres),
            albums: SearchPreviewData.shelfAlbums,
            artists: SearchPreviewData.shelfArtists,
            supportsLyricsSearch: false,
            clear: {},
            openRecent: { _ in },
            openDecade: { _ in },
            openGenre: { _ in },
            openLyrics: {}
        )
        .navigationTitle("Search")
        .hiddenNavigationTitle()
    }
    .dynamicTypeSize(.accessibility5)
    .preferredColorScheme(.dark)
}

#Preview("Search · All") {
    NavigationStack {
        SearchResultsContent(
            query: "moon",
            results: SearchPreviewData.results,
            isLoading: false,
            hasError: false,
            supportsLyricsSearch: false,
            filter: .constant(.all),
            narrowing: .constant(SearchNarrowing()),
            playingID: nil,
            open: { _ in },
            play: { _ in },
            retry: {}
        )
        .navigationTitle("")
        .hiddenNavigationTitle()
        .searchable(text: .constant("moon"), prompt: "Songs, artists, albums")
    }
    .modifier(SearchPreviewEnvironment())
}

private struct SearchTabPreview: View {
    @State var filter: SearchFilter
    @State var narrowing = SearchNarrowing()

    var body: some View {
        NavigationStack {
            SearchResultsContent(
                query: "moon", results: SearchPreviewData.results, isLoading: false, hasError: false,
                supportsLyricsSearch: true, filter: $filter, narrowing: $narrowing, playingID: nil,
                open: { _ in }, play: { _ in }, retry: {},
                lyricHits: SearchPreviewData.lyricHits, rankedSnapshot: SearchPreviewData.snapshot
            )
            .navigationTitle("")
            .hiddenNavigationTitle()
            .searchable(text: .constant("moon"), prompt: "Songs, artists, albums, lyrics")
        }
        .modifier(SearchPreviewEnvironment())
    }
}

private struct SearchPreviewEnvironment: ViewModifier {
    @State private var accounts: AccountManager?
    @State private var player: PlayerController?
    @State private var router = BrowseRouter()
    @State private var hasError = false

    func body(content: Content) -> some View {
        Group {
            if let accounts, let player {
                content.environment(accounts).environment(player).environment(router)
            } else if hasError {
                Text("Couldn't load preview")
            } else {
                ProgressView().accessibilityLabel("Loading preview")
            }
        }
        .task {
            guard accounts == nil else { return }
            do {
                let database = try await Task.detached { try AppDatabase.makeInMemory() }.value
                guard !Task.isCancelled else { return }
                let identity = ClientIdentity(version: "1.0", deviceName: "Preview", deviceId: "search-preview")
                let manager = AccountManager(
                    database: database, tokens: InMemoryTokenStore(), identity: identity,
                    auth: JellyfinAuthClient(identity: identity)
                )
                player = PlayerController(accounts: manager, database: database)
                accounts = manager
            } catch {
                hasError = true
            }
        }
    }
}

#Preview("Search · All · Ranked") { SearchTabPreview(filter: .all) }
#Preview("Search · Songs") { SearchTabPreview(filter: .songs) }
#Preview("Search · Albums") { SearchTabPreview(filter: .albums) }
#Preview("Search · Artists") { SearchTabPreview(filter: .artists) }
#Preview("Search · Lyrics") { SearchTabPreview(filter: .lyrics) }
#Preview("Search · All · Filter") {
    SearchTabPreview(filter: .all, narrowing: SearchNarrowing(isOpen: true, words: "juno"))
}
#Preview("Search · Albums · Filter by source") {
    SearchTabPreview(
        filter: .albums, narrowing: SearchNarrowing(isOpen: true, place: .service(named: "Comet")))
}
#Preview("Search · Songs · Filter without a match") {
    SearchTabPreview(filter: .songs, narrowing: SearchNarrowing(isOpen: true, words: "remix"))
}
#Preview("Search · Songs · Filter · Accessibility") {
    SearchTabPreview(filter: .songs, narrowing: SearchNarrowing(isOpen: true, words: "moon"))
        .dynamicTypeSize(.accessibility5)
}
#Preview("Search · Albums · Accessibility") {
    SearchTabPreview(filter: .albums).dynamicTypeSize(.accessibility5)
}
#Preview("Search · Artists · Accessibility") {
    SearchTabPreview(filter: .artists).dynamicTypeSize(.accessibility5)
}
#Preview("Search · Songs · Accessibility") {
    SearchTabPreview(filter: .songs).dynamicTypeSize(.accessibility5)
}

#Preview("Search · Top result tint") {
    ScrollView {
        VStack(spacing: 12) {
            SearchTopResult(
                hit: SearchPreviewData.artist, provider: nil, isLoading: false, open: {}, play: {},
                previewPalette: ArtworkPalette(
                    background: Color(red: 0.48, green: 0.18, blue: 0.18), primaryText: .white,
                    secondaryText: .white.opacity(0.7), isDark: true)
            )
            SearchTopResult(
                hit: SearchPreviewData.album, provider: nil, isLoading: false, open: {}, play: {},
                previewPalette: ArtworkPalette(
                    background: Color(red: 0.63, green: 0.28, blue: 0.16), primaryText: .white,
                    secondaryText: .white.opacity(0.7), isDark: true)
            )
            SearchTopResult(
                hit: SearchPreviewData.hits[1], provider: nil, isLoading: false, open: {}, play: {},
                previewPalette: ArtworkPalette(
                    background: Color(red: 0.18, green: 0.45, blue: 0.41), primaryText: .white,
                    secondaryText: .white.opacity(0.7), isDark: true)
            )
            LyricSearchBestMatch(
                hit: SearchPreviewData.lyricHits[0], artworkURL: nil, isPreparingPlayback: false, play: { _ in },
                previewPalette: ArtworkPalette(
                    background: Color(red: 0.43, green: 0.36, blue: 0.66), primaryText: .white,
                    secondaryText: .white.opacity(0.7), isDark: true)
            )
        }
        .padding(16)
    }
    .preferredColorScheme(.dark)
    .modifier(SearchPreviewEnvironment())
}

#Preview("Search · All · Plain Jellyfin") {
    SearchResultsContent(
        query: "moon", results: SearchResults(top: SearchPreviewData.artist, merged: SearchPreviewData.hits),
        isLoading: false, hasError: false, supportsLyricsSearch: false, filter: .constant(.all),
        narrowing: .constant(SearchNarrowing()), playingID: nil, open: { _ in }, play: { _ in }, retry: {}
    )
    .modifier(SearchPreviewEnvironment())
}

#Preview("Search · Lyrics capability") {
    NavigationStack {
        SearchStartContent(
            recent: SearchPreviewData.recent,
            supportsLyricsSearch: true,
            clear: {},
            openRecent: { _ in },
            openDecade: { _ in },
            openGenre: { _ in },
            openLyrics: {}
        )
        .navigationTitle("Search")
        .hiddenNavigationTitle()
        .searchable(text: .constant(""), prompt: "Songs, artists, albums, lyrics")
    }
}

#Preview("Search · Accessibility") {
    SearchResultsContent(
        query: "moon",
        results: SearchPreviewData.results,
        isLoading: false,
        hasError: false,
        supportsLyricsSearch: false,
        filter: .constant(.all),
        narrowing: .constant(SearchNarrowing()),
        playingID: nil,
        open: { _ in },
        play: { _ in },
        retry: {}
    )
    .dynamicTypeSize(.accessibility5)
    .preferredColorScheme(.dark)
    .modifier(SearchPreviewEnvironment())
}

#Preview("Search · Services arriving") {
    SearchResultsContent(
        query: "moon", results: SearchPreviewData.results, isLoading: false, hasError: false,
        supportsLyricsSearch: false, filter: .constant(.all),
        narrowing: .constant(SearchNarrowing()), playingID: nil,
        open: { _ in }, play: { _ in }, retry: {}, isSearchingServices: true
    )
    .modifier(SearchPreviewEnvironment())
}

#Preview("Search · No results") {
    SearchResultsContent(
        query: "moon",
        results: SearchResults(top: nil, merged: []),
        isLoading: false,
        hasError: false,
        supportsLyricsSearch: false,
        filter: .constant(.all),
        narrowing: .constant(SearchNarrowing()),
        playingID: nil,
        open: { _ in },
        play: { _ in },
        retry: {}
    )
    .modifier(SearchPreviewEnvironment())
}

#Preview("Search · Error with previous results") {
    SearchResultsContent(
        query: "moonlight",
        results: SearchPreviewData.results,
        isLoading: false,
        hasError: true,
        supportsLyricsSearch: false,
        filter: .constant(.all),
        narrowing: .constant(SearchNarrowing()),
        playingID: nil,
        open: { _ in },
        play: { _ in },
        retry: {}
    )
    .modifier(SearchPreviewEnvironment())
}

#Preview("Search · Lyric matches") {
    SearchResultsContent(
        query: "burning slow", results: nil, isLoading: false, hasError: false,
        supportsLyricsSearch: true, filter: .constant(.lyrics),
        narrowing: .constant(SearchNarrowing()), playingID: nil,
        open: { _ in }, play: { _ in }, retry: {}, lyricHits: SearchPreviewData.lyricHits
    )
}

#Preview("Search · Lyric matches · Dark") {
    SearchResultsContent(
        query: "burning slow", results: nil, isLoading: false, hasError: false,
        supportsLyricsSearch: true, filter: .constant(.lyrics),
        narrowing: .constant(SearchNarrowing()), playingID: nil,
        open: { _ in }, play: { _ in }, retry: {}, lyricHits: SearchPreviewData.lyricHits
    )
    .preferredColorScheme(.dark)
}

#Preview("Search · Lyric matches · Accessibility") {
    SearchResultsContent(
        query: "burning slow", results: nil, isLoading: false, hasError: false,
        supportsLyricsSearch: true, filter: .constant(.lyrics),
        narrowing: .constant(SearchNarrowing()), playingID: nil,
        open: { _ in }, play: { _ in }, retry: {}, lyricHits: SearchPreviewData.lyricHits
    )
    .dynamicTypeSize(.accessibility5)
}

#Preview("Search · Untimed lyric match") {
    SearchResultsContent(
        query: "burning slow", results: nil, isLoading: false, hasError: false,
        supportsLyricsSearch: true, filter: .constant(.lyrics),
        narrowing: .constant(SearchNarrowing()), playingID: nil,
        open: { _ in }, play: { _ in }, retry: {}, lyricHits: [SearchPreviewData.lyricHits[2]]
    )
}
