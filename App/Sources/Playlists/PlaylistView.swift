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
            rows: model.rows,
            source: source,
            headerSubtitle: model.headerSubtitle ?? initialSubtitle,
            coverURLs: model.coverURLs.isEmpty ? summary.artworkURL.map { [$0] } ?? [] : model.coverURLs,
            sort: Binding(
                get: { model.sort },
                set: { preference in
                    isEditing = false
                    withAnimation(reduceMotion ? nil : SongbirdMotion.quick) { model.changeSort(preference) }
                }),
            isPreparingSort: model.isPreparingSort,
            isOrderReady: model.hasRestoredSort && !model.isPreparingSort && (!model.hasError || model.sort.isDefault),
            isLoading: model.isLoading,
            hasError: model.hasError,
            isOffline: OfflinePages.isOffline(accounts: accounts),
            hasPlayableSongs: OfflinePages.canPlay(model.displayedTracks, accounts: accounts),
            isSaving: model.isSaving,
            isPinned: pins.isPinned(summary.id),
            isEditing: $isEditing,
            play: { index, shuffle in
                guard openedSource == source, !model.isSaving, !model.isPreparingSort,
                    let detail = model.detail, !model.rows.isEmpty
                else { return }
                startPlayback(detail: detail, index: index, shuffle: shuffle, source: source, connection: connection)
            },
            addToQueue: { next in
                guard openedSource == source, !model.isSaving, !model.isPreparingSort,
                    let detail = model.detail, !model.rows.isEmpty
                else { return }
                enqueue(detail: detail, source: source, connection: connection, next: next)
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
            isWhole: model.nextStartIndex >= model.total
        )
        .songSelectionHost(selection, songs: model.rows.map(\.entry.song))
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
        .onChange(of: PlaylistFactsWindow(rows: model.rows, generation: factsStore?.generation), initial: true) {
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
        let context = QueueContext(kind: .playlist, id: summary.id, title: detail.summary.name)
        // Before the connection is asked for: opened offline, the app has none, and Play did nothing.
        if OfflinePages.isOffline(accounts: accounts) {
            // Offline only the playlist's songs on this iPhone play, and no more of it is fetched.
            guard let here = OfflinePages.onPhone(model.displayedTracks, startingAt: index, accountID: source.accountID)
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
        if !model.sort.isDefault || model.nextStartIndex >= model.total {
            let tracks = model.displayedTracks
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
            guard let here = OfflinePages.onPhone(model.displayedTracks, startingAt: nil, accountID: source.accountID)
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
        let displayedTracks = model.sort.isDefault ? nil : model.displayedTracks
        enqueueTask = Task {
            do {
                let tracks: [PlayableTrack]
                if let displayedTracks {
                    tracks = displayedTracks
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
        let rows = model.rows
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

private struct PlaylistContent: View {
    let summary: PlaylistSummary
    let headerTitle: String
    let detail: PlaylistDetail?
    let rows: [PlaylistDisplayRow]
    let source: LibrarySourceID
    let headerSubtitle: String
    let coverURLs: [URL]
    @Binding var sort: PlaylistSortPreference
    let isPreparingSort: Bool
    let isOrderReady: Bool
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
    /// All of its songs are on the page, not only the first pages of them.
    var isWhole = true
    @State private var adding = PlaylistAdding()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.readingContentWidth) private var readingContentWidth
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var headerScroll = PlaylistHeaderScroll()
    @State private var palette: ArtworkPalette?
    @State private var coverIsUnderStatusBar = true
    /// What the phone's top buttons stand on.
    @State private var headerUnderBar = HeaderUnderBar.picture(eighth: 1)

    /// The cover's colors, at once when the cover was on screen before, so a wide page's header opens in them.
    private var shownPalette: ArtworkPalette? {
        palette ?? (widePage == nil ? nil : ArtworkPalette.known(for: coverURLs.first))
    }

    /// The phone's cover reaches under the bar, whose buttons then take their color from it. A wide page's header is as
    /// light or dark as the page.
    private var coverIsUnderBar: Bool { coverIsUnderStatusBar && widePage == nil && !isPhoneLandscape }

    private var navigationColorScheme: ColorScheme? {
        // The cover fades into the page's own color.
        guard widePage == nil, !isPhoneLandscape, case .picture(let eighth) = headerUnderBar, let palette else {
            return nil
        }
        return palette.isDark(inEighth: eighth) ? .dark : .light
    }

    var body: some View {
        GeometryReader { geometry in
            // How far the page scrolls until its songs reach the bar.
            let headerEnd =
                widePage.map(\.detailCoverSize)
                ?? PlaylistCoverHeader.portraitCoverHeight(for: geometry.size.width) - geometry.safeAreaInsets.top
            WideDetailColumns(tint: CoverTint(shownPalette).background) {
                header(width: geometry.size.width, topInset: 0)
            } content: {
                content(width: geometry.size.width, topInset: geometry.safeAreaInsets.top)
                    .scrollBarBelowTopBar(usesTabletLayout || isPhoneLandscape ? 0 : geometry.safeAreaInsets.top)
                    .ignoresSafeArea(.container, edges: usesTabletLayout || isPhoneLandscape ? [] : .top)
                    // No system haze over the cover: the bar follows the art instead, and the haze returns
                    // once the page has scrolled past the cover.
                    .scrollEdgeEffectHidden(coverIsUnderBar, for: .top)
                    .onScrollGeometryChange(for: Bool.self) { [isWide = widePage != nil] scrollGeometry in
                        // Only the phone's cover changes the bar, so a wide page needn't be drawn again for it.
                        guard !isWide else { return true }
                        return !isPhoneLandscape
                            && scrollGeometry.contentOffset.y + scrollGeometry.contentInsets.top < headerEnd
                    } action: { _, isUnderStatusBar in
                        withAnimation(reduceMotion ? nil : SongbirdMotion.quick) {
                            coverIsUnderStatusBar = isUnderStatusBar
                        }
                    }
                    .onScrollGeometryChange(for: HeaderUnderBar.self) {
                        [isPhonePage = widePage == nil && !isPhoneLandscape] scrollGeometry in
                        guard isPhonePage else { return .picture(eighth: 1) }
                        return HeaderUnderBar(
                            scrolled: scrollGeometry.contentOffset.y + scrollGeometry.contentInsets.top,
                            topInset: geometry.safeAreaInsets.top,
                            height: PlaylistCoverHeader.portraitCoverHeight(for: geometry.size.width),
                            pictureEnds: PlaylistCoverHeader.pictureEnds)
                    } action: { _, part in
                        // Eased: the buttons turned black in one frame.
                        withAnimation(reduceMotion ? nil : SongbirdMotion.quick) { headerUnderBar = part }
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        max(0, -(geometry.contentOffset.y + geometry.contentInsets.top))
                    } action: { _, distance in
                        headerScroll.pullDown = distance
                    }
                    .onScrollGeometryChange(for: CGFloat.self) { [isWide = widePage != nil] geometry in
                        isWide ? max(-headerEnd, -(geometry.contentOffset.y + geometry.contentInsets.top)) : 0
                    } action: { _, top in
                        headerScroll.top = top
                    }
                    .background(alignment: .top) {
                        if widePage != nil, !showsSideColumn {
                            PlaylistHeaderBand(scroll: headerScroll, tint: CoverTint(shownPalette).background)
                        }
                    }
            }
            .navigationTitle(summary.name)
            .hiddenNavigationTitle()
            .toolbar { navigationControls }
            .toolbarColorScheme(navigationColorScheme, for: .navigationBar)
        }
        .background(Color(.systemBackground))
        .modifier(
            PlaylistAddingHost(
                adding: adding, playlist: summary, rows: rows, isWhole: isWhole,
                isOffered: supportsEditing && detail?.canEdit == true, isBusy: isEditing || isSaving, reload: retry)
        )
        .task(id: MixPresentation.mosaicCovers(coverURLs)) {
            let loaded = await PlaylistMosaic.palette(for: coverURLs)
            guard !Task.isCancelled else { return }
            palette = loaded
        }
    }

    private func header(width: CGFloat, topInset: CGFloat) -> some View {
        PlaylistHeader(
            title: headerTitle,
            subtitle: headerSubtitle,
            coverURLs: coverURLs,
            width: width,
            topInset: topInset,
            pullDown: 0,
            canPlay: isOrderReady && !rows.isEmpty && !isSaving && hasPlayableSongs,
            play: play,
            titleMoved: { _ in },
            sortDescription: sort.subtitle,
            isPreparingSort: isPreparingSort,
            scroll: headerScroll,
            palette: shownPalette
        )
    }

    private func content(width: CGFloat, topInset: CGFloat) -> some View {
        List {
            if !showsSideColumn {
                header(width: width, topInset: topInset)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if detail != nil {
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
                    .listRowBackground(Color(.systemBackground))
                    .onAppear {
                        rowAppeared(row.index)
                        adding.rowAppeared(row.index)
                    }
                }
                .onMove(perform: canEditEntries ? move : nil)
                .onDelete(perform: canEditEntries ? delete : nil)
                if rows.isEmpty, !isRefreshing, !isPreparingSort, !hasError {
                    PlaylistWithoutSongs(adding: adding)
                        .padding(.top, 24)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                PlaylistSuggestionRows(adding: adding, isEditing: isEditing)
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
                    .transition(.opacity)
                }
            } else if isLoading {
                ShimmerSkeleton(showsTitle: false, wideCount: 12)
                    .padding(.top, showsSideColumn ? 4 : 6)
                    .accessibilityLabel("Loading playlist")
                    .listRowInsets(EdgeInsets(top: 0, leading: pageMargin, bottom: 0, trailing: pageMargin))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color(.systemBackground))
            } else if hasError, isOffline {
                SavedPagePlaceholder()
                    .padding(.top, showsSideColumn ? 4 : 6)
                    .listRowInsets(EdgeInsets(top: 0, leading: pageMargin, bottom: 0, trailing: pageMargin))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color(.systemBackground))
            } else if hasError {
                InlineLoadError(
                    message: String(localized: "Couldn't load playlist"),
                    spokenRetryLabel: String(localized: "Try loading playlist again"), retry: retry
                )
                .frame(maxWidth: .infinity)
                .revealSlot(0)
                .listRowSeparator(.hidden)
            }
        }
        .placeholderReveal(isPlaceholder: detail == nil && isLoading)
        .listStyle(.plain)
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

    private var canEditEntries: Bool {
        supportsEditing && isEditing && sort.isDefault && detail?.canEdit == true && !isSaving && !isRefreshing
            && !isPreparingSort
    }

    @ToolbarContentBuilder
    private var navigationControls: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isEditing {
                // In the sort button's place: songs can only be moved in the playlist's own order.
                Button(action: edit) {
                    navigationIcon("checkmark")
                }
                .tint(nil)
                .accessibilityLabel("Done editing playlist")
            } else {
                sortMenu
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
                }
                Section {
                    if supportsPins {
                        Button(
                            isPinned ? String(localized: "Unpin") : String(localized: "Pin to Top"),
                            systemImage: isPinned ? "pin.slash" : "pin", action: togglePin)
                    }
                    PlaylistHideMenuItem(playlist: summary)
                    PlaylistDownloadMenuItems(
                        playlist: summary,
                        detail: detail.flatMap { $0.entries.count >= $0.summary.songCount ? $0 : nil })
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

    /// In the top bar, where every list page keeps it; it was inside the menu beside it.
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
            navigationIcon("arrow.up.arrow.down")
        }
        .tint(nil)
        .disabled(isSaving || (isRefreshing && !isReloadingInPlace))
        .accessibilityLabel("Sort playlist")
        .accessibilityValue(sort.option.title)
    }

    private func navigationIcon(_ name: String) -> some View {
        Image(systemName: name)
            .foregroundStyle(.primary)
            .accessibilityHidden(true)
    }
}

@MainActor
@Observable
private final class PlaylistHeaderScroll {
    var pullDown: CGFloat = 0
    /// Where a wide page's header starts: under the bar at rest, lower when pulled, higher once scrolled.
    var top: CGFloat = 0
}

/// A wide page's color above its header, behind the bars and in a pull past the top. The header can't draw it there
/// itself, as an album's does: it is a row of a list, which ends where the row does.
private struct PlaylistHeaderBand: View {
    let scroll: PlaylistHeaderScroll
    let tint: Color
    private static let height: CGFloat = 1_000
    /// Reaches some way behind the header, so a quick pull opens no gap between the two.
    private static let overlap: CGFloat = 60

    var body: some View {
        tint
            .frame(height: Self.height)
            .offset(y: scroll.top + Self.overlap - Self.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct PlaylistHeader: View {
    let title: String
    let subtitle: String
    let coverURLs: [URL]
    let width: CGFloat
    let topInset: CGFloat
    let pullDown: CGFloat
    let canPlay: Bool
    let play: @MainActor (Int?, Bool) -> Void
    let titleMoved: (CGFloat) -> Void
    var sortDescription: String? = nil
    var isPreparingSort = false
    var scroll: PlaylistHeaderScroll? = nil
    var palette: ArtworkPalette? = nil
    @Environment(\.widePage) private var widePage
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.readingContentWidth) private var readingContentWidth
    @ScaledMetric(relativeTo: .caption) private var statusHeight = 20

    var body: some View {
        if widePage != nil {
            PlaylistWideHeader(
                eyebrow: String(localized: "PLAYLIST"), title: title, subtitle: subtitle, coverURLs: coverURLs,
                palette: palette, canPlay: canPlay, play: play, sortDescription: sortDescription,
                isPreparingSort: isPreparingSort
            )
        } else {
            phoneHeader
        }
    }

    private var phoneHeader: some View {
        VStack(spacing: 10) {
            PlaylistCoverHeader(
                eyebrow: String(localized: "PLAYLIST"), title: title, subtitle: subtitle,
                coverURLs: coverURLs, width: width, topInset: topInset,
                pullDown: scroll?.pullDown ?? pullDown, titleMoved: titleMoved,
                canPlayInLandscape: canPlay,
                playInLandscape: play
            )
            // The playlist's own order needs no line, and an empty one left a gap above Play.
            if let sortDescription {
                HStack(spacing: 8) {
                    Text(sortDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isPreparingSort {
                        LoadingDots(size: .small)
                            .controlSize(.mini)
                            .accessibilityLabel("Loading playlist order")
                    }
                }
                .frame(height: statusHeight)
                .padding(.horizontal, 16)
                .frame(maxWidth: readingContentWidth)
                .transition(.opacity)
            }
            if !isPhoneLandscape {
                PlaylistPlaybackButtons(title: title, canPlay: canPlay, play: play)
                    .padding(.horizontal, 16)
            }
        }
    }
}

/// A playlist's or a mix's header on a wide page, laid out as an album's (`WideDetailHeader`).
struct PlaylistWideHeader: View {
    let eyebrow: String
    let title: String
    let subtitle: String
    let coverURLs: [URL]
    let palette: ArtworkPalette?
    let canPlay: Bool
    let play: @MainActor (Int?, Bool) -> Void
    var sortDescription: String?
    var isPreparingSort = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tint = CoverTint(palette, contrast: contrast)
        WideDetailHeader(tint: tint.background) {
            PlaylistMosaic(urls: coverURLs)
                .clipShape(.rect(cornerRadius: SongbirdRadius.cover))
        } details: {
            VStack(alignment: .leading, spacing: 6) {
                details(tint)
                // The playlist's own order needs no line.
                if let sortDescription {
                    HStack(spacing: 8) {
                        Text(sortDescription)
                            .font(.caption)
                            .foregroundStyle(tint.secondary)
                        if isPreparingSort {
                            LoadingDots(size: .small, color: tint.secondary)
                                .controlSize(.mini)
                                .accessibilityLabel("Loading playlist order")
                        }
                    }
                    .transition(.opacity)
                }
            }
        } actions: {
            PlaylistPlaybackButtons(title: title, canPlay: canPlay, play: play)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: palette == nil)
    }

    private func details(_ tint: CoverTint) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(eyebrow)
                .font(.caption2.bold())
                .tracking(1)
                .foregroundStyle(tint.secondary)
            WideDetailTitle(title: title)
                .foregroundStyle(tint.primary)
                .padding(.top, 4)
            Text(subtitle.breakingAfterDots)
                .font(.caption)
                .foregroundStyle(tint.secondary)
                .padding(.top, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(eyebrow), \(title), \(subtitle)")
        .accessibilityAddTraits(.isHeader)
    }
}

/// The scrolling artwork and title shared by mix and playlist pages on a phone.
struct PlaylistCoverHeader: View {
    let eyebrow: String
    let title: String
    let subtitle: String
    let coverURLs: [URL]
    let width: CGFloat
    let topInset: CGFloat
    let pullDown: CGFloat
    let titleMoved: (CGFloat) -> Void
    var canPlayInLandscape = false
    var playInLandscape: @MainActor (Int?, Bool) -> Void = { _, _ in }
    @Environment(\.self) private var environment
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    private var background: Color { Color(.systemBackground) }
    private var coverSize: CGFloat { max(1, width) }
    private var coverHeight: CGFloat {
        isPhoneLandscape ? coverSize : Self.portraitCoverHeight(for: coverSize)
    }

    static func portraitCoverHeight(for width: CGFloat) -> CGFloat {
        (max(1, width) * 1.15).rounded()
    }

    /// Where, from 0 to 1, more of the page's color shows than of the cover: its fade begins at 0.68, and the shade under
    /// the name covers it about there.
    static let pictureEnds: CGFloat = 0.74

    private var secondaryText: Color {
        let text = Color.secondary.resolve(in: environment)
        let page = background.resolve(in: environment)
        // Check the remaining artwork at both luminance extremes behind the text fade.
        for artwork in [Float(0), Float(1)] {
            let red = page.red * 0.96 + artwork * 0.04
            let green = page.green * 0.96 + artwork * 0.04
            let blue = page.blue * 0.96 + artwork * 0.04
            let backdrop = luminance(red, green, blue)
            let foreground = luminance(
                text.red * text.opacity + red * (1 - text.opacity),
                text.green * text.opacity + green * (1 - text.opacity),
                text.blue * text.opacity + blue * (1 - text.opacity)
            )
            if (max(foreground, backdrop) + 0.05) / (min(foreground, backdrop) + 0.05) < 4.5 {
                return .primary.opacity(0.6)
            }
        }
        return .secondary
    }

    private func luminance(_ red: Float, _ green: Float, _ blue: Float) -> Double {
        func linear(_ component: Float) -> Double {
            let value = Double(component)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    var body: some View {
        if isPhoneLandscape {
            PhoneLandscapeHeader {
                PlaylistMosaic(urls: coverURLs)
                    .clipShape(.rect(cornerRadius: SongbirdRadius.cover))
            } information: {
                VStack(alignment: .leading, spacing: 16) {
                    details
                    PlaylistPlaybackButtons(title: title, canPlay: canPlayInLandscape, play: playInLandscape)
                }
            }
        } else {
            details
                .background {
                    GeometryReader { geometry in
                        // Protect the entire text block, including wrapped accessibility text.
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(
                                    color: background.opacity(0.96), location: min(1, 32 / max(1, geometry.size.height))
                                ),
                                .init(color: background, location: 1),
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    }
                    .padding(.horizontal, -SongbirdSpacing.page)
                    .padding(.top, -32)
                    .padding(.bottom, -14)
                }
                .padding(.horizontal, SongbirdSpacing.page)
                .padding(.bottom, 14)
                .padding(.top, topInset + 16)
                .frame(width: coverSize)
                .frame(minHeight: coverHeight, alignment: .bottomLeading)
                .background(alignment: .top) { cover }
        }
    }

    private var cover: some View {
        PlaylistMosaic(urls: coverURLs)
            .frame(width: coverHeight, height: coverHeight)
            .frame(width: coverSize, height: coverHeight)
            .clipped()
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: 0.68),
                        .init(color: background.opacity(0.7), location: 0.84),
                        .init(color: background, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .scaleEffect(reduceMotion ? 1 : 1 + pullDown / coverHeight, anchor: .bottom)
            .accessibilityHidden(true)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(eyebrow)
                .font(.caption2.bold())
                .tracking(1.2)
                .foregroundStyle(Color.primary.dimmed(0.75))
            Text(title)
                .font(.largeTitle.weight(.heavy))
                .tracking(-0.5)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .padding(.top, 4)
                .onGeometryChange(for: CGFloat.self) {
                    $0.frame(in: .global).maxY
                } action: {
                    titleMoved($0)
                }
            Text(subtitle.breakingAfterDots)
                .font(.subheadline)
                .foregroundStyle(secondaryText)
                .lineLimit(isPhoneLandscape || dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .padding(.top, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(eyebrow), \(title), \(subtitle)")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Play and Shuffle on every page about one thing: a playlist, a mix, a genre, an album, an artist, a decade.
/// Equal widths, Play in the accent, 48 points high; they stack at the accessibility text sizes.
struct PlaylistPlaybackButtons: View {
    let title: String
    let canPlay: Bool
    /// The page is gathering the songs a press asked for: dots stand in Play's icon and neither button answers.
    var isPreparing = false
    let play: @MainActor (Int?, Bool) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var buttonSize = 16

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        // At the accessibility sizes the buttons are stacked and as tall as their words need: held to the fixed
        // height, the glass grew past its frame and Play ran into Shuffle.
        let height = max(48, buttonSize + 24)
        let tallest: CGFloat? = dynamicTypeSize.isAccessibilitySize ? nil : height
        GlassEffectContainer(spacing: 12) {
            layout {
                Button {
                    // From the top, without naming the first song: offline a named song that isn't on the phone
                    // plays nothing, and Play did nothing for an album whose first song wasn't downloaded.
                    play(nil, false)
                } label: {
                    actionLabel(String(localized: "Play"), icon: "play.fill", weight: .bold, isWaiting: isPreparing)
                }
                .buttonStyle(.glassProminent)
                // The artist page's Play, the swipe pills and the All chip: one accent, with its own text color
                // (it was the deeper violet with white text here).
                .tint(SongbirdColor.accent)
                .foregroundStyle(SongbirdColor.onAccent)
                .frame(maxWidth: .infinity)
                .frame(minHeight: height, maxHeight: tallest)
                .accessibilityLabel("Play \(title)")
                .accessibilityValue(isPreparing ? String(localized: "Loading songs") : "")
                Button {
                    play(nil, true)
                } label: {
                    actionLabel(String(localized: "Shuffle"), icon: "shuffle", weight: .semibold)
                }
                .buttonStyle(.glass)
                .tint(nil)
                .frame(maxWidth: .infinity)
                .frame(minHeight: height, maxHeight: tallest)
                .accessibilityLabel("Shuffle \(title)")
            }
            .buttonSizing(.flexible)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(!canPlay || isPreparing)
        }
    }

    private func actionLabel(_ text: String, icon: String, weight: Font.Weight, isWaiting: Bool = false) -> some View {
        HStack(spacing: 8) {
            if isWaiting {
                LoadingDots(size: .small, color: SongbirdColor.onAccent)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: icon)
                    .font(.system(size: icon == "shuffle" ? buttonSize * 1.125 : buttonSize, weight: weight))
                    .accessibilityHidden(true)
            }
            // Side by side the buttons share the page's width, and "Shuffle" ended in dots at the largest ordinary size.
            Text(text)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.7)
        }
        .font(.system(size: buttonSize, weight: weight))
        .frame(maxWidth: .infinity)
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
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 0) {
                        PlaylistHeader(
                            title: "Night Drives",
                            subtitle: "32 songs · 2 hr 4 min · Updated Oct 28", coverURLs: [],
                            width: geometry.size.width, topInset: geometry.safeAreaInsets.top, pullDown: 0,
                            canPlay: true, play: { _, _ in }, titleMoved: { _ in }
                        )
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
                .ignoresSafeArea(.container, edges: usesTabletLayout || isPhoneLandscape ? [] : .top)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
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
