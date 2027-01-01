import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI

enum SearchFilter: String, CaseIterable {
    case all = "All"
    case songs = "Songs"
    case lyrics = "Lyrics"
    case albums = "Albums"
    case artists = "Artists"

    var title: String {
        switch self {
        case .all: String(localized: "All", comment: "Browse or filter label.")
        case .songs: String(localized: "Songs", comment: "Browse or filter label.")
        case .lyrics: String(localized: "Lyrics", comment: "Browse or filter label.")
        case .albums: String(localized: "Albums", comment: "Browse or filter label.")
        case .artists: String(localized: "Artists", comment: "Browse or filter label.")
        }
    }

    func includes(_ hit: SearchHit) -> Bool {
        switch (self, hit) {
        case (.all, _), (.songs, .song), (.albums, .album), (.artists, .artist): true
        default: false
        }
    }
}

struct SearchResultsContent: View {
    let query: String
    let results: SearchResults?
    let isLoading: Bool
    let hasError: Bool
    let supportsLyricsSearch: Bool
    @Binding var filter: SearchFilter
    /// What the listener narrows these results with, in the row under the tabs.
    @Binding var narrowing: SearchNarrowing
    let playingID: String?
    let open: @MainActor (SearchHit) -> Void
    let play: @MainActor (SearchHit) -> Void
    let retry: @MainActor () -> Void
    /// What a tap on the top card beside its Play button does, where that isn't what a tap on a row does.
    var openTop: (@MainActor (SearchHit) -> Void)?
    var lyricHits: [LyricSearchHit] = []
    var lyricArtworkURLs: [String: URL] = [:]
    /// The All tab's Lyrics section, under the top result.
    var allLyrics: [LyricSearchHit] = []
    var allLyricArtworkURLs: [String: URL] = [:]
    /// The All tab's lyric answer is still on its way.
    var awaitsAllLyrics = false
    var lyricPlayingID: String?
    /// Plays a lyric match, or the version of its song that the search found, from the line or from the start.
    var playLyric: @MainActor (LyricSearchHit, LibraryTrack?, Bool) -> Void = { _, _, _ in }
    /// The Lyrics tab's second group: songs found by lyrics services.
    var serviceLyrics = ServiceLyricGroup()
    var isSearchingServices = false
    var rankedSnapshot: RankedSearchSnapshot?
    /// The chosen source's own results, which then stand for those the search of everything found there.
    var placeAnswer: SearchPlaceAnswer?
    var isSearchingPlace = false
    /// Nil on plain Jellyfin, where search has no service marks.
    var libraryProvider: AllstarrProvider?
    /// Ways to finish what is being typed, as chips under the filters (not on the Lyrics tab, where a line is typed).
    var completions: [String] = []
    var complete: @MainActor (String) -> Void = { _ in }
    /// Searches for these words like typed ones: the search's own with the filter's behind them.
    var searchEverywhere: @MainActor (String) -> Void = { _ in }
    /// The current search has run for more than 0.6 s; quicker ones show no progress line at all.
    @State private var isSlow = false
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTouchingResults = false
    @State private var isScrollingResults = false
    @State private var resultsAreAtTop = true
    /// The library artist whose namesakes are being compared.
    @State private var reviewedArtist: ArtistSummary?
    @State private var reviewChangedArtists = false
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var filterTakesFocus = false
    /// Kept here, over the tabs, so going from one to another doesn't split the same names again.
    @State private var names = SearchNameIndex()

    private var shownResults: SearchResults? { placeAnswer?.results ?? results }
    private var displayHits: [SearchHit] {
        searchDisplayHits(results: shownResults, sections: placeAnswer?.sections ?? rankedSnapshot?.sections)
    }

    private var hits: [SearchHit] { displayHits.filter(filter.includes) }

    private var top: SearchHit? {
        guard filter == .all else { return nil }
        return searchTopResult(
            query: query, proposed: shownResults?.top, isRanked: shownResults?.topIsRanked == true, hits: displayHits)
    }
    /// Only asked for a line's worth of words, which is when the lyrics are searched beside the names.
    private var titleIsKnown: Bool {
        filter == .all && supportsLyricsSearch && searchTitleIsKnown(query: query, hits: displayHits)
    }
    /// Not while the sheet is open: a search of its own would move the rows behind it.
    private func searchAfterReview() {
        guard reviewChangedArtists else { return }
        reviewChangedArtists = false
        retry()
    }
    private var resultIDs: [String] { [top?.id].compactMap { $0 } + hits.map(\.id) }
    /// What stands at the top of All as things are now; the rows show it once the list rests at the top.
    private var lead: SearchLead? {
        guard filter == .all else { return nil }
        return searchLead(
            query: query, top: top, titleIsKnown: titleIsKnown,
            lyrics: supportsLyricsSearch ? allLyrics : [],
            awaitsLyrics: supportsLyricsSearch && awaitsAllLyrics, hits: displayHits, awaitsTop: awaitsTop
        )
    }
    /// A top result may still be named: a server that ranks its own says nothing until enough services have answered.
    private var awaitsTop: Bool { top == nil && (isLoading || !rankingIsOver) }
    private var rankingIsOver: Bool { rankedSnapshot?.done == true || !isSearchingServices }
    /// A lyric match that has to wait for the top result isn't on screen either.
    private var waitsForTop: Bool { filter == .all && lead == nil && awaitsTop && !allLyrics.isEmpty }
    /// A top result that waits for the lyric answer isn't on screen yet, so it doesn't count.
    private var hasResults: Bool { !hits.isEmpty || lead != nil || (!allLyrics.isEmpty && !waitsForTop) }
    /// Nothing to show yet and something still being asked: the placeholder stands for all of it. It used to go
    /// when the library answered with nothing, and "Searching your services…" then stood alone at the top until
    /// the services' results pushed it to the bottom.
    private var awaitsFirstResults: Bool {
        ((isLoading || isSearchingServices || (filter == .all && awaitsAllLyrics)) && !hasResults && !hasError)
            || awaitsPlace
    }
    /// The chosen source is being searched, and the search of everything found nothing there.
    private var awaitsPlace: Bool {
        guard isSearchingPlace, placeAnswer == nil, let place = narrowing.place else { return false }
        let sources = results?.sources ?? [:]
        return !hits.contains { place.holds(isLibrary: $0.searchIsLibrary, source: sources[$0.id]) }
    }
    /// Everything asked for this tab has answered.
    private var isOver: Bool {
        !isLoading && !isSearchingServices && !isSearchingPlace && !(filter == .all && awaitsAllLyrics)
    }
    /// The line under the results that says more are being looked for. Only once a search has run for a while, so
    /// typing never shifts or flashes what is already on screen, and only under results: it has
    /// one place, the end of the list.
    private var showsProgressLine: Bool { isSlow && hasResults && isSearching }
    private var isSearching: Bool { isLoading || isSearchingServices || isSearchingPlace }

    /// The Lyrics tab lists what lines say, by library and lyrics service, and has no use for the filter.
    private var showsFilterRow: Bool { narrowing.isOpen && filter != .lyrics }
    /// Of all the results, whichever tab is open, so a source chosen on one tab is still there on the next.
    private var places: [SearchPlace] {
        SearchPlace.places(
            of: searchDisplayHits(results: results, sections: rankedSnapshot?.sections), lyrics: allLyrics,
            sources: results?.sources ?? [:], matches: rankedSnapshot?.matches ?? [:], library: libraryProvider)
    }

    private func provider(for hit: SearchHit) -> SearchResultOrigin? {
        guard let source = shownResults?.sources[hit.id] else { return nil }
        return SearchResultOrigin(
            provider: source.searchProvider(library: libraryProvider),
            alsoOn: source.alsoOn.map { $0.searchProvider(library: libraryProvider) }, source: source,
            library: libraryProvider
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            filters
            if showsFilterRow {
                SearchNarrowingRow(narrowing: $narrowing, places: places, takesFocus: $filterTakesFocus)
                    .transition(.opacity)
            } else if filter != .lyrics, !completions.isEmpty {
                // Ways to finish the search's words would read as the filter's under its field.
                SearchCompletionRow(completions: completions, complete: complete)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if filter == .lyrics && supportsLyricsSearch {
                        LyricSearchResults(
                            query: query, hits: lyricHits, artworkURLs: lyricArtworkURLs,
                            isLoading: isLoading, hasError: hasError, playingID: lyricPlayingID,
                            play: { playLyric($0, nil, $1) }, retry: retry, services: serviceLyrics,
                            libraryProvider: libraryProvider
                        )
                    } else {
                        PlaceholderReveal(isPlaceholder: awaitsFirstResults, spacing: 14) {
                            resultsList
                        } placeholder: {
                            if let widePage, filter == .all, widePage.searchSongColumns(at: dynamicTypeSize) > 1 {
                                // The songs come in two columns there.
                                HStack(alignment: .top, spacing: widePage.songColumnGap) {
                                    ShimmerSkeleton(showsTitle: false)
                                    ShimmerSkeleton(showsTitle: false)
                                }
                                .songRowWidth(widePage.songColumnWidth)
                                .padding(.horizontal, pageMargin)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Searching")
                            } else {
                                ShimmerSkeleton(showsTitle: false)
                                    .padding(.horizontal, pageMargin)
                                    .accessibilityLabel("Searching")
                            }
                        }
                        if showsProgressLine {
                            HStack(spacing: 8) {
                                LoadingDots(size: .small, color: .secondary).accessibilityHidden(true)
                                Text(
                                    isSearchingServices || isSearchingPlace
                                        ? "Searching your services…" : "Searching…"
                                )
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, pageMargin)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                            .transition(.opacity)
                        }
                    }
                }
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
                .animation(reduceMotion ? nil : SongbirdMotion.quick, value: showsProgressLine)
            }
            // Nothing on screen moves under a finger. Watched without taking part: a SwiftUI drag gesture here
            // let a song's tap through beside its touch-and-hold menu (`PassiveTouchObserver`).
            .gesture(
                PassiveTouchObserver { touching in
                    if isTouchingResults != touching { isTouchingResults = touching }
                    #if DEBUG
                    // `-SongbirdDebugSearchTouch`: says on stderr when a finger lands on the results and leaves.
                    if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSearchTouch") {
                        FileHandle.standardError.write(Data("SEARCHTOUCH \(touching)\n".utf8))
                    }
                    #endif
                }
            )
            .onScrollPhaseChange { _, phase in
                isScrollingResults = phase == .tracking || phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top <= 1
            } action: { _, atTop in
                resultsAreAtTop = atTop
            }
            .scrollPosition($scrollPosition)
            .defaultScrollAnchor(.top, for: .sizeChanges)
            // Looking through the results puts the keyboard away.
            .scrollDismissesKeyboard(.immediately)
            // Reordering a finished search must never make the scroll view follow a moved result.
            .onChange(of: resultIDs) {
                guard resultsAreAtTop, !isTouchingResults, !isScrollingResults else { return }
                Task { @MainActor in scrollPosition.scrollTo(edge: .top) }
            }
            .onChange(of: filter) { scrollPosition.scrollTo(edge: .top) }
            .onChange(of: query) { scrollPosition.scrollTo(edge: .top) }
            // What is left after a letter more is another list, and starts at its first result.
            .onChange(of: narrowing.words) { scrollPosition.scrollTo(edge: .top) }
            .onChange(of: narrowing.place) { scrollPosition.scrollTo(edge: .top) }
            .environment(\.searchRefresh, retry)
            .environment(\.searchArtistReview) { reviewedArtist = $0 }
            .sheet(item: $reviewedArtist, onDismiss: searchAfterReview) { artist in
                ArtistMatchReview(artist: artist) { reviewChangedArtists = true }
            }
            .task(id: isSearching) {
                guard isSearching else {
                    isSlow = false
                    return
                }
                guard (try? await Task.sleep(for: .milliseconds(600))) != nil, !Task.isCancelled else { return }
                isSlow = true
            }
        }
        .padding(.top, 6)
        .phoneLandscapeReadingWidth()
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var resultsList: some View {
        if hasError, hasResults {
            // Over the last search's results: under them it was off the screen, and they looked like the answer.
            InlineLoadError(
                message: String(localized: "Couldn't load results"),
                spokenRetryLabel: String(localized: "Try searching again"), retry: { retry() }
            )
            .frame(maxWidth: .infinity)
            .padding(.horizontal, pageMargin)
            .padding(.vertical, 8)
        }
        RankedSearchRows(
            query: query, hits: hits, top: top, titleIsKnown: titleIsKnown, filter: filter,
            playingID: playingID,
            isInteracting: isTouchingResults || isScrollingResults, isAtTop: resultsAreAtTop,
            isFinished: rankingIsOver,
            showsEmpty: isOver && !hasError,
            provider: { provider(for: $0) }, open: open, openTop: openTop ?? open, play: play,
            seeAll: { filter = $0 },
            lyrics: filter == .all && supportsLyricsSearch ? allLyrics : [], lyricArtworkURLs: allLyricArtworkURLs,
            awaitsLyrics: filter == .all && supportsLyricsSearch && awaitsAllLyrics, awaitsTop: awaitsTop,
            lyricPlayingID: lyricPlayingID, playLyric: playLyric,
            narrowing: narrowing, sources: shownResults?.sources ?? [:], names: names, isOver: isOver,
            listsWholePlace: placeAnswer != nil,
            searchEverywhere: searchEverywhere
        )
        .id("\(query)-\(filter.rawValue)")
        // Only the row under the tabs eases in and out; the results it brings back are there at once.
        .transaction(value: narrowing) { $0.animation = nil }

        if hasError, !hasResults {
            PageLoadError(
                title: String(localized: "Couldn't load results"),
                spokenRetryLabel: String(localized: "Try searching again"), retry: { retry() }
            )
        }
    }

    private var filters: some View {
        HStack(spacing: 0) {
            FilterChips(
                options: SearchFilter.allCases.filter { $0 != .lyrics || supportsLyricsSearch }, selection: $filter,
                animates: false
            ) { $0.title }
            if filter != .lyrics {
                SearchNarrowingButton(isOpen: narrowing.isOpen) {
                    withAnimation(reduceMotion ? nil : SongbirdMotion.small) {
                        filterTakesFocus = !narrowing.isOpen
                        narrowing = SearchNarrowing(isOpen: !narrowing.isOpen)
                    }
                }
                // The tabs scroll away under the button instead of ending in a cut.
                .background(alignment: .leading) {
                    LinearGradient(
                        colors: [Color(.systemBackground).opacity(0), Color(.systemBackground)],
                        startPoint: .leading, endPoint: .trailing
                    )
                    .flipsForRightToLeftLayoutDirection(true)
                    .frame(width: 14)
                    .alignmentGuide(.leading) { $0[.trailing] }
                    .allowsHitTesting(false)
                }
                // The circle ends where the rows' text does; its touch area reaches past it.
                .padding(.trailing, pageMargin - 4)
            }
        }
        // The row keeps the room its 44-point chips had before they shared a view with the other chip rows.
        .padding(.vertical, 4)
        .padding(.bottom, 8)
    }
}

private struct RankedSearchRows: View {
    let query: String
    let hits: [SearchHit]
    let top: SearchHit?
    /// What was typed is the title of a song many artists sing, so a line of lyrics doesn't take its place.
    let titleIsKnown: Bool
    let filter: SearchFilter
    let playingID: String?
    let isInteracting: Bool
    let isAtTop: Bool
    let isFinished: Bool
    let showsEmpty: Bool
    let provider: @MainActor (SearchHit) -> SearchResultOrigin?
    let open: @MainActor (SearchHit) -> Void
    let openTop: @MainActor (SearchHit) -> Void
    let play: @MainActor (SearchHit) -> Void
    let seeAll: @MainActor (SearchFilter) -> Void
    /// Songs whose lyrics hold what was typed, for the section under the top result.
    let lyrics: [LyricSearchHit]
    let lyricArtworkURLs: [String: URL]
    /// The lyric answer hasn't come yet; the top of the tab may wait for it (`searchLead`).
    let awaitsLyrics: Bool
    /// A top result may still be named; a lyric match may wait for it.
    let awaitsTop: Bool
    let lyricPlayingID: String?
    let playLyric: @MainActor (LyricSearchHit, LibraryTrack?, Bool) -> Void
    let narrowing: SearchNarrowing
    let sources: [String: SearchResultSource]
    let names: SearchNameIndex
    /// Nothing more is on its way for this tab, so what the filter leaves is all it can.
    let isOver: Bool
    /// The list is the chosen source's own, so without words nothing is left out of it.
    let listsWholePlace: Bool
    let searchEverywhere: @MainActor (String) -> Void
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.widePage) private var widePage
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: [SearchHit]
    @State private var shownTop: SearchHit?
    /// The Lyrics section as it stands; like the top result it changes only while the list rests at the top.
    @State private var shownLyrics: [LyricSearchHit]
    @State private var shownAwaitsLyrics: Bool
    @State private var shownAwaitsTop: Bool
    /// Whether the Lyrics section stands below the songs, which it changes only then as well.
    @State private var shownTitleIsKnown: Bool
    @State private var freezesOrder = false
    @State private var returnedToTop = false

    init(
        query: String, hits: [SearchHit], top: SearchHit?, titleIsKnown: Bool, filter: SearchFilter,
        playingID: String?,
        isInteracting: Bool, isAtTop: Bool, isFinished: Bool, showsEmpty: Bool,
        provider: @escaping @MainActor (SearchHit) -> SearchResultOrigin?,
        open: @escaping @MainActor (SearchHit) -> Void, openTop: @escaping @MainActor (SearchHit) -> Void,
        play: @escaping @MainActor (SearchHit) -> Void,
        seeAll: @escaping @MainActor (SearchFilter) -> Void,
        lyrics: [LyricSearchHit] = [], lyricArtworkURLs: [String: URL] = [:], awaitsLyrics: Bool = false,
        awaitsTop: Bool, lyricPlayingID: String? = nil,
        playLyric: @escaping @MainActor (LyricSearchHit, LibraryTrack?, Bool) -> Void = { _, _, _ in },
        narrowing: SearchNarrowing, sources: [String: SearchResultSource], names: SearchNameIndex, isOver: Bool,
        listsWholePlace: Bool,
        searchEverywhere: @escaping @MainActor (String) -> Void
    ) {
        self.query = query
        self.hits = hits
        self.top = top
        self.titleIsKnown = titleIsKnown
        self.filter = filter
        self.playingID = playingID
        self.isInteracting = isInteracting
        self.isAtTop = isAtTop
        self.isFinished = isFinished
        self.showsEmpty = showsEmpty
        self.provider = provider
        self.open = open
        self.openTop = openTop
        self.play = play
        self.seeAll = seeAll
        self.lyrics = lyrics
        self.lyricArtworkURLs = lyricArtworkURLs
        self.awaitsLyrics = awaitsLyrics
        self.awaitsTop = awaitsTop
        self.lyricPlayingID = lyricPlayingID
        self.playLyric = playLyric
        self.narrowing = narrowing
        self.sources = sources
        self.names = names
        self.isOver = isOver
        self.listsWholePlace = listsWholePlace
        self.searchEverywhere = searchEverywhere
        _shown = State(initialValue: hits)
        _shownTop = State(initialValue: top)
        _shownLyrics = State(initialValue: lyrics)
        _shownAwaitsLyrics = State(initialValue: awaitsLyrics)
        _shownAwaitsTop = State(initialValue: awaitsTop)
        _shownTitleIsKnown = State(initialValue: titleIsKnown)
        _freezesOrder = State(initialValue: isInteracting || !isAtTop)
    }

    private var isOffline: Bool { accounts.map { OfflinePages.isOffline(accounts: $0) } == true }

    /// What the filter leaves of the results on screen, nil while it narrows nothing. It goes over the list as it
    /// stands, in the order kept for a listener who has scrolled: results that arrive meanwhile are in it like the
    /// others, and without the filter the list is the one from before.
    private var listing: SearchNarrowing.Listing? {
        guard narrowing.isActive else { return nil }
        return narrowing.listing(of: shown, top: shownTop, lyrics: shownLyrics, sources: sources, names: names)
    }

    var body: some View {
        let listing = listing
        let listed = listing?.hits ?? shown
        LazyVStack(spacing: 0) {
            if let listing, listing.found > 0, narrowing.hasWords || !listsWholePlace {
                Text(
                    "\(listing.shown) of \(listing.found)", comment: "How many of a search's results the filter leaves."
                )
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, pageMargin)
                .padding(.bottom, 4)
                .accessibilityLabel(
                    String(localized: "Showing \(listing.shown) of \(listing.found) results")
                )
                .accessibilityAddTraits(.updatesFrequently)
            }
            switch filter {
            case .all:
                // Narrowed, the best match for the search alone isn't the answer any more.
                let lead =
                    listing == nil
                    ? searchLead(
                        query: query, top: shownTop, titleIsKnown: shownTitleIsKnown, lyrics: shownLyrics,
                        awaitsLyrics: shownAwaitsLyrics, hits: shown, awaitsTop: shownAwaitsTop)
                    : nil
                if let top = lead?.result {
                    SearchTopResult(
                        hit: top, provider: provider(top), isLoading: playingID == top.id,
                        open: { openTop(top) }, play: { play(top) }, fromLink: searchIsLink(query)
                    )
                    .padding(.horizontal, pageMargin)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    .revealSlot(0)
                    .transition(.opacity)
                } else if let line = lead?.lyric {
                    // The song whose lyrics hold the typed line leads, as it does on the Lyrics tab.
                    let version = searchVersion(of: line, top: shownTop, hits: shown)
                    LyricSearchBestMatch(
                        hit: line, artworkURL: lyricArtworkURLs[line.id],
                        isPreparingPlayback: lyricPlayingID == line.id,
                        play: { playLyric(line, version, $0) }
                    )
                    .songSwipes(version ?? line.libraryTrack(artworkURL: lyricArtworkURLs[line.id]))
                    .padding(.horizontal, pageMargin)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                    .revealSlot(0)
                    .transition(.opacity)
                }
                // A typed line's song, with the line: the answer when the words aren't in any name.
                // See all opens the Lyrics tab, which also asks the lyrics services.
                // While a lyric match waits for the top result there is no section either: it would stand in its place.
                let waitsForTop = listing == nil && lead == nil && shownAwaitsTop
                let listedLyrics =
                    waitsForTop ? [] : (listing?.lyrics ?? shownLyrics).filter { $0.id != lead?.lyric?.id }
                if !shownTitleIsKnown { lyricsSection(listedLyrics) }
                // Each section takes the placeholder's place a moment after the one above it.
                let songColumns = widePage?.searchSongColumns(at: dynamicTypeSize) ?? 1
                let sections = searchAllSections(top: lead?.result, hits: listed, songLimit: 4 * songColumns)
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    let slot = 1 + index * 3
                    sectionHeader(section.kind.filter)
                        .revealSlot(slot)
                    if section.kind == .songs, let widePage, songColumns > 1 {
                        // Read across, unlike other pages' two columns of songs: a song found a moment later joins
                        // at the end, and the ones already there keep their places.
                        LazyVGrid(
                            columns: Array(
                                repeating: GridItem(.flexible(), spacing: widePage.songColumnGap, alignment: .top),
                                count: songColumns),
                            alignment: .leading, spacing: 0
                        ) { songRows(section.hits, firstSlot: slot + 1, hasMargins: false) }
                        .songRowWidth(widePage.songColumnWidth)
                        .padding(.horizontal, pageMargin)
                    } else if section.kind == .songs {
                        songRows(section.hits, firstSlot: slot + 1)
                    } else {
                        ScrollView(.horizontal) {
                            ShelfStack(spacing: 12) {
                                ForEach(section.hits) { hit in
                                    SearchCoverTile(hit: hit, origin: provider(hit)) { open(hit) }
                                        .frame(width: ShelfCover.regular.side(at: dynamicTypeSize))
                                }
                            }
                            .padding(.horizontal, pageMargin)
                        }
                        .scrollIndicators(.hidden)
                        .revealSlot(slot + 1)
                    }
                }
                // Under a well-known title the songs are the answer: other songs' lines come last, where they don't
                // push the songs down when they arrive.
                if shownTitleIsKnown { lyricsSection(listedLyrics) }
            case .songs:
                songRows(listed, firstSlot: 0)
            case .albums:
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: AlbumGrid.columnSpacing, alignment: .top),
                        count: albumColumns),
                    alignment: .leading, spacing: AlbumGrid.rowSpacing
                ) {
                    ForEach(listed) { hit in
                        SearchCoverTile(hit: hit, origin: provider(hit), showsSource: true) { open(hit) }
                    }
                }
                .padding(.horizontal, pageMargin)
                .padding(.top, 8)
                .revealSlot(0)
            case .artists:
                let slots = PlaceholderRevealTiming.standard.slots(for: listed.prefix(12).map(\.id))
                let rows = ForEach(listed) { hit in
                    SearchArtistRow(hit: hit, origin: provider(hit)) { open(hit) }
                        .revealSlot(slots[hit.id])
                }
                if widePage == nil {
                    rows
                        .padding(.horizontal, pageMargin)
                } else {
                    OpeningRows { rows }
                        .padding(.horizontal, pageMargin)
                }
            case .lyrics: EmptyView()
            }

            let isEmpty =
                filter == .all ? searchAllIsEmpty(top: shownTop, hits: shown) : shown.isEmpty && shownTop == nil
            if isEmpty && shownLyrics.isEmpty && lyrics.isEmpty && showsEmpty {
                ContentUnavailableView {
                    Label("No results for “\(query)”", systemImage: "magnifyingglass")
                } description: {
                    // Offline the search looks through the phone's own songs alone, so the spelling may be fine.
                    if isOffline {
                        Text("You're offline, so only music on this \(ThisDevice.name) was searched.")
                    } else {
                        Text("Try a different spelling or fewer words.")
                    }
                }
            }
            // Only when every answer is in: more results could still be what the filter looks for, and the search
            // under them would move away from a finger as they arrive.
            if let listing, isOver {
                SearchNarrowedFooter(
                    query: query, narrowing: narrowing, isEmpty: listing.shown == 0 && listing.found > 0,
                    isOffline: isOffline, searchEverywhere: searchEverywhere
                )
            }
        }
        .onChange(of: hits, initial: true) { applyOrder() }
        .onChange(of: top) { applyOrder() }
        .onChange(of: lyrics) { applyOrder() }
        .onChange(of: awaitsLyrics) { applyOrder() }
        .onChange(of: awaitsTop) { applyOrder() }
        .onChange(of: titleIsKnown) { applyOrder() }
        .onChange(of: isInteracting, initial: true) { _, interacting in
            if interacting { freezesOrder = true }
            releaseAtTopIfNeeded()
        }
        .onChange(of: isAtTop) { _, atTop in
            if !atTop { freezesOrder = true }
            returnedToTop = atTop && freezesOrder
            releaseAtTopIfNeeded()
        }
        .onChange(of: isFinished) { releaseAtTopIfNeeded() }
    }

    /// The Albums tab's covers: two across a phone, and those of the Albums page on a wide one.
    private var albumColumns: Int {
        let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
        return widePage.map {
            CoverLayout.large.columnCount(width: $0.contentWidth, isAccessibilitySize: isAccessibilitySize)
        } ?? (isAccessibilitySize ? 1 : 2)
    }

    @ViewBuilder
    private func lyricsSection(_ hits: [LyricSearchHit]) -> some View {
        if !hits.isEmpty {
            sectionHeader(.lyrics)
                .revealSlot(1)
                .transition(.opacity)
            ForEach(hits) { hit in
                let version = searchVersion(of: hit, top: shownTop, hits: shown)
                LyricSearchRow(
                    hit: hit, artworkURL: lyricArtworkURLs[hit.id], hasResolvedLine: true, version: version,
                    play: { playLyric(hit, version, $0) }
                )
                .disabled(lyricPlayingID == hit.id)
                .padding(.horizontal, pageMargin)
                .revealSlot(2)
                .transition(.opacity)
            }
        }
    }

    /// Song rows; where they take a placeholder's place, the first few do so one after another from `firstSlot`.
    @ViewBuilder
    private func songRows(_ songs: [SearchHit], firstSlot: Int, hasMargins: Bool = true) -> some View {
        let slots = PlaceholderRevealTiming.standard.slots(for: songs.prefix(12).map(\.id))
        ForEach(songs) { hit in
            if case .song(let song) = hit {
                SearchSongRow(song: song, origin: provider(hit)) { open(hit) }
                    .revealSlot(firstSlot + slots[hit.id])
            }
        }
        .padding(.horizontal, hasMargins ? pageMargin : 0)
    }

    private func sectionHeader(_ scope: SearchFilter) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // Under the item a pasted link names, the rest are other versions of it.
            SectionHeading(
                title: searchIsLink(query) && filter == .all && scope == .songs && !narrowing.isActive
                    ? String(localized: "Other versions") : scope.title,
                size: .detail
            )
            Spacer(minLength: 0)
            SectionHeadingAction(
                title: String(localized: "See all"), spokenTitle: String(localized: "See all \(scope.title)")
            ) { seeAll(scope) }
            .padding(.vertical, 8)
        }
        .padding(.horizontal, pageMargin)
        .padding(.top, 4)
    }

    private func applyOrder() {
        // Freeze reached results until the listener returns to the top; new hits can still join their sections.
        shown = SearchResultOrder.shown(
            current: shown, incoming: hits, firstBelowViewport: shown.count,
            interacting: freezesOrder || isInteracting || !isAtTop
        )
        if !freezesOrder && !isInteracting && isAtTop {
            shownTop = top
            shownTitleIsKnown = titleIsKnown
            shownAwaitsTop = awaitsTop
            // The lyric answer comes a moment after the first results; its section, or its song at the top, eases in.
            if shownLyrics != lyrics || shownAwaitsLyrics != awaitsLyrics {
                withAnimation(reduceMotion ? nil : SongbirdMotion.small) {
                    shownLyrics = lyrics
                    shownAwaitsLyrics = awaitsLyrics
                }
            }
        }
    }

    private func releaseAtTopIfNeeded() {
        guard freezesOrder, isAtTop, !isInteracting, returnedToTop || isFinished else { return }
        freezesOrder = false
        returnedToTop = false
        applyOrder()
    }
}

extension WidePage {
    /// The columns of the All tab's songs.
    fileprivate func searchSongColumns(at textSize: DynamicTypeSize) -> Int {
        Self.songColumns(in: contentWidth, isAccessibilitySize: textSize.isAccessibilitySize)
    }
}

extension SearchSectionKind {
    /// The tab that shows all of a section.
    fileprivate var filter: SearchFilter {
        switch self {
        case .songs: .songs
        case .albums: .albums
        case .artists: .artists
        }
    }
}
