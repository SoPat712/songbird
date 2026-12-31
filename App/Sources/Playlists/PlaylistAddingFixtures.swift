#if DEBUG
import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

/// Adding songs to playlists without a server, for pictures and touches. Everything answers after a moment, and songs
/// called "Undertow" can't be added.
///
/// - `fixture-add-songs`, `:loading`, `:empty`, `:results`, `:searching`, `:nothing`, `:error`: the sheet of Add Songs.
/// - `fixture-playlist-end`, `:empty`, `:marks`: the end of a playlist's songs, and one without any.
/// - `fixture-add-to-playlist`, `:marked`, `:saving`, `:player`: Add to Playlist, the last over the player.
struct PlaylistAddingFixtureScreen: View {
    let route: String
    let query: String

    var body: some View {
        SongRowsPreview {
            switch route {
            case "fixture-add-songs": AddSongsFixture(state: query)
            case "fixture-add-to-playlist": AddToPlaylistFixture(state: query)
            default: PlaylistEndFixture(state: query)
            }
        }
    }
}

@MainActor
private enum PlaylistAddingFixtureData {
    static let playlist = PlaylistSummary(id: "night-drives", name: "Night Drives", songCount: 6, duration: 1_300)
    static let own = songs(["Kindling", "Northbound", "Paper Boats", "Glass Harbor", "Slow Orbit", "Winter Keys"])
    static let similar = songs([
        "Undertow", "Night Ferry", "Harbor Lights", "Lanterns", "Two Moons Over Ohio", "Salt Roads", "Low Tide",
        "First Frost", "Cedar Line", "A Long Way Down to the Water Where We Used to Swim", "Marble", "Afterglow",
    ])
    static let recent = songs(["Tin Roof", "Kite Weather", "Undertow"], from: 40)
    static let favorites = songs(["Copper Sky", "Quiet Engines", "Hollow Hills", "Blue Hour"], from: 60)
    static let playlists = ["Road Trip", "Dinner", "Rain", "Morning Run", "Sunday"].enumerated().map { index, name in
        PlaylistSummary(id: name, name: name, songCount: 12 + index * 9, duration: Double(2_700 + index * 1_900))
    }

    private static let artists = ["Juno Reyes", "The Lantern Choir", "Mira Lund", "Ada Mirren", "Tomas Vale"]

    static func songs(_ titles: [String], from start: Int = 0) -> [LibraryTrack] {
        titles.enumerated().map { index, title in
            LibraryTrack(
                track: PlayableTrack(
                    id: "\(title)-\(start)", title: title, artist: artists[index % artists.count],
                    album: "Ember Season", duration: Double(170 + index * 17)),
                isFavorite: start == 60, isExplicit: index % 4 == 1)
        }
    }

    static func adding() -> PlaylistAdding {
        @MainActor func answer(_ song: LibraryTrack) async throws {
            try await Task.sleep(for: .milliseconds(300))
            if song.track.title == "Undertow" { throw URLError(.badServerResponse) }
        }
        let adding = PlaylistAdding()
        adding.open(
            playlist,
            service: PlaylistAddingService(
                changes: .init(add: answer, takeOut: answer, holds: { _ in false }),
                similar: { _, _ in similar.map(\.track) }, songs: { _ in [] }, recent: { recent },
                favorites: { favorites }, announce: {}, say: { PlaylistConfirmation.show($0) }))
        adding.offer(true)
        adding.show(
            PlaylistPageSongs(
                entries: own.map { PlaylistDetail.Entry(id: $0.id, song: $0) }, isLoaded: true, hasLastPage: true))
        return adding
    }
}

private struct AddSongsFixture: View {
    let state: String
    @State private var adding = PlaylistAddingFixtureData.adding()
    @State private var query: String
    @State private var isShown = true

    init(state: String) {
        self.state = state
        _query = State(initialValue: ["", "loading", "empty"].contains(state) ? "" : "harbor")
    }

    private var start: PlaylistAddSongsStart {
        typealias Data = PlaylistAddingFixtureData
        return state == "loading" || state == "empty"
            ? PlaylistAddSongsStart(recent: [], favorites: [], similar: [], isLoading: state == "loading")
            : PlaylistAddSongsStart(
                recent: Data.recent, favorites: Data.favorites, similar: Array(Data.similar.dropFirst().prefix(5)))
    }

    private var found: PlaylistFoundSongs {
        let songs = Array(PlaylistAddingFixtureData.own.prefix(2) + PlaylistAddingFixtureData.similar.prefix(8))
        return PlaylistFoundSongs(
            hits: state == "results" || state == "searching" ? songs.map(SearchHit.song) : [],
            isSearchingServices: state == "searching", hasError: state == "error")
    }

    var body: some View {
        Color(.systemBackground).ignoresSafeArea()
            .sheet(isPresented: $isShown) {
                PlaylistAddSongsContent(
                    playlistName: PlaylistAddingFixtureData.playlist.name, query: $query, start: start, found: found,
                    mark: { adding.mark(for: $0) }, tap: { adding.tap($0) }, retry: {})
            }
            .task {
                await adding.readSongs()
                guard state == "results" else { return }
                // One that is added and one that fails.
                for song in PlaylistAddingFixtureData.similar.prefix(3) { adding.tap(song) }
            }
    }
}

private struct PlaylistEndFixture: View {
    let state: String
    @State private var adding = PlaylistAddingFixtureData.adding()

    var body: some View {
        NavigationStack {
            List {
                if state == "empty" {
                    PlaylistWithoutSongs(adding: adding)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(PlaylistAddingFixtureData.own) { song in
                        LibrarySongRow(song: song, subtitle: song.track.artist, play: {})
                            .listRowInsets(
                                EdgeInsets(
                                    top: 0, leading: SongbirdSpacing.page, bottom: 0, trailing: SongbirdSpacing.page)
                            )
                            .listRowSeparator(.hidden)
                    }
                    PlaylistSuggestionRows(adding: adding, isEditing: false)
                }
            }
            .listStyle(.plain)
            .navigationTitle(PlaylistAddingFixtureData.playlist.name)
            .toolbar {
                Menu("More", systemImage: "ellipsis") { PlaylistAddSongsButton(adding: adding) }
            }
        }
        .modifier(
            PlaylistAddingFixtureHost(adding: adding)
        )
        .task {
            guard state != "empty" else { return }
            await adding.loadSuggestions()
            guard state == "marks" else { return }
            // The first fails; the second goes into the list, and the next song takes its row.
            for track in adding.suggestions.shown.prefix(2) { adding.tap(LibraryTrack(track: track)) }
        }
    }
}

/// The part of `PlaylistAddingHost` that needs no server.
private struct PlaylistAddingFixtureHost: ViewModifier {
    @Bindable var adding: PlaylistAdding

    func body(content: Content) -> some View {
        content
            .modifier(PlaylistSuggestionsMakingWay(adding: adding))
            .sheet(isPresented: $adding.showsSheet) { PlaylistAddSongsSheet(adding: adding) }
    }
}

private struct AddToPlaylistFixture: View {
    let state: String
    @State private var marks = PlaylistMarks()
    @State private var isShown = true

    private var style: SongDetailsStyle { state == "player" ? .nowPlaying : .app }
    private var cardFill: Color { style == .nowPlaying ? .white.opacity(0.1) : Color(.secondarySystemBackground) }

    var body: some View {
        Color(.systemBackground).ignoresSafeArea()
            .sheet(isPresented: $isShown) {
                VStack(spacing: 0) {
                    AddToPlaylistHeader(
                        marked: marks.marked.count, isSaving: state == "saving", style: style, add: {}, close: {})
                    ScrollView {
                        VStack(spacing: 0) {
                            SelectedPlaylistSongsCard(songs: [PlaylistAddingFixtureData.own[2]], fill: cardFill)
                                .padding(.vertical, 10)
                            NewPlaylistRow(size: 48, fill: cardFill)
                            ForEach(PlaylistAddingFixtureData.playlists) { playlist in
                                row(playlist)
                            }
                        }
                        .padding(.horizontal, SongbirdSpacing.page)
                    }
                }
                .modifier(AddToPlaylistTheme(style: style, artworkURL: nil))
                .sheetShape(phone: [.large], cornerRadius: 22, pad: .form)
            }
            .onAppear {
                guard state == "marked" || state == "saving" || state == "player" else { return }
                for playlist in PlaylistAddingFixtureData.playlists.dropFirst().prefix(2) where marks.marked.count < 2 {
                    marks.toggle(playlist)
                }
            }
    }

    private func row(_ playlist: PlaylistSummary) -> some View {
        let isAdded = playlist.name == "Morning Run"
        return AddToPlaylistRow(
            playlist: playlist,
            subtitle: isAdded ? String(localized: "Already has this song") : PlaylistFormatting.metadata(playlist),
            home: nil, isAdded: isAdded, isMarked: marks.isMarked(playlist.id), isMarking: !marks.isEmpty,
            mark: { marks.toggle(playlist) }, add: { isShown = false })
    }
}

#Preview("Add Songs") { PlaylistAddingFixtureScreen(route: "fixture-add-songs", query: "") }
#Preview("Add Songs · Results") { PlaylistAddingFixtureScreen(route: "fixture-add-songs", query: "results") }
#Preview("Playlist · Songs that go with it") {
    PlaylistAddingFixtureScreen(route: "fixture-playlist-end", query: "marks")
}
#Preview("Add to Playlist · Marked · Accessibility") {
    PlaylistAddingFixtureScreen(route: "fixture-add-to-playlist", query: "marked")
        .dynamicTypeSize(.accessibility3)
}
#endif
