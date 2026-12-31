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
    @Environment(LibraryPlaybackCoordinator.self) private var playbackCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var model = DecadeModel()
    @State private var sort = DecadeSort.newest
    @State private var openedSource: LibrarySourceID?
    @State private var shuffleTask: Task<Void, Never>?
    @State private var shuffleRequest = UUID()
    @State private var isShuffling = false
    @State private var showsShuffleError = false
    @State private var showsPartialError = false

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
            // Shown again, the list keeps what was loaded and its place; one left for a minute reads itself again.
            guard !model.isLoaded(source: source, sort: sort) else { return }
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
        .alert("Couldn't load all songs", isPresented: $showsPartialError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again. Songs already loaded can keep playing.")
        }
    }

    private var currentSource: LibrarySourceID {
        accounts.currentLibrarySource
    }

    /// Plays every song of the decade's albums, in the page's order or shuffled. It starts with the first few albums
    /// and the rest join while it plays: reading them all first took a long decade minutes.
    private func play(shuffled: Bool, connection: MusicAccountConnection?, source: LibrarySourceID) {
        guard let connection, currentSource == source, model.source == source, !model.isLoading, !isShuffling else {
            return
        }
        let request = UUID()
        shuffleRequest = request
        isShuffling = true
        let requestToken = player.beginPlaybackRequest()
        let songs = DecadeSongs(
            decade: decade, sort: sort, shuffled: shuffled, library: connection.musicLibrary, albums: model.albums,
            nextStartIndex: model.nextStartIndex, total: model.total ?? model.nextStartIndex)
        let context = QueueContext(kind: .songs, id: request.uuidString, title: decade.title)
        shuffleTask = Task {
            defer { if shuffleRequest == request { isShuffling = false } }
            do {
                let first = try await songs.next()
                try Task.checkCancellation()
                guard currentSource == source, shuffleRequest == request, player.playbackRequestToken == requestToken
                else { return }
                guard let first else { throw URLError(.resourceUnavailable) }
                player.play(first, context: context, shuffle: shuffled, requestToken: requestToken)
                playbackCoordinator.continueLoading(
                    context: context, accounts: accounts, player: player, requestToken: requestToken,
                    next: { try await songs.next() },
                    onFailure: { showsPartialError = true }
                )
            } catch {
                guard !Task.isCancelled, currentSource == source, shuffleRequest == request,
                    player.playbackRequestToken == requestToken
                else { return }
                showsShuffleError = true
            }
        }
    }
}

/// A decade's songs, a few albums at a time.
@MainActor
private final class DecadeSongs {
    private let decade: Decade
    private let sort: DecadeSort
    private let shuffled: Bool
    private let library: any MusicLibraryClient
    private let requests: LibraryBrowseRequests
    /// The albums whose songs haven't been handed over.
    private var albums: [AlbumSummary]
    private var nextStartIndex: Int
    private var total: Int
    private var knownAlbums: Set<String>
    private var seen: Set<String> = []
    /// Small at first, so the music starts soon; larger afterwards, so the queue changes less often.
    private var batchSize = 4

    init(
        decade: Decade, sort: DecadeSort, shuffled: Bool, library: any MusicLibraryClient, albums: [AlbumSummary],
        nextStartIndex: Int, total: Int
    ) {
        self.decade = decade
        self.sort = sort
        self.shuffled = shuffled
        self.library = library
        requests = LibraryBrowseRequests(library: library)
        self.albums = shuffled ? albums.shuffled() : albums
        self.nextStartIndex = nextStartIndex
        self.total = total
        knownAlbums = Set(albums.map(\.id))
    }

    /// The next songs, or nil after the last album. An album that can't be read is left out; when none of several
    /// can, the server is gone and the error is thrown.
    func next() async throws -> [PlayableTrack]? {
        // Shuffled, the albums are drawn from the whole decade, so its list has to be there first.
        while nextStartIndex < total, shuffled || albums.isEmpty { try await readAlbums() }
        while !albums.isEmpty {
            let batch = Array(albums.prefix(batchSize))
            let library = library
            var found: [Int: [PlayableTrack]] = [:]
            var failure: (any Error)?
            for start in stride(from: 0, to: batch.count, by: 4) {
                try Task.checkCancellation()
                await withTaskGroup(of: (Int, Result<[PlayableTrack], any Error>).self) { group in
                    for index in start..<min(start + 4, batch.count) {
                        let id = batch[index].id
                        group.addTask {
                            do {
                                return (index, .success(try await library.album(id: id).tracks.map(\.track)))
                            } catch {
                                return (index, .failure(error))
                            }
                        }
                    }
                    for await (index, result) in group {
                        switch result {
                        case .success(let tracks): found[index] = tracks
                        case .failure(let error): failure = error
                        }
                    }
                }
            }
            try Task.checkCancellation()
            if found.isEmpty, let failure { throw failure }
            albums.removeFirst(batch.count)
            batchSize = 24
            let tracks = batch.indices.flatMap { found[$0] ?? [] }.filter { seen.insert($0.id).inserted }
            if !tracks.isEmpty { return tracks }
            while albums.isEmpty, nextStartIndex < total { try await readAlbums() }
        }
        return nil
    }

    private func readAlbums() async throws {
        let page = try await requests.albums(in: decade, sort: sort, startIndex: nextStartIndex, limit: 200)
        try Task.checkCancellation()
        albums += page.albums.filter { knownAlbums.insert($0.id).inserted }
        if shuffled { albums.shuffle() }
        nextStartIndex += page.albums.count
        total = page.albums.isEmpty ? nextStartIndex : page.total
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
    /// The same choice as on Albums.
    @AppStorage(CoverLayout.albumsKey) private var chosenLayout = CoverLayout.large
    @State private var place = CoverPlace()
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @State private var barScroll = DetailBarScroll()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var layout: CoverLayout {
        chosenLayout.drawn(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }

    /// The covers of its first albums. Nil until there are any to take them from.
    private var coverURLs: [URL]? {
        albums.isEmpty && isLoading ? nil : albums.prefix(12).compactMap(\.artworkURL)
    }

    /// "13 albums · 1990–1999".
    private var facts: String {
        let years = (decade.startYear, decade.startYear + 9)
        let span =
            "\(years.0.formatted(.number.grouping(.never)))–\(years.1.formatted(.number.grouping(.never)))"
        return [total.map(AlbumFormatting.albumCount), span].compactMap { $0 }.joined(separator: " · ")
    }

    private var canPlay: Bool { !(isLoading || hasError || albums.isEmpty) }

    private var header: some View {
        PlaylistHeader(kind: "", title: decade.title, facts: facts, coverURLs: coverURLs) {
            DetailButtons(
                title: String(localized: "the \(decade.title)"), canPlay: canPlay, isPreparing: isShuffling,
                play: { _, shuffled in play(shuffled) })
        }
    }

    var body: some View {
        WideDetailColumns {
            header
        } content: {
            GeometryReader { geometry in
                ScrollViewReader { scroll in
                    page(
                        width: showsSideColumn
                            ? widePage?.sideListWidth ?? 0 : geometry.size.width - 2 * pageMargin
                    )
                    .keepsCoverPlace(place, layout: layout, ids: { albums.map(\.id) }, scroll: scroll)
                    .followsDetailCover(scroll: barScroll)
                }
            }
        }
        .detailBar(
            DetailBar(
                title: decade.title, covers: coverURLs, canPlay: canPlay && !isShuffling,
                // Its queue has an identity of its own each time it is played.
                isPlaying: { [title = decade.title] in $0.kind == .songs && $0.id != nil && $0.title == title },
                play: { _, shuffled in play(shuffled) }
            ) { PlaylistMosaic(urls: coverURLs ?? []) }, scroll: barScroll
        ) {
            ToolbarItem(placement: .topBarTrailing) { layoutMenu.tint(nil) }
        }
        .tint(SongbirdColor.accent)
    }

    private func page(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !showsSideColumn { header.padding(.horizontal, -pageMargin) }

                PlaceholderReveal(isPlaceholder: isLoading && albums.isEmpty, alignment: .leading, spacing: 14) {
                    let slots = PlaceholderRevealTiming.standard.slots(for: albums.prefix(12).map(\.id))
                    LazyVGrid(
                        columns: layout.columns(
                            width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize),
                        alignment: .leading, spacing: layout.rowSpacing
                    ) {
                        ForEach(albums) { album in
                            NavigationLink(value: AnyHashable(album)) { AlbumTile(album: album, layout: layout) }
                                .buttonStyle(.plain)
                                .albumContextMenu(album)
                                .accessibilityLabel(
                                    "\(MediaTitleFormatting.album(album.title)), \(AlbumFormatting.artistAndYear(album))"
                                )
                                .revealSlot(slots[album.id])
                                .onAppear { Task { await loadMore(album.id) } }
                        }
                    }
                    .scrollTargetLayout()
                    .animation(reduceMotion ? nil : SongbirdMotion.large, value: layout)
                    trailingState
                } placeholder: {
                    ShimmerSkeleton(
                        covers: layout, width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
                    )
                    .accessibilityLabel("Loading albums")
                }
            }
            .padding(.horizontal, pageMargin)
            .padding(.bottom, 20)
        }
        // On a phone's side the header's colors go out to the screen's edges.
        .scrollClipDisabled(isPhoneLandscape)
        .refreshesItself(automatically: albums.count <= QuietRefreshRule.longestListReloaded) { await refresh() }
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

    private var layoutMenu: some View {
        CoverLayoutMenu("View and sort albums", layout: $chosenLayout, currentChoice: sort.title) {
            CoverMenuChoices(title: "Sort by", selection: $sort, choices: Array(DecadeSort.allCases), name: \.title)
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
    /// The end of the list came on screen while it was being read again, when no further page could be asked for.
    private var wantsMore = false

    func isLoaded(source: LibrarySourceID, sort: DecadeSort) -> Bool {
        self.source == source && self.sort == sort && pager != nil && !isLoading && !hasError
    }

    func load(decade: Decade, sort: DecadeSort, connection: MusicAccountConnection?, source: LibrarySourceID) async {
        wantsMore = false
        await read(decade: decade, sort: sort, connection: connection, source: source)
        if wantsMore, let last = albums.last { await loadMore(near: last.id) }
    }

    private func read(
        decade: Decade, sort: DecadeSort, connection: MusicAccountConnection?, source: LibrarySourceID
    ) async {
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
        let shown = albums.count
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
            let page = try await pager.load(atLeast: shown)
            guard generation == request, !Task.isCancelled else { return }
            self.pager = pager
            apply(page)
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            hasError = true
        }
    }

    func loadMore(near id: String) async {
        guard !hasError, albums.suffix(20).contains(where: { $0.id == id }), nextStartIndex < (total ?? 0)
        else { return }
        guard !isLoading, let pager else {
            wantsMore = true
            return
        }
        wantsMore = false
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
                    AlbumSummary(
                        id: "faint-machinery", title: "Faint Machinery", artist: "Faint Machinery", year: 1996),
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
        .measuresWidePage()
        .environment(\.usesTabletLayout, true)
        .frame(width: 870, height: 834)
}
