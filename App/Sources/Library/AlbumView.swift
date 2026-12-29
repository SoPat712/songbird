import DesignSystem
import Observation
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

struct AlbumView: View {
    let summary: AlbumSummary
    /// Opened from the artist's page at one service: the album as that service has it, or only the library's songs.
    var opensAtService = false
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(BrowseRouter.self) private var router
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @State private var showsFavoriteError = false
    @Environment(\.dismiss) private var dismiss
    @State private var model = AlbumModel()
    @State private var selection = SongSelection()
    @State private var openedSource: LibrarySourceID?
    @State private var mixMessage: String?
    /// Why "Open Full Album" kept this page: the service's copy came back with fewer songs.
    @State private var twinMessage: String?
    @State private var libraryFailure: LibraryAdditionFailure?
    @State private var joinedSource = JoinedSource.asOpened
    @Environment(\.detailSearchOrigin) private var searchOrigin

    /// Which source of an album several services have this page stands for: allstarr's, or the service whose page it is.
    private enum JoinedSource {
        case asOpened, allstarr, ownService
    }

    var body: some View {
        let connection = accounts.currentMusicConnection
        let capabilities = accounts.currentCapabilities
        let source = LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection)
        let prefetched = source.accountID.flatMap { accountID in
            connection?.jellyfin.flatMap {
                ExternalAlbumPrefetcher.shared.cached(.init(id: summary.id, accountID: accountID, connection: $0))
            }
        }

        let shown = model.shownDetail
        // On a service's album picked from a library album's source menu, that menu stays. One opened by itself, as
        // from search, gets the same menu once the server knows it as one of the library's.
        let picked = router.albumOrigins[summary.id].flatMap { $0.accountID == source.accountID ? $0 : nil }
        // An album that isn't in the library has no other page to have come from: allstarr's list and its own service's
        // are both this one.
        let isOwnOrigin = picked?.summary.id == summary.id
        let showsOwnService =
            joinedSource == .ownService || joinedSource == .asOpened && (isOwnOrigin || opensAtService)
        let origin =
            (isOwnOrigin ? nil : picked)
            ?? model.twins.flatMap {
                AlbumSourceOrigin(
                    accountID: source.accountID, artist: (model.detail?.summary ?? summary).artist, twins: $0)
            }
        // What the search that opened the page knows of the album's services stands until the server has said more.
        let twins =
            model.knowsTwins || model.twins?.joinsServices == true ? model.twins : searchedTwins(source) ?? model.twins
        // Opened by itself, an album several services have is allstarr's until one of them is picked, also when it turns
        // out to be one of the library's: the page began as allstarr's and became one service's a moment later.
        let openedByItself = picked == nil || isOwnOrigin
        let isOnSeveral =
            origin.map { $0.twins.hasSeveralServices || searchedTwins(source) != nil } ?? (twins?.joinsServices == true)
        let showsAll = openedByItself && !showsOwnService && isOnSeveral
        let library = AlbumSourceOrigin(
            accountID: source.accountID, summary: model.detail?.summary ?? summary, library: model.detail,
            twins: model.twins ?? AllstarrAlbumTwins())
        let isJoined = showsAll || twins?.isOnSeveralServices == true
        let moreSearch = AlbumSourceChoices.moreSearch(
            for: (shown ?? prefetched)?.summary ?? summary, connection: connection?.jellyfin,
            capabilities: capabilities, isOffline: OfflinePages.isOffline(accounts: accounts))

        AlbumContent(
            summary: summary,
            detail: shown ?? prefetched,
            isLoading: model.isLoading,
            hasError: model.hasError,
            isOffline: OfflinePages.isOffline(accounts: accounts),
            hasPlayableSongs: OfflinePages.canPlay(
                (model.shownDetail ?? prefetched)?.tracks.map(\.track) ?? [], accounts: accounts),
            serviceDidNotAnswer: model.serviceDidNotAnswer,
            isStillWaiting: model.isStillWaiting,
            currentTrackID: player.currentTrack?.id,
            play: { index, shuffle in
                guard openedSource == source,
                    let detail = model.shownDetail, !detail.tracks.isEmpty
                else { return }
                var tracks = detail.tracks.map(\.track)
                var start = index
                if OfflinePages.isOffline(accounts: accounts) {
                    // Offline only the album's songs on this iPhone play.
                    guard let here = OfflinePages.onPhone(tracks, startingAt: index, accountID: source.accountID) else {
                        return
                    }
                    tracks = here.tracks
                    start = here.start
                }
                player.play(
                    tracks,
                    startingAt: start,
                    context: QueueContext(kind: .album, id: detail.id, title: detail.summary.title),
                    shuffle: shuffle
                )
            },
            retry: {
                await model.load(
                    id: summary.id, connection: connection, accountID: source.accountID, capabilities: capabilities)
                async let twins: Void = model.loadTwins(
                    id: summary.id, connection: connection, accountID: source.accountID, capabilities: capabilities)
                await model.loadShelves(
                    id: summary.id, connection: connection, accountID: source.accountID, capabilities: capabilities)
                await twins
            },
            featuredOn: model.featuredOn,
            suggestions: accounts.musicFeatures.showsSimilarAlbums ? model.suggestions : [],
            openingMixID: model.openingMixID,
            isFavorite: model.isFavorite,
            isSavingFavorite: model.isSavingFavorite || model.isRefreshingHeader,
            canShowArtist: model.artist != nil,
            addToQueue: { next in
                guard openedSource == source,
                    let detail = model.shownDetail
                else { return }
                let tracks = detail.tracks.map(\.track)
                // Offline only the songs on this iPhone go to the queue, as Play does: the others can't play.
                if OfflinePages.isOffline(accounts: accounts) {
                    guard let here = OfflinePages.onPhone(tracks, startingAt: nil, accountID: source.accountID) else {
                        return
                    }
                    next ? player.playNext(here.tracks) : player.playLast(here.tracks)
                    QueueConfirmation.show(next: next)
                } else {
                    next ? player.playNext(tracks) : player.playLast(tracks)
                    QueueConfirmation.show(next: next)
                }
            },
            showArtist: {
                guard openedSource == source,
                    let artist = model.artist
                else { return }
                router.show(artist)
            },
            toggleFavorite: {
                guard openedSource == source else { return }
                Task {
                    let saved = await model.toggleFavorite(id: summary.id, connection: connection, facts: factsStore)
                    if !saved { showsFavoriteError = true }
                }
            },
            openMix: { appearance in
                guard openedSource == source else { return }
                Task {
                    do {
                        if let mix = try await model.openMix(
                            appearance, connection: connection, capabilities: capabilities),
                            !Task.isCancelled, openedSource?.library == source.library,
                            source.library == accounts.currentLibrarySource.library
                        {
                            router.show(mix)
                        }
                    } catch {
                        guard !Task.isCancelled, !(error is CancellationError),
                            openedSource?.library == source.library
                        else { return }
                        mixMessage =
                            error is ForYouMixError
                            ? String(localized: "There aren't any playable songs in this mix yet. Try again later.")
                            : String(localized: "Couldn't open this mix. Try again.")
                    }
                }
            },
            reportLibraryFailure: { failure in
                guard openedSource == source else { return false }
                libraryFailure = failure
                return true
            },
            twins: origin?.twins ?? twins,
            openTwin: { twin in
                guard openedSource == source, let pageID = twin.pageID else { return }
                if pageID == summary.id {
                    joinedSource = .ownService
                    return
                }
                let replacement = AlbumSummary(
                    id: pageID, title: twin.title, artist: (model.detail?.summary ?? summary).artist,
                    year: twin.year, artworkURL: twin.artworkURL, songCount: twin.songCount)
                // Picking a service swaps this page for the service's album at once: its page names the service and
                // shows stand-in rows while the songs load, where waiting here kept the library's page up with no
                // sign of the pick. Only a copy already loaded (the menu warms it) that has fewer songs than this
                // page shows is refused, as a wrongly matched one-song release replaced a 15-song album.
                let sources = origin?.twins ?? twins
                let shownSongs = origin?.wholeSongCount ?? shown?.tracks.count ?? 0
                if sources?.serviceSources.contains(twin) == true, shownSongs > 1, let accountID = source.accountID,
                    let jellyfin = connection?.jellyfin,
                    case let request = ExternalAlbumPrefetcher.Request(
                        id: pageID, accountID: accountID, connection: jellyfin),
                    let service = ExternalAlbumPrefetcher.shared.cached(request),
                    !service.tracks.isEmpty, service.tracks.count < shownSongs,
                    // One service's release can be shorter than another's. Short of its own count it is still refused.
                    !(sources?.joinsServices == true && service.tracks.count >= twin.songCount ?? 0)
                {
                    let name = twin.provider?.name ?? String(localized: "Your service")
                    if let promised = twin.songCount, service.tracks.count < promised {
                        // The menu named more songs than came, so the answer is short, not the service's album.
                        ExternalAlbumPrefetcher.shared.replace(request)
                        twinMessage = String(
                            localized: "Only \(service.tracks.count) of \(name)'s \(promised) songs loaded.")
                    } else {
                        let songs = AlbumFormatting.songs(service.tracks.count)
                        twinMessage = String(localized: "\(name) has only \(songs) of this album.")
                    }
                    return
                }
                router.albumOrigins[pageID] = origin ?? library
                router.replaceTop(with: replacement)
            },
            libraryChoice: AlbumLibraryChoice(
                showsLibraryOnly: model.showsLibraryOnly,
                isInLibrary: !(origin?.summary ?? summary).isFromService,
                librarySongCount: (origin ?? library).librarySongCount,
                wholeSongCount: (origin ?? library).wholeSongCount,
                servicePageID: showsAll || origin == nil && !(showsOwnService && isOnSeveral) ? nil : summary.id,
                select: { libraryOnly in
                    guard let origin, libraryOnly || !openedByItself || !isOnSeveral else {
                        joinedSource = .allstarr
                        model.showsLibraryOnly = libraryOnly
                        return
                    }
                    if libraryOnly { router.opensLibraryOnly.insert(origin.summary.id) }
                    router.albumOrigins[origin.summary.id] = nil
                    router.replaceTop(with: origin.summary)
                }),
            moreSearch: moreSearch,
            matching: matching(source: source, origin: origin)
        )
        .songSelectionHost(selection, songs: shown?.tracks ?? [])
        .reloadsWhenShownAgain {
            guard openedSource == source else { return }
            await model.load(
                id: summary.id, connection: connection, accountID: source.accountID, capabilities: capabilities)
        }
        .task(id: source) {
            await AccountResponseCache.shared.use(accounts)
            guard !Task.isCancelled else { return }
            if let openedSource, openedSource.accountID != source.accountID {
                model.clear()
                dismiss()
                return
            }
            let isFirstLoad = openedSource == nil
            openedSource = source
            if router.opensLibraryOnly.remove(summary.id) != nil
                || opensAtService && isFirstLoad && !summary.isFromService
            {
                model.showsLibraryOnly = true
            }
            // Coming back from a page pushed on top shows what loaded moments ago; pull to refresh reloads.
            if model.isFresh(id: summary.id, source: source, capabilities: capabilities) {
                #if DEBUG
                UITestRouteSession.shared.loaded("album-first")
                #endif
                return
            }
            let started = ContinuousClock.now
            await model.load(
                id: summary.id, connection: connection, accountID: source.accountID, capabilities: capabilities)
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("album-first") }
            #endif
            async let twins: Void = model.loadTwins(
                id: summary.id, connection: connection, accountID: source.accountID, capabilities: capabilities)
            await model.loadShelves(
                id: summary.id, connection: connection, accountID: source.accountID, capabilities: capabilities)
            await twins
            guard !Task.isCancelled else { return }
            model.finishedLoading(id: summary.id, source: source, capabilities: capabilities, startedAt: started)
            await model.loadLateTwins(
                id: summary.id, connection: connection, accountID: source.accountID, capabilities: capabilities)
        }
        .onChange(of: shown?.tracks.map(\.id), initial: true) {
            requestFacts(joined: isJoined)
        }
        .onChange(of: isJoined) { _, joined in requestFacts(joined: joined) }
        .onChange(of: factsStore?.generation) {
            guard openedSource?.accountID == accounts.currentAccountId else { return }
            requestFacts(joined: isJoined)
        }
        .onChange(of: accounts.currentAccountId) {
            mixMessage = nil
            twinMessage = nil
            libraryFailure = nil
            model.clear()
            dismiss()
        }
        .alert(
            "Couldn't open mix",
            isPresented: Binding(
                get: { mixMessage != nil },
                set: { if !$0 { mixMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { mixMessage = nil }
                .accessibilityLabel("Dismiss mix message")
        } message: {
            Text(mixMessage ?? "")
        }
        .alert(
            "Album incomplete",
            isPresented: Binding(
                get: { twinMessage != nil },
                set: { if !$0 { twinMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { twinMessage = nil }
        } message: {
            Text(twinMessage ?? "")
        }
        .libraryFailureAlert($libraryFailure)
        .alert("Couldn't update Favorites", isPresented: $showsFavoriteError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    private func requestFacts(joined: Bool) {
        let songs = model.shownDetail?.tracks.map(\.id) ?? []
        // First, so the songs of an album on several services never show the one they came from.
        if joined { factsStore?.join(songs) }
        factsStore?.prefetch(songs)
    }

    /// The album's services as the search that opened this page listed them.
    private func searchedTwins(_ source: LibrarySourceID) -> AllstarrAlbumTwins? {
        guard let searchOrigin, searchOrigin.source == source, searchOrigin.hit.id == "album-\(summary.id)" else {
            return nil
        }
        return AllstarrAlbumTwins(searched: searchOrigin.origin, album: summary) {
            DetailServicesRow.serviceProvider(id: $0.id, name: $0.name)
        }
    }

    /// What comparing this album with others of its name needs; nil where the server takes no answers about albums, and
    /// offline. A service's page shown for a library album compares that library album.
    private func matching(source: LibrarySourceID, origin: AlbumSourceOrigin?) -> AlbumMatching? {
        let connection = accounts.currentMusicConnection
        let capabilities = accounts.currentCapabilities
        guard openedSource == source, !OfflinePages.isOffline(accounts: accounts),
            AllstarrPresentation.supports(
                .albumLinks, isAllstarr: connection?.isAllstarr == true, capabilities: capabilities)
        else { return nil }
        let yourLibrary = String(localized: "Your library")
        let subject: AlbumMatchSubject
        var offered: [AllstarrAlbumTwins.Twin] = []
        if let origin {
            // One that isn't in the library either has nothing here to be compared with.
            guard !origin.summary.isFromService else { return nil }
            subject = AlbumMatchSubject(album: origin.summary, isLibrary: true, place: yourLibrary)
        } else if summary.id.hasPrefix("ext-") {
            offered = model.twins?.libraryCouldBe ?? []
            guard !offered.isEmpty else { return nil }
            let provider = DetailServicesRow.externalProviderID(of: summary.id, kind: .album).map {
                DetailServicesRow.serviceProvider(id: $0, name: nil)
            }
            subject = AlbumMatchSubject(
                album: model.detail?.summary ?? summary, isLibrary: false,
                place: provider?.name ?? String(localized: "This album"))
        } else if summary.id.hasPrefix("alb_") {
            return nil
        } else {
            offered = model.twins?.couldBe ?? []
            subject = AlbumMatchSubject(album: model.detail?.summary ?? summary, isLibrary: true, place: yourLibrary)
        }
        return AlbumMatching(
            subject: subject, offered: offered,
            changed: {
                if let origin { AlbumModel.forgetTwins(id: origin.summary.id, accountID: source.accountID) }
                await model.reloadAfterAnswer(
                    id: summary.id, connection: connection, accountID: source.accountID, capabilities: capabilities)
            },
            closed: { changed, opens in
                guard openedSource == source else { return }
                if let opens {
                    router.show(opens)
                } else if changed, let picked = router.albumOrigins[summary.id], picked.accountID == source.accountID {
                    // This page was picked from the library album's sources, which may no longer hold it.
                    router.albumOrigins[summary.id] = nil
                    router.replaceTop(with: picked.summary)
                }
            })
    }
}

struct AlbumContent: View {
    let summary: AlbumSummary
    let detail: AlbumDetail?
    let isLoading: Bool
    let hasError: Bool
    /// Offline, an album nothing was kept of shows its songs' places empty and still, not an error to retry.
    var isOffline = false
    /// False offline when none of its songs is on the phone, so Play has nothing to start.
    var hasPlayableSongs = true
    /// The failure was the album's streaming service not answering.
    var serviceDidNotAnswer = false
    /// The songs are taking long enough that the page says so.
    var isStillWaiting = false
    let currentTrackID: String?
    /// Nil reads play and pause in the playing row alone, so they don't redraw the whole album.
    var isPlaying: Bool? = nil
    let play: @MainActor (Int?, Bool) -> Void
    let retry: @MainActor @Sendable () async -> Void
    /// Nil until loaded; the shelves stay hidden until then and when empty.
    var featuredOn: [AlbumFeature]? = nil
    var suggestions: [AlbumSuggestion]? = nil
    /// The mix whose songs are loading before it opens.
    var openingMixID: String? = nil
    var isFavorite: Bool? = nil
    var isSavingFavorite = false
    var canShowArtist = false
    /// Play Next when true, Play Last when false.
    var addToQueue: @MainActor (_ next: Bool) -> Void = { _ in }
    var showArtist: @MainActor () -> Void = {}
    var toggleFavorite: @MainActor () -> Void = {}
    var openMix: @MainActor (AllstarrAppearance) -> Void = { _ in }
    /// Shows a failed Add to Library or Request for Library from the menu; false when it couldn't.
    var reportLibraryFailure: @MainActor (LibraryAdditionFailure) -> Bool = { _ in false }
    /// The service albums a library album is or could be, for the versions row under the header.
    var twins: AllstarrAlbumTwins? = nil
    var openTwin: @MainActor (AllstarrAlbumTwins.Twin) -> Void = { _ in }
    var libraryChoice: AlbumLibraryChoice? = nil
    /// What the source menu's "Search for More" looks for, nil where the services can't be searched.
    var moreSearch: String? = nil
    var matching: AlbumMatching? = nil
    @State private var isReviewingMatches = false
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.detailSearchOrigin) private var searchOrigin
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(\.readingContentWidth) private var readingContentWidth
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.widePage) private var widePage
    @Environment(\.showsSideColumn) private var showsSideColumn
    @Environment(\.pageMargin) private var pageMargin
    @State private var palette: ArtworkPalette?
    /// The cover's colors, sampled before (Now Playing, an earlier visit) or from the picture on the tile that opened the
    /// page, so the header opens in them rather than fading in from grey once the page's own load ends. A service's
    /// album has another address for its cover in Search than on its own page.
    private var shownPalette: ArtworkPalette? {
        palette ?? ArtworkPalette.known(for: album.artworkURL) ?? ArtworkPalette.known(for: summary.artworkURL)
    }
    @State private var headerHeight: CGFloat = 0
    @State private var headerIsVisible = true

    private var album: AlbumSummary { detail?.summary ?? summary }
    /// The source every song of a service's album is shown with, the one that the header names: the service, or allstarr
    /// where it knows the album on several.
    private var service: AllstarrProvider? {
        guard summary.isFromService else { return nil }
        if twins?.hasOtherSources == true, libraryChoice?.servicePageID == nil {
            return DetailServicesRow.serviceProvider(id: "allstarr", name: "allstarr")
        }
        return DetailServicesRow.albumProvider(itemID: summary.id, accounts: accounts, searchOrigin: searchOrigin)
    }
    /// The bar's buttons stand on the cover's color. A wide page's header is as light or dark as the page.
    private var barIsOnHeader: Bool { headerIsVisible && widePage == nil }
    private var navigationForeground: Color { barIsOnHeader ? (shownPalette?.primaryText ?? .white) : .primary }

    private var header: some View {
        AlbumHeader(
            summary: album,
            openedCover: summary.artworkURL,
            detail: detail,
            palette: shownPalette,
            isFavorite: isFavorite,
            isSavingFavorite: isSavingFavorite,
            canShowArtist: canShowArtist,
            hasPlayableSongs: hasPlayableSongs,
            play: play,
            showArtist: showArtist,
            toggleFavorite: toggleFavorite,
            twins: detail == nil && libraryChoice?.servicePageID == nil && twins?.hasOtherSources != true ? nil : twins,
            openTwin: openTwin,
            libraryChoice: libraryChoice,
            moreSearch: moreSearch,
            reviewMatches: matching?.subject.isLibrary == true ? { isReviewingMatches = true } : nil
        )
    }

    var body: some View {
        WideDetailColumns(tint: CoverTint(shownPalette).background) {
            header
        } content: {
            songs
        }
        .background(Color(.systemBackground))
        .navigationTitle(MediaTitleFormatting.album(album.title))
        .hiddenNavigationTitle()
        .toolbar { navigationControls }
        .toolbarColorScheme(
            barIsOnHeader ? (shownPalette?.isDark == false ? .light : .dark) : nil, for: .navigationBar
        )
        .task(id: album.artworkURL) {
            palette = nil
            let loaded = await ArtworkPalette.load(from: album.artworkURL)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                palette = loaded
            }
        }
    }

    private var songs: some View {
        ScrollView {
            VStack(spacing: 0) {
                if !showsSideColumn {
                    header
                        .onGeometryChange(for: CGFloat.self) { geometry in
                            geometry.size.height
                        } action: { height in
                            headerHeight = height
                        }
                }

                if let matching {
                    AlbumMatchSection(matching: matching, isReviewing: $isReviewingMatches)
                        .padding(.horizontal, pageMargin)
                        .frame(maxWidth: readingContentWidth, alignment: .leading)
                }

                PlaceholderReveal(isPlaceholder: detail == nil && isLoading) {
                    if let detail {
                        tracks(detail)
                            .frame(maxWidth: readingContentWidth)
                        footer(detail)
                            .frame(maxWidth: readingContentWidth)
                            .revealSlot(detail.tracks.count)
                    } else if hasError, isOffline {
                        SavedPagePlaceholder(layout: .albumTracks)
                            .padding(.horizontal, pageMargin)
                            .frame(maxWidth: readingContentWidth)
                            .revealSlot(0)
                    } else if hasError {
                        InlineLoadError(
                            message: serviceDidNotAnswer
                                ? DetailServicesRow.didNotAnswer(itemID: summary.id, kind: .album)
                                : String(localized: "Couldn't load album"),
                            spokenRetryLabel: String(localized: "Try loading album again"), retry: retry
                        )
                        .padding(20)
                        .revealSlot(0)
                    }
                } placeholder: {
                    VStack(spacing: 0) {
                        if isStillWaiting {
                            Text(DetailServicesRow.stillWaiting(itemID: summary.id, kind: .album))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, pageMargin)
                                .padding(.top, SongbirdSpacing.xl)
                                .padding(.bottom, SongbirdSpacing.s)
                                .transition(.opacity)
                        }
                        ShimmerSkeleton(layout: .albumTracks, showsTitle: false, wideCount: 12)
                            .padding(.horizontal, pageMargin)
                            .frame(maxWidth: readingContentWidth)
                            .accessibilityLabel("Loading songs")
                    }
                    .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isStillWaiting)
                }
            }
            // Beside the header the first song starts level with the cover.
            .padding(.top, showsSideColumn ? 4 : 0)
            .padding(.bottom, 20)
        }
        .scrollClipDisabled(isPhoneLandscape)
        .onScrollGeometryChange(for: Bool.self) { [isWide = widePage != nil] geometry in
            // Only the phone's header changes the bar, so a wide page needn't be drawn again for it.
            // Until its lower end has passed the middle of the buttons, not only the end of the bar.
            isWide
                || geometry.contentOffset.y + geometry.contentInsets.top < max(1, headerHeight)
                    + HeaderUnderBar.buttonsAboveBarEnd
        } action: { _, isVisible in
            headerIsVisible = isVisible
        }
    }

    @ToolbarContentBuilder
    private var navigationControls: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            // In the order of the menu a touch and hold on the album opens.
            Menu {
                let canPlay = detail?.tracks.isEmpty == false && hasPlayableSongs
                ControlGroup {
                    AlbumLibraryMenuItems(album: album, place: .icons, report: reportLibraryFailure)
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { addToQueue(true) }
                        .disabled(!canPlay)
                    Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { addToQueue(false) }
                        .disabled(!canPlay)
                }
                Section {
                    Button("Shuffle", systemImage: "shuffle") { play(nil, true) }
                        .disabled(!canPlay)
                    Button("Go to Artist", systemImage: "person", action: showArtist)
                        .disabled(!canShowArtist)
                }
                Section {
                    AlbumDownloadMenuItems(album: album, detail: detail)
                    AlbumLibraryMenuItems(album: album, place: .row, report: reportLibraryFailure)
                }
            } label: {
                navigationIcon("ellipsis")
            }
            .tint(nil)
            .accessibilityLabel("More")
        }
    }

    private func navigationIcon(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .foregroundStyle(navigationForeground)
            .accessibilityHidden(true)
    }

    private func tracks(_ detail: AlbumDetail) -> some View {
        // A library album with songs from a service mixes both: the listener's own then carry the server's mark, as
        // in the queue, so the one library song among streamed ones doesn't read as having no source.
        let mixesSources = detail.tracks.contains { $0.id.hasPrefix("ext-") && !$0.id.hasPrefix("ext-allstarr-") }
        let hasServiceSongs = detail.tracks.contains { $0.id.hasPrefix("ext-") }
        let service = service
        let lastID = detail.tracks.last?.id
        return LazyVStack(spacing: 0) {
            ForEach(Array(detail.tracks.enumerated()), id: \.element.id) { index, track in
                if index > 0,
                    (track.track.discNumber ?? 1) != (detail.tracks[index - 1].track.discNumber ?? 1)
                {
                    Text("Disc \((track.track.discNumber ?? 1).formatted(.number.grouping(.never)))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, pageMargin)
                        .padding(.top, 18)
                        .padding(.bottom, 8)
                        .accessibilityAddTraits(.isHeader)
                        .revealSlot(index)
                }

                AlbumTrackRow(
                    track: track,
                    number: track.track.trackNumber ?? index + 1,
                    marksCurrent: currentTrackID == track.id,
                    isPlaying: isPlaying,
                    marksOwnSongs: mixesSources,
                    service: service,
                    keepsMarkPlace: hasServiceSongs,
                    isOffline: isOffline,
                    showsDivider: track.id != lastID
                ) {
                    play(index, false)
                }
                .revealSlot(index)
            }
        }
    }

    private func footer(_ detail: AlbumDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let release = AlbumFormatting.releaseLine(date: detail.releaseDate, label: detail.label, locale: locale)
            {
                Text(release.breakingAfterDots)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, pageMargin)
                    .padding(.top, 10)
            }

            if !detail.moreFromArtist.isEmpty {
                AlbumShelf(title: String(localized: "More from \(MediaTitleFormatting.artist(detail.summary.artist))"))
                {
                    ForEach(detail.moreFromArtist) { album in
                        AlbumShelfAlbumTile(album: album)
                    }
                }
            }

            // Shelves loaded after the album reveal in below it, each after the one above has settled,
            // so nothing already on screen moves.
            PlaceholderReveal(isPlaceholder: featuredOn == nil, alignment: .leading) {
                if let featuredOn, !featuredOn.isEmpty {
                    AlbumShelf(title: String(localized: "Featured on")) {
                        ForEach(featuredOn) { feature in
                            switch feature {
                            case .playlist(let appearance): AlbumShelfPlaylistTile(appearance: appearance)
                            case .mix(let appearance):
                                AlbumShelfMixTile(appearance: appearance, isOpening: openingMixID == appearance.id) {
                                    openMix(appearance)
                                }
                            }
                        }
                    }
                    .revealSlot(0)
                }
            } placeholder: {
                EmptyView()
            }

            PlaceholderReveal(isPlaceholder: featuredOn == nil || suggestions == nil, alignment: .leading) {
                if let suggestions, !suggestions.isEmpty {
                    AlbumShelf(title: String(localized: "You may also like")) {
                        ForEach(suggestions) { suggestion in
                            switch suggestion {
                            case .library(let album): AlbumShelfAlbumTile(album: album, isFromLibrary: true)
                            case .allstarr(let pick):
                                AlbumShelfAlbumTile(
                                    album: pick.album, provider: pick.provider, isFromLibrary: pick.isFromLibrary)
                            }
                        }
                    }
                    .revealSlot(0)
                }
            } placeholder: {
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AlbumHeaderPreview: View {
    @State private var isFavorite = true

    var body: some View {
        let summary = AlbumSummary(id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes", year: 2026)
        let detail = AlbumDetail(
            summary: summary,
            genres: ["Indie Folk"],
            songCount: 12,
            totalDuration: 2_460,
            playCount: 63,
            quality: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000),
            releaseDate: nil,
            label: nil,
            tracks: [
                LibraryTrack(track: PlayableTrack(id: "lantern-hour", title: "Lantern Hour", artist: summary.artist))
            ],
            moreFromArtist: []
        )
        ScrollView {
            AlbumHeader(
                summary: summary,
                detail: detail,
                palette: ArtworkPalette(
                    background: Color(red: 0xB8 / 255, green: 0x3A / 255, blue: 0x55 / 255),
                    primaryText: .white,
                    secondaryText: .white.opacity(0.85),
                    isDark: true
                ),
                isFavorite: isFavorite,
                isSavingFavorite: false,
                canShowArtist: true,
                play: { _, _ in },
                showArtist: {},
                toggleFavorite: { isFavorite.toggle() }
            )
        }
    }
}

#Preview("Album header") {
    AlbumHeaderPreview()
}

#Preview("Album · Loading songs") {
    NavigationStack {
        AlbumContent(
            summary: AlbumSummary(id: "ext-paper-moons", title: "Paper Moons", artist: "Juno Reyes", year: 2026),
            detail: nil, isLoading: true, hasError: false, currentTrackID: nil,
            play: { _, _ in }, retry: {}
        )
    }
}

#Preview("Album header · Landscape", traits: .fixedLayout(width: 844, height: 390)) {
    AlbumHeaderPreview()
        .environment(\.verticalSizeClass, .compact)
}

#Preview("Album header · Landscape · Accessibility", traits: .fixedLayout(width: 844, height: 390)) {
    AlbumHeaderPreview()
        .environment(\.verticalSizeClass, .compact)
        .dynamicTypeSize(.accessibility5)
}

#Preview("Album header · Accessibility") {
    AlbumHeaderPreview()
        .environment(\.dynamicTypeSize, .accessibility5)
        .preferredColorScheme(.dark)
}

extension AlbumSummary {
    /// A service's own album rather than one in the library.
    fileprivate var isFromService: Bool { id.hasPrefix("ext-") || id.hasPrefix("alb_") }
}

private struct AlbumHeader: View {
    let summary: AlbumSummary
    /// The cover as the tile showed it that opened the page.
    var openedCover: URL? = nil
    let detail: AlbumDetail?
    let palette: ArtworkPalette?
    let isFavorite: Bool?
    let isSavingFavorite: Bool
    let canShowArtist: Bool
    var hasPlayableSongs = true
    let play: @MainActor (Int?, Bool) -> Void
    let showArtist: @MainActor () -> Void
    let toggleFavorite: @MainActor () -> Void
    var twins: AllstarrAlbumTwins? = nil
    var openTwin: @MainActor (AllstarrAlbumTwins.Twin) -> Void = { _ in }
    var libraryChoice: AlbumLibraryChoice? = nil
    var moreSearch: String? = nil
    var reviewMatches: (@MainActor () -> Void)? = nil
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(\.detailSearchOrigin) private var searchOrigin
    @Environment(\.self) private var environment
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.widePage) private var widePage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title) private var titleSize = 26
    @ScaledMetric(relativeTo: .body) private var artistSize = 16

    /// The colors of a wide page's header, which are quieter than the phone's.
    private var wideTint: CoverTint? {
        widePage == nil ? nil : CoverTint(palette, contrast: environment.colorSchemeContrast)
    }
    private var background: Color { wideTint?.background ?? palette?.background ?? Color(.darkGray) }
    private var primaryText: Color { wideTint?.primary ?? palette?.primaryText ?? .white }
    private var secondaryText: Color {
        if let wideTint { return wideTint.secondary }
        if environment.colorSchemeContrast == .increased { return primaryText }
        return palette?.secondaryText ?? .white.opacity(0.85)
    }
    /// The phone's header has the cover's own color, which can be pale with dark text on it.
    private var sourceIconStyle: SongProviderIcon.Style {
        widePage == nil ? .nowPlaying(tint: background, ink: primaryText) : .neutral
    }
    private var keep: ItemFacts.Keep? { factsStore?.keep(for: detail?.tracks.map(\.id) ?? []) }

    @ViewBuilder
    var body: some View {
        if isPhoneLandscape {
            PhoneLandscapeHeader {
                ArtworkImage(
                    url: summary.artworkURL, item: summary.id, openedFrom: openedCover,
                    cornerRadius: SongbirdRadius.cover, placeholder: .album)
            } information: {
                VStack(alignment: .leading, spacing: 16) {
                    information
                    actions
                }
                .foregroundStyle(primaryText)
            }
            // Out to the screen's edges too: beside the notch the page's own color showed as a bar on each side.
            .background(alignment: .bottom) { background.padding(.top, -1000).padding(.horizontal, -1000) }
        } else if widePage != nil {
            WideDetailHeader(tint: background) {
                ArtworkImage(
                    url: summary.artworkURL, item: summary.id, openedFrom: openedCover,
                    cornerRadius: SongbirdRadius.cover, placeholder: .album)
            } details: {
                information.foregroundStyle(primaryText)
            } actions: {
                actions.foregroundStyle(primaryText)
            }
        } else {
            portraitHeader
        }
    }

    private var portraitHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            let layout =
                dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                : AnyLayout(HStackLayout(alignment: .bottom, spacing: 16))
            layout {
                ArtworkImage(
                    url: summary.artworkURL, item: summary.id, openedFrom: openedCover,
                    cornerRadius: SongbirdRadius.cover, placeholder: .album
                )
                .frame(width: 140, height: 140)
                .shadow(color: darkenedArtwork(by: 0.6).opacity(0.4), radius: 17, y: 16)
                .accessibilityHidden(true)

                information
            }
            .foregroundStyle(primaryText)

            actions
        }
        .padding(.horizontal, SongbirdSpacing.page)
        .padding(.top, 4)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Scroll content has no safe area to ignore, so the tint reaches upward itself: behind the
        // status bar and floating buttons (no header band) and into any pull-down overscroll.
        .background(alignment: .bottom) { background.padding(.top, -1000) }
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(AlbumFormatting.eyebrow(summary, genres: detail?.genres ?? []).breakingAfterDots)
                .font(.caption2.bold())
                .tracking(1)
                .foregroundStyle(secondaryText)
            Group {
                if widePage != nil {
                    WideDetailTitle(title: MediaTitleFormatting.album(summary.title))
                } else {
                    Text(MediaTitleFormatting.album(summary.title))
                        .font(.system(size: titleSize, weight: .heavy))
                }
            }
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
            Button(action: showArtist) {
                Text(MediaTitleFormatting.artist(summary.artist))
                    .font(.system(size: artistSize, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // Extend the tap target without changing the designed text spacing.
            .padding(.vertical, -12)
            .padding(.top, 2)
            .disabled(!canShowArtist)
            .accessibilityLabel("Go to artist \(MediaTitleFormatting.artist(summary.artist))")
            if let detail {
                let playCount = detail.shownPlayCount(factsStore)
                Text(
                    AlbumFormatting.metadata(
                        songCount: detail.songCount, duration: detail.knownDuration, playCount: playCount
                    ).breakingAfterDots
                )
                .animation(reduceMotion ? nil : SongbirdMotion.quick, value: playCount)
                .font(.caption)
                .foregroundStyle(secondaryText)
                .padding(.top, 6)
                .transition(.opacity)
                if let quality = detail.quality {
                    QualityBadge(quality)
                        .padding(.top, 6)
                        .transition(.opacity)
                }
            }
            // Where the album is, and when there are other versions of it or services to search for them, a menu.
            if AlbumSourceChoices.offersChoices(twins, moreSearch: offeredSearch) || reviewMatches != nil {
                AlbumVersionsMenu(
                    twins: twins ?? AllstarrAlbumTwins(), shownSongCount: detail?.tracks.count,
                    libraryChoice: libraryChoice, onlyService: onlyService, moreSearch: offeredSearch,
                    reviewMatches: reviewMatches, open: openTwin
                ) {
                    HStack(alignment: .bottom, spacing: 6) {
                        sourceLine
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption)
                            .imageScale(.small)
                            .padding(.bottom, 3)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(secondaryText)
                    // The line stays as low as the ones above it; a finger gets the usual 44 points.
                    .contentShape(Rectangle().inset(by: -8))
                }
                .transition(.opacity)
                // The full album on the service loads while its menu is on screen, as a search result's or a new
                // release's does: opened from the menu, it waited on the service from the tap.
                .prefetchExternalAlbum(
                    id: twins?.serviceSources.first {
                        $0.isAvailable && $0.pageID != libraryChoice?.servicePageID
                    }?.pageID)
            } else {
                sourceLine
                    .foregroundStyle(secondaryText)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The title block settles upward as the album's details arrive beneath it.
        .animation(reduceMotion ? nil : SongbirdMotion.large, value: detail == nil)
    }

    /// On an allstarr server a library album is allstarr's: it matches the album across the library and the
    /// listener's services and fills in what the library lacks, so naming the media server undersold it. Showing
    /// only the library's songs names the media server again; a service's own album names its service.
    private var showsAllstarrSource: Bool {
        accounts?.currentMusicConnection?.isAllstarr == true
            && (isServiceAlbum ? joinsServices : libraryChoice?.showsLibraryOnly != true)
    }

    /// Where allstarr's album comes from: the media server that has it, then each service, in the menu's order.
    private var joinedPlaces: [AllstarrProvider] {
        let library = libraryChoice?.isInLibrary == true ? accounts?.currentCapabilities?.library?.provider : nil
        return (twins ?? AllstarrAlbumTwins()).places(library: library)
    }

    /// allstarr knows the service's album on several services or in the library, and none of them was picked.
    private var joinsServices: Bool { twins?.hasOtherSources == true && libraryChoice?.servicePageID == nil }

    private var isServiceAlbum: Bool { summary.isFromService }
    /// A service's album that is neither one of the library's nor known on another service: its menu has no other entry.
    private var isOnlyOnService: Bool { isServiceAlbum && libraryChoice?.servicePageID == nil && !joinsServices }
    /// The service the source line names on such an album.
    private var onlyService: AllstarrProvider? {
        guard isOnlyOnService else { return nil }
        return DetailServicesRow.albumProvider(itemID: summary.id, accounts: accounts, searchOrigin: searchOrigin)
    }
    /// Where the source line has no service to name it draws nothing, and a menu there would be an arrow alone.
    private var offeredSearch: String? { isOnlyOnService && onlyService == nil ? nil : moreSearch }

    @ViewBuilder private var sourceLine: some View {
        if showsAllstarrSource {
            AlbumSourceLabel(
                provider: DetailServicesRow.serviceProvider(id: "allstarr", name: "allstarr"),
                places: joinedPlaces, iconStyle: sourceIconStyle)
        } else {
            DetailServicesRow(itemID: summary.id, kind: .album, iconStyle: sourceIconStyle)
        }
    }

    private var actions: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        // Play and Shuffle are the pair every page about one thing has, Play in the accent; the album's own star
        // follows them.
        return GlassEffectContainer(spacing: 12) {
            layout {
                PlaylistPlaybackButtons(
                    title: MediaTitleFormatting.album(summary.title),
                    canPlay: !(detail?.tracks.isEmpty ?? true) && hasPlayableSongs,
                    play: play
                )

                Button(action: toggleFavorite) {
                    SongSaveGlyph(
                        isSaved: isFavorite == true,
                        keep: keep,
                        badgeBackground: primaryText,
                        badgeForeground: background
                    )
                    .frame(width: 22, height: 22)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(reduceMotion ? nil : SongbirdMotion.small, value: isFavorite)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .tint(nil)
                .frame(minWidth: 48, minHeight: 48)
                .disabled(isFavorite == nil || isSavingFavorite)
                .accessibilityLabel(SongSaveGlyph.label(isSaved: isFavorite == true, keep: keep))
                .accessibilityHint(isFavorite == true ? String(localized: "Unfavorite") : "")
                .task(
                    id: AlbumSaveFactsRequest(ids: detail?.tracks.map(\.id) ?? [], generation: factsStore?.generation)
                ) {
                    factsStore?.request(detail?.tracks.map(\.id) ?? [])
                }
                .onChange(of: isSavingFavorite) {
                    if !isSavingFavorite {
                        Task { await factsStore?.refresh(detail?.tracks.map(\.id) ?? []) }
                    }
                }
            }
        }
        .environment(\.colorScheme, buttonColorScheme)
    }

    /// The phone's buttons take after the cover's color they stand on; a wide page's keep the page's own.
    private var buttonColorScheme: ColorScheme {
        if widePage != nil { return environment.colorScheme }
        return palette?.isDark == false ? .light : .dark
    }

    private func darkenedArtwork(by amount: Double) -> Color {
        let color = background.resolve(in: environment)
        return Color(
            .sRGB,
            red: Double(color.red) * (1 - amount),
            green: Double(color.green) * (1 - amount),
            blue: Double(color.blue) * (1 - amount)
        )
    }
}

private struct AlbumSaveFactsRequest: Hashable {
    let ids: [String]
    let generation: UUID?
}

@MainActor
@Observable
private final class AlbumModel {
    private(set) var detail: AlbumDetail?
    private(set) var isLoading = true
    private(set) var hasError = false
    /// The page failed because its streaming service didn't answer, not because of the listener's connection.
    private(set) var serviceDidNotAnswer = false
    /// Nothing has shown and the server is still working on it. A service can take longer than a listener expects
    /// and still answer, so the page says it is waiting and fills in, where it gave up before.
    private(set) var isStillWaiting = false
    private(set) var artist: ArtistSummary?
    private(set) var isFavorite: Bool?
    private(set) var isSavingFavorite = false
    private(set) var isRefreshingHeader = false
    private(set) var featuredOn: [AlbumFeature]?
    private(set) var suggestions: [AlbumSuggestion]?
    private(set) var openingMixID: String?
    /// The service albums this library album is or could be (allstarr), nil until known or where nothing is.
    private(set) var twins: AllstarrAlbumTwins?
    /// The server has said where the album is, also when that is nowhere else, and isn't looking any more.
    private(set) var knowsTwins = false
    /// Songs from the services that the saved page showed and the server's new answer came without. They stay until it is
    /// known which songs the album lacks: the page went from 12 songs to 8 and back to 12 in its first seconds.
    private var heldSongs: [LibraryTrack] = []
    /// The listener picked the media server's own songs over allstarr's whole album in the source menu.
    var showsLibraryOnly = false
    /// The last twins per album and account, so coming back to an album shows its full song list at once.
    private static var knownTwins: [String: AllstarrAlbumTwins] = [:]
    /// Albums an answer was given about since they were last read, so that no page of theirs keeps the services' songs it
    /// showed before.
    private static var answeredAlbums: Set<String> = []
    private var cacheAccountID: UUID?
    private var cacheItemID: String?
    private var generation = UUID()
    /// The newest read of `twins`. Apart from the page's own: two answers in a row read the page anew while the second
    /// one's albums were on their way, and they never arrived.
    private var twinsRequest = UUID()
    private var mixRequest: UUID?
    @ObservationIgnored private var reloads = ReloadThrottle<LoadKey>()

    private struct LoadKey: Hashable, Sendable {
        let id: String
        let source: LibrarySourceID
        let capabilities: AllstarrCapabilities?
    }

    /// Whether the album and its shelves loaded for this source under a minute ago.
    func isFresh(id: String, source: LibrarySourceID, capabilities: AllstarrCapabilities?) -> Bool {
        detail != nil && !hasError && !isLoading
            && reloads.isFresh(LoadKey(id: id, source: source, capabilities: capabilities))
    }

    func finishedLoading(
        id: String, source: LibrarySourceID, capabilities: AllstarrCapabilities?,
        startedAt start: ContinuousClock.Instant
    ) {
        guard cacheItemID == id, detail != nil, !hasError else { return }
        reloads.markLoaded(LoadKey(id: id, source: source, capabilities: capabilities), startedAt: start)
    }

    func clear() {
        reloads.reset()
        generation = UUID()
        twinsRequest = UUID()
        detail = nil
        hasError = false
        serviceDidNotAnswer = false
        isStillWaiting = false
        isLoading = true
        artist = nil
        isFavorite = nil
        isSavingFavorite = false
        isRefreshingHeader = false
        featuredOn = nil
        suggestions = nil
        openingMixID = nil
        mixRequest = nil
        twins = nil
        knowsTwins = false
        heldSongs = []
    }

    /// The album as the page lists it: with a proven service album, its songs the library lacks join the library's
    /// own in album order, so a library album of two songs plays as the whole album. Rows keep the library's songs
    /// first where two share a place.
    var shownDetail: AlbumDetail? {
        guard let detail else { return nil }
        guard !showsLibraryOnly else { return detail.libraryOnly }
        return (twins?.wholeAlbum(detail) ?? detail).joined(by: heldSongs)
    }

    /// Asks allstarr where else this album is, once the page is up: the server asks the services for up to 2.5 s,
    /// which must never hold up the songs.
    func loadTwins(
        id: String, connection: MusicAccountConnection?, accountID: UUID?, capabilities: AllstarrCapabilities?
    ) async {
        guard let jellyfin = connection?.jellyfin, cacheItemID == id,
            Self.supports(
                id.hasPrefix("ext-") ? .albumVersions : .albumTwins, connection: connection, capabilities: capabilities),
            !OfflinePages.isOffline(accountID: accountID)
        else { return }
        let key = Self.twinsKey(id: id, accountID: accountID)
        let request = UUID()
        twinsRequest = request
        let found: AllstarrAlbumTwins?
        do {
            found = try await AllstarrService(connection: jellyfin, capabilities: capabilities).albumTwins(albumID: id)
        } catch {
            // A slow or failed read keeps what was shown.
            return
        }
        guard twinsRequest == request, cacheItemID == id, !Task.isCancelled else { return }
        Self.knownTwins[key] = found
        knowsTwins = found?.isPending != true
        if twins != found || !heldSongs.isEmpty {
            withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : SongbirdMotion.large) {
                twins = found
                if found?.isRecognized == true { heldSongs = [] }
            }
        }
    }

    /// Asks again for a library album no service was recognized for. The first time an album is opened the services
    /// often answer the server only after it had to answer the page, and what they said waits for the next read: an
    /// album with 4 of its 12 songs in the library stayed at 4 until it was opened once more. A service's album is asked
    /// about again only while the server says it is still looking.
    func loadLateTwins(
        id: String, connection: MusicAccountConnection?, accountID: UUID?, capabilities: AllstarrCapabilities?
    ) async {
        // The server goes on searching for half a minute once the second read has found nothing.
        for wait in [3, 6, 15, 15] {
            guard id.hasPrefix("ext-") ? twins?.isPending == true : twins?.isRecognized != true,
                cacheItemID == id, detail != nil,
                Self.supports(.albumTwins, connection: connection, capabilities: capabilities),
                (try? await Task.sleep(for: .seconds(wait))) != nil
            else { return }
            await loadTwins(id: id, connection: connection, accountID: accountID, capabilities: capabilities)
        }
        // No service has the album after all, or an answer about it took the songs away.
        guard cacheItemID == id, !heldSongs.isEmpty else { return }
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : SongbirdMotion.large) { heldSongs = [] }
    }

    /// An answer about the album changed which services' songs belong to it. Those of an album just refused stayed in
    /// the list, and played with it, until the page was opened anew.
    func reloadAfterAnswer(
        id: String, connection: MusicAccountConnection?, accountID: UUID?, capabilities: AllstarrCapabilities?
    ) async {
        await loadTwins(id: id, connection: connection, accountID: accountID, capabilities: capabilities)
        guard cacheItemID == id, !Task.isCancelled else { return }
        Self.answeredAlbums.insert(Self.twinsKey(id: id, accountID: accountID))
        await load(id: id, connection: connection, accountID: accountID, capabilities: capabilities)
    }

    /// An answer about the album changed its sources, so the next visit asks instead of showing the old ones first.
    static func forgetTwins(id: String, accountID: UUID?) {
        let key = twinsKey(id: id, accountID: accountID)
        knownTwins[key] = nil
        answeredAlbums.insert(key)
    }

    private static func twinsKey(id: String, accountID: UUID?) -> String {
        "\(accountID?.uuidString ?? "-"):\(id)"
    }

    func load(
        id: String, connection: MusicAccountConnection?, accountID: UUID?, capabilities: AllstarrCapabilities?
    ) async {
        let albumKey = Self.twinsKey(id: id, accountID: accountID)
        // The services' songs shown stay until it is known whether the album still has them, unless an answer about it
        // may have taken them away.
        let holdsSongs = !Self.answeredAlbums.contains(albumKey)
        if !holdsSongs { heldSongs = [] }
        if cacheAccountID != accountID || cacheItemID != id {
            clear()
        } else {
            generation = UUID()
            hasError = false
            serviceDidNotAnswer = false
            isLoading = true
        }
        cacheAccountID = accountID
        cacheItemID = id
        isSavingFavorite = false
        // Before the songs, so an album seen before opens with all of them rather than the library's few first.
        if twins == nil, Self.supports(.albumTwins, connection: connection, capabilities: capabilities),
            !OfflinePages.isOffline(accountID: accountID)
        {
            twins = Self.knownTwins[albumKey]
        }
        let usesPrefetched = detail == nil
        if detail == nil, let accountID, let connection = connection?.jellyfin {
            detail = ExternalAlbumPrefetcher.shared.cached(.init(id: id, accountID: accountID, connection: connection))
        }
        let request = generation
        isRefreshingHeader = true
        defer {
            if generation == request {
                isLoading = false
                isRefreshingHeader = false
                isStillWaiting = false
            }
        }
        if detail == nil {
            let cached = await ScreenResponseCache.load(AlbumDetail.self, accountID: accountID, key: "album:\(id)")
            guard generation == request, !Task.isCancelled else { return }
            detail = cached
        }
        // Saved shelves join saved songs; with nothing saved the songs come first and the shelves follow them.
        if detail != nil, featuredOn == nil {
            let playlists = await ScreenResponseCache.load(
                [PlaylistAppearance].self, accountID: accountID, key: "album-featured-on:\(id)")
            var appearances: [AllstarrAppearance]?
            if Self.supports(.albumAppearances, connection: connection, capabilities: capabilities) {
                appearances = await ScreenResponseCache.load(
                    [AllstarrAppearance].self, accountID: accountID, key: "album-appearances:\(id)")
            }
            guard generation == request, !Task.isCancelled else { return }
            if playlists != nil || appearances != nil {
                featuredOn = AlbumFeature.merged(appearances ?? [], playlists: playlists ?? [])
            }
        }
        if detail != nil, suggestions == nil, connection?.capabilities.similarAlbums == true {
            let albums = await ScreenResponseCache.load(
                [AlbumSummary].self, accountID: accountID, key: "album-similar:\(id)")
            var picks: [AllstarrSimilarAlbum]?
            if Self.supports(.similarAlbums, connection: connection, capabilities: capabilities) {
                picks = await ScreenResponseCache.load(
                    [AllstarrSimilarAlbum].self, accountID: accountID, key: "album-similar-picks:\(id)")
            }
            guard generation == request, !Task.isCancelled else { return }
            if albums != nil || picks != nil {
                suggestions = AlbumSuggestion.merged(picks ?? [], library: albums ?? [], excluding: id)
            }
        }
        if let accountID,
            let header = await ResponseCache.shared.load(
                AlbumHeaderSnapshot.self, accountID: accountID, key: "album-header:\(id)")
        {
            guard generation == request, !Task.isCancelled else { return }
            if isFavorite == nil { isFavorite = header.isFavorite }
            if artist == nil { artist = header.artist.map { ArtistSummary(snapshot: $0) } }
        }
        guard generation == request, !Task.isCancelled else { return }
        // Offline the page is what was kept of it, or failing that the album's songs on this iPhone, and the
        // server isn't asked.
        if OfflinePages.isOffline(accountID: accountID) {
            if detail == nil,
                case .saved(let saved) = await SavedPages.page(
                    AlbumDetail.self, accountID: accountID, key: "album:\(id)")
            {
                guard generation == request, !Task.isCancelled else { return }
                detail = saved
            }
            if detail == nil { detail = OnPhoneLibrary.shared.album(id: id, accountID: accountID) }
            hasError = detail == nil
            return
        }
        guard let connection else {
            hasError = true
            return
        }
        let headerState = Task {
            await loadHeaderState(id: id, connection: connection, accountID: accountID, request: request)
        }
        // The artist's other albums sit at the bottom of the page and are a slower query, so the songs show
        // without waiting for them.
        let shelf = Task { try? await connection.musicLibrary.moreFromArtist(ofAlbum: id) }
        let slow = Task { await noteStillWaiting(id: id, request: request) }
        defer {
            headerState.cancel()
            shelf.cancel()
            slow.cancel()
        }
        #if DEBUG
        let requested = ContinuousClock.now
        #endif
        do {
            var loaded: AlbumDetail
            if let accountID, let jellyfin = connection.jellyfin {
                loaded = try await ExternalAlbumPrefetcher.shared.load(
                    .init(id: id, accountID: accountID, connection: jellyfin), usesCache: usesPrefetched)
            } else {
                loaded = try await connection.musicLibrary.album(id: id, includesMoreFromArtist: false)
            }
            #if DEBUG
            PageLog.note("album", id: id, detail == nil ? "songs" : "songs, others shown", since: requested)
            #endif
            try Task.checkCancellation()
            guard generation == request else { return }
            loaded.moreFromArtist = detail?.moreFromArtist ?? []
            if holdsSongs, twins?.isRecognized != true, let shown = shownDetail,
                Self.supports(.albumTwins, connection: connection, capabilities: capabilities)
            {
                heldSongs = AllstarrAlbumTwins.songs(shown.joinedSongs, missingFrom: loaded.tracks)
            }
            if detail != loaded { detail = loaded }
            Self.answeredAlbums.remove(albumKey)
            isLoading = false
            if let more = await shelf.value {
                guard generation == request, !Task.isCancelled else { return }
                loaded.moreFromArtist = more
                if detail != loaded { detail = loaded }
            }
            await ScreenResponseCache.save(loaded, accountID: accountID, key: "album:\(id)")
            // An album with songs on this iPhone also keeps its page where iOS doesn't clear it, for offline.
            if OnPhoneLibrary.shared.index(accountID: accountID).holds(album: loaded.summary) {
                await SavedPages.save(loaded, accountID: accountID, key: "album:\(id)")
            }
        } catch {
            #if DEBUG
            PageLog.note(
                "album", id: id, "failed \((error as NSError).domain) \((error as NSError).code)", since: requested)
            #endif
            guard generation == request, !Task.isCancelled else { return }
            hasError = true
            serviceDidNotAnswer = ServiceFailure.isTheServices(error, itemID: id)
            isLoading = false
            isRefreshingHeader = false
            return
        }
        await headerState.value
    }

    /// After 15 seconds with nothing to show, says the page is still waiting. The request carries on.
    private func noteStillWaiting(id: String, request: UUID) async {
        try? await Task.sleep(for: .seconds(15))
        guard !Task.isCancelled, generation == request, detail == nil, isLoading, !isStillWaiting else { return }
        isStillWaiting = true
        #if DEBUG
        PageLog.note("album", id: id, "still waiting after 15 s")
        #endif
        UIAccessibility.post(
            notification: .announcement, argument: DetailServicesRow.stillWaiting(itemID: id, kind: .album))
    }

    /// Loads "Featured on" and "You may also like" once the album is showing, so they never hold up its songs.
    /// allstarr adds its mixes, synced playlists and picks from the listener's services; without it, its
    /// lookups answer empty without asking the server.
    func loadShelves(
        id: String, connection: MusicAccountConnection?, accountID: UUID?, capabilities: AllstarrCapabilities?
    ) async {
        guard let connection, cacheItemID == id, detail != nil, !hasError, !Task.isCancelled else { return }
        let request = generation
        let library = connection.musicLibrary
        let service = connection.jellyfin.map { AllstarrService(connection: $0, capabilities: capabilities) }
        // With allstarr, Jellyfin's own Similar Items already merge library and service albums with their marks
        // so one request replaces the two.
        let picksFromSimilarItems = Self.supports(.similarAlbums, connection: connection, capabilities: capabilities)
        async let similar: [AlbumSummary]? =
            picksFromSimilarItems || !connection.capabilities.similarAlbums
            ? [] : try? await library.similarAlbums(to: id)
        async let allstarrSimilar: [AllstarrSimilarAlbum]? =
            picksFromSimilarItems
            ? try? await library.similarAlbumPicks(to: id) : []
        // The album's own route: the song route answers only for songs, so an album id there found nothing.
        async let allstarrAppearances = try? service?.albumAppearances(of: id)
        // Finding the album in every playlist takes a while with many large ones. The shelves show what's ready
        // after a moment while the scan carries on (filling the shared index for next time), and late playlists
        // join Featured on when it finishes. With allstarr, its appearances answer in one request: its synced
        // playlists each cost the server dozens of service lookups to read (allstarr), so there's no scan
        // until its playlist kinds let Songbird read only the listener's own Jellyfin playlists.
        let usesAppearances = Self.supports(.albumAppearances, connection: connection, capabilities: capabilities)
        let scan = Task { usesAppearances ? [] : try? await library.playlists(featuringAlbum: id) }
        let appearances = await allstarrAppearances
        let early = await Self.value(of: scan, within: .seconds(2))
        guard generation == request, !Task.isCancelled else { return }
        showFeatured(appearances: appearances, playlists: early)
        if let appearances, Self.supports(.albumAppearances, connection: connection, capabilities: capabilities) {
            await ScreenResponseCache.save(appearances, accountID: accountID, key: "album-appearances:\(id)")
        }
        let albums = await similar
        let picks = await allstarrSimilar
        guard generation == request, !Task.isCancelled else { return }
        if let albums, let picks {
            let suggested = AlbumSuggestion.merged(picks, library: albums, excluding: id)
            if suggestions != suggested { suggestions = suggested }
        } else if suggestions == nil {
            suggestions = AlbumSuggestion.merged(picks ?? [], library: albums ?? [], excluding: id)
        }
        if let albums { await ScreenResponseCache.save(albums, accountID: accountID, key: "album-similar:\(id)") }
        if let picks, Self.supports(.similarAlbums, connection: connection, capabilities: capabilities) {
            await ScreenResponseCache.save(picks, accountID: accountID, key: "album-similar-picks:\(id)")
        }
        let playlists: [PlaylistAppearance]?
        if let early { playlists = early } else { playlists = await scan.value }
        guard generation == request, !Task.isCancelled else { return }
        // Late playlists join even when allstarr's mixes didn't answer.
        if early == nil { showFeatured(appearances: appearances ?? [], playlists: playlists) }
        if let playlists {
            await ScreenResponseCache.save(playlists, accountID: accountID, key: "album-featured-on:\(id)")
        }
    }

    /// A failed or unfinished lookup keeps what was shown; with nothing shown, the shelf shows what did answer.
    private func showFeatured(appearances: [AllstarrAppearance]?, playlists: [PlaylistAppearance]?) {
        if let playlists, let appearances {
            let featured = AlbumFeature.merged(appearances, playlists: playlists)
            if featuredOn != featured {
                withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : SongbirdMotion.large) {
                    featuredOn = featured
                }
            }
        } else if featuredOn == nil {
            featuredOn = AlbumFeature.merged(appearances ?? [], playlists: playlists ?? [])
        }
    }

    /// The task's value if it finishes within `limit`, otherwise nil while the task keeps running.
    private static func value<Value: Sendable>(of task: Task<Value?, Never>, within limit: Duration) async -> Value? {
        let (results, continuation) = AsyncStream<Value?>.makeStream()
        Task { continuation.yield(await task.value) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.yield(nil)
        }
        var iterator = results.makeAsyncIterator()
        let first = await iterator.next() ?? nil
        timer.cancel()
        continuation.finish()
        return first
    }

    /// Loads a mix's songs before it opens, as For you does, so its page never opens empty.
    func openMix(
        _ appearance: AllstarrAppearance, connection: MusicAccountConnection?, capabilities: AllstarrCapabilities?
    ) async throws -> Mix? {
        guard let connection = connection?.jellyfin, mixRequest == nil, !Task.isCancelled else { return nil }
        let request = UUID()
        mixRequest = request
        openingMixID = appearance.id
        defer {
            if mixRequest == request {
                mixRequest = nil
                openingMixID = nil
            }
        }
        let tracks = try await AllstarrService(connection: connection, capabilities: capabilities).mixItems(
            mixId: appearance.id)
        try Task.checkCancellation()
        guard mixRequest == request else { return nil }
        guard !tracks.isEmpty else { throw ForYouMixError.empty }
        var seen = Set<URL>()
        let covers =
            appearance.coverURL.map { [$0] }
            ?? Array(tracks.compactMap(\.artworkURL).filter { seen.insert($0).inserted }.prefix(4))
        return Mix(
            id: appearance.id, title: appearance.title, reason: appearance.subtitle ?? "", tracks: tracks,
            coverURLs: covers)
    }

    private static func supports(
        _ feature: AllstarrCapabilities.Feature, connection: MusicAccountConnection?,
        capabilities: AllstarrCapabilities?
    ) -> Bool {
        AllstarrPresentation.supports(feature, isAllstarr: connection?.isAllstarr == true, capabilities: capabilities)
    }

    /// With no server to ask (none found yet, Offline mode, a dead spot) the heart is kept on the phone, shown, and
    /// sent when the server answers again (`KeptLibraryWrites`).
    /// The change is shared with the menus of this album's tiles, and false says that the server turned it down.
    func toggleFavorite(id: String, connection: MusicAccountConnection?, facts: ItemFactsStore?) async -> Bool {
        guard let previous = isFavorite, !isSavingFavorite, !isRefreshingHeader else { return true }
        let request = generation
        let accountID = cacheAccountID
        isFavorite = !previous
        facts?.setFavorite(!previous, for: id)
        isSavingFavorite = true
        defer {
            if generation == request { isSavingFavorite = false }
        }
        do {
            guard let connection else { throw URLError(.notConnectedToInternet) }
            try await connection.musicLibrary.setFavorite(!previous, itemId: id, kind: .album)
            if let accountID { await KeptLibraryWrites.shared.forget(.album, itemId: id, accountId: accountID) }
            guard generation == request, !Task.isCancelled else { return true }
            await saveHeader(id: id, accountID: accountID)
        } catch  where KeptLibraryWrites.isUnreachable(error) && accountID != nil {
            if let accountID {
                await KeptLibraryWrites.shared.keep(.album, itemId: id, isOn: !previous, accountId: accountID)
            }
            guard generation == request else { return true }
            await saveHeader(id: id, accountID: accountID)
        } catch {
            guard accountID == cacheAccountID else { return true }
            facts?.setFavorite(previous, for: id)
            guard generation == request else { return true }
            isFavorite = previous
            return false
        }
        return true
    }

    private func loadHeaderState(id: String, connection: MusicAccountConnection, accountID: UUID?, request: UUID) async
    {
        defer { if generation == request { isRefreshingHeader = false } }
        do {
            // AlbumDetail omits the album's own favorite state and artist identity.
            let item = try await connection.musicLibrary.item(id: id, kind: .album)
            try Task.checkCancellation()
            guard generation == request else { return }
            isFavorite = item.isFavorite
            artist = item.albumArtist
            await saveHeader(id: id, accountID: accountID)
        } catch {
            // Keep saving and artist navigation unavailable until their server state is known.
        }
    }

    private func saveHeader(id: String, accountID: UUID?) async {
        guard let accountID else { return }
        let header = AlbumHeaderSnapshot(isFavorite: isFavorite, artist: artist?.snapshot)
        try? await ResponseCache.shared.save(header, accountID: accountID, key: "album-header:\(id)")
    }
}
