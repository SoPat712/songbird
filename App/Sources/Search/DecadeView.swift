import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// Albums released in a decade, with playback across its releases.
struct DecadeView: View {
    let decade: Decade
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var model = DecadeModel()
    @State private var sort = DecadeSort.newest
    @State private var openedSource: LibrarySourceID?
    @State private var shuffleTask: Task<Void, Never>?
    @State private var shuffleRequest = UUID()
    @State private var isShuffling = false
    @State private var showsShuffleError = false

    var body: some View {
        let connection = accounts.currentMusicConnection
        let source = currentSource
        let isCurrent = model.source == source && model.sort == sort

        DecadeContent(
            decade: decade,
            albums: isCurrent ? model.albums : [],
            total: isCurrent ? model.total : nil,
            isLoading: !isCurrent || model.isLoading,
            hasError: isCurrent && model.hasError,
            isShuffling: isShuffling,
            sort: $sort,
            refresh: { await model.load(decade: decade, sort: sort, connection: connection, source: source) },
            loadMore: { await model.loadMore(near: $0) },
            play: { shuffled in play(shuffled: shuffled, connection: connection, source: source) }
        )
        .task(id: DecadeRequest(source: source, sort: sort)) {
            if let openedSource, openedSource.accountID != source.accountID {
                dismiss()
                return
            }
            openedSource = source
            await model.load(decade: decade, sort: sort, connection: connection, source: source)
        }
        .onChange(of: currentSource) {
            shuffleTask?.cancel()
            shuffleRequest = UUID()
            isShuffling = false
            showsShuffleError = false
            if openedSource?.accountID != accounts.currentAccountId { dismiss() }
        }
        .onDisappear {
            shuffleTask?.cancel()
            shuffleRequest = UUID()
            isShuffling = false
        }
        .alert("Couldn't play the \(decade.title)", isPresented: $showsShuffleError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    /// Plays every song of the decade's albums, in the page's order or shuffled.
    private func play(shuffled: Bool, connection: MusicAccountConnection?, source: LibrarySourceID) {
        guard let connection, currentSource == source, model.source == source, !model.isLoading, !isShuffling else {
            return
        }
        let loadedAlbums = model.albums
        let loadedOffset = model.nextStartIndex
        let loadedTotal = model.total ?? loadedOffset
        let requestedSort = sort
        let previousQueue = player.queue
        let request = UUID()
        shuffleRequest = request
        isShuffling = true
        shuffleTask = Task {
            defer { if shuffleRequest == request { isShuffling = false } }
            do {
                let library = connection.musicLibrary
                let requests = LibraryBrowseRequests(library: connection.musicLibrary)
                var albums = loadedAlbums
                var offset = loadedOffset
                var total = loadedTotal
                var albumIds = Set(albums.map(\.id))
                while offset < total {
                    let page = try await requests.albums(
                        in: decade, sort: requestedSort, startIndex: offset, limit: 200)
                    try Task.checkCancellation()
                    guard currentSource == source, shuffleRequest == request,
                        player.queue == previousQueue
                    else { return }
                    albums.append(contentsOf: page.albums.filter { albumIds.insert($0.id).inserted })
                    offset += page.albums.count
                    total = page.total
                    if page.albums.isEmpty { break }
                }
                var tracks: [PlayableTrack] = []
                var seen: Set<String> = []
                for album in albums {
                    try Task.checkCancellation()
                    let detail = try await library.album(id: album.id)
                    try Task.checkCancellation()
                    guard currentSource == source, shuffleRequest == request,
                        player.queue == previousQueue
                    else { return }
                    let additions = detail.tracks.map(\.track).filter { seen.insert($0.id).inserted }
                    tracks += additions
                }
                try Task.checkCancellation()
                guard !tracks.isEmpty, currentSource == source, shuffleRequest == request,
                    player.queue == previousQueue
                else { return }
                player.play(tracks, context: QueueContext(kind: .songs, title: decade.title), shuffle: shuffled)
            } catch {
                guard !Task.isCancelled, currentSource == source, shuffleRequest == request else { return }
                showsShuffleError = true
            }
        }
    }
}

private typealias DecadeSort = DecadeAlbumSort

private struct DecadeRequest: Hashable {
    let source: LibrarySourceID
    let sort: DecadeSort
}

private struct DecadeContent: View {
    let decade: Decade
    let albums: [AlbumSummary]
    let total: Int?
    let isLoading: Bool
    let hasError: Bool
    let isShuffling: Bool
    @Binding var sort: DecadeSort
    let refresh: @MainActor @Sendable () async -> Void
    var loadMore: @MainActor @Sendable (String) async -> Void = { _ in }
    /// Plays the decade, shuffled when the argument is true.
    let play: @MainActor (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.usesWideContent) private var usesWideContent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BrowseContentTitle(title: decade.title)
                Text(
                    "Albums from \(decade.startYear.formatted(.number.grouping(.never))) to \((decade.startYear + 9).formatted(.number.grouping(.never)))"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                // The pair every page about one thing has (a decade once had "Shuffle the …" alone).
                PlaylistPlaybackButtons(
                    title: String(localized: "the \(decade.title)"),
                    canPlay: !(isLoading || hasError || albums.isEmpty),
                    isPreparing: isShuffling, play: { _, shuffled in play(shuffled) }
                )

                count

                PlaceholderReveal(isPlaceholder: isLoading && albums.isEmpty, alignment: .leading, spacing: 14) {
                    let slots = PlaceholderRevealTiming.standard.slots(for: albums.prefix(12).map(\.id))
                    LazyVGrid(columns: columns, alignment: .leading, spacing: AlbumGrid.rowSpacing) {
                        ForEach(albums) { album in
                            NavigationLink(value: AnyHashable(album)) { AlbumTile(album: album) }
                                .buttonStyle(.plain)
                                .albumContextMenu(album)
                                .accessibilityLabel(
                                    "\(MediaTitleFormatting.album(album.title)), \(AlbumFormatting.artistAndYear(album))"
                                )
                                .revealSlot(slots[album.id])
                                .onAppear { Task { await loadMore(album.id) } }
                        }
                    }
                    trailingState
                } placeholder: {
                    ShimmerSkeleton(layout: .grid, count: 6, showsTitle: false)
                        .accessibilityLabel("Loading albums")
                }
            }
            .padding(.horizontal, SongbirdSpacing.page)
            .padding(.bottom, 20)
        }
        .refreshesItself { await refresh() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { sortMenu }
        }
        .background(Color(.systemBackground))
        .navigationTitle(decade.title)
        .hiddenNavigationTitle()
        .tint(SongbirdColor.accent)
    }

    @ViewBuilder
    private var trailingState: some View {
        if isLoading, albums.isEmpty {
            // The placeholder stands in while the first page loads.
        } else if isLoading {
            LoadingDots(size: .small)
                .frame(maxWidth: .infinity, minHeight: 100)
                .accessibilityLabel("Loading albums")
        } else if hasError {
            PageLoadError(
                title: String(localized: "Couldn't load albums"),
                spokenRetryLabel: String(localized: "Try loading albums again"), retry: refresh
            )
            .revealSlot(0)
            .transition(.opacity)
        } else if albums.isEmpty {
            ContentUnavailableView("No albums from the \(decade.title)", systemImage: "square.stack")
                .revealSlot(0)
        }
    }

    private var columns: [GridItem] {
        if usesWideContent {
            return [
                GridItem(
                    .adaptive(
                        minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 168,
                        maximum: dynamicTypeSize.isAccessibilitySize ? 400 : 200), spacing: AlbumGrid.columnSpacing,
                    alignment: .top)
            ]
        }
        return Array(
            repeating: GridItem(.flexible(), spacing: AlbumGrid.columnSpacing, alignment: .top),
            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }

    private var count: some View {
        // A blank line until the total arrives keeps the grid from moving down when it does.
        Text(total.map(AlbumFormatting.albumCount) ?? " ")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .contentTransition(.numericText(value: Double(total ?? 0)))
            .animation(reduceMotion ? nil : SongbirdMotion.list, value: total)
            .accessibilityHidden(total == nil)
    }

    private var sortMenu: some View {
        LibrarySortMenu("Sort albums", currentChoice: sort.title) {
            Picker("Sort albums", selection: $sort) {
                ForEach(DecadeSort.allCases, id: \.self) { option in Text(option.title).tag(option) }
            }
        }
    }
}

extension DecadeSort {
    /// The choice's name in the listener's language (its raw value is English and names the request).
    fileprivate var title: String {
        switch self {
        case .newest: String(localized: "Newest first", comment: "Library sort order.")
        case .oldest: String(localized: "Oldest first", comment: "Library sort order.")
        case .title: String(localized: "Title", comment: "Library sort order.")
        }
    }
}

@MainActor
@Observable
private final class DecadeModel {
    private(set) var source: LibrarySourceID?
    private(set) var albums: [AlbumSummary] = []
    private(set) var total: Int?
    private(set) var isLoading = true
    private(set) var hasError = false
    private(set) var sort = DecadeSort.newest
    private(set) var nextStartIndex = 0
    private var generation = UUID()
    private var pager: DecadeAlbumPager?

    func load(decade: Decade, sort: DecadeSort, connection: MusicAccountConnection?, source: LibrarySourceID) async {
        let request = UUID()
        generation = request
        // The same list asked for again, as when the page is shown again, stays until its answer comes.
        if self.source != source || self.sort != sort {
            self.source = source
            self.sort = sort
            albums = []
            nextStartIndex = 0
            total = nil
        }
        pager = nil
        isLoading = true
        hasError = false
        defer { if generation == request { isLoading = false } }
        guard let connection else {
            hasError = true
            return
        }
        do {
            let pager = DecadeAlbumPager(
                requests: LibraryBrowseRequests(library: connection.musicLibrary), decade: decade, sort: sort)
            self.pager = pager
            let page = try await pager.load()
            guard generation == request, !Task.isCancelled else { return }
            apply(page)
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasError = true
        }
    }

    func loadMore(near id: String) async {
        guard !isLoading, !hasError, let pager, albums.suffix(20).contains(where: { $0.id == id }),
            nextStartIndex < (total ?? 0)
        else { return }
        let request = generation
        isLoading = true
        defer { if generation == request { isLoading = false } }
        do {
            let page = try await pager.loadMore(near: id)
            guard generation == request, !Task.isCancelled else { return }
            if let page { apply(page) }
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasError = true
        }
    }

    private func apply(_ page: DecadeAlbumPage) {
        albums = page.albums
        total = page.total
        nextStartIndex = page.nextStartIndex
    }
}

private struct DecadePreview: View {
    var body: some View {
        NavigationStack {
            DecadeContent(
                decade: Decade(startYear: 1990),
                albums: [
                    AlbumSummary(id: "harbor-lights", title: "Harbor Lights", artist: "Harbor & Vale", year: 1998),
                    AlbumSummary(id: "static-bloom", title: "Static Bloom", artist: "Static Bloom", year: 1996),
                    AlbumSummary(id: "long-distance", title: "Long Distance", artist: "The Tidelines", year: 1994),
                    AlbumSummary(id: "velvet-hours", title: "Velvet Hours", artist: "Marlowe Kane", year: 1991),
                ],
                total: 46,
                isLoading: false,
                hasError: false,
                isShuffling: false,
                sort: .constant(.newest),
                refresh: {},
                play: { _ in }
            )
        }
    }
}

#Preview("Decade") { DecadePreview() }

#Preview("Decade · Accessibility") {
    DecadePreview()
        .dynamicTypeSize(.accessibility5)
        .preferredColorScheme(.dark)
}

#Preview("Decade · iPad") {
    DecadePreview()
        .environment(\.usesTabletLayout, true)
        .frame(width: 870, height: 834)
}
