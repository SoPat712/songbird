import SongbirdModels
import DesignSystem
import PlaybackEngine
import Player
import ServerKit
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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Namespace private var nowPlayingNamespace
    @State private var showsNowPlaying = false
    @State private var opensNowPlayingInLyrics = false
    @State private var showsYou = false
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

    private var usesTabletLayout: Bool {
        isPadDevice && horizontalSizeClass == .regular
    }

    var body: some View {
        let _ = DebugBodyCount.tick("MainView")
        #if DEBUG
        // With `-SongbirdDebugPlayerChanges`: what made the root of the app redraw, beside the player's own lines.
        let _ = NowPlayingDebugChanges.isOn ? DebugHitchProbe.note("main body") : ()
        let _ = NowPlayingDebugChanges.isOn ? Self._printChanges() : ()
        #endif
        tabsWithPlayer
            .widgetDeepLinks(home: homeRouter, library: libraryRouter, search: searchRouter,
                             selectedTab: selectedTab, showsNowPlaying: $showsNowPlaying)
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
            .modifier(PlayingLyricsLoading(
                itemFacts: itemFacts, lyricsPrefetcher: lyricsPrefetcher, lyricsLoader: lyricsLoader,
                subsonicLyricsLoader: subsonicLyricsLoader
            ))
            .onAppear {
                WatchBridge.current?.share(lyrics: lyricsLoader, facts: itemFacts)
                // The Lock Screen's lyric reads the same lyrics, for the playing song only.
                LyricsActivityBridge.current?.share(
                    lyrics: { [accounts, player, lyricsLoader, subsonicLyricsLoader] in
                        let id = player.currentTrack?.id
                        if accounts.currentServerKind == .subsonic {
                            return subsonicLyricsLoader.follows(id) ? subsonicLyricsLoader.lyrics : nil
                        }
                        return lyricsLoader.follows(id) ? lyricsLoader.lyrics : nil
                    },
                    showsLyrics: { [accounts] in accounts.musicFeatures.showsLyrics }
                )
            }
            .task {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                usesLiveCapabilities = true
            }
            .modifier(LyricsPrefetchSync(itemFacts: itemFacts, prefetcher: lyricsPrefetcher))
            .modifier(KeptWritesSync(itemFacts: itemFacts))
            // Its own view, so only it reads the added songs' library ids.
            .background { LibraryCopySwap(itemFacts: itemFacts, player: player) { selectedDestination = .tab(.search) } }
            .onAppear { SongbirdIntentRuntime.shared.itemFacts = itemFacts }
            .onChange(of: ItemFactsConnectionID(
                accountId: accounts.currentAccountId,
                connection: accounts.currentConnection,
                capabilities: accounts.currentCapabilities
            ), initial: true) {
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
                    case .playlist(let id):
                        compactLibraryRoot = selectedDestination
                        if let playlist = pins.playlists.first(where: { $0.id == id }) {
                            libraryRouter.path.insert(AnyHashable(playlist), at: 0)
                        }
                        selectedDestination = .tab(.library)
                    case .tab: break
                    }
                } else if selectedDestination == .tab(.library) {
                    // The compact stack includes the sidebar root before its detail pages.
                    if let page = libraryRouter.path.first?.base as? LibraryChipPage {
                        compactLibraryRoot = .section(page.selection)
                        libraryRouter.path.removeFirst()
                    } else if case .playlist(let id) = compactLibraryRoot,
                              let playlist = libraryRouter.path.first?.base as? PlaylistSummary, playlist.id == id {
                        libraryRouter.path.removeFirst()
                    }
                    if case .playlist(let id) = compactLibraryRoot, !pins.playlists.contains(where: { $0.id == id }) {
                        selectedDestination = .section(.playlists)
                    } else {
                        selectedDestination = compactLibraryRoot
                    }
                }
            }
            .onChange(of: pins.playlists.map(\.id)) {
                if case .playlist(let id) = selectedDestination, !pins.playlists.contains(where: { $0.id == id }) {
                    libraryRouter.path = []
                    selectedDestination = .section(.playlists)
                }
            }
            .onChange(of: player.lastError) {
                guard !showsNowPlaying, let error = player.lastError else { return }
                playbackError = error
            }
            .onChange(of: showsForYou) {
                if !showsForYou, selectedDestination == .tab(.forYou) { selectedDestination = .tab(.home) }
            }
            .onChange(of: player.playbackFailure) {
                guard !showsNowPlaying, let failure = player.playbackFailure else { return }
                playbackError = failure.message
            }
            .tabBarMinimizeBehavior(player.currentTrack == nil ? .never : .onScrollDown)
            .sheet(isPresented: $showsYou) {
                // Outside `.environment(itemFacts)` above, so it's passed in; Library requests reads it.
                YouSheet()
                    .environment(itemFacts)
            }
            .modifier(PinPrompts(pins: pins))
            .modifier(ServerReconnect(player: player, accounts: accounts))
            .additionNotice(itemFacts.additionUpdate, playback: player.playbackNotice)
            .modifier(NowPlayingPresenceEffects(
                isPresented: $showsNowPlaying, otherwiseBlocksPrompt: showsYou || playbackError != nil
            ) { presented in
                NowPlayingClosing.hasBegun = !presented
                if !presented { opensNowPlayingInLyrics = false } else { playbackError = nil }
            })
            .alert(playbackErrorTitle, isPresented: Binding(
                get: { playbackError != nil },
                set: { if !$0 { playbackError = nil } }
            )) {
                Button("OK", role: .cancel) { playbackError = nil }
            } message: {
                Text(playbackError ?? "")
            }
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
                    await pause(2)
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
                      let seconds = TimeInterval(arguments[flag + 1]) else { return }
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
                    DebugProbeLine.write("HEARTPROBE \(track.id) heart \(favorite): shown \(itemFacts.isFavorite(for: track.id) == favorite), \(kept == nil ? "sent to the server" : "kept for later")")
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
                   let start = TimeInterval(arguments[flag + 1]) {
                    player.seek(to: start)
                }
                opensNowPlayingInLyrics = true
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
                    showYou: { showsYou = true },
                    showDetails: { debugSongDetails = $0 },
                    showNowPlaying: {
                        if UITestSupport.route?.name == "driving" { debugShowsDriving = true }
                        else { showsNowPlaying = true }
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
        if #available(iOS 26.1, *) {
            tabs
                .tabViewBottomAccessory(isEnabled: player.currentTrack != nil) {
                    miniPlayer
                }
        } else {
            // iOS 26.0 hides empty accessory content without replacing the tab view.
            tabs
                .tabViewBottomAccessory {
                    if player.currentTrack != nil {
                        miniPlayer
                    }
                }
        }
    }

    private var miniPlayer: some View {
        // Behind Now Playing its lyrics needn't animate; a device trace showed them drawing every frame there.
        MiniPlayerCoverState(isCovered: $showsNowPlaying) {
            MiniPlayerView(transitionNamespace: nowPlayingNamespace) {
                opensNowPlayingInLyrics = false
                showsNowPlaying = true
            }
        }
    }

    private var playbackErrorTitle: String {
        if let playbackError, playbackError.hasPrefix("Couldn't start "), playbackError.hasSuffix(" Radio.") {
            return String(localized: "Couldn't start Radio")
        }
        return String(localized: "Playback failed")
    }

    /// The player as the cover presents it. Out of the body's chain, which is as long as the compiler will type-check.
    @ViewBuilder private var nowPlayingCover: some View {
        if reduceMotion {
            nowPlaying
                .environment(itemFacts)
        } else {
            nowPlaying
                .environment(itemFacts)
                .navigationTransition(.zoom(sourceID: NowPlayingTransition.coverID, in: nowPlayingNamespace))
        }
    }

    private var nowPlaying: some View {
        // Equatable: this body runs several times per song change, and each run made a new, equal player value that
        // SwiftUI redrew in full (three of the twelve passes per skip, `-SongbirdDebugPlayerChanges`, 2026-11-19).
        NowPlayingView(initiallyShowsLyrics: opensNowPlayingInLyrics ? true : nil) {
            selectedDestination = .tab(.search)
        }
        .equatable()
        .environment(lyricsLoader)
        // The cover hangs outside the root's own `.environment` lines. Without this one the player on a Subsonic
        // account never heard of its lyrics: three dots for as long as the song played (seen on Navidrome's demo
        // server, 2026-11-19), while the mini player, which reads the loader directly, had them.
        .environment(subsonicLyricsLoader)
    }

    private var tabs: some View {
        TabView(selection: tabSelection) {
            Tab("Home", systemImage: "house", value: MainDestination.tab(.home)) {
                NavigationStack(path: $homeRouter.path) {
                    HomeView(model: home)
                        .offlineContent(.home)
                        .toolbar { mainTabActions }
                        .browseDestinations()
                }
                .environment(homeRouter)
            }
            if usesTabletLayout {
                if showsForYou {
                    forYouTab
                }
                TabSection("Library") {
                    ForEach(LibrarySection.allCases, id: \.self) { section in
                        Tab(section == .onDevice ? String(localized: "On this iPad") : section.title,
                            systemImage: sidebarSymbol(section), value: MainDestination.section(section)) {
                            NavigationStack(path: $libraryRouter.path) {
                                LibraryChipPageView(page: LibraryChipPage(selection: section))
                                    .offlineContent(.library)
                                    .toolbar { mainTabActions }
                                    .browseDestinations()
                            }
                            .environment(libraryRouter)
                        }
                        .tabPlacement(.sidebarOnly)
                    }
                }
                if !pins.playlists.isEmpty {
                    TabSection("Pinned") {
                        ForEach(pins.playlists) { playlist in
                            Tab(value: MainDestination.playlist(playlist.id)) {
                                NavigationStack(path: $libraryRouter.path) {
                                    PlaylistView(summary: playlist, showsBackButton: false)
                                        .offlineContent(.downloads)
                                        .browseDestinations()
                                }
                                .environment(libraryRouter)
                            } label: {
                                Label {
                                    Text(playlist.name)
                                } icon: {
                                    ArtworkImage(url: playlist.artworkURL, cornerRadius: SongbirdRadius.coverRow)
                                        .frame(width: 30, height: 30)
                                }
                            }
                            .tabPlacement(.sidebarOnly)
                        }
                    }
                }
            } else {
                Tab("Library", systemImage: "books.vertical", value: MainDestination.tab(.library)) {
                    NavigationStack(path: $libraryRouter.path) {
                        LibraryView(model: library)
                            .offlineContent(.library)
                            .toolbar { mainTabActions }
                            .browseDestinations()
                    }
                    .environment(libraryRouter)
                }
                if showsForYou {
                    forYouTab
                }
            }
            // A plain tab rather than the search role, so a minimized tab bar shows only the current tab and
            // leaves the mini player the room.
            Tab("Search", systemImage: "magnifyingglass", value: MainDestination.tab(.search)) {
                NavigationStack(path: $searchRouter.path) {
                    SearchView()
                        .toolbar { mainTabActions }
                        .browseDestinations()
                }
                .environment(searchRouter)
            }
            .defaultVisibility(.hidden, for: .sidebar)
        }
        .tabViewStyle(.sidebarAdaptable)
        .onChange(of: supportsForYou) {
            if !supportsForYou {
                if selectedDestination != .tab(.forYou) { forYouRouter.path = [] }
            }
        }
        .onChange(of: accounts.currentAccountId) {
            forYouRouter.path = []
        }
        .tabViewSidebarHeader {
            Button {
                selectedDestination = .tab(.search)
            } label: {
                Label("Search", systemImage: "magnifyingglass")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: SongbirdRadius.control))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search")
        }
        .tabViewSidebarBottomBar {
            Button { showsYou = true } label: {
                HStack(spacing: 10) {
                    InitialAvatar(
                        name: accounts.currentAccount?.userName ?? "?",
                        imageURL: accounts.currentAccountId.flatMap { accounts.userImageURL(for: $0) },
                        size: 32
                    )
                    Text(accounts.currentAccount?.userName ?? String(localized: "Accounts"))
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Account, \(accounts.currentAccount?.userName ?? String(localized: "Accounts"))")
            .task(id: accounts.currentAccountId) {
                if let id = accounts.currentAccountId { await accounts.loadUserImage(for: id) }
            }
        }
        .background {
            VStack {
                Button("Search") { selectedDestination = .tab(.search) }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Show Lyrics") {
                    opensNowPlayingInLyrics = true
                    showsNowPlaying = true
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(player.currentTrack == nil)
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
                case .section, .playlist: libraryRouter.path = []
                case .tab: break
                }
            }
            selectedDestination = destination
        }
    }

    private var selectedTab: Binding<BrowseTab> {
        Binding {
            selectedDestination.browseTab
        } set: { tab in
            guard selectedDestination.browseTab != tab else { return }
            selectedDestination = usesTabletLayout && tab == .library
                ? .section(.playlists) : .tab(tab)
        }
    }

    private var forYouTab: some TabContent<MainDestination> {
        Tab("For You", systemImage: "sparkles", value: MainDestination.tab(.forYou)) {
            NavigationStack(path: $forYouRouter.path) {
                ForYouView(model: forYou)
                    .offlineContent(.forYou)
                    .toolbar { mainTabActions }
                    .browseDestinations()
                    #if DEBUG
                    .debugRouteLoaded("for-you")
                    #endif
            }
            .environment(forYouRouter)
        }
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

    @ToolbarContentBuilder
    private var mainTabActions: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            MainTabActions { showsYou = true }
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
            followingIsDownloaded: usesCurrentDownloads && target?.following.map { downloads.isDownloaded($0.id) } == true,
            followingSelection: target?.following.flatMap { itemFacts.lyricsSources(for: $0.id)?.chosen }
        )
    }
}

/// Tells the facts store which entry is playing. Its own modifier, so queue changes don't redraw the tab view.
private struct CurrentItemFactsSync: ViewModifier {
    let itemFacts: ItemFactsStore
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts

    func body(content: Content) -> some View {
        content.onChange(of: ItemFactsPlaybackID(itemId: player.currentTrack?.id, entryId: player.queue.current?.id), initial: true) {
            prepareNowPlayingBatch(player: player, accounts: accounts)
            itemFacts.setCurrentItem(player.currentTrack?.id)
        }
        // A stream that answers after its song became current brings the id its quality is read by.
        // Onto the main queue before anything written here runs: the stream's delegate posts this from its own
        // queue, and a closure made in a view's body may only run on the main actor. With the id read first, the
        // app stopped the moment a stream answered (three crash reports from a test phone, 2026-11-17).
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
/// times per skip (`-SongbirdDebugPlayerChanges`, 2026-11-19). A modifier and not a background view: one more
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
        accounts.musicFeatures.showsLyrics && MiniPlayerRows(top: miniPlayerTopRow, bottom: miniPlayerBottomRow).needsLyrics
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
            isDownloaded: usesCurrentDownloads && player.currentTrack.map { downloads.isDownloaded($0.id) } == true
        )
    }

    private var subsonicLyricsRequest: SubsonicLyricsRequest {
        SubsonicLyricsRequest(
            itemID: player.currentTrack?.id,
            source: LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: accounts.currentMusicConnection),
            isEnabled: accounts.currentServerKind == .subsonic && accounts.musicFeatures.showsLyrics,
            isOffline: DownloadManager.shared.accountId == accounts.currentAccountId && DownloadManager.shared.isOffline,
            networkRevision: DownloadManager.shared.networkChanges
        )
    }

    func body(content: Content) -> some View {
        content
            .modifier(LyricsTimingSync(
                lyrics: accounts.currentServerKind == .subsonic ? subsonicLyricsLoader.lyrics : lyricsLoader.lyrics
            ))
            .task(id: lyricsRequest) {
                guard !Task.isCancelled else { return }
                prepareNowPlayingBatch(player: player, accounts: accounts)
                lyricsLoader.update(lyricsRequest, connection: accounts.currentConnection, prefetcher: lyricsPrefetcher)
            }
            .task(id: subsonicLyricsRequest) {
                await subsonicLyricsLoader.load(subsonicLyricsRequest, connection: accounts.currentMusicConnection)
            }
            .task(id: MainLyricsFactsRequest(
                itemId: player.currentTrack?.id, generation: itemFacts.generation,
                loadsSupplemental: miniPlayerShowsLyrics
            )) {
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
    case playlist(String)

    var browseTab: BrowseTab {
        switch self {
        case .tab(let tab): tab
        case .section, .playlist: .library
        }
    }
}

#if DEBUG
private extension MainDestination {
    /// The destination in a word or two, for the stall log.
    var stallName: String {
        switch self {
        case .tab(let tab): "\(tab)"
        case .section(let section): "library \(section)"
        case .playlist: "pinned playlist"
        }
    }
}
#endif

private struct ComingSoonView: View {
    let milestone: String
    let detail: String

    var body: some View {
        ContentUnavailableView("Coming in \(milestone)", systemImage: "hammer", description: Text(detail))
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

/// Keeps the server reachable as the phone moves between networks (songs were stuck on "Waiting for connection").
/// A song held waiting plays the moment Songbird's server check passes again; starting to wait checks afresh instead of
/// trusting a check up to 30 s old; and a network change, or every 30 s while the server can't be reached, looks
/// again among the account's addresses, since home and remote addresses answer on different networks.
/// How often the server is looked for while it isn't answering.
private struct CheckPace: Hashable {
    let isNeeded: Bool
    let songIsWaiting: Bool
}

private struct ServerReconnect: ViewModifier {
    let player: PlayerController
    let accounts: AccountManager
    @State private var downloads = DownloadManager.shared

    private var needsPeriodicCheck: Bool {
        !downloads.settings.offlineMode && (accounts.currentServerKind == .subsonic || downloads.isOffline)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: downloads.isOffline) { _, offline in
                if !offline { player.serverIsReachableAgain() }
            }
            .onChange(of: player.isWaitingForConnection) { _, waiting in
                if waiting {
                    Task {
                        if accounts.currentServerKind == .subsonic { await lookForServer() }
                        else { await downloads.refresh() }
                        // The check has just passed, so the connection isn't what the held song is waiting for.
                        if !downloads.isOffline { player.serverAnsweredWhileWaiting() }
                    }
                }
            }
            .onChange(of: downloads.networkChanges) {
                Task { await lookForServer() }
            }
            .task(id: CheckPace(isNeeded: needsPeriodicCheck, songIsWaiting: player.isWaitingForConnection)) {
                guard needsPeriodicCheck else { return }
                // A song waiting for its connection is someone listening for the server to come back (often a
                // restart, which leaves the network as it was and so sends no network change): every 5 s then.
                let pause: Duration = player.isWaitingForConnection ? .seconds(5) : .seconds(30)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: pause) } catch { return }
                    await lookForServer()
                }
            }
    }

    /// Looks for the active server after a network change and while reconnecting.
    private func lookForServer() async {
        guard !downloads.settings.offlineMode, let account = accounts.currentAccount else { return }
        let before = accounts.currentMusicConnection?.baseURL
        let isSubsonic = accounts.serverKind(for: account.id) == .subsonic
        let answered = await accounts.refresh(account, waitForCapabilityRefresh: false, quietly: !isSubsonic)
        guard accounts.currentAccountId == account.id else { return }
        if isSubsonic || accounts.currentMusicConnection?.baseURL != before {
            await downloads.activate(accountId: account.id, musicConnection: accounts.currentMusicConnection)
            downloads.useReachability(accounts.currentReachability, accountId: account.id)
        } else if answered {
            // The same address answering again also ends the offline page, which shimmers until it does.
            downloads.useReachability(.reachable, accountId: account.id)
        }
    }
}

/// Gives the player's songs their covers' newest addresses when a cover changes on the server (`CoverVersions`).
private struct CoverRefresh: View {
    let player: PlayerController
    @Environment(AccountManager.self) private var accounts
    @Environment(\.scenePhase) private var scenePhase
    @State private var askedAt: ContinuousClock.Instant?

    /// The playing song's id when its cover should be asked for: it has none, or the address it holds names an item
    /// that is neither the song nor its album, which is what a song that became a library copy keeps from before.
    private var songToAskFor: String? {
        guard let track = player.currentTrack else { return nil }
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
            // by its id: the answer names the cover the song has now, and the player takes it (`CoverVersions`).
            .task(id: songToAskFor) {
                guard let id = songToAskFor, let library = accounts.currentMusicConnection?.musicLibrary else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                _ = try? await library.songDetail(id: id)
            }
            // Back in the app, the playing song is asked for again, at most once a minute: its answer names
            // its cover's newest version, which the player and every page then show.
            .onChange(of: scenePhase) {
                guard scenePhase == .active, let track = player.currentTrack,
                      let library = accounts.currentMusicConnection?.musicLibrary else { return }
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
