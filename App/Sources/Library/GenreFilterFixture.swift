#if DEBUG
import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// `fixture-genres`: the genre chips without a server. After a colon, more than one with commas:
/// `on` (one genre is chosen), `two` (two are), `loading` (the rest of a long list is still on its way), `offline` (no
/// playlist can be made). The list is Favorites, or with `playlist` a playlist, which can also have `none` of its songs
/// say a genre and be `long` (1,200 songs).
struct GenreFilterFixtureScreen: View {
    let query: String

    var body: some View {
        let options = Set(query.split(separator: ",").map(String.init))
        SongRowsPreview {
            NavigationStack {
                if options.contains("playlist") {
                    PlaylistGenresFixture(options: options)
                } else {
                    FavoriteGenresFixture(options: options)
                }
            }
            .measuresWidePage()
        }
        .environment(PinnedPlaylists())
        .tint(SongbirdColor.accent)
    }
}

/// The songs of a made-up list, and the genres chosen among them.
private struct GenreFixtureList {
    var filter = GenreFilter()
    let songs: [LibraryTrack]

    init(options: Set<String>) {
        let count = options.contains("long") ? 1_200 : 34
        songs = (0..<count).map { index in
            let genres = options.contains("none") ? [] : Self.genres[index % Self.genres.count]
            let album = Self.albums[index % Self.albums.count]
            return LibraryTrack(
                track: PlayableTrack(
                    id: "song-\(index)", title: Self.titles[index % Self.titles.count],
                    artist: Self.artists[index % Self.artists.count], album: album,
                    duration: Double(170 + index % 9 * 17), artworkURL: SampleCovers.url(album)),
                isFavorite: !options.contains("playlist"), genres: genres)
        }
        filter.take(GenreCounts(songs))
        let chosen =
            options.contains("two") ? [1, 3] : options.contains("on") || options.contains("loading") ? [1] : []
        for index in chosen where filter.chips.indices.contains(index) { filter.toggle(filter.chips[index].id) }
    }

    var shown: [LibraryTrack] { songs.filter(filter.shows) }

    private static let genres = [
        ["Rock"], ["Hip-Hop"], ["Indie Pop"], ["Jazz"], ["Rock"], ["hip hop"], ["Folk; Singer/Songwriter"], ["Rock"],
        ["Indie Pop"], ["Hip Hop"], ["Electronic"], ["Jazz"], ["Rock", "Alternative"], ["Classical"], [], ["Soul"],
        ["R&B/Soul"], ["Indie Pop"], ["Drum & Bass"], ["Ambient"], ["Rock"], ["Country"], ["Film Score"],
    ]
    private static let titles = [
        "Kindling", "Northbound", "Paper Boats", "Glass Harbor", "Slow Orbit", "Winter Keys", "Night Ferry", "Lanterns",
        "Salt Roads", "Low Tide", "First Frost", "Cedar Line", "Afterglow",
    ]
    private static let artists = ["Juno Reyes", "The Lantern Choir", "Mira Lund", "Ada Mirren", "Tomas Vale"]
    private static let albums = ["Half Moon Bay", "Paper Moons", "Ember Season"]
}

private struct FavoriteGenresFixture: View {
    let options: Set<String>
    @State private var list: GenreFixtureList
    @State private var saving = SaveAsPlaylist()
    @Environment(\.pageMargin) private var pageMargin

    init(options: Set<String>) {
        self.options = options
        _list = State(initialValue: GenreFixtureList(options: options))
    }

    var body: some View {
        let shown = list.shown
        let header = LibraryPageHeader(title: "Favorites", count: list.songs.count, spokenCount: nil)
        ScrollView {
            VStack(spacing: 0) {
                header
                LazyVStack(spacing: 0) {
                    GenreFilterRow(
                        filter: list.filter, songCount: shown.count, isLoadingRest: options.contains("loading"),
                        toggle: { list.filter.toggle($0) },
                        save: options.contains("offline")
                            ? nil : { saving.ask(for: list.filter.title(of: "Favorites"), songs: shown) }
                    )
                    .padding(.horizontal, -pageMargin)
                    ForEach(shown) { song in
                        LibrarySongRow(
                            song: song, subtitle: "\(song.track.artist) · \(song.track.album ?? "")", play: {},
                            isLibraryList: true)
                    }
                }
                .padding(.horizontal, pageMargin)
            }
            .pageReadingWidth()
        }
        .libraryTitleInBar(header)
        .modifier(SaveAsPlaylistPrompt(saving: saving))
        .navigationTitle("Favorites")
        .hiddenNavigationTitle()
    }
}

/// The real page's content, with the songs in place of a server's.
private struct PlaylistGenresFixture: View {
    let options: Set<String>
    @State private var list: GenreFixtureList
    @State private var saving = SaveAsPlaylist()
    @State private var sort = PlaylistSortPreference()
    @State private var isEditing = false

    init(options: Set<String>) {
        self.options = options
        _list = State(initialValue: GenreFixtureList(options: options))
    }

    var body: some View {
        let name = "Night Drives"
        let summary = PlaylistSummary(
            id: "night-drives", name: name, songCount: list.songs.count, duration: Double(list.songs.count * 230))
        let isLoadingRest = options.contains("loading") && list.filter.isOn
        PlaylistContent(
            summary: summary, headerTitle: name,
            detail: PlaylistDetail(summary: summary, entries: entries(list.songs), canEdit: true, canDelete: true),
            rows: rows(list.shown), allRows: rows(list.songs), genres: list.filter,
            source: LibrarySourceID(accountID: nil, musicConnection: nil),
            headerSubtitle: PlaylistFormatting.metadata(summary),
            coverURLs: ["Half Moon Bay", "Paper Moons", "Ember Season", "Light Years"].compactMap(SampleCovers.url),
            sort: $sort, isPreparingSort: false, isOrderReady: !isLoadingRest, isLoadingChosenGenres: isLoadingRest,
            isLoading: false, hasError: false, isSaving: false, isPinned: false, isEditing: $isEditing,
            play: { _, _ in }, addToQueue: { _ in }, toggleGenre: { list.filter.toggle($0) },
            saveAsPlaylist: { saving.ask(for: list.filter.title(of: name), songs: list.shown) }, togglePin: {},
            retry: {}, rowAppeared: { _ in }, loadMore: {},
            edit: {
                list.filter.showAll()
                isEditing.toggle()
            }, move: { _, _ in }, delete: { _ in }, supportsEditing: !options.contains("offline")
        )
        .modifier(SaveAsPlaylistPrompt(saving: saving))
    }

    private func entries(_ songs: [LibraryTrack]) -> [PlaylistDetail.Entry] {
        songs.map { PlaylistDetail.Entry(id: $0.id, song: $0) }
    }

    private func rows(_ songs: [LibraryTrack]) -> [PlaylistDisplayRow] {
        entries(songs).enumerated().map { PlaylistDisplayRow(entry: $0.element, index: $0.offset) }
    }
}
#endif
