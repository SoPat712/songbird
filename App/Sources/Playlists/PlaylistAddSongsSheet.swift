import DesignSystem
import Observation
import ServerKit
import SongbirdModels
import SwiftUI

/// Finds songs for one playlist and adds each with a tap. It stays open until it is closed, so that a list can be filled
/// in one go.
struct PlaylistAddSongsSheet: View {
    let adding: PlaylistAdding
    @Environment(AccountManager.self) private var accounts
    @State private var query = ""
    @State private var search = SearchModel()
    @State private var start = PlaylistAddSongsStart()
    @State private var retryID = 0

    var body: some View {
        let connection = accounts.currentMusicConnection
        let capabilities = accounts.currentCapabilities
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        PlaylistAddSongsContent(
            playlistName: adding.playlist?.name ?? "",
            query: $query,
            start: start,
            found: PlaylistFoundSongs(
                search: search, term: term, source: accounts.currentLibrarySource,
                library: connection?.isAllstarr == true ? capabilities?.library?.provider : nil),
            mark: { adding.mark(for: $0) },
            tap: { adding.tap($0) },
            retry: { retryID += 1 }
        )
        .task {
            await adding.readSongs()
            await start.load(adding)
        }
        .task(
            id: PlaylistSongSearch(
                source: accounts.currentLibrarySource, query: term, capabilities: capabilities, retryID: retryID)
        ) {
            await search.search(
                query: term, source: accounts.currentLibrarySource, connection: connection, isLyrics: false,
                capabilities: capabilities)
        }
    }
}

private struct PlaylistSongSearch: Hashable {
    let source: LibrarySourceID
    let query: String
    let capabilities: AllstarrCapabilities?
    let retryID: Int
}

/// The songs of a search as Search's own Songs tab lists them: the same order, and each with the service it is from.
struct PlaylistFoundSongs {
    var hits: [SearchHit] = []
    var origins: [String: SearchResultOrigin] = [:]
    var isLoading = false
    var isSearchingServices = false
    var hasError = false

    var isSearching: Bool { isLoading || isSearchingServices }
}

extension PlaylistFoundSongs {
    @MainActor
    init(search: SearchModel, term: String, source: LibrarySourceID, library: AllstarrProvider?) {
        let isCurrent = search.source == source && search.query == term
        isLoading = !isCurrent || search.isLoading
        isSearchingServices = isCurrent && search.isSearchingServices
        hasError = isCurrent && search.hasError
        // What the last words found stays while the next are searched, as in Search.
        guard search.source == source, let results = search.results,
            searchResultsCanStay(from: search.resultsQuery, for: term)
        else { return }
        hits = searchDisplayHits(results: results, sections: isCurrent ? search.rankedSnapshot?.sections : nil)
            .filter(SearchFilter.songs.includes)
        for hit in hits {
            guard let source = results.sources[hit.id] else { continue }
            origins[hit.id] = SearchResultOrigin(
                provider: source.searchProvider(library: library),
                alsoOn: source.alsoOn.map { $0.searchProvider(library: library) }, source: source, library: library)
        }
    }
}

/// What the sheet offers before anything is typed: songs of the listener's the playlist doesn't have yet.
@MainActor
@Observable
final class PlaylistAddSongsStart {
    private(set) var recent: [LibraryTrack] = []
    private(set) var favorites: [LibraryTrack] = []
    private(set) var similar: [LibraryTrack] = []
    private(set) var isLoading = true

    private static let mostRecent = 5
    private static let mostOthers = 10

    /// The listener's own come together. Similar songs can take the server many seconds: they are last on the page, so
    /// that nothing moves when they arrive.
    func load(_ adding: PlaylistAdding) async {
        guard isLoading, let service = adding.service else { return }
        async let played = try? service.recent()
        async let starred = try? service.favorites()
        let (recentSongs, favoriteSongs) = await (played ?? [], starred ?? [])
        guard !Task.isCancelled else { return }
        var seen = adding.held
        recent = Self.fresh(recentSongs, count: Self.mostRecent, seen: &seen)
        favorites = Self.fresh(Self.newestFirst(favoriteSongs), count: Self.mostOthers, seen: &seen)
        isLoading = false
        await adding.loadSuggestions()
        guard !Task.isCancelled else { return }
        let suggested = adding.suggestions.best(Self.mostOthers).map { LibraryTrack(track: $0) }
        similar = Self.fresh(suggested, count: Self.mostOthers, seen: &seen)
    }

    #if DEBUG
    init(recent: [LibraryTrack], favorites: [LibraryTrack], similar: [LibraryTrack], isLoading: Bool = false) {
        self.recent = recent
        self.favorites = favorites
        self.similar = similar
        self.isLoading = isLoading
    }
    #endif

    init() {}

    /// Without dates the server's order is by artist, and the same few would stand there every time.
    private static func newestFirst(_ songs: [LibraryTrack]) -> [LibraryTrack] {
        guard songs.contains(where: { $0.favoritedAt != nil }) else { return songs.shuffled() }
        return songs.sorted { ($0.favoritedAt ?? .distantPast) > ($1.favoritedAt ?? .distantPast) }
    }

    private static func fresh(_ songs: [LibraryTrack], count: Int, seen: inout PlaylistSongSet) -> [LibraryTrack] {
        var fresh: [LibraryTrack] = []
        for song in songs where fresh.count < count && !seen.hasVersion(of: song.track) {
            seen.insert(song.track)
            fresh.append(song)
        }
        return fresh
    }
}

struct PlaylistAddSongsContent: View {
    let playlistName: String
    @Binding var query: String
    let start: PlaylistAddSongsStart
    let found: PlaylistFoundSongs
    let mark: @MainActor (LibraryTrack) -> PlaylistAddMark
    let tap: @MainActor (LibraryTrack) -> Void
    let retry: @MainActor () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isTouching = false
    @State private var isScrolling = false
    @State private var isAtTop = true
    @State private var scrollPosition = ScrollPosition(edge: .top)

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            header
            PlaylistSongSearchField(query: $query)
                .padding(.horizontal, pageMargin)
                .padding(.vertical, SongbirdSpacing.m)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if term.isEmpty {
                        PlaylistAddSongsStartRows(start: start, mark: mark, tap: tap)
                    } else {
                        PlaylistFoundSongRows(
                            query: term, found: found, isHeld: isTouching || isScrolling || !isAtTop, mark: mark,
                            tap: tap, retry: retry
                        )
                        .id(term)
                    }
                }
                .padding(.horizontal, pageMargin)
                .padding(.bottom, SongbirdSpacing.xl)
            }
            .gesture(PassiveTouchObserver { if isTouching != $0 { isTouching = $0 } })
            .onScrollPhaseChange { _, phase in
                isScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top <= 1
            } action: { _, atTop in
                isAtTop = atTop
            }
            .scrollPosition($scrollPosition)
            .scrollDismissesKeyboard(.immediately)
            .onChange(of: term) { scrollPosition.scrollTo(edge: .top) }
        }
        .phoneLandscapeReadingWidth()
        .background(Color(.systemBackground))
        .tint(SongbirdColor.accent)
        .additionNoticeInSheet()
        .sheetShape(phone: [.large], cornerRadius: 22, pad: .form)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 0) {
            if !dynamicTypeSize.isAccessibilitySize {
                Color.clear.frame(width: 44, height: 1).accessibilityHidden(true)
            }
            VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .center, spacing: 1) {
                Text("Add Songs")
                    .font(.headline)
                Text(playlistName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .frame(
                maxWidth: .infinity, minHeight: 44, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .center
            )
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            SheetCloseButton { dismiss() }
        }
        .padding(.top, 16)
        .padding(.horizontal, 16)
    }
}

private struct PlaylistSongSearchField: View {
    @Binding var query: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: SongbirdSpacing.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search for songs", text: $query)
                .focused($isFocused)
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 13)
        .frame(minHeight: 44)
        .background(Color(.secondarySystemBackground), in: .capsule)
        .contentShape(.capsule)
        .onTapGesture { isFocused = true }
        .onAppear { isFocused = true }
    }
}

private struct PlaylistAddSongsStartRows: View {
    let start: PlaylistAddSongsStart
    let mark: @MainActor (LibraryTrack) -> PlaylistAddMark
    let tap: @MainActor (LibraryTrack) -> Void

    var body: some View {
        if start.isLoading {
            ShimmerSkeleton(showsTitle: false)
                .accessibilityLabel("Loading")
        } else {
            section(String(localized: "Recently played"), songs: start.recent)
            section(String(localized: "Favorites"), songs: start.favorites)
            section(String(localized: "Goes well with it"), songs: start.similar)
        }
    }

    @ViewBuilder private func section(_ title: String, songs: [LibraryTrack]) -> some View {
        if !songs.isEmpty {
            SectionHeading(title: title, size: .detail)
                .padding(.top, SongbirdSpacing.m)
                .padding(.bottom, SongbirdSpacing.xs)
            ForEach(songs) { song in
                PlaylistAddRow(song: song, mark: mark(song)) { tap(song) }
            }
            Color.clear.frame(height: SongbirdSpacing.m)
        }
    }
}

private struct PlaylistFoundSongRows: View {
    let query: String
    let found: PlaylistFoundSongs
    /// Nothing moves under a finger, or out of the place it was scrolled to.
    let isHeld: Bool
    let mark: @MainActor (LibraryTrack) -> PlaylistAddMark
    let tap: @MainActor (LibraryTrack) -> Void
    let retry: @MainActor () -> Void
    @State private var shown: [SearchHit] = []
    @State private var hasAdded = false
    @State private var isSlow = false

    var body: some View {
        Group {
            if found.hasError {
                InlineLoadError(
                    message: String(localized: "Couldn't load results"),
                    spokenRetryLabel: String(localized: "Try searching again"), retry: { retry() }
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, SongbirdSpacing.s)
            }
            ForEach(shown) { hit in
                if case .song(let song) = hit {
                    PlaylistAddRow(song: song, origin: found.origins[hit.id], mark: mark(song)) {
                        hasAdded = true
                        tap(song)
                    }
                }
            }
            if shown.isEmpty, !found.hasError {
                if found.isSearching {
                    ShimmerSkeleton(showsTitle: false)
                        .accessibilityLabel("Searching")
                } else {
                    ContentUnavailableView {
                        Label("No results for “\(query)”", systemImage: "magnifyingglass")
                    } description: {
                        Text("Try a different spelling or fewer words.")
                    }
                }
            } else if found.isSearching, isSlow {
                progressLine
            }
        }
        .onChange(of: found.hits, initial: true) { applyOrder() }
        .onChange(of: isHeld) { applyOrder() }
        .task(id: found.isSearching) {
            isSlow = false
            guard found.isSearching, (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
            isSlow = true
        }
    }

    /// Later answers go under the rows the listener is looking at or has added from.
    private func applyOrder() {
        shown = SearchResultOrder.shown(
            current: shown, incoming: found.hits, firstBelowViewport: shown.count, interacting: isHeld || hasAdded)
    }

    private var progressLine: some View {
        HStack(spacing: SongbirdSpacing.s) {
            LoadingDots(size: .small, color: .secondary).accessibilityHidden(true)
            Text(found.isSearchingServices ? "Searching your services…" : "Searching…")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, SongbirdSpacing.s)
        .accessibilityElement(children: .combine)
    }
}
