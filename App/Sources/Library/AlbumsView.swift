import DesignSystem
import Observation
import Player
import ServerKit
import SongbirdModels
import SwiftUI

struct AlbumsView: View {
    let sort: AlbumSort
    /// True once the server has answered with an empty list: there is nothing to shuffle then.
    @Binding var hasNoAlbums: Bool
    @Environment(AccountManager.self) private var accounts
    @State private var model = AlbumsModel()
    @State private var downloads = DownloadManager.shared

    var body: some View {
        let connection = accounts.currentMusicConnection
        // Offline mode, or a server that doesn't answer: the list is what it last saved, and an album with nothing
        // on the phone keeps its cover, greyed.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        let request = AlbumsRequest(
            source: LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection),
            sort: sort, isOffline: isOffline
        )

        let isCurrent = model.source?.accountID == request.source.accountID && model.sort == request.sort

        AlbumsContent(
            albums: isCurrent ? model.albums : [],
            // A Subsonic server lists albums a page at a time without saying how many there are: its total is one
            // more than what has loaded, so there's no count to show before the last page.
            total: isCurrent && !(model.hasMore && connection.map { $0.jellyfin == nil } == true) ? model.total : nil,
            isLoading: !isCurrent || (model.isLoading && !model.isRefreshing),
            hasError: isCurrent && model.hasError,
            hasNothingSaved: isCurrent && isOffline && model.hasNothingSaved,
            refresh: {
                // Offline, a pull looks for the server again; the list loads by itself once it answers.
                if isOffline {
                    await OfflinePages.lookForServer(accounts: accounts, downloads: downloads)
                } else {
                    await model.refresh()
                }
            },
            retry: { await model.retry() },
            loadMore: { await model.loadMore(near: $0) }
        )
        .onChange(
            of: isCurrent && !isOffline && !model.isLoading && !model.hasError && model.albums.isEmpty, initial: true
        ) { hasNoAlbums = $1 }
        .environment(\.onPhoneIndex, isOffline ? OnPhoneLibrary.shared.index(accountID: request.source.accountID) : nil)
        .task(id: request) {
            await AccountResponseCache.shared.use(accounts)
            await SavedPages.use(accounts)
            guard !Task.isCancelled else { return }
            await model.load(connection: connection, sort: request.sort, source: request.source, isOffline: isOffline)
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("albums") }
            #endif
        }
    }
}

struct AlbumsContent: View {
    let albums: [AlbumSummary]
    let total: Int?
    let isLoading: Bool
    let hasError: Bool
    /// Offline with no list ever saved: the grid keeps its shape, drawn empty and still.
    var hasNothingSaved = false
    let refresh: @MainActor @Sendable () async -> Void
    let retry: @MainActor @Sendable () async -> Void
    let loadMore: @MainActor @Sendable (String) async -> Void
    @AppStorage(CoverLayout.albumsKey) private var chosenLayout = CoverLayout.large
    @State private var place = CoverPlace()
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onPhoneIndex) private var onPhone

    private var layout: CoverLayout {
        chosenLayout.drawn(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                page(size: geometry.size)
                    .keepsCoverPlace(place, layout: layout, ids: { albums.map(\.id) }, scroll: scroll)
            }
        }
    }

    private func page(size: CGSize) -> some View {
        let width = size.width - 2 * pageMargin
        let header = LibraryPageHeader(
            title: String(localized: "Albums"), count: total, spokenCount: total.map(AlbumFormatting.albumCount))
        return ScrollView {
            VStack(spacing: 0) {
                header

                PlaceholderReveal(isPlaceholder: albums.isEmpty && isLoading, spacing: 8) {
                    if albums.isEmpty {
                        firstPageState(width: width)
                            .fillsLibraryPage(height: size.height, alignment: .top)
                            .revealSlot(0)
                    } else {
                        let slots = PlaceholderRevealTiming.standard.slots(for: albums.prefix(12).map(\.id))
                        LazyVGrid(
                            columns: layout.columns(
                                width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize),
                            alignment: .leading, spacing: layout.rowSpacing
                        ) {
                            ForEach(albums) { album in
                                NavigationLink(value: AnyHashable(album)) {
                                    AlbumTile(album: album, layout: layout)
                                }
                                .buttonStyle(.plain)
                                .albumContextMenu(album)
                                .accessibilityLabel(
                                    "\(MediaTitleFormatting.album(album.title)), \(AlbumFormatting.artistAndYear(album))"
                                )
                                .offlineDimmed(
                                    onPhone.map { !$0.holds(album: album) } ?? false, opening: AnyHashable(album)
                                )
                                .revealSlot(slots[album.id])
                                .onAppear {
                                    Task { await loadMore(album.id) }
                                }
                            }
                        }
                        .scrollTargetLayout()
                        .animation(reduceMotion ? nil : SongbirdMotion.large, value: layout)
                        .padding(.horizontal, pageMargin)

                        if isLoading {
                            MoreRowsLoading(spokenLabel: String(localized: "Loading more albums"))
                        } else if hasError {
                            pageError
                                .padding(.vertical, 12)
                                .transition(.opacity)
                        }
                    }
                } placeholder: {
                    ShimmerSkeleton(
                        covers: layout, width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                    )
                    .padding(.horizontal, pageMargin)
                    .accessibilityLabel("Loading albums")
                }
            }
            .padding(.bottom, 20)
        }
        .libraryTitleInBar(header)
        .refreshesItself(automatically: albums.count <= QuietRefreshRule.longestListReloaded) { await refresh() }
    }

    @ViewBuilder
    private func firstPageState(width: CGFloat) -> some View {
        if isLoading {
            // The placeholder stands in while the first page loads.
        } else if hasNothingSaved {
            SavedPagePlaceholder(
                covers: layout, width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            )
            .padding(.horizontal, pageMargin)
        } else if hasError {
            PageLoadError(
                title: String(localized: "Couldn't load albums"),
                spokenRetryLabel: String(localized: "Try loading albums again"), retry: retry
            )
        } else {
            ContentUnavailableView("No albums yet", systemImage: "square.stack")
        }
    }

    private var pageError: some View {
        InlineLoadError(
            message: String(localized: "Couldn't load albums"),
            spokenRetryLabel: String(localized: "Try loading albums again"), retry: retry
        )
    }
}

/// Albums' button: how the covers are laid out and in what order.
struct AlbumsLayoutMenu: View {
    @Binding var sort: AlbumSort
    let choices: [AlbumSort]
    @AppStorage(CoverLayout.albumsKey) private var layout = CoverLayout.large

    var body: some View {
        CoverLayoutMenu("View and sort albums", layout: $layout, currentChoice: sort.libraryTitle) {
            CoverMenuChoices(
                title: "Sort by", selection: $sort, choices: choices, name: \.libraryTitle)
        }
    }
}

struct AlbumTile: View {
    let album: AlbumSummary
    var layout = CoverLayout.large
    @Environment(\.usesTabletLayout) private var usesTabletLayout

    var body: some View {
        let artist = MediaTitleFormatting.artist(album.artist)
        // Three across has room for the year beside a short name only, and half the covers with one looked uneven.
        CoverTile(
            title: MediaTitleFormatting.album(album.title),
            subtitle: layout == .medium ? artist : AlbumFormatting.artistAndYear(album), shortSubtitle: artist,
            layout: layout
        ) { corner in
            ArtworkImage(url: album.artworkURL, item: album.id, cornerRadius: corner, placeholder: .album)
        }
        .hoverEffect(.lift, isEnabled: usesTabletLayout)
        .accessibilityElement(children: .combine)
    }
}

extension AlbumSort {
    /// The orders an account's server can give: Most played needs one that counts what is played by album.
    static func choices(on server: MusicServerCapabilities?) -> [AlbumSort] {
        allCases.filter { $0 != .mostPlayed || server?.albumLists == true }
    }

    var libraryTitle: String {
        switch self {
        case .recentlyAdded: String(localized: "Recently added", comment: "Library sort order.")
        case .title: String(localized: "Title", comment: "Library sort order.")
        case .artist: String(localized: "Artist", comment: "Library sort order.")
        case .year: String(localized: "Year", comment: "Library sort order.")
        case .mostPlayed: String(localized: "Most played", comment: "Library sort order.")
        }
    }
}

private struct AlbumsRequest: Hashable {
    let source: LibrarySourceID
    let sort: AlbumSort
    /// Whether the list is drawn from what it saved; a change loads again.
    let isOffline: Bool
}

@MainActor
@Observable
private final class AlbumsModel {
    private(set) var albums: [AlbumSummary] = []
    private(set) var total: Int?
    private(set) var isLoading = true
    private(set) var hasError = false
    private(set) var isRefreshing = false
    private(set) var source: LibrarySourceID?
    /// Offline with no list ever saved for this order.
    private(set) var hasNothingSaved = false
    private var isOffline = false
    /// The rows came from the saved list. When the server is back only the first page is asked for again, not a
    /// request for every hundred of the saved rows.
    private var showsSavedList = false
    private var library: (any MusicLibraryClient)?
    private(set) var sort = AlbumSort.recentlyAdded
    private var generation = UUID()
    private var nextStartIndex = 0
    private(set) var hasMore = false
    private var failedOperation: FailedOperation?
    /// The list was read from the server to its asked length, so showing the page again needs no other read: a page
    /// left for a minute reads itself again (`refreshesItself`).
    private var isLoaded = false
    /// The end of the list came on screen while it was being read again, when no further page could be asked for.
    private var wantsMore = false

    private enum FailedOperation: Equatable {
        case refresh, loadMore
    }

    func load(connection: MusicAccountConnection?, sort: AlbumSort, source: LibrarySourceID, isOffline: Bool) async {
        let isSameList = self.source == source && self.sort == sort && self.isOffline == isOffline
        if isLoaded, isSameList, !isOffline {
            library = connection.map { $0.musicLibrary }
            return
        }
        let request = UUID()
        generation = request
        isLoaded = false
        // Offline the model holds no way to the server, so nothing in it can ask.
        library = isOffline ? nil : connection.map { $0.musicLibrary }
        self.isOffline = isOffline
        if self.source?.accountID != source.accountID || self.sort != sort {
            albums = []
            total = nil
            nextStartIndex = 0
            hasMore = false
        }
        self.source = source
        self.sort = sort
        if isOffline {
            await showSaved(request: request, sort: sort, source: source)
            return
        }
        hasNothingSaved = false
        isRefreshing = total != nil
        isLoading = true
        if albums.isEmpty,
            let cached = await ScreenResponseCache.loadPage(
                AlbumSummary.self, accountID: source.accountID, key: "albums:\(sort.rawValue)"
            )
        {
            guard generation == request, !Task.isCancelled else { return }
            albums = cached.items
            total = cached.total
            isRefreshing = true
            nextStartIndex = cached.nextStartIndex
            hasMore = nextStartIndex < cached.total
        }
        guard generation == request, !Task.isCancelled else { return }
        await refresh()
    }

    /// The list as it was last saved, with the server asked nothing: how Albums is shown in Offline mode and while
    /// the server doesn't answer. What the page already holds stays as it is.
    private func showSaved(request: UUID, sort: AlbumSort, source: LibrarySourceID) async {
        hasError = false
        failedOperation = nil
        if albums.isEmpty {
            isLoading = true
            let key = SavedPages.key("albums:\(sort.rawValue)", libraries: source.musicLibraryIDs)
            if case .saved(let saved) = await SavedPages.list(AlbumSummary.self, accountID: source.accountID, key: key)
            {
                guard generation == request, !Task.isCancelled else { return }
                albums = saved.items
                total = saved.total
                showsSavedList = true
            } else if let cached = await ScreenResponseCache.loadPage(
                AlbumSummary.self, accountID: source.accountID, key: "albums:\(sort.rawValue)"
            ) {
                guard generation == request, !Task.isCancelled else { return }
                albums = cached.items
                total = cached.total
            }
        }
        guard generation == request, !Task.isCancelled else { return }
        // Nothing saved for this order: the albums on the phone stand in, in color, so a downloaded album is still
        // found from Albums. Empty places only when there are none.
        if albums.isEmpty, total == nil {
            let here = OnPhoneLibrary.shared.albums(accountID: source.accountID)
            if !here.isEmpty {
                albums = here
                total = here.count
            }
        }
        hasMore = false
        isRefreshing = false
        isLoading = false
        hasNothingSaved = albums.isEmpty && total == nil
    }

    func refresh() async {
        // Offline the list is what it saved; a retry or a quiet reload asks nothing.
        guard !isOffline else { return }
        wantsMore = false
        await readAgain()
        // Without this the list looked as if it ended where the rows had been when the read began.
        if wantsMore, let last = albums.last { await loadMore(near: last.id) }
    }

    private func readAgain() async {
        isRefreshing = total != nil
        let request = UUID()
        generation = request
        isLoading = true
        hasError = false
        failedOperation = nil
        defer {
            if generation == request { isLoading = false }
        }
        guard let library else {
            hasError = total == nil
            failedOperation = .refresh
            return
        }
        do {
            let targetCount = showsSavedList ? 100 : max(100, albums.count)
            showsSavedList = false
            let requestedSort = sort
            let accountID = source?.accountID
            let libraries = source?.musicLibraryIDs
            let first = try await library.albums(sort: requestedSort, startIndex: 0, limit: 100)
            try Task.checkCancellation()
            guard generation == request else { return }
            var seen: Set<String> = []
            let firstAlbums = first.albums.filter { seen.insert($0.id).inserted }
            var refreshed = firstAlbums
            var offset = first.albums.count
            var refreshedTotal = first.total
            while offset < min(targetCount, refreshedTotal), !first.albums.isEmpty {
                let page = try await library.albums(sort: requestedSort, startIndex: offset, limit: 100)
                try Task.checkCancellation()
                guard generation == request else { return }
                refreshed.append(contentsOf: page.albums.filter { seen.insert($0.id).inserted })
                refreshedTotal = page.total
                offset += page.albums.count
                if page.albums.isEmpty { break }
            }
            // By artist, the server files an album with two album artists under one it doesn't name: Her Loss shows
            // Drake and sat beside 21 Savage, as it does on Jellyfin's own page. With the whole list loaded it is
            // ordered by the artist each row shows; a larger library keeps the server's order.
            var firstPage = firstAlbums
            if requestedSort == .artist, refreshedTotal <= AlbumArtistOrder.limit {
                while offset < refreshedTotal {
                    let page = try await library.albums(sort: requestedSort, startIndex: offset, limit: 500)
                    try Task.checkCancellation()
                    guard generation == request else { return }
                    if page.albums.isEmpty { break }
                    refreshed.append(contentsOf: page.albums.filter { seen.insert($0.id).inserted })
                    refreshedTotal = page.total
                    offset += page.albums.count
                }
                refreshed = AlbumArtistOrder.sorted(refreshed)
                firstPage = Array(refreshed.prefix(first.albums.count))
            }
            if albums != refreshed { albums = refreshed }
            total = refreshedTotal
            nextStartIndex = offset
            hasMore = !refreshed.isEmpty && offset < refreshedTotal
            isLoaded = true
            await ScreenResponseCache.savePage(
                firstPage, total: first.total, nextStartIndex: first.albums.count,
                accountID: accountID, key: "albums:\(requestedSort.rawValue)")
            // Everything loaded, not the first page alone, is kept where iOS doesn't purge it, for offline.
            await SavedPages.saveList(
                refreshed, total: refreshedTotal, accountID: accountID,
                key: SavedPages.key("albums:\(requestedSort.rawValue)", libraries: libraries)
            )
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasError = true
            failedOperation = .refresh
        }
    }

    func loadMore(near albumID: String) async {
        guard hasMore, !hasError, let library, albums.suffix(20).contains(where: { $0.id == albumID }) else { return }
        guard !isLoading else {
            wantsMore = true
            return
        }
        wantsMore = false
        let request = generation
        isRefreshing = false
        isLoading = true
        failedOperation = nil
        defer {
            if generation == request { isLoading = false }
        }
        do {
            let page = try await library.albums(sort: sort, startIndex: nextStartIndex, limit: 100)
            try Task.checkCancellation()
            guard generation == request else { return }
            var seen = Set(albums.map(\.id))
            albums.append(contentsOf: page.albums.filter { seen.insert($0.id).inserted })
            total = page.total
            nextStartIndex += page.albums.count
            hasMore = !page.albums.isEmpty && nextStartIndex < page.total
            keepLoadedList()
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasError = true
            failedOperation = .loadMore
        }
    }

    /// Saves the longer list after a further page, without holding up the next one. Past the most rows a saved
    /// list keeps there is nothing new to save.
    private func keepLoadedList() {
        guard let source, let total, albums.count - 100 < SavedPages.longestListSaved else { return }
        let kept = albums
        let accountID = source.accountID
        let key = SavedPages.key("albums:\(sort.rawValue)", libraries: source.musicLibraryIDs)
        Task { await SavedPages.saveList(kept, total: total, accountID: accountID, key: key) }
    }

    func retry() async {
        if failedOperation == .loadMore, let last = albums.last, hasMore {
            hasError = false
            await loadMore(near: last.id)
        } else {
            await refresh()
        }
    }
}
