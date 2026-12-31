import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

struct HomeView: View {
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(BrowseRouter.self) private var router
    @Environment(ItemFactsStore.self) private var itemFacts: ItemFactsStore?
    @Environment(LibraryPlaybackCoordinator.self) private var playbackCoordinator
    @State private var model: HomeModel
    @State private var actionError: HomeActionError?
    @State private var downloads = DownloadManager.shared
    @State private var arrangements = HomeArrangements.shared
    @State private var starter = HomePlayNowStarter()
    @State private var isEditing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: HomeModel = HomeModel()) {
        _model = State(initialValue: model)
    }

    var body: some View {
        let connection = accounts.currentMusicConnection
        let source = currentSource
        let isCurrentSource =
            model.source == source || (model.source != nil && model.source?.accountID == source.accountID)
        // Offline mode, or a server that doesn't answer: Home stays this page, drawn from what it last saved, and
        // only what is on the phone is in full color and plays.
        let isOffline = OfflinePages.isOffline(accounts: accounts, downloads: downloads)
        let onPhone = isOffline ? OnPhoneLibrary.shared.index(accountID: source.accountID) : nil
        let available = source.visibleSections
        let order = arrangements.arrangement(for: source.accountID).shown(of: available)

        TimelineView(.periodic(from: .now, by: 60)) { context in
            HomeContent(
                feed: isCurrentSource ? model.feed : nil,
                isLoading: !isCurrentSource || model.isLoading,
                hasError: isCurrentSource && model.hasError,
                now: context.date,
                refresh: {
                    guard source == currentSource, model.source == source else { return }
                    // Offline, a pull looks for the server again; Home loads by itself once it answers.
                    if isOffline {
                        await OfflinePages.lookForServer(accounts: accounts, downloads: downloads)
                    } else {
                        await model.refresh()
                    }
                },
                playSong: { song in
                    guard source == currentSource, model.source == source else {
                        actionError = .song(song.track.title)
                        return
                    }
                    player.play([song.track])
                },
                storedMixes: isCurrentSource ? model.storedMixes : nil,
                releases: isCurrentSource ? model.releases : [],
                followedArtistCount: isCurrentSource ? model.followedArtistCount : 0,
                loadingMixID: isCurrentSource ? model.loadingMixID : nil,
                openStoredMix: { mix in
                    guard source == currentSource, model.source == source else { return }
                    Task {
                        do {
                            if let result = try await model.openMix(mix), source == currentSource {
                                router.show(result)
                            }
                        } catch {
                            guard source == currentSource, !(error is CancellationError) else { return }
                            actionError = .mix
                        }
                    }
                },
                playStoredMix: { mix in
                    guard source == currentSource, model.source == source else { return }
                    // Taken before the mix loads, so something else started meanwhile stays.
                    let requestToken = player.beginPlaybackRequest()
                    Task {
                        do {
                            if let result = try await model.openMix(mix, forPlaying: true), source == currentSource,
                                player.playbackRequestToken == requestToken
                            {
                                let tracks = onPhone?.playable(result.tracks) ?? result.tracks
                                guard !tracks.isEmpty else {
                                    // A play button that did nothing read as a missed tap.
                                    actionError = .nothingToPlay(isOffline: onPhone != nil)
                                    return
                                }
                                player.play(
                                    tracks, context: QueueContext(kind: .mix, id: result.id, title: result.title),
                                    requestToken: requestToken)
                            }
                        } catch {
                            guard source == currentSource, player.playbackRequestToken == requestToken,
                                !(error is CancellationError)
                            else { return }
                            actionError = .mix
                        }
                    }
                },
                openReleases: {
                    guard source == currentSource, model.source == source else { return }
                    router.show(AllstarrReleasesDestination(source: source, releases: model.releases))
                },
                playNow: isCurrentSource ? playNowCards(source: source, onPhone: onPhone, now: context.date) : [],
                startCard: { card in
                    guard source == currentSource, model.source == source else { return }
                    starter.play(card, accounts: accounts, player: player, coordinator: playbackCoordinator) {
                        actionError = .songs(card.context.title)
                    }
                },
                failedSections: model.source == source ? model.failedSections : [],
                loadingSections: isCurrentSource ? model.loadingSections : available,
                order: order,
                hidesSections: order.count < available.count,
                emptySections: isCurrentSource && isOffline ? model.emptySections : [],
                savedMixSongs: isCurrentSource && isOffline ? model.savedMixSongs : [:],
                edit: { isEditing = true }
            )
            .environment(\.onPhoneIndex, onPhone)
            .environment(starter)
        }
        .task(id: HomeLoad(source: source, isOffline: isOffline)) {
            await AccountResponseCache.shared.use(accounts)
            await SavedPages.use(accounts)
            guard !Task.isCancelled else { return }
            if case .mix? = actionError { actionError = nil }
            await model.load(
                musicConnection: connection, source: source, capabilities: accounts.currentCapabilities,
                isOffline: isOffline
            )
            #if DEBUG
            if !Task.isCancelled { UITestRouteSession.shared.loaded("home") }
            #endif
        }
        .onChange(of: itemFacts?.libraryRevision) { old, new in
            Task {
                guard model.source == currentSource else { return }
                if old?.news == new?.news {
                    await model.refreshAfterMissedEvents()
                } else {
                    await model.refreshAfterCurrentRequest()
                }
            }
        }
        // A picture changed on the server, or an album that had none got one: Home's tiles for it were loaded with
        // the old one or without, so Home loads again, once for however many changed together.
        .task(id: ArtworkPipeline.shared.coverReplacements) {
            guard ArtworkPipeline.shared.coverReplacements > 0 else { return }
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            guard model.source == currentSource else { return }
            await model.refreshAfterCurrentRequest()
        }
        .modifier(
            PlayedAWhile { track in
                guard model.source == currentSource else { return }
                withAnimation(reduceMotion ? nil : SongbirdMotion.list) { model.notePlayed(track) }
            }
        )
        .sheet(isPresented: $isEditing) {
            HomeEditorSheet(available: available, accountID: source.accountID)
        }
        .alert(
            actionError?.title ?? String(localized: "Couldn't open mix"),
            isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { actionError = nil }
                .accessibilityLabel(actionError?.dismissLabel ?? String(localized: "Dismiss message"))
        } message: {
            Text(actionError?.message ?? "")
        }
    }

    private func playNowCards(source: HomeSourceID, onPhone: OnPhoneIndex?, now: Date) -> [HomePlayNowCard] {
        let mixes = source.makesOwnMixes ? model.feed?.madeForYou ?? [] : []
        let albums = model.feed?.albums ?? HomeAlbums()
        guard let onPhone else {
            return HomePlayNowCard.cards(mixes: mixes, playNow: model.playNow, albums: albums, now: now)
        }
        return HomePlayNowCard.cardsOnPhone(
            mixes: mixes, playNow: model.playNow, albums: albums, favorites: model.savedFavorites,
            tracks: OnPhoneLibrary.shared.tracks(accountID: source.accountID),
            listed: OnPhoneLibrary.shared.listedTracks(accountID: source.accountID), index: onPhone)
    }

    private var currentSource: HomeSourceID {
        HomeSourceID(
            accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection,
            capabilities: accounts.currentCapabilities, musicCapabilities: accounts.currentMusicCapabilities
        )
    }
}

/// Servers list a play once it has run for about half a minute; Home shows it then, without a reload. A song that
/// only stands ready, as after a launch, hasn't been played. Apart from Home's own body, which pausing would redraw.
private struct PlayedAWhile: ViewModifier {
    let note: @MainActor (PlayableTrack) -> Void
    @Environment(PlayerController.self) private var player

    private struct Playing: Hashable {
        let trackID: String?
        let isPlaying: Bool
    }

    func body(content: Content) -> some View {
        content.task(id: Playing(trackID: player.currentTrack?.id, isPlaying: player.isPlaying)) {
            guard player.isPlaying, let track = player.currentTrack else { return }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard player.isPlaying, player.currentTrack?.id == track.id else { return }
            note(track)
        }
    }
}

/// What Home loads for: its source, and whether the server may be asked. A change of either loads again.
private struct HomeLoad: Hashable {
    let source: HomeSourceID
    let isOffline: Bool
}

private enum HomeActionError {
    case mix
    case song(String)
    /// The music of a Play now card, by its queue's name.
    case songs(String)
    case nothingToPlay(isOffline: Bool)

    var title: String {
        switch self {
        case .mix: String(localized: "Couldn't open mix")
        case .song(let title): String(localized: "Couldn't play \(MediaTitleFormatting.song(title))")
        case .songs(let name): String(localized: "Couldn't play \(name)")
        case .nothingToPlay: String(localized: "Couldn't play mix")
        }
    }

    var message: String {
        switch self {
        case .mix: String(localized: "Try opening this mix again.")
        case .song, .songs: String(localized: "Try again.")
        case .nothingToPlay(isOffline: true): String(localized: "None of its songs are downloaded.")
        case .nothingToPlay: String(localized: "There aren't any songs in this mix yet. Try again later.")
        }
    }

    var dismissLabel: String {
        switch self {
        case .mix: String(localized: "Dismiss mix message")
        case .song, .songs, .nothingToPlay: String(localized: "Dismiss playback message")
        }
    }
}

struct HomeContent: View {
    let feed: HomeFeed?
    let isLoading: Bool
    let hasError: Bool
    let now: Date
    let refresh: @MainActor @Sendable () async -> Void
    let playSong: @MainActor (LibraryTrack) -> Void
    var showsSongContextMenus = true
    var storedMixes: [HomeStoredMix]?
    var releases: [AllstarrRelease] = []
    var followedArtistCount = 0
    var loadingMixID: String?
    var openStoredMix: @MainActor (HomeStoredMix) -> Void = { _ in }
    var playStoredMix: @MainActor (HomeStoredMix) -> Void = { _ in }
    var openReleases: @MainActor () -> Void = {}
    var playNow: [HomePlayNowCard] = []
    var startCard: @MainActor (HomePlayNowCard) -> Void = { _ in }
    var failedSections: [HomeLoadingSection] = []
    var loadingSections: Set<HomeLoadingSection> = []
    /// The sections Home shows, from the top.
    var order = HomeLoadingSection.allCases
    /// The listener took some of them away.
    var hidesSections = false
    /// Offline, the sections nothing was saved for: drawn in their own shape, empty.
    var emptySections: Set<HomeLoadingSection> = []
    /// Offline, each opened Made for you mix's songs, which say whether it has anything on the phone.
    var savedMixSongs: [String: [String]] = [:]
    var edit: @MainActor () -> Void = {}
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.pageMargin) private var pageMargin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onPhoneIndex) private var onPhone
    @Environment(ItemFactsStore.self) private var itemFacts: ItemFactsStore?
    /// What is in view between the bars, which a message in place of the sections fills.
    @State private var pageHeight: CGFloat = 0

    var body: some View {
        let shownFeed = feed ?? HomeFeed(madeForYou: [], jumpBackIn: [], recentlyPlayed: [])
        let loading = loadingSections.intersection(order)
        // The row's own cards say what is on the phone, so it never stands there empty.
        let empty = emptySections.intersection(order).subtracting([.playNow])
        // While New releases is still loading it counts as showing: a Just Dropped card that left when the
        // releases arrived would move the row under the listener's thumb.
        let showsNewReleases = order.contains(.releases) && (!releases.isEmpty || loading.contains(.releases))
        let mixes = storedMixes.map { mixes in
            MixPresentation.madeForYou(
                mixes.filter { HomeFormatting.showsStoredMix($0.summary) }, showsNewReleases: showsNewReleases
            ) { $0.summary }
        }
        let hasContent = order.contains {
            HomeSections.hasContent($0, feed: shownFeed, storedMixes: mixes, releases: releases, playNow: playNow)
        }
        let hasSections = hasContent || !loading.isEmpty || !empty.isEmpty
        let failed = failedSections.filter(isShown)
        ScrollView {
            VStack(alignment: .leading, spacing: usesTabletLayout ? 22 : 24) {
                if hasSections {
                    HomeSections(
                        feed: shownFeed,
                        now: now,
                        order: order,
                        playSong: playSong,
                        showsSongContextMenus: showsSongContextMenus,
                        storedMixes: mixes,
                        releases: releases,
                        followedArtistCount: followedArtistCount,
                        loadingMixID: loadingMixID,
                        openStoredMix: openStoredMix,
                        playStoredMix: playStoredMix,
                        openReleases: openReleases,
                        playNow: playNow,
                        startCard: startCard,
                        loadingSections: loading,
                        emptySections: empty,
                        savedMixSongs: savedMixSongs
                    )
                } else if hasError {
                    errorState
                        .frame(maxWidth: .infinity, minHeight: max(0, pageHeight - 100))
                        .transition(.opacity)
                } else if failed.isEmpty, !hidesSections {
                    // Where the server lists its newest albums, none of them means there is nothing to play yet.
                    HomeEmptyMessage(listsNoAlbums: order.contains(.recentlyAdded))
                        .frame(maxWidth: .infinity, minHeight: max(0, pageHeight - 100))
                        .transition(.opacity)
                }
                if !isLoading, hasContent || !hasError {
                    ForEach(failed, id: \.self) { section in
                        sectionError(section)
                            .padding(.horizontal, pageMargin)
                            .transition(.opacity)
                    }
                }
                if hasSections || hidesSections { editButton }
            }
            // Error and empty states fade in and out instead of replacing the sections at once.
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: hasError)
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: failedSections)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .phoneLandscapeReadingWidth()
        }
        .modifier(RootTabTitle(title: "Home"))
        #if DEBUG
        .modifier(DebugHomeScrolled(isLoading: isLoading))
        #endif
        // Not in a reader around the page: that built the whole page again for each width it has while the sidebar moves.
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            pageHeight = $0
        }
        .refreshesItself { await refresh() }
        .background(alignment: .top) { HomeGround(coverURL: onPhone == nil ? groundCover : nil) }
        .navigationTitle("Home")
        .hiddenNavigationTitle()
        .toolbar(.visible, for: .navigationBar)
        .tint(SongbirdColor.accent)
        .onChange(of: feed?.recentlyPlayed.map(\.song.id), initial: true) { prefetchFacts() }
        .onChange(of: itemFacts?.generation) { prefetchFacts() }
        // Back from offline, the rows ask for the facts they did without.
        .onChange(of: onPhone == nil) { prefetchFacts() }
    }

    private func prefetchFacts() {
        // Drawn from saved data, the rows do without their facts: nothing is asked of the server.
        guard onPhone == nil else { return }
        itemFacts?.prefetch(feed?.recentlyPlayed.map(\.song.id) ?? [])
    }

    private var errorState: some View {
        PageLoadError(
            title: String(localized: "Couldn't load Home"),
            spokenRetryLabel: String(localized: "Try loading Home again"), retry: refresh
        )
        .frame(maxWidth: .infinity)
    }

    /// The two rows of albums fail together and are named together (`HomeModel.failedSections`).
    private func isShown(_ section: HomeLoadingSection) -> Bool {
        order.contains(section) || section == .recentlyAdded && order.contains(.mostPlayed)
    }

    private var editButton: some View {
        Button("Edit Home", action: edit)
            .font(.subheadline)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44)
    }

    /// The cover of what was played last, or the first one there is.
    private var groundCover: URL? {
        if let last = feed?.recentlyPlayed.first { return last.song.track.artworkURL }
        // It would only be there until the last song's.
        guard !loadingSections.contains(.recentlyPlayed) else { return nil }
        return feed?.jumpBackIn.lazy.compactMap(\.artworkURL).first
            ?? storedMixes?.lazy.compactMap(\.coverURLs.first).first
            ?? feed?.albums.recentlyAdded.lazy.compactMap(\.artworkURL).first
    }

    private func sectionError(_ section: HomeLoadingSection) -> some View {
        let name =
            section == .recentlyAdded
            ? String(localized: "Albums", comment: "Home section that could not be loaded.") : section.title
        return VStack(alignment: .leading, spacing: 0) {
            Text("Couldn't load \(name)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                Task { await refresh() }
            } label: {
                Text("Try Again")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Try loading \(name) again")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Home's own background, which the offline notice above it shares.
    static var pageBackground: Color {
        Color(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 11 / 255, green: 11 / 255, blue: 13 / 255, alpha: 1)
                    : .systemBackground
            })
    }
}

/// Home's background: at the top a cover's colors, very soft, and the page's own under them. They stay where they are
/// while the page scrolls over them.
private struct HomeGround: View {
    let coverURL: URL?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape

    var body: some View {
        ZStack(alignment: .top) {
            HomeContent.pageBackground
            if contrast != .increased {
                CoverGroundView(url: coverURL, ground: .page(isDark: colorScheme == .dark))
                    .frame(maxWidth: .infinity)
                    .frame(height: isPhoneLandscape ? 200 : 330)
            }
        }
        .ignoresSafeArea()
    }
}

#if DEBUG
/// The route `home-scrolled`: Home at its end. Only there is the page given a position to hold. A page that is given one
/// goes back to it when its layout changes, where one that isn't stays where it was scrolled to.
private struct DebugHomeScrolled: ViewModifier {
    let isLoading: Bool
    @State private var position = ScrollPosition(edge: .top)

    func body(content: Content) -> some View {
        if UITestSupport.route?.name == "home-scrolled" {
            content
                .scrollPosition($position)
                .onChange(of: isLoading, initial: true) {
                    guard !isLoading else { return }
                    position.scrollTo(edge: .bottom)
                    UITestRouteSession.shared.loaded("home-scrolled")
                }
        } else {
            content
        }
    }
}
#endif

/// Home with nothing to show: nothing was played yet, or there is no music on the server that could be.
private struct HomeEmptyMessage: View {
    /// The server lists its newest albums on Home, and there are none.
    let listsNoAlbums: Bool
    @Environment(AccountManager.self) private var accounts: AccountManager?
    /// Asked for on servers without such a list, where an empty Home doesn't say which of the two it is.
    @State private var countsNoSongs = false

    var body: some View {
        let hasNoMusic = listsNoAlbums || countsNoSongs
        ContentUnavailableView {
            Label(hasNoMusic ? "No music yet" : "Play something and it'll show up here", systemImage: "music.note")
        } description: {
            if hasNoMusic { Text("Add music to your server and it'll show up here.") }
        }
        .task(id: accounts?.currentAccountId) {
            countsNoSongs = false
            guard !listsNoAlbums, let library = accounts?.currentMusicConnection?.musicLibrary else { return }
            let counts = try? await library.libraryCounts()
            guard !Task.isCancelled else { return }
            countsNoSongs = counts?.songs == 0
        }
    }
}
