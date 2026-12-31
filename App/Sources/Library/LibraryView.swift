import DesignSystem
import Observation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The pins, the Library's categories and the newest albums on the server.
struct LibraryView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(PinnedPlaylists.self) private var pins
    @Environment(BrowseRouter.self) private var router
    @State private var model: LibraryLandingModel
    @State private var showsNewPlaylist = false
    @State private var isCreatingPlaylist = false
    @State private var downloads = DownloadManager.shared
    @State private var cachedSongs = CachedSongsIndex.shared

    init(model: LibraryLandingModel = LibraryLandingModel()) {
        _model = State(initialValue: model)
    }

    /// Downloads plus the songs kept from listening that On this iPhone lists beside them.
    private func onDeviceCount(accountID: UUID?) -> Int? {
        guard let accountID, downloads.accountId == accountID else { return nil }
        return OnPhoneLibrary.shared.listedTracks(
            accountID: accountID, downloads: downloads, cachedSongs: cachedSongs
        ).count
    }

    var body: some View {
        let connection = accounts.currentMusicConnection
        let source = LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection)
        let isCurrent = model.source?.accountID == source.accountID
        // Offline mode, or a server that doesn't answer: the Library stays this page, drawn from what it last
        // saved, with what isn't on the phone greyed.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)

        LibraryLandingContent(
            counts: isCurrent ? model.counts : LibraryCategoryCounts(),
            genres: isCurrent ? model.genres : nil,
            downloadedSongs: onDeviceCount(accountID: source.accountID),
            pins: pins.pins,
            canCreatePlaylist: accounts.musicFeatures.showsPlaylistEditing && connection != nil && !isOffline,
            isCreatingPlaylist: isCreatingPlaylist,
            newPlaylist: { showsNewPlaylist = true },
            recentlyAdded: isCurrent ? model.recentlyAdded : [],
            isLoadingCounts: !isCurrent || model.isInitialLoadingCounts,
            isLoadingAlbums: !isCurrent || model.isInitialLoadingAlbums,
            hasError: isCurrent && model.hasError,
            hasAlbumsError: isCurrent && model.hasAlbumsError,
            hasNoSavedAlbums: isCurrent && isOffline && model.hasNoSavedAlbums,
            refresh: {
                // Offline, a pull looks for the server again; the page loads by itself once it answers.
                if isOffline {
                    await OfflinePages.lookForServer(accounts: accounts, downloads: downloads)
                } else {
                    await model.load(connection: connection, source: source)
                }
            }
        )
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil)
        .modifier(
            NewPlaylistPrompt(isPresented: $showsNewPlaylist, isCreating: $isCreatingPlaylist) { playlist in
                router.show(playlist)
                PlaylistListChanges.shared.changed()
            }
        )
        .task(id: LibraryLoad(source: source, isOffline: isOffline)) {
            await AccountResponseCache.shared.use(accounts)
            await SavedPages.use(accounts)
            guard !Task.isCancelled else { return }
            await model.load(connection: connection, source: source, isOffline: isOffline)
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("library") }
            #endif
        }
    }
}

/// What the Library loads for: its source, and whether the server may be asked. A change of either loads again.
private struct LibraryLoad: Hashable {
    let source: LibrarySourceID
    let isOffline: Bool
}

struct LibraryLandingContent: View {
    let counts: LibraryCategoryCounts
    var genres: Int? = nil
    let downloadedSongs: Int?
    let pins: [PlaylistPin]
    /// Not where the server has no playlists to make, and not offline: the button goes then.
    var canCreatePlaylist = false
    var isCreatingPlaylist = false
    var newPlaylist: @MainActor () -> Void = {}
    let recentlyAdded: [AlbumSummary]
    let isLoadingCounts: Bool
    let isLoadingAlbums: Bool
    let hasError: Bool
    let hasAlbumsError: Bool
    /// Offline with no albums ever saved: Recently added keeps its grid, drawn empty and still.
    var hasNoSavedAlbums = false
    let refresh: @MainActor @Sendable () async -> Void
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // The pins come first, above the categories, with no title of their own.
                if !pins.isEmpty {
                    PinnedGridContent(pins: pins)
                        .padding(.top, 12)
                        .transition(.opacity)
                }

                categories
                    .padding(.top, pins.isEmpty ? 12 : 20)

                // The row of covers runs to the screen's edges; everything else in the section keeps the 16 pt edge.
                albums
                    .padding(.top, 20)

                if hasError {
                    InlineLoadError(
                        message: String(localized: "Couldn't load Library"),
                        spokenRetryLabel: String(localized: "Try loading Library again")
                    ) { await refresh() }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.top, 32)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: hasError)
            .animation(reduceMotion ? nil : SongbirdMotion.large, value: pins)
            .padding(.top, 2)
            .padding(.bottom, 20)
            .phoneLandscapeReadingWidth()
        }
        .modifier(RootTabTitle(title: "Library"))
        .refreshesItself { await refresh() }
        .background(Color(.systemBackground))
        .navigationTitle("Library")
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
        .toolbar {
            if canCreatePlaylist {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: newPlaylist) {
                        Image(systemName: "plus")
                            .accessibilityHidden(true)
                    }
                    .disabled(isCreatingPlaylist)
                    .accessibilityLabel("New playlist")
                }
            }
        }
    }

    private var categories: some View {
        LibraryCategoryGrid {
            category(.playlists, symbol: "music.note.list", count: counts.playlists)
            category(.artists, symbol: "person", count: counts.artists)
            category(.albums, symbol: "square.stack", count: counts.albums)
            category(.songs, symbol: "music.note", count: counts.songs)
            // Genres need the server, so offline the tile would only lead to an error.
            if onPhone == nil {
                NavigationLink(value: AnyHashable(LibraryListPage.genres)) {
                    LibraryCategoryTile(
                        title: String(localized: "Genres"), symbol: "guitars", count: genres,
                        isLoading: genres == nil && isLoadingCounts)
                }
                .accessibilityLabel(categoryLabel(String(localized: "Genres"), count: genres))
            }
            NavigationLink(value: AnyHashable(LibraryListPage.favorites)) {
                LibraryCategoryTile(
                    title: String(localized: "Favorites"), symbol: "star",
                    count: counts.savedSongs, isLoading: isLoadingCounts
                )
            }
            .accessibilityLabel(categoryLabel(String(localized: "Favorites"), count: counts.savedSongs))
            .contentShape(.contextMenuPreview, .rect(cornerRadius: SongbirdRadius.card))
            .contextMenu { PinMenuItems(pin: .favorites) }
            category(.onDevice, symbol: "arrow.down.circle.fill", count: downloadedSongs)
        }
    }

    private func category(_ section: LibrarySection, symbol: String, count: Int?) -> some View {
        let title = isPadDevice && section == .onDevice ? String(localized: "On this iPad") : section.title
        return NavigationLink(value: AnyHashable(LibraryChipPage(selection: section))) {
            LibraryCategoryTile(
                title: title, symbol: symbol, count: count, isLoading: section != .onDevice && isLoadingCounts)
        }
        .accessibilityLabel(categoryLabel(title, count: count))
    }

    private func categoryLabel(_ title: String, count: Int?) -> String {
        count.map { "\(title), \($0.formatted())" } ?? title
    }

    private var albums: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The name opens the whole list and carries the arrow, as on Home and For You.
            NavigationLink(value: AnyHashable(LibraryChipPage(selection: .albums, visitAlbumSort: .recentlyAdded))) {
                SectionHeadingLinkLabel(title: String(localized: "Recently added"))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Recently added, see all")
            .padding(.horizontal, 16)

            if hasNoSavedAlbums, recentlyAdded.isEmpty, !isLoadingAlbums {
                albumPlaceholders
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Nothing saved to show offline")
            } else if !recentlyAdded.isEmpty || isLoadingAlbums || (!hasAlbumsError && !hasError) {
                PlaceholderReveal(isPlaceholder: recentlyAdded.isEmpty && isLoadingAlbums, alignment: .leading) {
                    if !recentlyAdded.isEmpty {
                        let slots = PlaceholderRevealTiming.standard.slots(for: recentlyAdded.prefix(12).map(\.id))
                        // A row like Home's shelves: about five covers at a glance instead of two big ones under
                        // the mini player. The heading opens the whole grid.
                        albumRow {
                            ForEach(recentlyAdded) { album in
                                NavigationLink(value: AnyHashable(album)) {
                                    LibraryRecentAlbumTile(album: album)
                                        .frame(width: recentTileWidth)
                                }
                                .buttonStyle(.plain)
                                .albumContextMenu(album)
                                .accessibilityLabel(
                                    "\(MediaTitleFormatting.album(album.title)), \(MediaTitleFormatting.artist(album.artist))"
                                )
                                .offlineDimmed(
                                    onPhone.map { !$0.holds(album: album) } ?? false, opening: AnyHashable(album)
                                )
                                .revealSlot(slots[album.id])
                            }
                        }
                        .transition(.opacity)
                    } else if !isLoadingAlbums, !hasAlbumsError, !hasError {
                        ContentUnavailableView("No albums yet", systemImage: "square.stack")
                            .padding(.horizontal, 16)
                            .revealSlot(0)
                    }
                } placeholder: {
                    albumPlaceholders
                        .shimmering()
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Loading recently added albums")
                }
            }

            if hasAlbumsError, !hasError {
                InlineLoadError(
                    message: String(localized: "Couldn't load recently added albums"),
                    spokenRetryLabel: String(localized: "Try loading recently added albums again")
                ) { await refresh() }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: recentlyAdded)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isLoadingAlbums)
    }

    /// The row's own shape with nothing in it: shimmering while the albums load, still where nothing was saved to
    /// show offline.
    private var albumPlaceholders: some View {
        albumRow {
            ForEach(0..<6, id: \.self) { index in
                LibraryRecentAlbumTile(album: AlbumSummary(id: "", title: "Album title", artist: "Artist"))
                    .frame(width: recentTileWidth)
                    .redacted(reason: .placeholder)
                    .revealSlot(index)
            }
        }
    }

    /// Recently added scrolls sideways, edge to edge, with the page's 16 pt inset at either end.
    private func albumRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal) {
            ShelfStack(spacing: AlbumGrid.columnSpacing) {
                content()
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private var recentTileWidth: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 220 : isPhoneLandscape ? 168 : 140
    }
}

private struct LibraryRecentAlbumTile: View {
    let album: AlbumSummary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var titleSize = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkImage(url: album.artworkURL, item: album.id, cornerRadius: SongbirdRadius.cover, placeholder: .album)
                .aspectRatio(1, contentMode: .fit)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(MediaTitleFormatting.album(album.title))
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                Text(MediaTitleFormatting.artist(album.artist))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        // The row is as tall as its tallest tile; without this a tile whose artist wraps to a second line kept the
        // row's height by shrinking its cover instead of growing.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(.rect)
    }
}

@MainActor
@Observable
final class LibraryLandingModel {
    private(set) var source: LibrarySourceID?
    private(set) var counts = LibraryCategoryCounts()
    /// How many genres the Genres page lists.
    private(set) var genres: Int?
    private(set) var recentlyAdded: [AlbumSummary] = []
    private(set) var isLoading = true
    private(set) var hasError = false
    private(set) var hasAlbumsError = false
    /// True while the Library is drawn from what it last saved and the server isn't asked.
    private(set) var isOffline = false
    private var cached = LibraryOverviewSnapshot()
    /// Offline, whether Recently added has nothing saved to show.
    var hasNoSavedAlbums: Bool { isOffline && cached.recentlyAdded == nil }
    var isInitialLoadingCounts: Bool { isLoading && !hasPresentedCounts }
    var isInitialLoadingAlbums: Bool { isLoading && !hasPresentedAlbums }
    private var hasPresentedContent = false
    private var hasPresentedCounts = false
    private var hasPresentedAlbums = false
    private var preparedSource: LibrarySourceID?
    private var generation = UUID()
    private var requestID: UUID?
    private var fetchTask: Task<Void, Never>?
    private var genresTask: Task<Void, Never>?

    /// Restores the account snapshot before the Library becomes visible, without networking.
    func prepare(connection _: MusicAccountConnection?, source: LibrarySourceID) async {
        guard !Task.isCancelled else { return }
        if self.source != source {
            let previous = self.source
            fetchTask?.cancel()
            fetchTask = nil
            genresTask?.cancel()
            genresTask = nil
            requestID = nil
            generation = UUID()
            preparedSource = nil
            self.source = source
            isLoading = true
            hasError = false
            hasAlbumsError = false
            if previous == nil || previous?.accountID != source.accountID {
                counts = LibraryCategoryCounts()
                genres = nil
                recentlyAdded = []
                cached = LibraryOverviewSnapshot()
                hasPresentedContent = false
                hasPresentedCounts = false
                hasPresentedAlbums = false
            }
        }
        guard preparedSource != source else { return }
        let preparation = generation
        if !hasPresentedContent, let accountID = source.accountID,
            let snapshot = await ResponseCache.shared.load(
                LibraryOverviewSnapshot.self, accountID: accountID, key: "library")
        {
            guard generation == preparation, self.source == source, !Task.isCancelled else { return }
            if !hasPresentedContent {
                cached = snapshot
                applySnapshot()
                hasPresentedContent = hasCachedSnapshot
            }
        }
        guard generation == preparation, self.source == source, !Task.isCancelled else { return }
        preparedSource = source
    }

    /// `isOffline` draws the Library from what it last saved and asks the server nothing (`showSaved`).
    func load(connection: MusicAccountConnection?, source: LibrarySourceID, isOffline: Bool = false) async {
        await prepare(connection: connection, source: source)
        guard !Task.isCancelled, self.source == source else { return }
        if isOffline {
            await showSaved(source: source)
            return
        }
        self.isOffline = false
        guard requestID == nil else { return }
        let request = UUID()
        requestID = request
        isLoading = true
        defer {
            if requestID == request, self.source == source {
                requestID = nil
                fetchTask = nil
                isLoading = false
                hasPresentedContent = true
                hasPresentedCounts = true
                hasPresentedAlbums = true
            }
        }
        guard let connection else {
            hasError = !hasCachedSnapshot
            return
        }
        let library = connection.musicLibrary
        countGenres(of: library, source: source)
        // Tab changes leave the refresh running; a source change invalidates its result.
        let task = Task {
            let result = await library.libraryOverview()
            guard self.requestID == request, self.source == source, !Task.isCancelled else { return }
            if let songs = result.counts.songs { self.cached.songs = songs }
            if let albums = result.counts.albums { self.cached.albums = albums }
            if let playlists = result.counts.playlists { self.cached.playlists = playlists }
            if let artists = result.counts.artists { self.cached.artists = artists }
            if let savedSongs = result.counts.savedSongs { self.cached.savedSongs = savedSongs }
            if let recentlyAdded = result.recentlyAdded { self.cached.recentlyAdded = recentlyAdded.snapshot }
            self.applySnapshot()
            self.hasAlbumsError = result.recentlyAdded == nil && self.cached.recentlyAdded == nil
            self.hasError = !result.hasLoadedSection && !self.hasCachedSnapshot
            if result.hasLoadedSection { await self.save(source: source) }
            SiriVocabulary.librarySizeLoaded(result.counts.songs)
        }
        fetchTask = task
        await task.value
    }

    /// On its own beside the refresh: a server can take long over the names, and nothing else on the page waits for them.
    private func countGenres(of library: any MusicLibraryBrowsing, source: LibrarySourceID) {
        guard genresTask == nil else { return }
        let current = generation
        genresTask = Task {
            defer { if generation == current { genresTask = nil } }
            guard let names = try? await library.musicGenres(matching: "", limit: 1_000) else { return }
            let genres = await Task.detached { GenreArt.count(of: names) }.value
            guard generation == current, !Task.isCancelled, cached.genres != genres else { return }
            cached.genres = genres
            self.genres = genres
            await save(source: source)
        }
    }

    private func save(source: LibrarySourceID) async {
        guard let accountID = source.accountID else { return }
        let saved = cached
        try? await ResponseCache.shared.save(saved, accountID: accountID, key: "library")
        await SavedPages.saveSnapshot(
            saved, accountID: accountID, key: SavedPages.key("library", libraries: source.musicLibraryIDs)
        )
    }

    /// Draws the Library from what its last successful load saved and asks the server nothing: how it is shown in
    /// Offline mode and while the server doesn't answer. Counts that were never saved stay blank, and Recently
    /// added keeps its grid as empty placeholders.
    private func showSaved(source: LibrarySourceID) async {
        isOffline = true
        // A load under way would only time out, or in Offline mode use data the listener switched off.
        fetchTask?.cancel()
        fetchTask = nil
        genresTask?.cancel()
        genresTask = nil
        requestID = nil
        if !hasCachedSnapshot,
            let saved = await SavedPages.snapshot(
                LibraryOverviewSnapshot.self, accountID: source.accountID,
                key: SavedPages.key("library", libraries: source.musicLibraryIDs)
            ).value
        {
            guard self.source == source, !Task.isCancelled else { return }
            cached = saved
            applySnapshot()
        }
        guard self.source == source, !Task.isCancelled else { return }
        isLoading = false
        hasError = false
        hasAlbumsError = false
    }

    private var hasCachedSnapshot: Bool {
        counts.hasLoadedCount || cached.recentlyAdded != nil
    }

    private func applySnapshot() {
        counts = LibraryCategoryCounts(
            songs: cached.songs, albums: cached.albums, playlists: cached.playlists,
            artists: cached.artists, savedSongs: cached.savedSongs
        )
        genres = cached.genres
        if counts.hasLoadedCount { hasPresentedCounts = true }
        if let albums = cached.recentlyAdded {
            let latest = [AlbumSummary](snapshot: albums)
            if recentlyAdded != latest { recentlyAdded = latest }
            hasPresentedAlbums = true
        }
    }
}

// Count keys also decode the earlier Library snapshot, so existing totals appear on launch.
private struct LibraryOverviewSnapshot: Codable, Sendable {
    var songs: Int?
    var albums: Int?
    var playlists: Int?
    var artists: Int?
    var savedSongs: Int?
    var genres: Int?
    var recentlyAdded: [CachedAlbum]?
}
