import DesignSystem
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Library · Playlists, with the pinned grid on top.
struct PlaylistsView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(BrowseRouter.self) private var router
    @Environment(PinnedPlaylists.self) private var pins
    @AppStorage("library.playlists.sort") private var sort = PlaylistSort.recentlyAdded
    @State private var playlists: [PlaylistSummary] = []
    @State private var isLoading = true
    @State private var isCreating = false
    @State private var hasError = false
    @State private var showsNewPlaylist = false
    @State private var generation = UUID()
    @State private var loadedSource: LibrarySourceID?
    @State private var hasSnapshot = false
    /// Offline with no list of playlists ever saved.
    @State private var hasNothingSaved = false
    @State private var sorted = SortedPlaylists()
    @State private var downloads = DownloadManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A playlist hidden from its menu leaves at once, before the list reloads.
    private var sortedPlaylists: [PlaylistSummary] {
        let hidden = accounts.hiddenPlaylists.ids(for: accounts.currentAccountId)
        let playlists = sorted.playlists(playlists, by: sort)
        return hidden.isEmpty ? playlists : playlists.filter { !hidden.contains($0.id) }
    }

    var body: some View {
        let source = accounts.currentLibrarySource
        // Offline mode, or a server that doesn't answer: the list is what it last saved, and a playlist that wasn't
        // downloaded keeps its cover, greyed.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        PlaylistsContent(
            allPlaylists: loadedSource?.accountID == source.accountID ? sortedPlaylists : [],
            isLoading: loadedSource?.accountID != source.accountID || (isLoading && !hasSnapshot),
            hasError: loadedSource?.accountID == source.accountID && hasError,
            hasNothingSaved: loadedSource?.accountID == source.accountID && isOffline && hasNothingSaved,
            canCreate: !isCreating && !isOffline && accounts.currentMusicConnection != nil,
            newPlaylist: {
                showsNewPlaylist = true
            },
            retry: { await load() },
            supportsEditing: accounts.musicFeatures.showsPlaylistEditing
        )
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil)
        .tint(SongbirdColor.accent)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                PlaylistsLayoutMenu(sort: $sort)
                if accounts.musicFeatures.showsPlaylistEditing {
                    Button {
                        showsNewPlaylist = true
                    } label: {
                        Image(systemName: "plus")
                            .accessibilityHidden(true)
                    }
                    .disabled(isCreating || isOffline || accounts.currentMusicConnection == nil)
                    .accessibilityLabel("New playlist")
                }
            }
        }
        .modifier(
            NewPlaylistPrompt(
                isPresented: $showsNewPlaylist, isCreating: $isCreating,
                known: { isLoading || hasError ? nil : Set(playlists.map(\.id)) },
                onCreated: { playlist in
                    playlists.removeAll { $0.id == playlist.id }
                    playlists.insert(playlist, at: 0)
                    router.show(playlist)
                })
        )
        .task(id: PlaylistsLoad(source: source, isOffline: isOffline)) {
            await AccountResponseCache.shared.use(accounts)
            await SavedPages.use(accounts)
            guard !Task.isCancelled else { return }
            isCreating = false
            showsNewPlaylist = false
            pins.use(accounts)
            await load()
            guard !Task.isCancelled else { return }
            // The pins the phone holds are shown as they are; their sync with the server waits for it.
            if !isOffline { await pins.refresh() }
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("playlists") }
            #endif
        }
        .refreshesItself {
            // Offline, a pull looks for the server again; the list loads by itself once it answers.
            if isOffline {
                await OfflinePages.lookForServer(accounts: accounts, downloads: downloads)
            } else {
                await load()
                await pins.refresh()
            }
        }
        // A playlist renamed or deleted on its own page: a deleted one leaves at once, then the names load again.
        .onChange(of: PlaylistListChanges.shared.revision) {
            let deleted = PlaylistListChanges.shared.deletedIDs
            playlists.removeAll { deleted.contains($0.id) }
            Task { await load() }
        }
        // A playlist brought back from Settings returns with the next list.
        .onChange(of: accounts.hiddenPlaylists.ids(for: accounts.currentAccountId)) { hidden, now in
            guard !hidden.isSubset(of: now) else { return }
            Task { await load() }
        }
    }

    private func load() async {
        let request = UUID()
        generation = request
        let source = accounts.currentLibrarySource
        if loadedSource?.accountID != source.accountID {
            playlists = []
            hasSnapshot = false
        }
        loadedSource = source
        isLoading = true
        hasError = false
        defer { if generation == request { isLoading = false } }
        if playlists.isEmpty,
            let cached = await ScreenResponseCache.load(
                [PlaylistSummary].self, accountID: source.accountID, key: "playlists")
        {
            guard generation == request, !Task.isCancelled else { return }
            // A copy from before a delete on this phone would bring the playlist back until the server answers.
            playlists = cached.filter { !PlaylistListChanges.shared.deletedIDs.contains($0.id) }
            hasSnapshot = true
        }
        guard generation == request, !Task.isCancelled else { return }
        let savedKey = SavedPages.key("playlists", libraries: source.musicLibraryIDs)
        if OfflinePages.isOffline(accounts: accounts, downloads: downloads) {
            // The list as it was last saved, with the server asked nothing. Where the cache has no copy, the one
            // in Application Support, which iOS doesn't purge.
            if playlists.isEmpty,
                let saved = await SavedPages.page([PlaylistSummary].self, accountID: source.accountID, key: savedKey)
                    .value
            {
                guard generation == request, !Task.isCancelled else { return }
                playlists = saved.filter { !PlaylistListChanges.shared.deletedIDs.contains($0.id) }
                hasSnapshot = true
            }
            // Nothing saved: the playlists downloaded whole stand in, so they are still found from Playlists.
            if playlists.isEmpty, !hasSnapshot {
                playlists = OnPhoneLibrary.shared.playlists(accountID: source.accountID, downloads: downloads)
            }
            hasNothingSaved = playlists.isEmpty && !hasSnapshot
            return
        }
        hasNothingSaved = false
        guard let connection = accounts.currentMusicConnection else {
            hasError = true
            return
        }
        do {
            let loaded = try await connection.musicLibrary.playlists { @MainActor checking in
                // With nothing showing yet, every playlist shows while the music library filter checks them.
                guard generation == request, !hasSnapshot, !Task.isCancelled else { return }
                playlists = checking
                hasSnapshot = true
            }
            try Task.checkCancellation()
            guard generation == request,
                source == accounts.currentLibrarySource
            else { return }
            if playlists != loaded {
                // The ones the filter hides fade out of a list already showing.
                if !connection.musicLibraryIds.isEmpty, !playlists.isEmpty, !reduceMotion {
                    withAnimation(SongbirdMotion.large) { playlists = loaded }
                } else {
                    playlists = loaded
                }
            }
            hasSnapshot = true
            await ScreenResponseCache.save(loaded, accountID: source.accountID, key: "playlists")
            await SavedPages.save(loaded, accountID: source.accountID, key: savedKey)
            SiriVocabulary.playlistsLoaded(loaded, accountID: source.accountID)
        } catch {
            guard generation == request, !Task.isCancelled,
                source == accounts.currentLibrarySource
            else { return }
            hasError = true
        }
    }
}

/// Playlists' button: how the covers are laid out and in what order.
private struct PlaylistsLayoutMenu: View {
    @Binding var sort: PlaylistSort
    @AppStorage(CoverLayout.playlistsKey) private var layout = CoverLayout.list

    var body: some View {
        CoverLayoutMenu("View and sort playlists", layout: $layout, currentChoice: sort.title) {
            CoverMenuChoices(
                title: "Sort by", selection: $sort, choices: Array(PlaylistSort.allCases), name: \.title)
        }
    }
}

/// What the page loads for: its source, and whether the server may be asked. A change of either loads again.
private struct PlaylistsLoad: Hashable {
    let source: LibrarySourceID
    let isOffline: Bool
}

/// The last sorted list, so redraws reuse it until the playlists or the order change.
@MainActor
private final class SortedPlaylists {
    private var input: [PlaylistSummary] = []
    private var sort: PlaylistSort?
    private var output: [PlaylistSummary] = []

    func playlists(_ playlists: [PlaylistSummary], by sort: PlaylistSort) -> [PlaylistSummary] {
        if sort == self.sort, playlists == input { return output }
        input = playlists
        self.sort = sort
        output = playlists.sorted { lhs, rhs in
            switch sort {
            case .recentlyAdded:
                if lhs.dateCreated != rhs.dateCreated {
                    return (lhs.dateCreated ?? .distantPast) > (rhs.dateCreated ?? .distantPast)
                }
            case .name:
                let order = lhs.name.localizedStandardCompare(rhs.name)
                if order != .orderedSame { return order == .orderedAscending }
            }
            return lhs.id < rhs.id
        }
        return output
    }
}

private struct PlaylistsContent: View {
    /// Every playlist shown; allstarr's feeds and followed playlists get sections of their own, and its mixes live
    /// in For You.
    let allPlaylists: [PlaylistSummary]
    let isLoading: Bool
    let hasError: Bool
    /// Offline with no list ever saved: the rows keep their shape, drawn empty and still.
    var hasNothingSaved = false
    let canCreate: Bool
    let newPlaylist: () -> Void
    let retry: @MainActor @Sendable () async -> Void
    var supportsEditing = true
    @AppStorage(CoverLayout.playlistsKey) private var chosenLayout = CoverLayout.list
    @State private var place = CoverPlace()
    @Environment(PinnedPlaylists.self) private var pins
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.readingContentWidth) private var readingContentWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onPhoneIndex) private var onPhone

    private var layout: CoverLayout {
        chosenLayout.drawn(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }
    /// The listener's own playlists, and everything on plain Jellyfin. A pinned playlist shows only in the pinned
    /// grid, never a second time in the list under it.
    private var playlists: [PlaylistSummary] { unpinned.filter { $0.source == nil } }
    private var feeds: [PlaylistSummary] { unpinned.filter { $0.source == .feed } }
    private var followed: [PlaylistSummary] { unpinned.filter { $0.source == .followed } }
    private var unpinned: [PlaylistSummary] { allPlaylists.filter { !pins.isPinned($0.id) } }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                page(size: geometry.size)
                    .keepsCoverPlace(
                        place, layout: layout, ids: { (playlists + feeds + followed).map(\.id) }, scroll: scroll)
            }
        }
        .background(Color(.systemBackground))
    }

    private func page(size: CGSize) -> some View {
        let width = min(size.width, readingContentWidth) - 2 * pageMargin
        let header = LibraryPageHeader(
            // No count over empty places: offline with nothing saved, "0" said the listener had none.
            title: String(localized: "Playlists"),
            count: (isLoading || hasNothingSaved) && allPlaylists.isEmpty ? nil : allPlaylists.count,
            spokenCount: PlaylistFormatting.playlists(allPlaylists.count))
        return ScrollView {
            VStack(spacing: 0) {
                header
                PinnedPlaylistsGrid()
                if !pins.pins.isEmpty, !playlists.isEmpty {
                    sectionTitle(String(localized: "All playlists"))
                }
                PlaceholderReveal(isPlaceholder: isLoading && allPlaylists.isEmpty, spacing: 0) {
                    grid(playlists, width: width)
                    if !feeds.isEmpty {
                        section(
                            String(
                                localized: "Feeds", comment: "Library playlists made by a service for the listener."),
                            feeds, width: width)
                    }
                    if !followed.isEmpty {
                        section(
                            String(
                                localized: "Followed",
                                comment: "Library playlists by other people that the listener follows."), followed,
                            width: width)
                    }
                    if hasError {
                        // A failed refresh leaves the list up, with a quiet line under it.
                        Group {
                            if allPlaylists.isEmpty {
                                errorState
                            } else {
                                InlineLoadError(
                                    message: String(localized: "Couldn't load playlists"),
                                    spokenRetryLabel: String(localized: "Try loading playlists again"), retry: retry
                                )
                                .padding(20)
                            }
                        }
                        .revealSlot(0)
                        .transition(.opacity)
                    } else if hasNothingSaved, allPlaylists.isEmpty, !isLoading {
                        savedPlaceholder(width: width)
                            .padding(.horizontal, pageMargin)
                            .revealSlot(0)
                            .transition(.opacity)
                    } else if allPlaylists.isEmpty, !isLoading {
                        // In the middle of the page, as on Songs, Artists and Albums.
                        emptyState
                            .fillsLibraryPage(height: size.height)
                            .revealSlot(0)
                            .transition(.opacity)
                    }
                } placeholder: {
                    loadingPlaceholder(width: width)
                        .padding(.horizontal, pageMargin)
                        .accessibilityLabel("Loading playlists")
                }
            }
            // Pinning or unpinning from a playlist's menu moves the shelf and the list along smoothly.
            .animation(reduceMotion ? nil : SongbirdMotion.large, value: pins.pins)
            // On everything under each other, so the later sections move with the covers above them.
            .animation(reduceMotion ? nil : SongbirdMotion.large, value: layout)
            .padding(.bottom, 20)
            .phoneLandscapeReadingWidth()
            .frame(maxWidth: .infinity)
        }
        .libraryTitleInBar(header)
    }

    private func section(_ title: String, _ playlists: [PlaylistSummary], width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle(title)
            grid(playlists, width: width)
        }
    }

    /// Section titles get 28 pt above and 6 pt below on every Library page. Rows bring as much room of their own, and
    /// covers none, so over those the title has it too.
    private func sectionTitle(_ title: String) -> some View {
        SectionHeading(title: title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, pageMargin)
            .padding(.top, 28)
            .padding(.bottom, layout == .list ? 6 : 12)
    }

    private func grid(_ playlists: [PlaylistSummary], width: CGFloat) -> some View {
        let slots = PlaceholderRevealTiming.standard.slots(for: allPlaylists.prefix(12).map(\.id))
        return CoverGrid(layout: layout, width: width) {
            ForEach(playlists) { playlist in
                NavigationLink(value: AnyHashable(playlist)) { tile(playlist) }
                    .buttonStyle(.plain)
                    .hoverEffect(layout == .list ? .highlight : .lift, isEnabled: usesTabletLayout)
                    .accessibilityLabel("\(playlist.name), \(PlaylistFormatting.metadata(playlist))")
                    .playlistContextMenu(playlist)
                    .offlineDimmed(
                        onPhone.map { !$0.holds(playlistID: playlist.id) } ?? false, opening: AnyHashable(playlist)
                    )
                    .revealSlot(slots[playlist.id])
            }
        }
        .padding(.horizontal, pageMargin)
    }

    private func tile(_ playlist: PlaylistSummary) -> some View {
        let songs = PlaylistFormatting.songs(playlist.songCount)
        // Three across has room for the length beside a small count only, and a page with it under half of its covers
        // looks uneven.
        return CoverTile(
            title: playlist.name, subtitle: layout == .medium ? songs : PlaylistFormatting.metadata(playlist),
            shortSubtitle: songs, layout: layout
        ) { corner in
            PlaylistMosaic(urls: [playlist.artworkURL].compactMap(\.self))
                .clipShape(.rect(cornerRadius: corner))
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func loadingPlaceholder(width: CGFloat) -> some View {
        if layout == .list {
            ShimmerSkeleton(
                showsTitle: false, artworkSize: 48, rowVerticalPadding: 8, wideCount: 24, opensPages: true)
        } else {
            ShimmerSkeleton(covers: layout, width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        }
    }

    @ViewBuilder
    private func savedPlaceholder(width: CGFloat) -> some View {
        if layout == .list {
            SavedPagePlaceholder(artworkSize: 48)
        } else {
            SavedPagePlaceholder(
                covers: layout, width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        }
    }

    private var errorState: some View {
        PageLoadError(
            title: String(localized: "Couldn't load playlists"),
            spokenRetryLabel: String(localized: "Try loading playlists again"), retry: retry
        )
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No playlists yet", systemImage: "music.note.list")
        } actions: {
            if supportsEditing {
                Button(action: newPlaylist) {
                    Text("New Playlist…")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .tint(SongbirdColor.accent)
                .disabled(!canCreate)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
    }
}

/// The covers of a page with a View button. One grid for every layout, so that a change of layout moves what is in it
/// and builds nothing anew; its list has the columns of `OpeningRows`.
struct CoverGrid<Content: View>: View {
    let layout: CoverLayout
    /// Between the page's margins.
    let width: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.widePage) private var widePage
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
        guard layout == .list, let widePage else {
            return layout.columns(width: width, isAccessibilitySize: isAccessibilitySize)
        }
        let count = WidePage.openingRowColumns(
            in: widePage.contentWidth, spacing: widePage.margin, isAccessibilitySize: isAccessibilitySize)
        return Array(repeating: GridItem(.flexible(), spacing: widePage.margin, alignment: .top), count: count)
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: layout.rowSpacing) { content }
            .scrollTargetLayout()
    }
}

private enum PlaylistSort: String, CaseIterable {
    case recentlyAdded = "Recently added"
    case name = "Name"

    var title: String {
        switch self {
        case .recentlyAdded: String(localized: "Recently added", comment: "Browse or filter label.")
        case .name: String(localized: "Name", comment: "Browse or filter label.")
        }
    }
}

#Preview("Library · Playlists") {
    NavigationStack {
        PlaylistsContent(
            allPlaylists: [
                PlaylistSummary(id: "night-drives", name: "Night Drives", songCount: 32, duration: 7_440),
                PlaylistSummary(id: "sunday-morning", name: "Sunday Morning", songCount: 18, duration: 4_260),
                PlaylistSummary(
                    id: "weekly", name: "Weekly Discoveries", songCount: 30, duration: 6_300, source: .feed),
                PlaylistSummary(
                    id: "friend", name: "A Friend's Road Trip", songCount: 41, duration: 9_120, source: .followed),
                PlaylistSummary(id: "workout", name: "Workout", songCount: 46, duration: 10_680),
            ],
            isLoading: false, hasError: false, canCreate: true,
            newPlaylist: {}, retry: {}
        )
        .navigationTitle("Playlists")
        .hiddenNavigationTitle()
    }
    .environment(PinnedPlaylists())
    .tint(SongbirdColor.accent)
}
