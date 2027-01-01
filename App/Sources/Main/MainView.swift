import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// The tab structure: Home · Library · Search always; For You only with allstarr.
struct MainView: View {
    let home: HomeModel
    let library: LibraryLandingModel
    let forYou: ForYouModel
    private let launchSupportsForYou: Bool
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @Environment(\.scenePhase) private var scenePhase
    @Environment(PinnedPlaylists.self) private var pins
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isWideTabletWindow) private var usesTabletLayout
    @Namespace private var nowPlayingNamespace
    @State private var showsNowPlaying = false
    /// The page the player opens on when a button asked for one.
    @State private var nowPlayingMode: NowPlayingMode?
    @State private var showsYou = false
    @State private var approvesDevice = false
    @State private var homeRouter = BrowseRouter()
    @State private var libraryRouter = BrowseRouter()
    @State private var searchRouter = BrowseRouter()
    @State private var forYouRouter = BrowseRouter()
    @State private var selectedDestination = MainDestination.tab(.home)
    @State private var compactLibraryRoot = MainDestination.section(.playlists)
    @State private var itemFacts = ItemFactsStore()
    @State private var lyricsPrefetcher = LyricsPrefetcher()
    @State private var lyricsLoader = NowPlayingLyricsLoader()
    @State private var subsonicLyricsLoader = SubsonicLyricsLoader()
    @State private var playbackCoordinator = LibraryPlaybackCoordinator()
    @State private var pagesUnderPlayer = PagesUnderPlayer()
    @State private var pageRoom = PageRoom()
    @State private var sidebarEdge = SidebarEdge()
    @State private var asksForNewPlaylist = false
    @State private var isCreatingPlaylist = false
    @State private var playbackError: String?
    @State private var usesLiveCapabilities = false
    #if DEBUG
    @State private var debugSongDetails: LibraryTrack?
    @State private var debugShowsDriving = false
    #endif

    init(
        home: HomeModel = HomeModel(), library: LibraryLandingModel = LibraryLandingModel(),
        forYou: ForYouModel = ForYouModel(), supportsForYou: Bool = false
    ) {
        self.home = home
        self.library = library
        self.forYou = forYou
        launchSupportsForYou = supportsForYou
    }

    private var isPadDevice: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        let _ = DebugBodyCount.tick("MainView")
        #if DEBUG
        // With `-SongbirdDebugPlayerChanges`: what made the root of the app redraw, beside the player's own lines.
        let _ = NowPlayingDebugChanges.isOn ? DebugHitchProbe.note("main body") : ()
        let _ = NowPlayingDebugChanges.isOn ? Self._printChanges() : ()
        #endif
        tabsWithPlayer
            .modifier(KeptTabsUnderPlayer(pages: pagesUnderPlayer))
            .widgetDeepLinks(
                home: homeRouter, library: libraryRouter, search: searchRouter,
                selectedTab: selectedTab, showsNowPlaying: $showsNowPlaying, showsYou: $showsYou
            )
            // Inside `.environment(itemFacts)`, so they see the song facts: outside it they read none, so the lock
            // screen's love button always thought the song wasn't loved and Up next's facts never prefetched.
            .modifier(RemoteLoveSync())
            .modifier(QueueFactsPrefetch())
            .modifier(QueueArtworkPrefetch())
            .environment(pins)
            .environment(itemFacts)
            .environment(lyricsPrefetcher)
            .environment(lyricsLoader)
            .environment(subsonicLyricsLoader)
            .environment(playbackCoordinator)
            // Its own modifier, so only it reads the lyrics, their request and the lyrics clock.
            .modifier(
                PlayingLyricsLoading(
                    itemFacts: itemFacts, lyricsPrefetcher: lyricsPrefetcher, lyricsLoader: lyricsLoader,
                    subsonicLyricsLoader: subsonicLyricsLoader
                )
            )
            .onAppear {
                // The Watch, the Lock Screen and the car read the same lyrics, for the playing song only.
                PlayingLyrics.current?.share(
                    lyrics: lyricsLoader, subsonicLyrics: subsonicLyricsLoader, facts: itemFacts)
                WatchBridge.current?.share(facts: itemFacts)
            }
            .task {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                usesLiveCapabilities = true
            }
            .modifier(LyricsPrefetchSync(itemFacts: itemFacts, prefetcher: lyricsPrefetcher))
            .modifier(LrclibPrefetchSync(lyricsPrefetcher: lyricsPrefetcher))
            .modifier(KeptWritesSync(itemFacts: itemFacts))
            // Its own view, so only it reads the added songs' library ids.
            .background {
                LibraryCopySwap(itemFacts: itemFacts, player: player, showSearch: showSearch)
            }
            .onAppear { SongbirdIntentRuntime.shared.itemFacts = itemFacts }
            .onChange(
                of: ItemFactsConnectionID(
                    accountId: accounts.currentAccountId,
                    connection: accounts.currentConnection,
                    capabilities: accounts.currentCapabilities
                ), initial: true
            ) {
                itemFacts.use(
                    accountId: accounts.currentAccountId,
                    connection: accounts.currentConnection,
                    capabilities: accounts.currentCapabilities
                )
                itemFacts.setActive(scenePhase == .active)
                prepareNowPlayingBatch(player: player, accounts: accounts)
            }
            .onChange(of: scenePhase, initial: true) {
                itemFacts.setActive(scenePhase == .active)
            }
            .modifier(CurrentItemFactsSync(itemFacts: itemFacts))
            .task(id: accounts.currentAccountId) {
                pins.use(accounts)
                await PlaylistPinStore.sharingRefreshes { await pins.refresh() }
            }
            .onChange(of: usesTabletLayout) {
                if !usesTabletLayout {
                    switch selectedDestination {
                    case .section(let section):
                        compactLibraryRoot = selectedDestination
                        libraryRouter.path.insert(AnyHashable(LibraryChipPage(selection: section)), at: 0)
                        selectedDestination = .tab(.library)
                    case .list(let page):
                        compactLibraryRoot = selectedDestination
                        libraryRouter.path.insert(AnyHashable(page), at: 0)
                        selectedDestination = .tab(.library)
                    case .pin(let id):
                        compactLibraryRoot = selectedDestination
                        if let pin = pins.sidebarPins.first(where: { $0.id == id }) {
                            libraryRouter.path.insert(pin.page, at: 0)
                        }
                        selectedDestination = .tab(.library)
                    case .tab: break
                    }
                } else if selectedDestination == .tab(.library) {
                    // The compact stack includes the sidebar root before its detail pages.
                    if let page = libraryRouter.path.first?.base as? LibraryChipPage {
                        compactLibraryRoot = .section(page.selection)
                        libraryRouter.path.removeFirst()
                    } else if let page = libraryRouter.path.first?.base as? LibraryListPage {
                        compactLibraryRoot = .list(page)
                        libraryRouter.path.removeFirst()
                    } else if case .pin(let id) = compactLibraryRoot, let page = libraryRouter.path.first,
                        PlaylistPin.id(ofPage: page) == id
                    {
                        libraryRouter.path.removeFirst()
                    }
                    if case .pin(let id) = compactLibraryRoot, !pins.isPinned(id) {
                        selectedDestination = .section(.playlists)
                    } else {
                        selectedDestination = compactLibraryRoot
                    }
                }
            }
            .onChange(of: pins.sidebarPins.map(\.id)) {
                if case .pin(let id) = selectedDestination, !pins.isPinned(id) {
                    libraryRouter.path = []
                    selectedDestination = .section(.playlists)
                }
            }
            .onChange(of: player.lastError) {
                // A skip is told by the notice pill; the alert is for playback that stopped.
                guard !showsNowPlaying, let error = player.lastError,
                    !(player.playbackFailure?.skipped == true && player.playbackFailure?.message == error)
                else { return }
                playbackError = error
            }
            .onChange(of: showsForYou) {
                if !showsForYou, selectedDestination == .tab(.forYou) { selectedDestination = .tab(.home) }
            }
            .onChange(of: player.playbackFailure) {
                guard !showsNowPlaying, let failure = player.playbackFailure, !failure.skipped else { return }
                playbackError = failure.message
            }
            .tabBarMinimizeBehavior(player.hasCurrentTrack ? .onScrollDown : .never)
            .sheet(isPresented: $showsYou) {
                // Outside `.environment(itemFacts)` above, so it's passed in; Library requests reads it.
                YouSheet()
                    .environment(itemFacts)
            }
            .modifier(PinPrompts(pins: pins))
            .additionNotice(itemFacts.additionUpdates, playback: player.playbackNotice)
            .modifier(
                NowPlayingPresenceEffects(
                    isPresented: $showsNowPlaying, otherwiseBlocksPrompt: showsYou || playbackError != nil
                ) { presented in
                    NowPlayingClosing.hasBegun = !presented
                    NowPlayingPresence.shared.coversPages = presented
                    if presented {
                        playbackError = nil
                    } else {
                        nowPlayingMode = nil
                        pagesUnderPlayer.reveal()
                    }
                }
            )
            .alert(
                playbackErrorTitle,
                isPresented: Binding(
                    get: { playbackError != nil },
                    set: { if !$0 { playbackError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { playbackError = nil }
            } message: {
                Text(radioFailure?.message ?? playbackError ?? "")
            }
            .modifier(DownloadFailureAlert())
            .modifier(AccountIssuePrompt(isBlocked: showsYou || showsNowPlaying || playbackError != nil))
            .fullScreenCover(isPresented: $showsNowPlaying) { nowPlayingCover }
            .environment(\.usesTabletLayout, usesTabletLayout)
            .environment(\.isPadDevice, isPadDevice)
            #if DEBUG
        // `-SongbirdDebugTabs`: switches from Home to Search and back four times, to time building Search the first
        // time against switching to it once it exists. Needs no song and no server.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTabs") else { return }
            func pause(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }
            DebugHitchProbe.startIfRequested()
            await pause(4)
            for round in 1...4 {
                DebugHitchProbe.mark("search \(round)")
                selectedDestination = .tab(.search)
                await pause(1.5)
                DebugHitchProbe.mark("home \(round)")
                selectedDestination = .tab(.home)
                await pause(1.5)
            }
            DebugHitchProbe.mark("done")
        }
        // `-SongbirdDebugOpenLyrics`: resumes the restored song and opens it in lyrics, for hands-free device traces.
        // `-SongbirdDebugTour`: Now Playing's own tour (see NowPlayingView), then closing it and opening a
        // playlist and an album, for hands-free device traces.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTour") else { return }
            func pause(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }
            for _ in 0..<40 where player.currentTrack == nil { await pause(0.25) }
            // Now Playing's part needs only the restored song, so it also runs while the server isn't answering.
            guard player.currentTrack != nil else { return }
            DebugHitchProbe.startIfRequested()
            player.resume()
            // `-SongbirdDebugOpenClose`: only opens and closes Now Playing, eight times, to time building it.
            if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugOpenClose") {
                // Long enough for the player's parts to be built ahead, as they are when someone opens it.
                await pause(5)
                for _ in 0..<8 {
                    DebugHitchProbe.mark("open")
                    showsNowPlaying = true
                    await pause(1.4)
                    DebugHitchProbe.mark("close")
                    showsNowPlaying = false
                    await pause(1.4)
                }
                DebugHitchProbe.mark("done")
                return
            }
            DebugHitchProbe.mark("opening Now Playing")
            showsNowPlaying = true
            // `-SongbirdDebugTurns`: Now Playing's turns are timed with nothing else going on.
            guard !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTurns") else { return }
            // The stress variant: Now Playing's own part (about 52 s), then the app around it.
            if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStress") {
                await pause(54)
                DebugHitchProbe.mark("closing Now Playing")
                showsNowPlaying = false
                await pause(1.5)
                DebugHitchProbe.mark("Now Playing open and close")
                for _ in 0..<4 {
                    showsNowPlaying = true
                    await pause(0.9)
                    showsNowPlaying = false
                    await pause(0.9)
                }
                DebugHitchProbe.mark("tab switches")
                for tab in [BrowseTab.library, .search, .home, .library, .home, .search, .home] {
                    selectedDestination = .tab(tab)
                    await pause(0.5)
                }
                guard let connection = accounts.currentMusicConnection else {
                    DebugHitchProbe.mark("stress done (offline: no pages)")
                    return
                }
                let library = connection.musicLibrary
                selectedDestination = .tab(.library)
                await pause(1)
                DebugHitchProbe.mark("opening playlists")
                for playlist in ((try? await library.playlists()) ?? []).prefix(3) {
                    libraryRouter.show(playlist)
                    await pause(1.6)
                    libraryRouter.path = []
                    await pause(0.8)
                }
                DebugHitchProbe.mark("opening albums")
                for album in (try? await library.albums(startIndex: 0, limit: 3).albums) ?? [] {
                    libraryRouter.show(album)
                    await pause(1.6)
                    libraryRouter.path = []
                    await pause(0.8)
                }
                DebugHitchProbe.mark("opening artists")
                for artist in (try? await library.artists(startIndex: 0, limit: 2).artists) ?? [] {
                    libraryRouter.show(artist)
                    await pause(1.6)
                    libraryRouter.path = []
                    await pause(0.8)
                }
                DebugHitchProbe.mark("Songs list")
                libraryRouter.show(LibraryChipPage(selection: .songs))
                await pause(2.5)
                libraryRouter.path = []
                await pause(1)
                selectedDestination = .tab(.home)
                await pause(1.5)
                DebugHitchProbe.mark("stress done")
                return
            }
            // The mode-cycle variant runs 18 switches and 16 rapid toggles (about 37 s) and ends there.
            if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugModeCycle") {
                await pause(40)
                DebugHitchProbe.mark("done")
                return
            }
            await pause(36)
            DebugHitchProbe.mark("closing Now Playing")
            showsNowPlaying = false
            await pause(2)
            guard let connection = accounts.currentMusicConnection else {
                DebugHitchProbe.mark("done (offline: no pages)")
                return
            }
            let library = connection.musicLibrary
            DebugHitchProbe.mark("Library tab")
            selectedDestination = .tab(.library)
            await pause(2)
            if let playlist = try? await library.playlists().first {
                DebugHitchProbe.mark("opening a playlist")
                libraryRouter.show(playlist)
                await pause(4)
                DebugHitchProbe.mark("closing the playlist")
                libraryRouter.path = []
                await pause(2)
            }
            if let album = try? await library.albums(startIndex: 0, limit: 1).albums.first {
                DebugHitchProbe.mark("opening an album")
                libraryRouter.show(album)
                await pause(4)
                DebugHitchProbe.mark("closing the album")
                libraryRouter.path = []
                await pause(2)
            }
            DebugHitchProbe.mark("Search tab")
            selectedDestination = .tab(.search)
            await pause(2)
            DebugHitchProbe.mark("For You tab")
            selectedDestination = .tab(.forYou)
            await pause(3)
            DebugHitchProbe.mark("Home tab")
            selectedDestination = .tab(.home)
            await pause(3)
            DebugHitchProbe.mark("tour done")
        }
        .task {
            // `-SongbirdDebugHeartAfter <seconds>`: that long after launch the playing song is hearted as its star
            // does, or unhearted with `-SongbirdDebugHeartOff`. For hearts made with no server.
            let arguments = ProcessInfo.processInfo.arguments
            guard let flag = arguments.firstIndex(of: "-SongbirdDebugHeartAfter"), arguments.indices.contains(flag + 1),
                let seconds = TimeInterval(arguments[flag + 1])
            else { return }
            try? await Task.sleep(for: .seconds(seconds))
            guard let track = player.currentTrack, let accountId = accounts.currentAccountId else {
                DebugProbeLine.write("HEARTPROBE nothing is playing")
                return
            }
            let favorite = !arguments.contains("-SongbirdDebugHeartOff")
            let source = LibrarySourceID(accountID: accountId, musicConnection: accounts.currentMusicConnection)
            do {
                try await SongFavorites.setFavorite(
                    favorite, for: track, source: source, accounts: accounts, factsStore: itemFacts
                )
                let kept = await KeptLibraryWrites.shared.kept(.song, itemId: track.id, accountId: accountId)
                DebugProbeLine.write(
                    "HEARTPROBE \(track.id) heart \(favorite): shown \(itemFacts.isFavorite(for: track.id) == favorite), \(kept == nil ? "sent to the server" : "kept for later")"
                )
            } catch {
                DebugProbeLine.write("HEARTPROBE failed: \(error)")
            }
        }
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugOpenLyrics") else { return }
            for _ in 0..<40 where player.currentTrack == nil {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard player.currentTrack != nil else { return }
            DebugHitchProbe.startIfRequested()
            player.resume()
            // `-SongbirdDebugStartAt <seconds>`: starts there, so a probe never runs into the song's end.
            let arguments = ProcessInfo.processInfo.arguments
            if let flag = arguments.firstIndex(of: "-SongbirdDebugStartAt"), arguments.indices.contains(flag + 1),
                let start = TimeInterval(arguments[flag + 1])
            {
                player.seek(to: start)
            }
            nowPlayingMode = .lyrics
            showsNowPlaying = true
            DebugHitchProbe.mark("lyrics")
            // `-SongbirdDebugKaraokeOn`: karaoke (vocals removed) once its model is ready, for phone traces with
            // `-SongbirdDebugKaraokeTrace -SongbirdDebugLyricJumps -SongbirdDebugSilent`.
            guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugKaraokeOn") else { return }
            player.warmUpKaraokeModel()
            for _ in 0..<240 where player.karaokeModelState != .ready {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard player.karaokeModelState == .ready else { return }
            player.karaoke = KaraokeSettings(vocals: 0)
        }
        // What the player does after a lyric jump's seek, lined up with the late frames. Its own view, so only it
        // reads the player's status and clock; hitch runs only.
        .background {
            if DebugHitchProbe.isRequested { DebugPlayerEvents(player: player) }
        }
        // The stall log's idea of where the listener is (`StallRecorder`), read in a view of its own.
        .background {
            StallContextWatcher(
                player: player, tab: selectedDestination.stallName,
                routers: [homeRouter, libraryRouter, searchRouter, forYouRouter], showsNowPlaying: showsNowPlaying
            )
        }
        .task {
            await UITestSupport.openRoute(
                accounts: accounts, player: player, libraryRouter: libraryRouter,
                usesTabletLayout: usesTabletLayout,
                selectTab: { selectedDestination = .tab($0) },
                showLibrary: { section in
                    compactLibraryRoot = .section(section)
                    libraryRouter.path = []
                    if usesTabletLayout {
                        selectedDestination = .section(section)
                    } else {
                        selectedDestination = .tab(.library)
                        libraryRouter.show(LibraryChipPage(selection: section))
                    }
                },
                showList: { page in
                    libraryRouter.path = []
                    selectedDestination = .list(page)
                },
                showYou: { showsYou = true },
                showDetails: { debugSongDetails = $0 },
                showNowPlaying: {
                    if UITestSupport.route?.name == "driving" {
                        debugShowsDriving = true
                    } else {
                        showsNowPlaying = true
                    }
                }
            )
        }
        .sheet(item: $debugSongDetails) { song in
            SongDetailsSheet(song: song)
            .environment(libraryRouter)
            .environment(itemFacts)
            .environment(\.debugAllstarrFixDestination, UITestSupport.route?.fixDestination)
        }
        .fullScreenCover(isPresented: $debugShowsDriving) {
            DrivingModeView().debugRouteLoaded("driving")
        }
            #endif
    }

    @ViewBuilder
    private var tabsWithPlayer: some View {
        // On the tabs alone: the pages opened from the player lie over it and follow the phone.
        let tabs = self.tabs.environment(pagesUnderPlayer)
            .environment(
                \.playerBarRoom,
                usesTabletLayout && player.hasCurrentTrack ? PlayerBarPieces.height + PlayerBarPieces.margin : 0
            )
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if usesTabletLayout, player.hasCurrentTrack {
                    Color.clear.frame(height: PlayerBarPieces.height + PlayerBarPlace.bottom).allowsHitTesting(false)
                }
            }
            // Not in the inset itself, which rises with the keyboard: a small floating one pushed the bar up into the
            // middle of the page.
            .overlay(alignment: .bottom) {
                cornerPlayer
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea([.container, .keyboard], edges: .bottom)
            }
            .environment(pageRoom)
            .modifier(
                NewPlaylistPrompt(isPresented: $asksForNewPlaylist, isCreating: $isCreatingPlaylist) { playlist in
                    selectedDestination = usesTabletLayout ? .section(.playlists) : .tab(.library)
                    libraryRouter.path = []
                    libraryRouter.show(playlist)
                    PlaylistListChanges.shared.changed()
                }
            )
        let showsAccessory = player.hasCurrentTrack && !usesTabletLayout
        if #available(iOS 26.1, *) {
            tabs
                .tabViewBottomAccessory(isEnabled: showsAccessory) {
                    miniPlayer
                }
        } else {
            // iOS 26.0 hides empty accessory content without replacing the tab view.
            tabs
                .tabViewBottomAccessory {
                    if showsAccessory {
                        miniPlayer
                    }
                }
        }
    }

    /// A wide window has no tab bar at its foot to sit on, so the player is a bar of its own in the middle of the page.
    /// Its song menu opens pages on the tab behind it, as the song's rows there do.
    @ViewBuilder private var cornerPlayer: some View {
        if usesTabletLayout, player.hasCurrentTrack {
            miniPlayer
                .modifier(PlayerBarPlace())
                .environment(routerBehindPlayer)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private var routerBehindPlayer: BrowseRouter {
        switch selectedDestination.browseTab {
        case .home: homeRouter
        case .library: libraryRouter
        case .forYou: forYouRouter
        case .search: searchRouter
        }
    }

    private var miniPlayer: some View {
        // Behind Now Playing its lyrics needn't animate; a device trace showed them drawing every frame there.
        MiniPlayerCoverState(isCovered: $showsNowPlaying) {
            MiniPlayerView(transitionNamespace: nowPlayingNamespace) { mode in
                nowPlayingMode = mode
                showsNowPlaying = true
            }
            .background { NowPlayingRehearsal { nowPlaying.environment(itemFacts) } }
        }
        .environment(pagesUnderPlayer)
    }

    private var playbackErrorTitle: String {
        radioFailure == nil ? String(localized: "Couldn't play") : String(localized: "Couldn't start Radio")
    }

    /// What the alert is about when it is a radio that couldn't start: its error only says the title again, and this
    /// says why.
    private var radioFailure: PlayerController.PlaybackFailure? {
        guard let playbackError, playbackError.hasPrefix("Couldn't start "), playbackError.hasSuffix(" Radio.")
        else { return nil }
        return player.radioFailure
    }

    /// The player as the cover presents it. Out of the body's chain, which is as long as the compiler will type-check.
    @ViewBuilder private var nowPlayingCover: some View {
        let cover =
            nowPlaying
            .environment(itemFacts)
            .environment(pagesUnderPlayer)
            .background {
                // On an iPad too: turning it laid out Home and its sidebar under the player, which took most of the
                // quarter of a second the picture stood still. A window resized by hand has its pages follow as the
                // player begins to close.
                PlayerCoverWatch(pages: pagesUnderPlayer)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        if reduceMotion {
            cover
        } else {
            cover
                .navigationTransition(.zoom(sourceID: NowPlayingTransition.coverID, in: nowPlayingNamespace))
        }
    }

    private var nowPlaying: some View {
        // Equatable: this body runs several times per song change, and each run made a new, equal player value that
        // SwiftUI redrew in full (three of the twelve passes per skip, `-SongbirdDebugPlayerChanges`).
        NowPlayingView(initialMode: nowPlayingMode) {
            selectedDestination = .tab(.search)
        } onBrowse: {
            openBehindPlayer($0)
        }
        .equatable()
        // The page for the largest text sizes is a phone's: on an iPad its controls covered Up next. An iPad's own
        // page has room for large words, and its lyrics are larger than those sizes make them.
        .dynamicTypeSize(...(isPadDevice ? .xxxLarge : .accessibility5))
        .environment(lyricsLoader)
        // The cover hangs outside the root's own `.environment` lines. Without this one the player on a Subsonic
        // account never heard of its lyrics: three dots for as long as the song played (seen on Navidrome's demo
        // server), while the mini player, which reads the loader directly, had them.
        .environment(subsonicLyricsLoader)
    }

    /// Opens an artist, an album or a playlist named in the player on the tab behind it, and closes the player over it.
    /// In a sheet over the player such a page had no tabs, no way back to what was open before, and was gone with it.
    private func openBehindPlayer(_ page: AnyHashable) {
        // In place before the player begins to leave, so it uncovers the page and not the one before it.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { routerBehindPlayer.showUnlessOnTop(page) }
        showsNowPlaying = false
    }

    private var tabs: some View {
        TabView(selection: tabSelection) {
            if usesTabletLayout {
                // First in the sidebar, last in the bar over the page, where the search role puts it. A tab hidden from
                // the sidebar, for a row of the app's own there, was missing from the bar too.
                Tab(value: MainDestination.tab(.search), role: .search) { searchPage }
                    .customizationID("search")
                    .customizationBehavior(.disabled, for: .sidebar, .tabBar)
            }
            Tab("Home", systemImage: "house", value: MainDestination.tab(.home)) {
                NavigationStack(path: $homeRouter.path) {
                    HomeView(model: home)
                        .offlineContent(.home)
                        .toolbar { mainTabActions }
                        .approvesDevices(isPresented: $approvesDevice)
                        .browseDestinations()
                }
                .environment(homeRouter)
            }
            .customizationID("home")
            .customizationBehavior(.disabled, for: .sidebar, .tabBar)
            if usesTabletLayout {
                if showsForYou {
                    forYouTab
                }
                TabSection("Library") {
                    // The rows of the phone's Library page, in its order.
                    ForEach(LibrarySection.allCases.filter { $0 != .onDevice }, id: \.self) { sectionTab($0) }
                    if showsGenres { listTab(.genres) }
                    listTab(.favorites)
                    sectionTab(.onDevice)
                }
                .customizationID("library")
                .sectionActions {
                    if canCreatePlaylist {
                        Button("New Playlist", systemImage: "plus") { asksForNewPlaylist = true }
                    }
                }
                if !pins.sidebarPins.isEmpty {
                    TabSection("Pinned") {
                        ForEach(pins.sidebarPins) { pinTab($0) }
                    }
                    .customizationID("pinned")
                }
            } else {
                Tab("Library", systemImage: "books.vertical", value: MainDestination.tab(.library)) {
                    NavigationStack(path: $libraryRouter.path) {
                        LibraryView(model: library)
                            .offlineContent(.library)
                            .browseDestinations()
                    }
                    .environment(libraryRouter)
                }
                if showsForYou {
                    forYouTab
                }
            }
            if !usesTabletLayout {
                // A plain tab rather than the search role, so a minimized tab bar shows only the current tab and
                // leaves the mini player the room.
                Tab("Search", systemImage: "magnifyingglass", value: MainDestination.tab(.search)) { searchPage }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(EditableSidebar())
        .onChange(of: supportsForYou) {
            if !supportsForYou {
                if selectedDestination != .tab(.forYou) { forYouRouter.path = [] }
            }
        }
        .onChange(of: accounts.currentAccountId) {
            forYouRouter.path = []
        }
        .tabViewSidebarHeader { SidebarEdgeMark(edge: sidebarEdge, room: pageRoom) }
        .tabViewSidebarBottomBar {
            VStack(spacing: 0) {
                SidebarDownloadsRow {
                    // Set here rather than by the sidebar, which clears it: an open album stayed on top of the page.
                    libraryRouter.path = []
                    selectedDestination = .section(.onDevice)
                }
                .padding(.horizontal, sidebarEdge.leading)
                SidebarProfileRow(accounts: accounts, edge: sidebarEdge) { showsYou = true }
            }
            // The bar only softens the rows that pass under it, and a pin's name showed through beside the account's.
            // They fade into the sidebar's own gray instead.
            .background {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color(.systemGray5).opacity(0), Color(.systemGray5)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 10)
                    Color(.systemGray5)
                }
                .ignoresSafeArea()
            }
        }
        .background {
            VStack {
                Button("Search") { selectedDestination = .tab(.search) }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Show Lyrics") {
                    nowPlayingMode = .lyrics
                    showsYou = false
                    showsNowPlaying = true
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(!player.hasCurrentTrack)
            }
            .hidden()
            .accessibilityHidden(true)
        }
    }

    private var tabSelection: Binding<MainDestination> {
        Binding {
            selectedDestination
        } set: { destination in
            // Clear only for a sidebar tap; resizing and incoming links retain their paths.
            if destination != selectedDestination {
                switch destination {
                case .section, .list, .pin: libraryRouter.path = []
                case .tab: break
                }
            }
            selectedDestination = destination
        }
    }

    /// Shows the Search tab for words a page handed over. A page opened from the player lies over the tabs, so the
    /// player closes with it.
    private func showSearch() {
        showsNowPlaying = false
        selectedDestination = .tab(.search)
    }

    private var selectedTab: Binding<BrowseTab> {
        Binding {
            selectedDestination.browseTab
        } set: { tab in
            guard selectedDestination.browseTab != tab else { return }
            selectedDestination =
                usesTabletLayout && tab == .library
                ? .section(.playlists) : .tab(tab)
        }
    }

    private var searchPage: some View {
        NavigationStack(path: $searchRouter.path) {
            SearchView()
                .offlineContent(.search)
                .browseDestinations()
        }
        .environment(searchRouter)
    }

    private var forYouTab: some TabContent<MainDestination> {
        Tab("For You", systemImage: "sparkles", value: MainDestination.tab(.forYou)) {
            NavigationStack(path: $forYouRouter.path) {
                ForYouView(model: forYou)
                    .offlineContent(.forYou)
                    .browseDestinations()
                    #if DEBUG
                .debugRouteLoaded("for-you")
                    #endif
            }
            .environment(forYouRouter)
        }
        .customizationID("forYou")
    }

    private var canCreatePlaylist: Bool {
        accounts.musicFeatures.showsPlaylistEditing && accounts.currentMusicConnection != nil && !isCreatingPlaylist
            && !OfflinePages.isOffline(accounts: accounts)
    }

    private func sectionTab(_ section: LibrarySection) -> some TabContent<MainDestination> {
        Tab(
            section == .onDevice ? ThisDevice.onThis : section.title,
            systemImage: sidebarSymbol(section), value: MainDestination.section(section)
        ) {
            NavigationStack(path: $libraryRouter.path) {
                LibraryChipPageView(page: LibraryChipPage(selection: section))
                    .offlineContent(.library)
                    .browseDestinations()
            }
            .environment(libraryRouter)
        }
        .tabPlacement(.sidebarOnly)
        .customizationID("library.\(section)")
    }

    private func pinTab(_ pin: PlaylistPin) -> some TabContent<MainDestination> {
        Tab(value: MainDestination.pin(pin.id)) {
            NavigationStack(path: $libraryRouter.path) {
                // Offline it stays the saved page under the notice, as when opened from Library, rather than giving way
                // to everything on the iPad.
                PinPage(pin: pin)
                    .offlineContent(.library)
                    .browseDestinations()
            }
            .environment(libraryRouter)
        } label: {
            Label {
                Text(pin.title)
            } icon: {
                if let cover = pins.sidebarCovers[pin.id] {
                    Image(uiImage: cover)
                } else {
                    Image(systemName: pin.symbol)
                }
            }
        }
        .tabPlacement(.sidebarOnly)
        .customizationID("\(pin.reference.kind == .playlist ? "playlist" : "pin").\(pin.id)")
        // The pins keep their own order everywhere, and are taken away by unpinning.
        .customizationBehavior(.disabled, for: .sidebar, .tabBar)
    }

    private func listTab(_ page: LibraryListPage) -> some TabContent<MainDestination> {
        Tab(page.title, systemImage: page.symbol, value: MainDestination.list(page)) {
            NavigationStack(path: $libraryRouter.path) {
                LibraryListPageView(page: page)
                    .offlineContent(.library)
                    .browseDestinations()
            }
            .environment(libraryRouter)
        }
        .tabPlacement(.sidebarOnly)
        .customizationID("library.\(page)")
    }

    /// Genres need the server: offline the row goes, as on the phone's Library page, but not from under its own page.
    private var showsGenres: Bool {
        selectedDestination == .list(.genres) || !OfflinePages.isOffline(accounts: accounts)
    }

    private var supportsForYou: Bool {
        accounts.musicFeatures.showsForYou
    }

    private var showsForYou: Bool {
        usesLiveCapabilities ? supportsForYou : launchSupportsForYou
    }

    private func sidebarSymbol(_ section: LibrarySection) -> String {
        switch section {
        case .playlists: "music.note.list"
        case .artists: "person"
        case .albums: "square.stack"
        case .songs: "music.note"
        case .onDevice: "arrow.down.circle.fill"
        }
    }

    /// AirPlay, the tip jar and the profile, on Home only: the other tabs give their room to their own content,
    /// and Now Playing has its own AirPlay button.
    @ToolbarContentBuilder
    private var mainTabActions: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            MainTabActions(showYou: { showsYou = true }, approveDevice: { approvesDevice = true })
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

private struct TabletLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PadDeviceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the main view lays itself out as on a tablet. One answer in place of the size class itself: the largest
    /// iPhones have the regular width on their side, so reading that redraws the root of the app and every tab on each
    /// turn, for a layout they never use.
    fileprivate var isWideTabletWindow: Bool { isPadDevice && horizontalSizeClass == .regular }

    /// Keeps device names correct when an iPad window uses the compact layout.
    var isPadDevice: Bool {
        get { self[PadDeviceKey.self] || usesTabletLayout }
        set { self[PadDeviceKey.self] = newValue }
    }

    /// Enables the wide layout only for an iPad window with a regular horizontal size class.
    var usesTabletLayout: Bool {
        get { self[TabletLayoutKey.self] }
        set { self[TabletLayoutKey.self] = newValue }
    }
}

/// Keeps the lyrics prefetcher on the next song. Its own modifier, so play, pause, buffering and queue changes
/// update only this, not the tab view and Now Playing above it.
private struct LyricsPrefetchSync: ViewModifier {
    let itemFacts: ItemFactsStore
    let prefetcher: LyricsPrefetcher
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts

    func body(content: Content) -> some View {
        content.onChange(of: request, initial: true) { _, request in
            prefetcher.update(request, connection: accounts.currentConnection)
        }
    }

    private var request: LyricsPrefetchRequest {
        let target = LyricsPrefetchTarget(queue: player.queue)
        let downloads = DownloadManager.shared
        let usesCurrentDownloads = downloads.accountId == accounts.currentAccountId
        return LyricsPrefetchRequest(
            source: ItemFactsConnectionID(
                accountId: accounts.currentAccountId, connection: accounts.currentConnection,
                capabilities: accounts.currentCapabilities
            ),
            playbackId: player.playbackID, target: target,
            isPlaying: player.accountId == accounts.currentAccountId && player.isPlaying && player.status == .playing,
            isOffline: usesCurrentDownloads && downloads.isOffline,
            nextIsDownloaded: usesCurrentDownloads && target.map { downloads.isDownloaded($0.track.id) } == true,
            selection: target.flatMap { itemFacts.lyricsSources(for: $0.track.id)?.chosen },
            followingIsDownloaded: usesCurrentDownloads
                && target?.following.map { downloads.isDownloaded($0.id) } == true,
            followingSelection: target?.following.flatMap { itemFacts.lyricsSources(for: $0.id)?.chosen }
        )
    }
}

/// Looks up the next two songs on LRCLIB while it is switched on. The server is asked first: LRCLIB hears only of songs
/// without timed lyrics there.
private struct LrclibPrefetchSync: ViewModifier {
    let lyricsPrefetcher: LyricsPrefetcher
    @State private var prefetcher = LrclibPrefetcher()
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts

    func body(content: Content) -> some View {
        content.onChange(of: songs, initial: true) { _, songs in
            prefetcher.update(songs: songs) { [accounts, lyricsPrefetcher] itemID in
                if accounts.currentServerKind == .subsonic {
                    // No connection yet says nothing about the server's lyrics, and LRCLIB would be asked for no reason.
                    guard let connection = accounts.currentMusicConnection else { throw CancellationError() }
                    return try await connection.musicLibrary.lyrics(itemId: itemID, allstarrRich: false)
                }
                return try await lyricsPrefetcher.lyrics(itemId: itemID, allstarrRich: false)
            }
        }
    }

    private var songs: [LrclibSong] {
        let downloads = DownloadManager.shared
        guard LrclibLyrics.shared.isOn, player.accountId == accounts.currentAccountId, player.isPlaying,
            player.status == .playing, !(downloads.accountId == accounts.currentAccountId && downloads.isOffline),
            let target = LyricsPrefetchTarget(queue: player.queue)
        else { return [] }
        return [target.track, target.following].compactMap { accounts.lrclibSong(for: $0) }
    }
}

/// Tells the facts store which entry is playing. Its own modifier, so queue changes don't redraw the tab view.
private struct CurrentItemFactsSync: ViewModifier {
    let itemFacts: ItemFactsStore
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts

    func body(content: Content) -> some View {
        content.onChange(
            of: ItemFactsPlaybackID(itemId: player.currentTrack?.id, entryId: player.queue.current?.id), initial: true
        ) {
            prepareNowPlayingBatch(player: player, accounts: accounts)
            itemFacts.setCurrentItem(player.currentTrack?.id)
        }
        // A stream that answers after its song became current brings the id its quality is read by.
        // Onto the main queue before anything written here runs: the stream's delegate posts this from its own
        // queue, and a closure made in a view's body may only run on the main actor. With the id read first, the
        // app stopped the moment a stream answered (three crash reports from a test phone).
        .onReceive(
            NotificationCenter.default.publisher(for: AllstarrPlaybackRequests.didRecord)
                .receive(on: DispatchQueue.main)
                .compactMap { $0.object as? String }
        ) { itemFacts.streamAnswered(for: $0) }
        // A streamed song's loudness, measured while it plays: the player eases to it.
        .onChange(of: itemFacts.measuredGainsRevision) {
            for (id, gain) in itemFacts.measuredGains { player.setMeasuredGain(gain, forTrackID: id) }
        }
        // A choice of music libraries made in another app or on the web reaches this one at once.
        .onChange(of: itemFacts.librariesPreferenceRevision) {
            guard let accountId = accounts.currentAccountId else { return }
            Task { await accounts.syncMusicLibraries(for: accountId) }
        }
    }
}

@MainActor
func prepareNowPlayingBatch(player: PlayerController, accounts: AccountManager) {
    let downloads = DownloadManager.shared
    AllstarrNowPlayingLoader.shared.prepare(
        queue: player.queue, accountId: accounts.currentAccountId, connection: accounts.currentConnection,
        capabilities: accounts.currentCapabilities,
        isOffline: downloads.accountId == accounts.currentAccountId && downloads.isOffline
    )
}

/// Loads the playing song's lyrics and keeps the player's clock on them, from a modifier of its own. Read in the main
/// view's body, every change of the lyrics, their request or a song's lyric sources redrew the root of the app: five
/// times per skip (`-SongbirdDebugPlayerChanges`). A modifier and not a background view: one more
/// `.background` in the main view's chain was more than the compiler would type-check.
private struct PlayingLyricsLoading: ViewModifier {
    let itemFacts: ItemFactsStore
    let lyricsPrefetcher: LyricsPrefetcher
    let lyricsLoader: NowPlayingLyricsLoader
    let subsonicLyricsLoader: SubsonicLyricsLoader
    @Environment(AccountManager.self) private var accounts
    @Environment(PlayerController.self) private var player
    @AppStorage(MiniPlayerRows.topKey) private var miniPlayerTopRow: MiniPlayerRow = MiniPlayerRows.initial.top
    @AppStorage(MiniPlayerRows.bottomKey) private var miniPlayerBottomRow: MiniPlayerRow = MiniPlayerRows.initial.bottom

    private var miniPlayerShowsLyrics: Bool {
        accounts.musicFeatures.showsLyrics
            && MiniPlayerRows(top: miniPlayerTopRow, bottom: miniPlayerBottomRow).needsLyrics
    }

    private var lyricsRequest: NowPlayingLyricsRequest {
        let downloads = DownloadManager.shared
        let usesCurrentDownloads = downloads.accountId == accounts.currentAccountId
        return NowPlayingLyricsRequest(
            itemId: accounts.currentServerKind == .subsonic ? nil : player.currentTrack?.id,
            source: ItemFactsConnectionID(
                accountId: accounts.currentAccountId, connection: accounts.currentConnection,
                capabilities: accounts.currentCapabilities
            ),
            allstarrRich: accounts.currentCapabilities?.supports(.lyricsRich) == true,
            selection: player.currentTrack.flatMap { itemFacts.lyricsSources(for: $0.id)?.chosen },
            generation: itemFacts.generation,
            revision: lyricsPrefetcher.revision,
            isOffline: usesCurrentDownloads && downloads.isOffline,
            isDownloaded: usesCurrentDownloads && player.currentTrack.map { downloads.isDownloaded($0.id) } == true,
            lrclib: accounts.lrclibSong(for: player.currentTrack)
        )
    }

    private var subsonicLyricsRequest: SubsonicLyricsRequest {
        let downloads = DownloadManager.shared
        let usesCurrentDownloads = downloads.accountId == accounts.currentAccountId
        return SubsonicLyricsRequest(
            itemID: player.currentTrack?.id,
            source: accounts.currentLibrarySource,
            isEnabled: accounts.currentServerKind == .subsonic && accounts.musicFeatures.showsLyrics,
            isOffline: usesCurrentDownloads && downloads.isOffline,
            networkRevision: downloads.networkChanges,
            isDownloaded: usesCurrentDownloads && player.currentTrack.map { downloads.isDownloaded($0.id) } == true,
            lrclib: accounts.lrclibSong(for: player.currentTrack)
        )
    }

    func body(content: Content) -> some View {
        content
            .modifier(
                LyricsTimingSync(
                    lyrics: accounts.currentServerKind == .subsonic ? subsonicLyricsLoader.lyrics : lyricsLoader.lyrics
                )
            )
            .task(id: lyricsRequest) {
                guard !Task.isCancelled else { return }
                prepareNowPlayingBatch(player: player, accounts: accounts)
                lyricsLoader.update(lyricsRequest, connection: accounts.currentConnection, prefetcher: lyricsPrefetcher)
            }
            .task(id: subsonicLyricsRequest) {
                await subsonicLyricsLoader.load(subsonicLyricsRequest, connection: accounts.currentMusicConnection)
            }
            .task(
                id: MainLyricsFactsRequest(
                    itemId: player.currentTrack?.id, generation: itemFacts.generation,
                    loadsSupplemental: miniPlayerShowsLyrics
                )
            ) {
                guard miniPlayerShowsLyrics, let itemId = player.currentTrack?.id else { return }
                prepareNowPlayingBatch(player: player, accounts: accounts)
                await itemFacts.loadSupplemental(for: itemId)
            }
    }
}

private struct MainLyricsFactsRequest: Hashable {
    let itemId: String?
    let generation: UUID
    let loadsSupplemental: Bool
}

private enum MainDestination: Hashable {
    case tab(BrowseTab)
    case section(LibrarySection)
    case list(LibraryListPage)
    case pin(String)

    var browseTab: BrowseTab {
        switch self {
        case .tab(let tab): tab
        case .section, .list, .pin: .library
        }
    }
}

#if DEBUG
extension MainDestination {
    /// The destination in a word or two, for the stall log.
    fileprivate var stallName: String {
        switch self {
        case .tab(let tab): "\(tab)"
        case .section(let section): "library \(section)"
        case .list(let page): "library \(page)"
        case .pin: "pin"
        }
    }
}
#endif

/// Where the names of the sidebar's sections start. The system chooses it, a few points further in on some iPads than
/// on others, and only tells what stands above the rows; what stands under them starts at the window's edge. Kept
/// here and not in the main view, which would draw the whole app again for it.
@MainActor
@Observable
private final class SidebarEdge {
    /// How far a chosen row's capsule reaches past that line on both sides.
    static let capsule: CGFloat = 16
    /// The column of the rows' icons, which starts on that line, and the space before their names.
    static let iconWidth: CGFloat = 28
    static let iconSpacing: CGFloat = 10

    private(set) var leading: CGFloat = 36

    /// While the sidebar slides in, the line is on its way too.
    func note(_ position: CGFloat) {
        if (24...60).contains(position), position != leading { leading = position }
    }
}

/// Lets the iPad's sidebar be edited: rows hidden or put in another order, which the device remembers.
private struct EditableSidebar: ViewModifier {
    @AppStorage("sidebar.customization") private var customization: TabViewCustomization

    func body(content: Content) -> some View { content.tabViewCustomization($customization) }
}

/// Stands above the sidebar's rows without being seen, to learn where they start and how wide the sidebar is.
private struct SidebarEdgeMark: View {
    let edge: SidebarEdge
    let room: PageRoom

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 0)
            .background { SidebarSpanProbe { room.note(sidebarSpan: $0) } }
            .accessibilityHidden(true)
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .global).minX
            } action: {
                edge.note($0)
            }
    }
}

/// The account at the sidebar's foot, which opens the account pages: its picture as large as the pins' covers and in
/// their column, its name under the rows' names.
private struct SidebarProfileRow: View {
    let accounts: AccountManager
    let edge: SidebarEdge
    let action: @MainActor () -> Void
    @State private var approvesDevice = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let name = accounts.currentAccount?.userName
        AccountButton(action: action, approve: { approvesDevice = true }) {
            HStack(spacing: SidebarEdge.iconSpacing) {
                InitialAvatar(
                    name: name ?? "?",
                    imageURL: accounts.currentAccountId.flatMap { accounts.userImageURL(for: $0) },
                    size: SidebarEdge.iconWidth
                )
                Text(name ?? String(localized: "Accounts"))
                    .font(.body)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, SidebarEdge.capsule)
            .contentShape(.capsule)
            .hoverEffect(.highlight)
        }
        .padding(.horizontal, edge.leading - SidebarEdge.capsule)
        .approvesDevices(isPresented: $approvesDevice)
    }
}

/// Reacts to Now Playing opening and closing. MainView only passes the binding: reading the flag while it builds
/// made every open and close rebuild all the tabs (about 50 ms a close in a device trace).
private struct NowPlayingPresenceEffects: ViewModifier {
    @Binding var isPresented: Bool
    let otherwiseBlocksPrompt: Bool
    let changed: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { changed(isPresented) }
            .modifier(MusicLibraryPrompt(isBlocked: isPresented || otherwiseBlocksPrompt))
    }
}

/// Tells the mini player whether Now Playing covers it, reading the flag here rather than in MainView.
private struct MiniPlayerCoverState<Content: View>: View {
    @Binding var isCovered: Bool
    @ViewBuilder let content: Content

    var body: some View {
        content.environment(\.miniPlayerIsCovered, isCovered)
    }
}

/// Gives the player's songs their covers' newest addresses when a cover changes on the server (`CoverVersions`).
private struct CoverRefresh: View {
    let player: PlayerController
    @Environment(AccountManager.self) private var accounts
    @Environment(\.scenePhase) private var scenePhase
    @State private var askedAt: ContinuousClock.Instant?

    /// The playing song's id when its own answer may know more than the list it came from. It has no cover, or the
    /// address it holds names an item that is neither the song nor its album, which is what a song that became a
    /// library copy keeps from before. Or it is a streamed song by one artist: some services name a song's guests only
    /// when they are asked for that song.
    private var songToAskFor: String? {
        guard let track = player.currentTrack else { return nil }
        if track.id.hasPrefix("ext-"), track.artists == nil { return track.id }
        guard let url = track.artworkURL else { return track.id }
        guard let item = CoverVersions.item(in: url) else { return nil }
        return item == track.id || item == track.albumId ? nil : track.id
    }

    var body: some View {
        let revision = ArtworkPipeline.shared.coverRevision
        Color.clear
            .task(id: revision) {
                guard revision > 0 else { return }
                // An album's covers change together; one pass after the last of them.
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                player.refreshArtwork()
            }
            // A song that plays without a cover, or with one that is neither its own nor its album's, is asked for
            // by its id: the answer names the cover the song has now, and the player takes it (`CoverVersions`). The
            // answer's artists go into the line of the small player, the Lock Screen and the car.
            .task(id: songToAskFor) {
                guard let id = songToAskFor, let library = accounts.currentMusicConnection?.musicLibrary else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let detail = try? await library.songDetail(id: id), !Task.isCancelled else { return }
                player.credit(detail.trackArtists, to: id)
            }
            // Back in the app, the playing song is asked for again, at most once a minute: its answer names
            // its cover's newest version, which the player and every page then show.
            .onChange(of: scenePhase) {
                guard scenePhase == .active, let track = player.currentTrack,
                    let library = accounts.currentMusicConnection?.musicLibrary
                else { return }
                let now = ContinuousClock.now
                if let askedAt, !QuietRefreshRule.isDue(loadedAt: askedAt, now: now) { return }
                askedAt = now
                Task { _ = try? await library.songDetail(id: track.id) }
            }
    }
}

/// Moves queued songs to their library copies once allstarr has added them, so they stream the library file
/// and hearts and playlists point at the same item. The song playing now finishes as it started.
private struct LibraryCopySwap: View {
    let itemFacts: ItemFactsStore
    let player: PlayerController
    /// Shows the Search tab, when a page hands it words to look for (`SearchHandoff`).
    let showSearch: @MainActor () -> Void

    var body: some View {
        Color.clear
            .onChange(of: itemFacts.libraryItemIds) { _, libraryIDs in
                player.replaceTrackIDs(libraryIDs)
            }
            // Mounted here: the main view's own chain of modifiers is as long as the compiler will type-check.
            .background { CoverRefresh(player: player) }
            .onChange(of: SearchHandoff.shared.asks) { showSearch() }
    }
}

/// An album or playlist downloaded from a list's menu: its songs are fetched after the menu has closed, so a failure
/// is told from here.
private struct DownloadFailureAlert: ViewModifier {
    @State private var failure: DownloadCollectionFailure?

    func body(content: Content) -> some View {
        content
            .onChange(of: DownloadManager.shared.collectionFailure) { _, new in
                if let new { failure = new }
            }
            .alert(
                failure?.kind == .playlist
                    ? String(localized: "Couldn't download playlist") : String(localized: "Couldn't download album"),
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                presenting: failure
            ) { _ in
                Button("OK", role: .cancel) { failure = nil }
            } message: { failure in
                Text("Songbird couldn't get the songs in \(failure.title) from your server. Try again in a moment.")
            }
    }
}
