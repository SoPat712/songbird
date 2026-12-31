import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct SavedItemsView: View {
    let songsOnly: Bool
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var items: [SearchHit] = []
    @State private var selection = SongSelection()
    /// The genres of the favorite songs, and which of them are chosen.
    @State private var genres = GenreFilter()
    @State private var saving = SaveAsPlaylist()
    @State private var showsGenreFailure = false
    @State private var isLoading = true
    @State private var failedOperation: SavedItemsOperation?
    @State private var generation = UUID()
    @State private var loadedSource: LibrarySourceID?
    @State private var nextStartIndex = 0
    @State private var total = 0
    @State private var seen: Set<String> = []
    @State private var hasSnapshot = false
    /// The rows whose star was taken off since the list loaded (`UnfavoritedWatch`).
    @State private var unfavorited: Set<String> = []
    @State private var isRefreshing = false
    @State private var shuffleTask: Task<Void, Never>?
    @State private var isPreparingShuffle = false
    @State private var showsShuffleError = false
    @State private var downloads = DownloadManager.shared
    @Environment(\.pageMargin) private var pageMargin
    /// The Favorites page's order, kept across launches (`FavoritesSort`).
    @AppStorage("favoritesSort") private var sortChoice = FavoritesSort.title.rawValue

    init(songsOnly: Bool = false) {
        self.songsOnly = songsOnly
    }

    private var title: String {
        songsOnly ? String(localized: "Favorites") : String(localized: "Recent favorites")
    }
    private var cacheKey: String { songsOnly ? "saved-songs" : "saved" }
    private var sort: FavoritesSort { FavoritesSort(rawValue: sortChoice) ?? .title }
    nonisolated private static func song(_ hit: SearchHit) -> LibraryTrack? {
        if case .song(let song) = hit { song } else { nil }
    }

    /// The favorite songs in the chosen order, or by title where the list can't be put in it ("Recently favorited"
    /// on a server that keeps no star dates); the mixed list of recent favorites keeps the server's.
    private func ordered(_ hits: [SearchHit]) -> [SearchHit] {
        guard songsOnly else { return hits }
        return sort.resolved(among: FavoritesSort.choices(for: hits, song: Self.song)).ordered(hits, song: Self.song)
    }
    private var hasError: Bool { failedOperation != nil }

    /// Without the songs whose star was just taken off.
    private var visibleItems: [SearchHit] { items.filter { !unfavorited.contains($0.id) } }

    /// What is left of them with a genre chosen.
    private var shownItems: [SearchHit] {
        genres.isOn ? visibleItems.filter { Self.song($0).map(genres.shows) == true } : visibleItems
    }

    /// Songs of the chosen genres may still come.
    private var isLoadingChosenGenres: Bool { genres.isOn && isLoading && nextStartIndex < total }

    var body: some View {
        GeometryReader { page(height: $0.size.height) }
    }

    @ViewBuilder
    private func page(height: CGFloat) -> some View {
        let connection = accounts.currentMusicConnection
        let source = LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection)
        let isCurrent = loadedSource != nil && loadedSource?.accountID == source.accountID
        let visibleItems = visibleItems
        let shownItems = shownItems
        let showsPlaceholder = !isCurrent || (isLoading && !hasSnapshot)
        let slots = PlaceholderRevealTiming.standard.slots(for: shownItems.prefix(12).map(\.id))
        // Offline mode, or a server that doesn't answer: the list is what it last saved, and a song that isn't on
        // the phone keeps its row, dimmed.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        // Offline with no list ever saved there's no count to give: "0" beside the empty rows said there were none.
        let knowsCount = isCurrent && (hasSnapshot || !isLoading) && !(isOffline && !hasSnapshot && items.isEmpty)

        let header = LibraryPageHeader(
            title: title, count: knowsCount ? total - unfavorited.count : nil,
            spokenCount: songsOnly ? HomeFormatting.songCount(total - unfavorited.count) : nil)

        ScrollView {
            VStack(spacing: 0) {
                header
                PlaceholderReveal(isPlaceholder: showsPlaceholder) {
                    LazyVStack(spacing: 0) {
                        if isCurrent {
                            if !genres.chips.isEmpty {
                                genreRow(shownItems, connection: connection, source: source, isOffline: isOffline)
                                    .padding(.horizontal, -pageMargin)
                                    .revealSlot(0)
                            }
                            ForEach(shownItems) { hit in
                                savedRow(hit, shownItems: shownItems, connection: connection, source: source)
                                    .revealSlot(slots[hit.id])
                            }
                        }
                        if showsPlaceholder {
                            // The placeholder stands in while the first page loads.
                        } else if isLoading, !isRefreshing {
                            MoreRowsLoading(spokenLabel: String(localized: "Loading more favorites"))
                        } else if hasError, !visibleItems.isEmpty {
                            InlineLoadError(
                                message: String(localized: "Couldn't load favorites"),
                                spokenRetryLabel: String(localized: "Try loading favorites again"),
                                retry: { await retry(connection: connection, source: source) }
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .transition(.opacity)
                        } else if hasError {
                            PageLoadError(
                                title: String(localized: "Couldn't load favorites"),
                                spokenRetryLabel: String(localized: "Try loading favorites again"),
                                retry: { await retry(connection: connection, source: source) }
                            )
                            .revealSlot(0)
                        } else if visibleItems.isEmpty, isOffline, !hasSnapshot {
                            // Offline with no list ever saved: the rows keep their shape, drawn empty and still.
                            SavedPagePlaceholder()
                                .revealSlot(0)
                                .transition(.opacity)
                        } else if visibleItems.isEmpty {
                            // In the middle of the page, as on Songs, Artists and Albums.
                            ContentUnavailableView("No favorites yet", systemImage: "star")
                                .fillsLibraryPage(height: height)
                                .revealSlot(0)
                                .transition(.opacity)
                        }
                    }
                    // A song unsaved from its menu leaves the list instead of vanishing.
                    .animation(reduceMotion ? nil : SongbirdMotion.list, value: unfavorited)
                } placeholder: {
                    ShimmerSkeleton(showsTitle: false, wideCount: 16)
                        .accessibilityLabel("Loading favorites")
                }
                .padding(.horizontal, pageMargin)
            }
            .padding(.bottom, 20)
            .pageReadingWidth()
        }
        .libraryTitleInBar(header)
        .background(Color(.systemBackground))
        .background {
            UnfavoritedWatch(items: items, unfavorited: $unfavorited) {
                guard loadedSource == source else { return }
                Task { await load(connection: connection, source: source) }
            }
            .id(source)
        }
        .navigationTitle(title)
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
        .toolbar {
            // Sort and Shuffle in the top bar, where Songs, Albums and On this iPhone have them.
            if songsOnly {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // "Recently favorited" is offered where the list says when its stars were set.
                    let choices = FavoritesSort.choices(for: items, song: Self.song)
                    let shown = sort.resolved(among: choices)
                    LibrarySortMenu("Sort favorites", currentChoice: shown.title) {
                        Picker("Sort favorites", selection: Binding(get: { shown.rawValue }, set: { sortChoice = $0 }))
                        {
                            ForEach(choices, id: \.self) { choice in
                                Text(choice.title).tag(choice.rawValue)
                            }
                        }
                    }
                    Button {
                        shuffle(shownItems, connection: connection, source: source)
                    } label: {
                        Image(systemName: "shuffle")
                            .accessibilityHidden(true)
                    }
                    .disabled(
                        (connection == nil && !isOffline) || !isCurrent || shownItems.isEmpty || isPreparingShuffle
                            || isLoadingChosenGenres
                    )
                    .accessibilityLabel("Shuffle favorites")
                }
            }
        }
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil)
        .songSelectionHost(
            selection,
            songs: shownItems.compactMap(Self.song)
        )
        .onChange(of: source) { cancelShuffle() }
        .onChange(of: sortChoice) { items = ordered(items) }
        .onDisappear { cancelShuffle() }
        .alert("Couldn't shuffle favorites", isPresented: $showsShuffleError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
        .alert("Couldn't load all songs", isPresented: $showsGenreFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The genre is off again. Check your connection and try again.")
        }
        .modifier(SaveAsPlaylistPrompt(saving: saving))
        .task(id: SavedItemsLoad(source: source, isOffline: isOffline)) {
            await AccountResponseCache.shared.use(accounts)
            await SavedPages.use(accounts)
            guard !Task.isCancelled else { return }
            await load(connection: connection, source: source)
        }
        .refreshesItself(automatically: items.count <= QuietRefreshRule.longestListReloaded) {
            // Offline, a pull looks for the server again; the list loads by itself once it answers.
            if isOffline {
                await OfflinePages.lookForServer(accounts: accounts, downloads: downloads)
            } else {
                await load(connection: connection, source: source)
            }
        }
        .onChange(of: unfavorited, initial: true) {
            if songsOnly { genres.take(GenreCounts(visibleItems.compactMap(Self.song))) }
            guard !unfavorited.isEmpty, loadedSource == source else { return }
            Task { await load(connection: connection, source: source) }
        }
        .onChange(of: isLoading) { _, loading in
            if !loading, !hasError, visibleItems.isEmpty, nextStartIndex < total {
                Task { await loadMore(connection: connection, source: source) }
            }
            // Some of a genre's songs are never shown as if they were all of them.
            if !loading, hasError, genres.isOn, nextStartIndex < total {
                genres.showAll()
                showsGenreFailure = true
            }
        }
    }

    private func genreRow(
        _ shownItems: [SearchHit], connection: MusicAccountConnection?, source: LibrarySourceID, isOffline: Bool
    ) -> some View {
        GenreFilterRow(
            filter: genres, songCount: shownItems.count, isLoadingRest: isLoadingChosenGenres,
            toggle: { id in
                genres.toggle(id)
                // The end of the list may have failed to load.
                if genres.isOn { Task { await loadMore(connection: connection, source: source) } }
            },
            save: accounts.musicFeatures.showsPlaylistEditing && !isOffline
                ? { saving.ask(for: genres.title(of: title), songs: shownItems.compactMap(Self.song)) } : nil)
    }

    private func savedRow(
        _ hit: SearchHit, shownItems: [SearchHit], connection: MusicAccountConnection?, source: LibrarySourceID
    ) -> some View {
        Group {
            if case .song(let song) = hit {
                // The artist and the album, as the Songs page says them: sorted by album, the artist alone left
                // nothing on the page to say why the order was what it was.
                SavedSongRow(
                    song: song,
                    subtitle: [
                        MediaTitleFormatting.artist(song.track.artist), MediaTitleFormatting.album(song.track.album),
                    ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                    play: { play(song) }
                )
                .equatable()
            } else {
                savedCollectionRow(hit)
            }
        }
        .onAppear {
            guard !hasError, shownItems.suffix(20).contains(where: { $0.id == hit.id }) else { return }
            Task { await loadMore(connection: connection, source: source) }
        }
    }

    private func savedCollectionRow(_ hit: SearchHit) -> some View {
        SavedItemLink(hit: hit) {
            OpeningRowLabel(
                title: hit.displaySearchTitle, subtitle: hit.savedSubtitle, isRound: hit.searchIsArtist,
                showsDivider: true,
                picture: {
                    ArtworkImage(
                        url: hit.searchArtworkURL, cornerRadius: hit.searchIsArtist ? 24 : SongbirdRadius.coverRow,
                        placeholder: hit.searchPlaceholder
                    )
                },
                trailing: {
                    switch hit {
                    case .album, .artist, .playlist:
                        RowChevron()
                    case .song:
                        EmptyView()
                    }
                }
            )
        }
    }

    private func load(connection: MusicAccountConnection?, source: LibrarySourceID) async {
        guard !Task.isCancelled,
            source == accounts.currentLibrarySource
        else { return }
        let request = UUID()
        generation = request
        if loadedSource?.accountID != source.accountID {
            items = []
            genres = GenreFilter()
            nextStartIndex = 0
            total = 0
            seen = []
            hasSnapshot = false
        }
        loadedSource = source
        isRefreshing = true
        isLoading = true
        failedOperation = nil
        defer { if generation == request { isLoading = false } }
        if items.isEmpty,
            let cached = await ScreenResponseCache.loadPage(SearchHit.self, accountID: source.accountID, key: cacheKey)
        {
            guard await show(cached.items, request: request) else { return }
            hasSnapshot = true
            seen = Set(items.map(\.id))
            nextStartIndex = cached.nextStartIndex
            total = cached.total
        }
        guard generation == request, !Task.isCancelled else { return }
        let savedKey = SavedPages.key(cacheKey, libraries: source.musicLibraryIDs)
        if OfflinePages.isOffline(accounts: accounts, downloads: downloads) {
            // The list as it was last saved, with the server asked nothing: the copy in Application Support, which
            // iOS doesn't purge and which holds every row that was ever loaded, where it has more than the page does.
            if let saved = await SavedPages.list(SearchHit.self, accountID: source.accountID, key: savedKey).value,
                saved.items.count > items.count
            {
                guard await show(saved.items, request: request) else { return }
                hasSnapshot = true
                seen = Set(items.map(\.id))
                total = saved.total
            }
            // No further page is asked for: the list ends where the saved one does.
            nextStartIndex = total
            return
        }
        guard let connection else {
            failedOperation = hasSnapshot ? nil : .refresh
            return
        }
        do {
            let library = connection.musicLibrary
            // The favorite songs are read to their end, because the phone puts them in order (`FavoritesSort`);
            // the mixed list reads as far as the page had got.
            let targetIndex = songsOnly ? Int.max : max(200, nextStartIndex)
            let first = try await savedPage(in: library, startIndex: 0)
            try Task.checkCancellation()
            guard generation == request else { return }
            var freshIDs: Set<String> = []
            let firstItems = first.items.filter { freshIDs.insert($0.id).inserted }
            // With nothing on the page yet, the first page shows while the rest is read: reading all of a long
            // list first (887 favorites, five pages one after another) kept the page on placeholders for over
            // 15 s on the phone, and leaving before the end saved nothing for next time.
            if items.isEmpty, !firstItems.isEmpty {
                guard await show(firstItems, request: request) else { return }
                total = first.total
                nextStartIndex = first.nextStartIndex
                hasSnapshot = true
            }
            var refreshed = firstItems
            var offset = first.nextStartIndex
            var refreshedTotal = first.total
            while offset > 0, offset < min(targetIndex, refreshedTotal) {
                let page = try await savedPage(in: library, startIndex: offset)
                try Task.checkCancellation()
                guard generation == request else { return }
                refreshed.append(contentsOf: page.items.filter { freshIDs.insert($0.id).inserted })
                refreshedTotal = page.total
                if page.nextStartIndex <= offset { break }
                offset = page.nextStartIndex
            }
            guard await show(refreshed, request: request) else { return }
            refreshed = items
            seen = freshIDs
            nextStartIndex = offset
            total = refreshedTotal
            hasSnapshot = true
            // The quick copy for the next opening is the top of the list as shown, so it doesn't reshuffle when
            // the whole list arrives.
            let quick = songsOnly ? Array(refreshed.prefix(200)) : firstItems
            await ScreenResponseCache.savePage(
                quick, total: first.total, nextStartIndex: first.nextStartIndex,
                accountID: source.accountID, key: cacheKey)
            await SavedPages.saveList(refreshed, total: refreshedTotal, accountID: source.accountID, key: savedKey)
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            failedOperation = .refresh
        }
    }

    /// Puts the list on the page in its order, together with the genres to choose from: chips that came after the songs
    /// would push them down. False when another load has taken over meanwhile.
    private func show(_ hits: [SearchHit], request: UUID) async -> Bool {
        let counts =
            songsOnly
            ? await Task.detached(priority: .userInitiated) { GenreCounts(hits.compactMap(Self.song)) }.value
            : GenreCounts()
        guard generation == request, !Task.isCancelled else { return false }
        let hits = ordered(hits)
        if items != hits { items = hits }
        genres.take(counts)
        return true
    }

    /// The tapped song, and the favorites after it follow, as on the other pages of songs; offline those of them that
    /// are on this iPhone.
    /// Reads the page's state when tapped: a row keeps the action it was first given (`SavedSongRow`).
    private func play(_ song: LibraryTrack) {
        play(
            song, among: shownItems,
            source: LibrarySourceID(
                accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection))
    }

    private func play(_ song: LibraryTrack, among shown: [SearchHit], source: LibrarySourceID) {
        cancelShuffle()
        let songs = shown.compactMap(Self.song)
        var tracks = songs.map(\.track)
        var start = songs.firstIndex { $0.id == song.id }
        if OfflinePages.isOffline(accounts: accounts, downloads: downloads),
            let here = OfflinePages.onPhone(tracks, startingAt: start, accountID: source.accountID)
        {
            (tracks, start) = here
        }
        guard let start else { return player.play([song.track]) }
        player.play(tracks, startingAt: start, context: context)
    }

    private var context: QueueContext { QueueContext(kind: .songs, title: genres.title(of: title)) }

    private func cancelShuffle() {
        shuffleTask?.cancel()
        shuffleTask = nil
        isPreparingShuffle = false
    }

    /// Shuffles every favorite song, or those of the chosen genres. The page holds the first ones only, so the rest are
    /// fetched first; a tap on another song meanwhile takes over (the request token).
    private func shuffle(_ shown: [SearchHit], connection: MusicAccountConnection?, source: LibrarySourceID) {
        guard !isPreparingShuffle else { return }
        let context = context
        let loaded = shown.compactMap { Self.song($0)?.track }
        // Offline, Shuffle plays the favorites that are on the phone; the rest of the list isn't fetched. Before
        // the connection is asked for: opened offline the app has none, and Shuffle did nothing.
        if OfflinePages.isOffline(accounts: accounts, downloads: downloads) {
            let tracks = OnPhoneLibrary.shared.index(accountID: source.accountID).playable(loaded)
            guard !tracks.isEmpty else { return }
            player.play(tracks, context: context, shuffle: true)
            return
        }
        // Chosen genres wait for the whole list, so the page has all their songs.
        if genres.isOn {
            player.play(loaded, context: context, shuffle: true)
            return
        }
        guard let connection else { return }
        let token = player.beginPlaybackRequest()
        // With the whole list on the page nothing more is fetched; while it is still arriving, the shuffle reads
        // the list from its start, because the rows shown are the top of another order than the server's.
        let hasWholeList = nextStartIndex >= total
        let known = hasWholeList ? loaded : []
        let start = hasWholeList ? nextStartIndex : 0
        let count = total
        isPreparingShuffle = true
        shuffleTask?.cancel()
        shuffleTask = Task {
            defer { if !Task.isCancelled { isPreparingShuffle = false } }
            let tracks = await FavoritesShuffle.tracks(
                loaded: known, nextStartIndex: start, total: count
            ) { try await connection.musicLibrary.favoriteSongs(startIndex: $0, limit: 200).songs.map(\.track) }
            let current = accounts.currentLibrarySource
            guard !Task.isCancelled, source == current else { return }
            guard !tracks.isEmpty else {
                showsShuffleError = player.playbackRequestToken == token
                return
            }
            player.play(tracks, context: context, shuffle: true, requestToken: token)
        }
    }

    private func retry(connection: MusicAccountConnection?, source: LibrarySourceID) async {
        switch failedOperation {
        case .refresh: await load(connection: connection, source: source)
        case .page: await loadMore(connection: connection, source: source)
        case nil: break
        }
    }

    private func loadMore(connection: MusicAccountConnection?, source: LibrarySourceID) async {
        guard loadedSource == source, !isLoading else { return }
        guard !OfflinePages.isOffline(accounts: accounts, downloads: downloads) else { return }
        if items.isEmpty, hasError {
            await load(connection: connection, source: source)
            return
        }
        // The favorite songs have no next page of their own order: the whole list is read again.
        if songsOnly {
            if hasError || nextStartIndex < total { await load(connection: connection, source: source) }
            return
        }
        guard nextStartIndex < total, let connection else { return }
        let request = generation
        isRefreshing = false
        isLoading = true
        failedOperation = nil
        defer { if generation == request { isLoading = false } }
        do {
            let page = try await savedPage(in: connection.musicLibrary, startIndex: nextStartIndex)
            try Task.checkCancellation()
            guard generation == request else { return }
            items += page.items.filter { seen.insert($0.id).inserted }
            total = page.nextStartIndex == nextStartIndex ? nextStartIndex : page.total
            nextStartIndex = page.nextStartIndex
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            failedOperation = .page
        }
    }

    private func savedPage(
        in library: any MusicLibraryClient, startIndex: Int
    ) async throws -> (items: [SearchHit], total: Int, nextStartIndex: Int) {
        guard songsOnly else { return try await library.savedItemsPage(startIndex: startIndex, limit: 200) }
        let page = try await library.favoriteSongs(startIndex: startIndex, limit: 200)
        return (page.songs.map { .song($0) }, page.total, startIndex + page.songs.count)
    }
}

private enum SavedItemsOperation {
    case refresh, page
}

/// What the page loads for: its source, and whether the server may be asked. A change of either loads again.
private struct SavedItemsLoad: Hashable {
    let source: LibrarySourceID
    let isOffline: Bool
}

private struct SavedItemLink<Content: View>: View {
    let hit: SearchHit
    let content: Content

    init(hit: SearchHit, @ViewBuilder content: () -> Content) {
        self.hit = hit
        self.content = content()
    }

    var body: some View {
        Group {
            switch hit {
            case .album(let album): NavigationLink(value: AnyHashable(album)) { content }.albumContextMenu(album)
            case .artist(let artist): NavigationLink(value: AnyHashable(artist)) { content }
            case .playlist(let playlist): NavigationLink(value: AnyHashable(playlist)) { content }
            case .song(let song):
                SavedSongButton(song: song, content: content)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(hit.displaySearchTitle), \(hit.savedSubtitle)")
    }
}

private struct SavedSongButton<Content: View>: View {
    let song: LibraryTrack
    let content: Content
    @Environment(PlayerController.self) private var player

    var body: some View {
        Button {
            player.play([song.track])
        } label: {
            content
        }
        .songContextMenu(song)
        .accessibilityLabel(
            "\(MediaTitleFormatting.song(song.track.title)), \(MediaTitleFormatting.artist(song.track.artist))")
    }
}

extension SearchHit {
    fileprivate var savedSubtitle: String {
        switch self {
        case .song(let song): String(localized: "Song · \(MediaTitleFormatting.artist(song.track.artist))")
        case .album(let album): String(localized: "Album · \(MediaTitleFormatting.artist(album.artist))")
        case .artist: String(localized: "Artist")
        case .playlist(let playlist): String(localized: "Playlist · \(HomeFormatting.songCount(playlist.songCount))")
        }
    }
}

/// Knows which of the page's songs lost their star, and tells the page only when that changes. Read by the page itself,
/// every song's star was part of it: each time the details of a few songs arrived, the whole page and all rows on
/// screen were built again, in the middle of a scroll.
private struct UnfavoritedWatch: View {
    let items: [SearchHit]
    @Binding var unfavorited: Set<String>
    /// A song that had left has its star again: the page asks for the list once more, which no longer held the song.
    let onReturn: @MainActor () -> Void
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    /// The songs that lost their star while the page was open, by their hit's id. The list drops them soon after.
    @State private var left: [String: String] = [:]

    private var current: [String: String] {
        var songs: [String: String] = [:]
        for case .song(let song) in items where factsStore?.isFavorite(for: song.id) == false {
            songs[SearchHit.song(song).id] = song.id
        }
        return songs
    }

    private var returned: Set<String> {
        Set(left.filter { factsStore?.isFavorite(for: $0.value) == true }.keys)
    }

    var body: some View {
        Color.clear
            .onChange(of: current, initial: true) { _, songs in
                left.merge(songs) { $1 }
                let ids = Set(songs.keys)
                if unfavorited != ids { unfavorited = ids }
            }
            .onChange(of: returned) { _, ids in
                guard !ids.isEmpty else { return }
                for id in ids { left[id] = nil }
                onReturn()
            }
            .accessibilityHidden(true)
    }
}

/// A song's row that redraws only when what it shows changes, as on the Songs page.
private struct SavedSongRow: View, Equatable {
    let song: LibraryTrack
    let subtitle: String
    let play: @MainActor () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.song == rhs.song && lhs.subtitle == rhs.subtitle
    }

    var body: some View {
        LibrarySongRow(song: song, subtitle: subtitle, play: play, isLibraryList: true)
    }
}
