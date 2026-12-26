import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// One of the library's genres, as Search's Genres chips open it.
struct MusicGenre: Hashable, Sendable {
    /// The genre as the server spells it, which is what its songs are asked for by.
    let name: String

    /// The name to show. Tags written all in lowercase ("afrobeat", "hip hop") get their capitals; a name with
    /// any capital of its own ("R&B", "K-Pop") is left as written.
    var title: String {
        guard let name = MediaTitleFormatting.knownGenre(name) else { return MediaTitleFormatting.genre(nil) }
        return name == name.lowercased() ? name.localizedCapitalized : name
    }
}

/// Songs in a genre, with playback across them.
struct GenreView: View {
    let genre: MusicGenre
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var model = GenreModel()
    @State private var openedSource: LibrarySourceID?

    var body: some View {
        let connection = accounts.currentMusicConnection
        let source = currentSource
        let isCurrent = model.source == source

        GenreContent(
            genre: genre,
            songs: isCurrent ? model.songs : [],
            isLoading: !isCurrent || model.isLoading,
            hasError: isCurrent && model.hasError,
            isPart: isCurrent && model.isPart,
            refresh: { await model.load(genre: genre, connection: connection, source: source) },
            play: { index, shuffle in play(startingAt: index, shuffle: shuffle, source: source) }
        )
        .task(id: source) {
            if let openedSource, openedSource.accountID != source.accountID {
                dismiss()
                return
            }
            openedSource = source
            // Shown again, the list stays as it was: a genre's songs are a new random choice each time they are read.
            guard model.source != source || model.songs.isEmpty else { return }
            await model.load(genre: genre, connection: connection, source: source)
        }
        .onChange(of: currentSource) {
            if openedSource?.accountID != accounts.currentAccountId { dismiss() }
        }
    }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    private func play(startingAt index: Int?, shuffle: Bool, source: LibrarySourceID) {
        guard currentSource == source, model.source == source, !model.songs.isEmpty else { return }
        player.play(
            model.songs.map(\.track), startingAt: index,
            context: QueueContext(kind: .songs, title: genre.title), shuffle: shuffle
        )
    }
}

private struct GenreContent: View {
    let genre: MusicGenre
    let songs: [LibraryTrack]
    let isLoading: Bool
    let hasError: Bool
    /// The genre has more songs than are listed.
    var isPart = false
    let refresh: @MainActor @Sendable () async -> Void
    /// The row to start from (none picks one when shuffling), and whether to shuffle.
    let play: @MainActor (Int?, Bool) -> Void
    var showsSongContextMenus = true
    @Environment(\.pageMargin) private var pageMargin

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BrowseContentTitle(title: genre.title)
                    .padding(.horizontal, pageMargin)

                PlaylistPlaybackButtons(title: genre.title, canPlay: !songs.isEmpty, play: play)
                    .wideButtons()
                    .padding(.horizontal, pageMargin)

                PlaceholderReveal(isPlaceholder: isLoading && songs.isEmpty, alignment: .leading) {
                    let slots = PlaceholderRevealTiming.standard.slots(for: songs.prefix(12).map(\.id))
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                            LibrarySongRow(
                                song: song,
                                subtitle: subtitle(song),
                                play: { play(index, false) },
                                showsContextMenu: showsSongContextMenus,
                                isLibraryList: true
                            )
                            .revealSlot(slots[song.id])
                        }
                    }
                    .padding(.horizontal, pageMargin)
                    trailingState
                } placeholder: {
                    ShimmerSkeleton(showsTitle: false, wideCount: 12)
                        .padding(.horizontal, pageMargin)
                        .accessibilityLabel("Loading songs")
                }
            }
            .padding(.bottom, 20)
            .phoneLandscapeReadingWidth()
            .frame(maxWidth: .infinity)
        }
        .refreshable { await refresh() }
        .background(Color(.systemBackground))
        .navigationTitle(genre.title)
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    @ViewBuilder
    private var trailingState: some View {
        if isLoading {
            // The placeholder stands in while the songs load.
        } else if hasError {
            PageLoadError(
                title: String(localized: "Couldn't load songs"),
                spokenRetryLabel: String(localized: "Try loading songs again"), retry: refresh
            )
            .revealSlot(0)
            .transition(.opacity)
        } else if songs.isEmpty {
            ContentUnavailableView("No songs in this genre", systemImage: "music.note")
                .revealSlot(0)
        } else if isPart {
            Text("Showing \(songs.count) songs from this genre")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }

    /// Artist and album, as on the library's Songs page.
    private func subtitle(_ song: LibraryTrack) -> String {
        [MediaTitleFormatting.artist(song.track.artist), MediaTitleFormatting.album(song.track.album)]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

@MainActor
@Observable
private final class GenreModel {
    private(set) var source: LibrarySourceID?
    private(set) var songs: [LibraryTrack] = []
    private(set) var isLoading = true
    private(set) var hasError = false
    /// The genre has more songs than the page asks for.
    private(set) var isPart = false
    private var generation = UUID()
    private static let limit = 200

    func load(genre: MusicGenre, connection: MusicAccountConnection?, source: LibrarySourceID) async {
        let request = UUID()
        generation = request
        // Pulled to load again, the list stays until the new one is here.
        if self.source != source { songs = [] }
        self.source = source
        isLoading = true
        hasError = false
        defer { if generation == request { isLoading = false } }
        guard let connection else {
            hasError = true
            return
        }
        do {
            let loaded = try await connection.musicLibrary.genreSongs(named: genre.name, limit: Self.limit)
            guard generation == request, !Task.isCancelled else { return }
            // A song is one row however many times the server lists it.
            var seen: Set<String> = []
            songs = loaded.filter { seen.insert($0.id).inserted }
            isPart = loaded.count >= Self.limit
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasError = true
        }
    }
}

private struct GenrePreview: View {
    var songs = [
        LibraryTrack(
            track: PlayableTrack(
                id: "cartographer", title: "Cartographer", artist: "Juno Reyes", album: "Paper Moons", duration: 224)),
        LibraryTrack(
            track: PlayableTrack(
                id: "fieldwork", title: "Fieldwork", artist: "Low Hum", album: "Fields", duration: 200),
            isFavorite: true),
        LibraryTrack(
            track: PlayableTrack(
                id: "kindling", title: "Kindling", artist: "The Lantern Choir", album: "Ember Season", duration: 238),
            isExplicit: true),
        LibraryTrack(
            track: PlayableTrack(
                id: "slow-weather", title: "Slow Weather", artist: "Marlowe Kane", album: "Halcyon Days", duration: 281)
        ),
    ]
    var isLoading = false
    var hasError = false

    var body: some View {
        NavigationStack {
            GenreContent(
                genre: MusicGenre(name: "Ambient"),
                songs: songs,
                isLoading: isLoading,
                hasError: hasError,
                refresh: {},
                play: { _, _ in },
                showsSongContextMenus: false
            )
        }
    }
}

#Preview("Genre") { GenrePreview() }

#Preview("Genre · Loading") { GenrePreview(songs: [], isLoading: true) }

#Preview("Genre · Empty") { GenrePreview(songs: []) }

#Preview("Genre · Error") { GenrePreview(songs: [], hasError: true) }

#Preview("Genre · Accessibility") {
    GenrePreview()
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
}

#Preview("Genre · iPad") {
    GenrePreview()
        .measuresWidePage()
        .environment(\.usesTabletLayout, true)
        .frame(width: 870, height: 834)
}
