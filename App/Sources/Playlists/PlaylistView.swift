import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// A playlist's artwork, remembered display order, playback controls and editing.
struct PlaylistView: View {
    let summary: PlaylistSummary
    let showsBackButton: Bool
    private let initialSubtitle: String
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(LibraryPlaybackCoordinator.self) private var playbackCoordinator
    @Environment(PinnedPlaylists.self) private var pins
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = PlaylistModel()
    @State private var openedSource: LibrarySourceID?
    @State private var isEditing = false
    @State private var playbackTask: Task<Void, Never>?
    @State private var playbackRequest = UUID()
    @State private var enqueueTask: Task<Void, Never>?
    @State private var enqueueRequest = UUID()
    @State private var showsPlaybackError = false
    @State private var factsPrefetch = FactsPrefetcher()
    @State private var selection = SongSelection()
    @State private var saving = SaveAsPlaylist()
    @State private var showsRename = false
    @State private var renameText = ""
    @State private var showsDeleteConfirmation = false
    /// Looked up as the question opens: read in the body, every step of a download would draw the page again.
    @State private var hasDownload = false

    init(summary: PlaylistSummary, showsBackButton: Bool = true) {
        self.summary = summary
        self.showsBackButton = showsBackButton
        initialSubtitle = PlaylistFormatting.metadata(summary)
    }

    var body: some View {
        let connection = accounts.currentMusicConnection
        let source = LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection)
        PlaylistContent(
            summary: model.detail?.summary ?? summary,
            headerTitle: model.detail?.summary.name ?? summary.name,
            detail: model.detail,
            rows: model.shownRows,
            allRows: model.rows,
            genres: model.genres,
            source: source,
            headerSubtitle: model.headerSubtitle ?? initialSubtitle,
            coverURLs: model.coverURLs.isEmpty
                ? summary.artworkURL.map { [$0] } ?? (model.detail == nil && model.isLoading ? nil : [])
                : model.coverURLs,
            sort: Binding(
                get: { model.sort },
                set: { preference in
                    isEditing = false
                    withAnimation(reduceMotion ? nil : SongbirdMotion.quick) { model.changeSort(preference) }
                }),
            isPreparingSort: model.isPreparingSort,
            isOrderReady: model.hasRestoredSort && !model.isPreparingSort && !model.isLoadingChosenGenres
                && (!model.hasError || model.sort.isDefault),
            isLoadingChosenGenres: model.isLoadingChosenGenres,
            isLoading: model.isLoading,
            hasError: model.hasError,
            isOffline: OfflinePages.isOffline(accounts: accounts),
            hasPlayableSongs: OfflinePages.canPlay(model.shownTracks, accounts: accounts),
            isSaving: model.isSaving,
            isPinned: pins.isPinned(summary.id),
            isEditing: $isEditing,
            play: { index, shuffle in
                guard openedSource == source, !model.isSaving, !model.isPreparingSort, !model.isLoadingChosenGenres,
                    let detail = model.detail, !model.rows.isEmpty
                else { return }
                startPlayback(detail: detail, index: index, shuffle: shuffle, source: source, connection: connection)
            },
            addToQueue: { next in
                guard openedSource == source, !model.isSaving, !model.isPreparingSort, !model.isLoadingChosenGenres,
                    let detail = model.detail, !model.rows.isEmpty
                else { return }
                enqueue(detail: detail, source: source, connection: connection, next: next)
            },
            toggleGenre: model.toggleGenre,
            saveAsPlaylist: {
                saving.ask(
                    for: model.genres.title(of: model.detail?.summary.name ?? summary.name),
                    songs: model.shownRows.map(\.entry.song))
            },
            togglePin: {
                guard openedSource == source else { return }
                if pins.isPinned(summary.id) {
                    pins.unpin(summary.id)
                } else {
                    pins.pin(model.detail?.summary ?? summary)
                }
            },
            retry: { await model.load(id: summary.id, connection: connection, accountID: source.accountID) },
            rowAppeared: { index in
                model.loadMore(near: index)
                prefetchFacts(around: index)
            },
            loadMore: {
                if model.nextStartIndex < model.total {
                    model.loadNextPage()
                } else {
                    Task { await model.load(id: summary.id, connection: connection, accountID: source.accountID) }
                }
            },
            edit: {
                if isEditing {
                    isEditing = false
                } else {
                    Task {
                        if await model.prepareForEditing(), openedSource == source { isEditing = true }
                    }
                }
            },
            move: model.move,
            delete: model.delete,
            rename: {
                renameText = model.detail?.summary.name ?? summary.name
                showsRename = true
            },
            deletePlaylist: {
                let downloads = DownloadManager.shared
                hasDownload =
                    downloads.accountId == accounts.currentAccountId
                    && downloads.collections.contains { $0.kind == .playlist && $0.itemId == summary.id }
                showsDeleteConfirmation = true
            },
            deleteQuestion: PlaylistDeleteQuestion(
                name: model.detail?.summary.name ?? summary.name, hasDownload: hasDownload,
                isAsked: $showsDeleteConfirmation, delete: deletePlaylist),
            showsBackButton: showsBackButton,
            isRefreshing: model.isLoading,
            isReloadingInPlace: model.isReloadingInPlace,
            // Offline an edit can't be saved, and it only ended in "Couldn't save playlist".
            supportsEditing: accounts.musicFeatures.showsPlaylistEditing && !OfflinePages.isOffline(accounts: accounts),
            supportsPins: accounts.musicFeatures.showsPlaylistPins,
            pageSongs: model.pageSongs
        )
        .songSelectionHost(selection, songs: model.shownRows.map(\.entry.song))
        .task(id: source) {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled else { return }
            if let openedSource, openedSource.accountID != source.accountID {
                model.clear()
                dismiss()
                return
            }
            openedSource = source
            isEditing = false
            // Coming back from a page pushed on top shows what loaded moments ago; pull to refresh reloads.
            if !model.isFresh(id: summary.id, source: source) {
                await model.load(id: summary.id, connection: connection, accountID: source.accountID)
            }
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("playlist-first") }
            #endif
        }
        // Ask for the sources of the songs around the visible rows as soon as they arrive, so row icons
        // don't wait to appear. Not every song: a long playlist would push its first rows out of the cache.
        // allstarr refreshed the mix this playlist publishes while it's open: reload it now.
        .onChange(of: factsStore?.mixChanges[summary.id]) {
            guard let openedSource, openedSource.accountID == accounts.currentAccountId else { return }
            Task { await model.load(id: summary.id, connection: connection, accountID: openedSource.accountID) }
        }
        .onChange(of: PlaylistFactsWindow(rows: model.shownRows, generation: factsStore?.generation), initial: true) {
            factsPrefetch.reset()
            prefetchFacts(around: factsPrefetch.index)
        }
        .onChange(of: accounts.currentAccountId) {
            playbackTask?.cancel()
            playbackRequest = UUID()
            enqueueTask?.cancel()
            enqueueRequest = UUID()
            model.clear()
            dismiss()
        }
        .alert("Rename Playlist", isPresented: $showsRename) {
            TextField("Name", text: $renameText)
                .textInputAutocapitalization(.words)
                .accessibilityLabel("Playlist name")
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = renameText
                Task {
                    // A pin keeps its own copy of the playlist, which the Library tiles and the sidebar show.
                    guard await model.rename(to: name), pins.isPinned(summary.id), let renamed = model.detail?.summary
                    else { return }
                    pins.pin(renamed)
                }
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .modifier(SaveAsPlaylistPrompt(saving: saving))
        .alert("Couldn't delete playlist", isPresented: $model.showsDeleteError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
        .alert("Couldn't save playlist", isPresented: $model.showsEditError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your change couldn't be saved. Try again.")
        }
        .alert("Couldn't load all songs", isPresented: $showsPlaybackError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again. Songs already loaded can keep playing.")
        }
        .alert("Couldn't save the sort order", isPresented: $model.showsSortError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("It stays until you leave this playlist.")
        }
        .alert("Couldn't sort playlist", isPresented: $model.showsSortFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Some of its songs couldn't be loaded. Check your connection and try again.")
        }
        .alert("Couldn't load all songs", isPresented: $model.showsGenreFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The genre is off again. Check your connection and try again.")
        }
    }

    private func deletePlaylist() async {
        guard await model.deletePlaylist() else { return }
        if pins.isPinned(summary.id) { pins.unpin(summary.id) }
        dismiss()
        // With its page gone, the saved songs could only be found and removed in Settings.
        if hasDownload { await DownloadManager.shared.remove(playlistId: summary.id) }
    }

    private func startPlayback(
        detail: PlaylistDetail, index: Int?, shuffle: Bool, source: LibrarySourceID, connection: MusicAccountConnection?
    ) {
        let context = QueueContext(
            kind: .playlist, id: summary.id, title: model.genres.title(of: detail.summary.name))
        // Before the connection is asked for: opened offline, the app has none, and Play did nothing.
        if OfflinePages.isOffline(accounts: accounts) {
            // Offline only the playlist's songs on this iPhone play, and no more of it is fetched.
            guard let here = OfflinePages.onPhone(model.shownTracks, startingAt: index, accountID: source.accountID)
            else { return }
            playbackTask?.cancel()
            enqueueTask?.cancel()
            enqueueRequest = UUID()
            playbackRequest = UUID()
            let requestToken = player.beginPlaybackRequest()
            let start = here.start ?? (shuffle ? Int.random(in: here.tracks.indices) : 0)
            player.play(here.tracks, startingAt: start, context: context, shuffle: shuffle, requestToken: requestToken)
            return
        }
        guard let connection else { return }
        playbackTask?.cancel()
        enqueueTask?.cancel()
        enqueueRequest = UUID()
        let operation = UUID()
        playbackRequest = operation
        let requestToken = player.beginPlaybackRequest()
        if !model.sort.isDefault || model.genres.isOn || model.nextStartIndex >= model.total {
            let tracks = model.shownTracks
            let start = index ?? (shuffle ? Int.random(in: tracks.indices) : 0)
            player.play(tracks, startingAt: start, context: context, shuffle: shuffle, requestToken: requestToken)
            return
        }
        let library = connection.musicLibrary
        let offset = model.nextStartIndex
        let total = max(model.total, detail.entries.count)
        let start = index ?? (shuffle ? Int.random(in: 0..<total) : 0)
        if detail.entries.indices.contains(start) {
            player.play(
                detail.entries.map(\.song.track), startingAt: start, context: context, shuffle: shuffle,
                requestToken: requestToken)
            playbackCoordinator.continueLoading(
                library: library, playlistID: detail.summary.id, offset: offset, total: total,
                seen: Set(detail.entries.map(\.id)), context: context, accounts: accounts, player: player,
                requestToken: requestToken
            ) {
                guard playbackIsCurrent(operation, source: source), player.playbackRequestToken == requestToken else {
                    return
                }
                showsPlaybackError = true
            }
            return
        }
        let generation = player.playGeneration
        playbackTask = Task {
            do {
                let pageStart = start / 200 * 200
                let page = try await library.playlistEntries(id: detail.summary.id, startIndex: pageStart, limit: 200)
                try Task.checkCancellation()
                guard playbackIsCurrent(operation, source: source), player.playGeneration == generation,
                    player.playbackRequestToken == requestToken
                else { return }
                guard page.entries.indices.contains(start - pageStart) else {
                    showsPlaybackError = true
                    return
                }
                player.play(
                    page.entries.map(\.song.track), startingAt: start - pageStart, context: context, shuffle: shuffle,
                    requestToken: requestToken)
                playbackCoordinator.continueLoading(
                    library: library, playlistID: detail.summary.id, offset: 0, total: page.total,
                    skipping: pageStart..<(pageStart + page.entries.count), seen: Set(page.entries.map(\.id)),
                    context: context, accounts: accounts, player: player, requestToken: requestToken
                ) {
                    guard playbackIsCurrent(operation, source: source), player.playbackRequestToken == requestToken
                    else { return }
                    showsPlaybackError = true
                }
            } catch {
                guard !Task.isCancelled, playbackIsCurrent(operation, source: source),
                    player.playGeneration == generation,
                    player.playbackRequestToken == requestToken
                else { return }
                showsPlaybackError = true
            }
        }
    }

    private func enqueue(
        detail: PlaylistDetail, source: LibrarySourceID, connection: MusicAccountConnection?, next: Bool
    ) {
        if OfflinePages.isOffline(accounts: accounts) {
            // Offline the server can't be asked for the rest, and a song not on this iPhone can't play: what is
            // here goes to the queue, in the order shown, as Play does.
            enqueueTask?.cancel()
            enqueueRequest = UUID()
            guard let here = OfflinePages.onPhone(model.shownTracks, startingAt: nil, accountID: source.accountID)
            else { return }
            next ? player.playNext(here.tracks) : player.playLast(here.tracks)
            QueueConfirmation.show(next: next)
            return
        }
        guard let connection else { return }
        enqueueTask?.cancel()
        let operation = UUID()
        enqueueRequest = operation
        let previousContext = player.queue.context
        let shownTracks = model.sort.isDefault && !model.genres.isOn ? nil : model.shownTracks
        enqueueTask = Task {
            do {
                let tracks: [PlayableTrack]
                if let shownTracks {
                    tracks = shownTracks
                } else {
                    let playlist = try await connection.musicLibrary.playlist(id: detail.summary.id)
                    tracks = await Task.detached(priority: .userInitiated) { playlist.entries.map(\.song.track) }.value
                }
                try Task.checkCancellation()
                guard enqueueRequest == operation, isCurrentSource(source), player.queue.context == previousContext
                else { return }
                next ? player.playNext(tracks) : player.playLast(tracks)
                QueueConfirmation.show(next: next)
            } catch {
                guard !Task.isCancelled, enqueueRequest == operation, isCurrentSource(source) else { return }
                showsPlaybackError = true
            }
        }
    }

    private func prefetchFacts(around index: Int) {
        let rows = model.shownRows
        factsPrefetch.prefetch(count: rows.count, around: index, into: factsStore) { rows[$0].entry.song.id }
    }

    private func playbackIsCurrent(_ operation: UUID, source: LibrarySourceID) -> Bool {
        playbackRequest == operation && isCurrentSource(source)
    }

    /// The server's other address, taken when the phone leaves home, doesn't undo a tap: only another account does.
    private func isCurrentSource(_ source: LibrarySourceID) -> Bool {
        source.accountID == accounts.currentAccountId
    }
}

/// What changes the facts window: the rows' count or order, or a new facts store.
private struct PlaylistFactsWindow: Equatable {
    let count: Int
    let first: String?
    let last: String?
    let generation: UUID?

    init(rows: [PlaylistDisplayRow], generation: UUID?) {
        count = rows.count
        first = rows.first?.id
        last = rows.last?.id
        self.generation = generation
    }
}

struct PlaylistContent: View {
    let summary: PlaylistSummary
    let headerTitle: String
    let detail: PlaylistDetail?
    /// The songs on the page: with a genre chosen, only that genre's.
    let rows: [PlaylistDisplayRow]
    let allRows: [PlaylistDisplayRow]
    var genres = GenreFilter()
    let source: LibrarySourceID
    let headerSubtitle: String
    /// Nil while they aren't known.
    let coverURLs: [URL]?
    @Binding var sort: PlaylistSortPreference
    let isPreparingSort: Bool
    let isOrderReady: Bool
    var isLoadingChosenGenres = false
    let isLoading: Bool
    let hasError: Bool
    /// Offline, a playlist nothing was kept of shows its rows' places empty and still, not an error to retry.
    var isOffline = false
    /// False offline when none of its songs is on the phone, so Play has nothing to start.
    var hasPlayableSongs = true
    let isSaving: Bool
    let isPinned: Bool
    @Binding var isEditing: Bool
    let play: @MainActor (Int?, Bool) -> Void
    /// Play Next when true, Play Last when false.
    let addToQueue: (_ next: Bool) -> Void
    var toggleGenre: (SongGenre.ID) -> Void = { _ in }
    var saveAsPlaylist: () -> Void = {}
    let togglePin: () -> Void
    let retry: @MainActor @Sendable () async -> Void
    let rowAppeared: (Int) -> Void
    let loadMore: () -> Void
    let edit: () -> Void
    let move: (IndexSet, Int) -> Void
    let delete: (IndexSet) -> Void
    var rename: () -> Void = {}
    var deletePlaylist: () -> Void = {}
    var deleteQuestion: PlaylistDeleteQuestion?
    var showsBackButton = true
    var isRefreshing = false
    /// A reload behind the rows leaves Sort usable: choosing an order replaces the reload.
    var isReloadingInPlace = false
    var supportsEditing = true
    var supportsPins = true
    var pageSongs = PlaylistPageSongs()
    @State private var adding = PlaylistAdding()
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.readingContentWidth) private var readingContentWidth
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageMargin) private var pageMargin
    @State private var barScroll = DetailBarScroll()

    private var canPlay: Bool { isOrderReady && !rows.isEmpty && !isSaving && hasPlayableSongs }

    var body: some View {
        WideDetailColumns {
            header
        } content: {
            content.followsDetailCover(scroll: barScroll)
        }
        .detailBar(
            DetailBar(
                title: headerTitle, covers: coverURLs, canPlay: canPlay,
                isPlaying: { [id = summary.id, chosen = genres.isOn ? genres.title(of: headerTitle) : nil] in
                    // With a genre chosen, Play starts its songs, also while the whole playlist plays.
                    $0.kind == .playlist && $0.id == id && (chosen == nil || $0.title == chosen)
                }, play: play
            ) { PlaylistMosaic(urls: coverURLs ?? []) }, scroll: barScroll
        ) { navigationControls }
        .modifier(
            PlaylistAddingHost(
                adding: adding, playlist: summary, songs: pageSongs,
                isOffered: supportsEditing && detail?.canEdit == true, isBusy: isEditing || isSaving, reload: retry)
        )
    }

    private var header: some View {
        PlaylistHeader(
            kind: String(localized: "PLAYLIST"), title: headerTitle, facts: headerSubtitle, coverURLs: coverURLs
        ) {
            // The playlist's own order needs no line, and an empty one left a gap above Play.
            if let sortDescription = sort.subtitle {
                PlaylistSortLine(text: sortDescription, isPreparing: isPreparingSort)
            }
        } actions: {
            VStack(spacing: 12) {
                DetailButtons(title: headerTitle, canPlay: canPlay, play: play) {
                    PlaylistDownloadButton(playlist: summary, detail: wholeDetail)
                }
                actionChips
            }
        }
    }

    /// Whether it is known which chips there are: with the songs, and Add Songs a moment after them.
    private var knowsActionChips: Bool {
        detail.map { !(supportsEditing && $0.canEdit) || adding.isOffered } ?? false
    }

    /// The row comes in finished. With Sort standing there from the beginning, it slid to its place while the others
    /// appeared around it.
    private var actionChips: some View {
        ZStack {
            PlaylistActionChips {
                if supportsEditing, detail?.canEdit == true {
                    PlaylistAddSongsButton(adding: adding).disabled(isEditing)
                    editChip
                }
                sortMenu
            } last: {
                if supportsEditing, detail?.canEdit == true {
                    Button("Rename", systemImage: "character.cursor.ibeam", action: rename)
                        .disabled(isSaving || isRefreshing || isPreparingSort)
                        .accessibilityLabel("Rename…")
                }
            }
            // Until then it only keeps its room.
            .opacity(knowsActionChips ? 1 : 0)
            .id(knowsActionChips)
            .transition(.opacity)
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: knowsActionChips)
    }

    private var editChip: some View {
        PlaylistEditChip(isEditing: isEditing, toggle: edit)
            .disabled(!isEditing && (isSaving || isRefreshing || isPreparingSort))
    }

    /// The playlist with all its songs; nil while the page has only the first of a long one.
    private var wholeDetail: PlaylistDetail? {
        detail.flatMap { $0.entries.count >= $0.summary.songCount ? $0 : nil }
    }

    private var content: some View {
        List {
            if !showsSideColumn {
                header
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if detail != nil {
                if !genres.chips.isEmpty {
                    genreRow
                }
                ForEach(rows) { row in
                    // One view per song by its type alone. A list counts the views of every row before it changes
                    // anything, and a row whose modifiers decide what to show can only be counted by building it:
                    // each update of the page (the tab bar changing size, a reload) built every row of a long
                    // playlist, and froze for as long as that took.
                    ZStack {
                        PlaylistSongRow(row: row, source: source) { if !isEditing { play(row.index, false) } }
                            .equatable()
                            // The skeleton row can't outlive the list's diff, so each song covers its own placeholder row.
                            .revealSlot(row.index, over: row.index < 6 ? ShimmerSkeletonRow(index: row.index) : nil)
                            .disabled(!isOrderReady)
                            // Not disabled while editing: grey names look like songs that can't be played.
                            .allowsHitTesting(!isEditing)
                            .modifier(LovedSongMark(song: row.entry.song, gutterWidth: pageMargin))
                            // The trailing side is the list's delete only while editing; otherwise the row swipes
                            // both ways, as an album's rows do.
                            .songContextMenu(
                                row.entry.song, swipes: isEditing ? [.leading] : [.leading, .trailing],
                                swipeGutter: pageMargin, moreInset: 0
                            )
                            // Outside the star and the … button, which stand in the middle of what they are given.
                            // Beside the header the first song's cover starts level with the playlist's.
                            .padding(.top, row.index > 0 ? 0 : showsSideColumn ? 4 : 6)
                    }
                    .deleteDisabled(!canEditEntries)
                    .moveDisabled(!canEditEntries)
                    .listRowInsets(EdgeInsets(top: 0, leading: pageMargin, bottom: 0, trailing: pageMargin))
                    .listRowSeparator(.hidden)
                    // The header's colors end behind the first songs. A row being moved lies over the others.
                    .listRowBackground(isEditing ? Color(.systemBackground) : Color.clear)
                    .onAppear {
                        rowAppeared(row.index)
                        if !genres.isOn { adding.rowAppeared(row.index) }
                    }
                }
                .onMove(perform: canEditEntries ? move : nil)
                .onDelete(perform: canEditEntries ? delete : nil)
                if allRows.isEmpty, !isRefreshing, !isPreparingSort, !hasError {
                    PlaylistWithoutSongs(adding: adding)
                        .padding(.top, 24)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                PlaylistSuggestionRows(adding: adding, isHidden: isEditing || genres.isOn)
                if hasError {
                    InlineLoadError(
                        message: String(localized: "Couldn't load playlist"),
                        spokenRetryLabel: String(localized: "Try loading playlist again"),
                        retry: {
                            if sort.isDefault { loadMore() } else { await retry() }
                        }
                    )
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .transition(.opacity)
                }
            } else if isLoading {
                ShimmerSkeleton(showsTitle: false, wideCount: 12)
                    .padding(.top, showsSideColumn ? 4 : 6)
                    .accessibilityLabel("Loading playlist")
                    .listRowInsets(EdgeInsets(top: 0, leading: pageMargin, bottom: 0, trailing: pageMargin))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if hasError, isOffline {
                SavedPagePlaceholder()
                    .padding(.top, showsSideColumn ? 4 : 6)
                    .listRowInsets(EdgeInsets(top: 0, leading: pageMargin, bottom: 0, trailing: pageMargin))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if hasError {
                InlineLoadError(
                    message: String(localized: "Couldn't load playlist"),
                    spokenRetryLabel: String(localized: "Try loading playlist again"), retry: retry
                )
                .frame(maxWidth: .infinity)
                .revealSlot(0)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .placeholderReveal(isPlaceholder: detail == nil && isLoading)
        .listStyle(.plain)
        // On a phone's side the header's colors go out to the screen's edges, past the songs' width.
        .scrollClipDisabled(isPhoneLandscape)
        .frame(maxWidth: readingContentWidth)
        .frame(maxWidth: .infinity)
        .contentMargins(.top, 0, for: .scrollContent)
        .environment(\.editMode, .constant(isEditing ? .active : .inactive))
        .environment(\.songListIsEdited, isEditing)
        .scrollContentBackground(.hidden)
        .refreshesItself(automatically: !isEditing && !isSaving) {
            guard !isSaving else { return }
            await retry()
        }
        .tint(SongbirdColor.accent)
    }

    /// Over the header's colors, which reach behind it.
    private var genreRow: some View {
        GenreFilterRow(
            filter: genres, songCount: rows.count, isLoadingRest: isLoadingChosenGenres,
            unselectedFill: Color(.secondarySystemFill), toggle: toggleGenre,
            save: supportsEditing ? saveAsPlaylist : nil
        )
        // A list centers a row lower than its least height. The chips alone were one, and moved up when a genre was
        // chosen and the line under them made the row taller.
        .padding(.top, SongbirdSpacing.xs)
        .padding(.bottom, genres.isOn ? 0 : SongbirdSpacing.xs)
        .disabled(isEditing || isSaving || isPreparingSort)
        .revealSlot(0)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private var canEditEntries: Bool {
        supportsEditing && isEditing && !genres.isOn && sort.isDefault && detail?.canEdit == true && !isSaving
            && !isRefreshing
            && !isPreparingSort
    }

    @ToolbarContentBuilder
    private var navigationControls: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isEditing {
                // Also here, where it is in reach at every song.
                Button(action: edit) {
                    navigationIcon("checkmark")
                }
                .tint(nil)
                .accessibilityLabel("Done editing playlist")
            }
            // In the order of the menu a touch and hold on the playlist opens, with what only its own page can do.
            Menu {
                let canQueue = isOrderReady && !rows.isEmpty && !isSaving && hasPlayableSongs
                ControlGroup {
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { addToQueue(true) }
                        .disabled(!canQueue)
                    Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { addToQueue(false) }
                        .disabled(!canQueue)
                }
                Section {
                    Button("Shuffle", systemImage: "shuffle") { play(nil, true) }
                        .disabled(!canQueue)
                    if genres.isOn, supportsEditing {
                        Button("Save as Playlist", systemImage: "text.badge.plus", action: saveAsPlaylist)
                            .disabled(isLoadingChosenGenres)
                    }
                    if supportsEditing, detail?.canEdit == true {
                        if !isEditing {
                            PlaylistAddSongsButton(adding: adding)
                            Button("Edit Playlist", systemImage: "pencil", action: edit)
                                .disabled(isSaving || isRefreshing || isPreparingSort)
                                .accessibilityLabel("Edit playlist")
                        }
                        Button("Rename…", systemImage: "character.cursor.ibeam", action: rename)
                            .disabled(isSaving || isRefreshing || isPreparingSort)
                    }
                    // Also here: from the middle of a long playlist the buttons under its name are far away.
                    sortMenu
                }
                Section {
                    if supportsPins {
                        Button(
                            isPinned ? String(localized: "Unpin") : String(localized: "Pin to Top"),
                            systemImage: isPinned ? "pin.slash" : "pin", action: togglePin)
                    }
                    PlaylistHideMenuItem(playlist: summary)
                    PlaylistDownloadMenuItems(playlist: summary, detail: wholeDetail)
                }
                if supportsEditing, detail?.canDelete == true {
                    Section {
                        Button("Delete Playlist", systemImage: "trash", role: .destructive, action: deletePlaylist)
                            .disabled(isSaving || isRefreshing)
                    }
                }
            } label: {
                navigationIcon("ellipsis")
            }
            .tint(nil)
            .accessibilityLabel("More playlist actions")
            .modifier(PlaylistDeleteQuestionPlace(question: deleteQuestion))
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker(
                "Sort by",
                selection: Binding(
                    get: { sort.option },
                    set: { sort = PlaylistSortPreference(option: $0, isReversed: sort.isReversed) }
                )
            ) {
                ForEach(PlaylistSortOption.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.inline)
            Toggle(
                "Reverse Order",
                isOn: Binding(
                    get: { sort.isReversed },
                    set: { sort = PlaylistSortPreference(option: sort.option, isReversed: $0) }
                ))
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        // Songs can only be moved in the playlist's own order.
        .disabled(isEditing || isSaving || isLoadingChosenGenres || (isRefreshing && !isReloadingInPlace))
        .accessibilityLabel("Sort playlist")
        .accessibilityValue(sort.option.title)
    }

    private func navigationIcon(_ name: String) -> some View {
        Image(systemName: name)
            .foregroundStyle(.primary)
            .accessibilityHidden(true)
    }
}

private struct PlaylistSongRow: View, Equatable {
    let row: PlaylistDisplayRow
    let source: LibrarySourceID?
    let play: () -> Void
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.usesTabletLayout) private var usesTabletLayout

    private var song: LibraryTrack { row.entry.song }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.source == rhs.source
    }

    var body: some View {
        HStack(spacing: 0) {
            button
            // The "…" comes from the row's menu (`songContextMenu(moreInset:)`).
            SongRowMoreSpace()
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator))
                .frame(height: 0.5)
                .padding(.leading, 56)
        }
    }

    private var button: some View {
        Button(action: play) {
            SongRowLabel(
                song: song, subtitle: row.subtitle, keepsToOneLine: true,
                // Facts arrive later; reserve the source and kept-copy width before they do.
                accessoryWidth: accounts?.currentMusicConnection?.isAllstarr == true ? 52 : 0,
                besideAlbum: MediaTitleFormatting.artist(song.track.artist)
            )
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight, isEnabled: usesTabletLayout)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(row.accessibilityLabel)
        .saysWhilePlaying(song.track)
        .accessibilityHint("Play from this song")
    }
}

#if DEBUG
private struct PlaylistPreviewContent: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    PlaylistHeader(
                        kind: "PLAYLIST", title: "Night Drives", facts: "32 songs · 2 hr 4 min · Updated Oct 28",
                        coverURLs: []
                    ) {
                        DetailButtons(title: "Night Drives", canPlay: true, play: { _, _ in })
                    }
                    SongRowsPreview {
                        PlaylistSongRow(
                            row: PlaylistDisplayRow(
                                entry: PlaylistDetail.Entry(
                                    id: "kindling-entry",
                                    song: LibraryTrack(
                                        track: PlayableTrack(
                                            id: "kindling", title: "Kindling", artist: "The Lantern Choir",
                                            album: "Ember Season", duration: 238
                                        ), isFavorite: true)), index: 0
                            ), source: nil
                        ) {}
                        .modifier(
                            LovedSongMark(
                                song: LibraryTrack(
                                    track: PlayableTrack(
                                        id: "kindling", title: "Kindling", artist: "The Lantern Choir",
                                        duration: 238
                                    ), isFavorite: true), gutterWidth: 16)
                        )
                        .songContextMenu(
                            LibraryTrack(
                                track: PlayableTrack(
                                    id: "kindling", title: "Kindling", artist: "The Lantern Choir", duration: 238),
                                isFavorite: true), swipeGutter: 16, moreInset: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                }
            }
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .background(Color(.systemBackground))
        }
    }
}

#Preview("Playlist header") {
    PlaylistPreviewContent()
        .preferredColorScheme(.light)
}

#Preview("Playlist · Dark") {
    PlaylistPreviewContent()
        .preferredColorScheme(.dark)
}

#Preview("Playlist · Landscape", traits: .fixedLayout(width: 844, height: 390)) {
    PlaylistPreviewContent()
        .environment(\.verticalSizeClass, .compact)
        .preferredColorScheme(.dark)
}

#Preview("Playlist · Accessibility") {
    PlaylistPreviewContent()
        .environment(\.dynamicTypeSize, .accessibility5)
        .preferredColorScheme(.dark)
}

#Preview("Playlist · iPad", traits: .fixedLayout(width: 1_024, height: 1_000)) {
    PlaylistPreviewContent()
        .measuresWidePage()
        .environment(\.usesTabletLayout, true)
}
#endif

/// Asked before a playlist is deleted, like every other removal: it is gone from the server for every device.
struct PlaylistDeleteQuestion {
    let name: String
    let hasDownload: Bool
    @Binding var isAsked: Bool
    let delete: @MainActor () async -> Void
}

/// Puts the question at the button whose menu asked it. On the whole page, an iPad pointed at the page's edge.
private struct PlaylistDeleteQuestionPlace: ViewModifier {
    let question: PlaylistDeleteQuestion?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Delete \(question?.name ?? "")?", isPresented: question?.$isAsked ?? .constant(false),
            titleVisibility: .visible
        ) {
            Button("Delete Playlist", role: .destructive) { Task { await question?.delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            if question?.hasDownload == true {
                Text(
                    "It's removed from your server for every device, and its download from this \(ThisDevice.name). The songs stay in your library."
                )
            } else {
                Text("It's removed from your server for every device. The songs stay in your library.")
            }
        }
    }
}
