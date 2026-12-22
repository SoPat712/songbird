import Ambience
import DesignSystem
import LyricsKit
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Full-screen lyrics, artwork, liner notes and the playback queue.
struct NowPlayingView: View {
    let initiallyShowsLyrics: Bool?
    let onSearch: @MainActor () -> Void
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(LyricsPrefetcher.self) private var lyricsPrefetcher: LyricsPrefetcher?
    @Environment(NowPlayingLyricsLoader.self) private var sharedLyricsLoader: NowPlayingLyricsLoader?
    @Environment(SubsonicLyricsLoader.self) private var subsonicLyricsLoader: SubsonicLyricsLoader?
    @Environment(LibraryPlaybackCoordinator.self) private var playbackCoordinator: LibraryPlaybackCoordinator?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverIsRunning
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.lyricsKaraokeControls) private var karaokeControls
    @State private var mode = NowPlayingMode.lyrics
    /// Where turning lyrics off goes: back to the queue when they were opened from it, otherwise the cover.
    @State private var lyricsReturnMode = NowPlayingMode.cover
    /// The up-next card over the lyrics is on screen, so the coming song's colors grow out of it.
    @State private var upNextCardShows = false
    @State private var upNextLyricsInset: CGFloat = 0
    /// Lyrics and Up next in the order they were opened, so closing one returns to the other when it was open first.
    @State private var pageTrail = NowPlayingPageTrail<NowPlayingMode>()
    /// The sideways drag that the title and the cover follow together.
    @State private var songSwipe = NowPlayingSongSwipe()
    /// Told of every switch and song change, so rows being built out of sight wait for the screen to rest.
    @State private var stillness = NowPlayingStillness()
    @State private var headerIsCompact = true
    @State private var coverIsCompact = true
    @State private var compactHeaderOpacity = 1.0
    @State private var expandedHeaderOpacity = 0.0
    @State private var headerTask: Task<Void, Never>?
    @State private var showsNotes = false
    /// Whether the phone's lyrics and Up next last filled the screen or sat beside the cover.
    @AppStorage("nowPlaying.paneIsFull") private var paneIsFull = false
    /// The cover without its buttons, after a tap on it.
    @State private var coverControlsAreHidden = false
    /// The playing song has no lyrics: the page stays on its cover and says so. Kept while the next song's load.
    @State private var songLacksLyrics = false
    @State private var stageLook = NowPlayingStageLook()
    @State private var stageNameHeight: CGFloat = 51
    @State private var stageBarHeight: CGFloat = 104
    @State private var showsPlayOn = false
    @State private var showsDrivingMode = false
    @State private var lyricsPane = NowPlayingPanePresentation()
    @State private var lyricsReveal = LyricsReveal.hidden
    /// Opening in lyrics, the rows join once the sheet is up (see `revealLyricsAfterOpening`).
    @State private var lyricsWaitForOpening = true
    @State private var lyricsOpeningTask: Task<Void, Never>?
    /// The lyrics and Up next that wait out of sight are built once the sheet is up (see `mountHiddenPanesAfterOpening`).
    @State private var hiddenPanesWaitForOpening = true
    @State private var hiddenPanesTask: Task<Void, Never>?
    @State private var queuePane = NowPlayingPanePresentation()
    @State private var paneRiseID: UUID?
    @State private var paneCoverTransition: NowPlayingCoverTransition?
    @State private var queuePresentation = QueuePresentation()
    @State private var notesPane = NowPlayingPanePresentation()
    @State private var modeTask: Task<Void, Never>?
    @State private var coverReadyAt: ContinuousClock.Instant?
    @State private var wideLayoutIsActive = false
    @State private var tabletContentMode = NowPlayingMode.lyrics
    @State private var stageScrollPosition = ScrollPosition(edge: .top)
    /// The compact title row's height, which sets the stage's compact header height (at least the compact cover's side).
    @State private var compactHeaderRowHeight: CGFloat = NowPlayingCoverGeometry.compactSide
    @State private var expandedHeaderHeight: CGFloat = 100
    @State private var controlsHeight: CGFloat = 200
    @State private var portraitPaneControlsHeight: CGFloat?
    @State private var controlsHeightIsMeasured = false
    @State private var controlsHeightWasLandscape = false
    @State private var showsTimingPill = false
    /// The timing bar's measured height; it grows past its usual height only at accessibility text sizes.
    @State private var timingBarHeight = LyricsTimingBar.totalHeight
    @State private var controlsAreHidden = false
    @State private var coverWasManuallyHidden = false
    @State private var landscapeHeaderHeight: CGFloat = 56
    @State private var phoneStageSize = CGSize.zero
    /// The stage height in artwork view, where the panel sits below the stage. Lyrics view floats the panel
    /// over a taller stage; centering on that height made the cover jump the moment lyrics were chosen.
    @State private var artworkStageHeight: CGFloat?
    @State private var lyricsViewport = LyricsViewportSnapshot()
    @State private var scrubPreview = NowPlayingScrubPreview()
    @State private var touch = NowPlayingTouchState()
    @State private var controlHold = NowPlayingControlHold()
    @State private var idleTask: Task<Void, Never>?
    @State private var switchControlIsRunning = UIAccessibility.isSwitchControlRunning
    @State private var isVisible = false
    @State private var lyricsAreBrowsing = false
    @State private var failureAnnouncements = PlaybackFailureAnnouncements()
    @State private var showsSleepTimer = false
    @State private var fallbackLyricsLoader = NowPlayingLyricsLoader()
    @State private var detail: SongDetail?
    @State private var detailIsLoading = true
    @State private var albumTrackCount: Int?
    @State private var albumCounts: [String: Int] = [:]
    /// The next song's details, loaded while this one plays: a skip shows the album's year and "of N" straight
    /// away instead of adding them half a second later.
    @State private var upcomingDetail: NowPlayingUpcomingDetail?
    @State private var albumCountsSource: LibrarySourceID?
    @State private var palette = ArtworkPalette.nowPlayingFallback
    @State private var prefetchedPalette: NowPlayingPrefetchedPalette?
    @State private var activeRequest: NowPlayingRequest?
    @State private var favoriteOverride: Bool?
    @State private var favoriteRequest: UUID?
    @State private var showsFavoriteError = false
    @State private var songMenuPresentation: NowPlayingSongMenuPresentation?
    @State private var songMenuRouter = BrowseRouter()
    @State private var songMenuDestination: NowPlayingBrowseDestination?
    @State private var songPlaybackCoordinator = LibraryPlaybackCoordinator()
    @State private var downloads = DownloadManager.shared
    @State private var playPauseFeedback = false
    @AppStorage(NowPlayingBeatLevels.settingKey) private var colorsMoveWithMusic = true
    #if DEBUG
    @State private var debugArtworkIsReady = false
    @State private var debugModeCycleTask: Task<Void, Never>?
    #endif

    private var foreground: Color { palette.primaryText }
    private var palettePrefetchURL: URL? {
        guard player.remoteDeviceName == nil else { return nil }
        if player.crossfade != nil { return player.currentTrack?.artworkURL }
        guard player.playbackSettings.crossfadeSeconds > 0,
            let next = player.queue.peekNext()
        else { return nil }
        let sameAlbum = player.currentTrack?.albumId != nil && player.currentTrack?.albumId == next.albumId
        guard player.playbackSettings.crossfadeInsideAlbums || !sameAlbum else { return nil }
        return next.artworkURL
    }
    private var ambientCrossfade: AmbientCrossfade? {
        guard let crossfade = player.crossfade, crossfade.nextTrackID == player.currentTrack?.id else { return nil }
        let anchor = player.timingAnchor
        return AmbientCrossfade(
            id: crossfade.id,
            progress: crossfade.progress(at: anchor.position(at: PlaybackTimingAnchor.currentHostTime)),
            duration: crossfade.duration, rate: anchor.rate
        )
    }
    private var crossfadePalette: ArtworkPalette? {
        guard player.crossfade != nil else { return nil }
        if player.currentTrack?.artworkURL == nil { return .nowPlayingFallback }
        guard prefetchedPalette?.url == player.currentTrack?.artworkURL else { return nil }
        return prefetchedPalette?.palette
    }
    private var lyricsLoader: NowPlayingLyricsLoader { sharedLyricsLoader ?? fallbackLyricsLoader }
    private var fallbackLyricsRequest: NowPlayingLyricsRequest? {
        guard sharedLyricsLoader == nil, accounts.currentServerKind != .subsonic else { return nil }
        let itemId = player.currentTrack?.id
        return NowPlayingLyricsRequest(
            itemId: itemId,
            source: ItemFactsConnectionID(
                accountId: accounts.currentAccountId, connection: accounts.currentConnection,
                capabilities: accounts.currentCapabilities
            ),
            allstarrRich: accounts.currentCapabilities?.supports(.lyricsRich) == true,
            selection: itemId.flatMap { factsStore?.lyricsSources(for: $0)?.chosen },
            generation: factsStore?.generation,
            revision: lyricsPrefetcher?.revision,
            isOffline: downloads.accountId == accounts.currentAccountId && downloads.isOffline,
            isDownloaded: downloads.accountId == accounts.currentAccountId
                && itemId.map { downloads.isDownloaded($0) } == true
        )
    }
    private var supportsLyrics: Bool { accounts.musicFeatures.showsLyrics }
    /// The loaders hear of a new song a moment after the player has moved to it. Until then their lyrics are the last
    /// song's, and the lyrics pane, rebuilt for the new song, showed them against the new song's clock: at the end of
    /// every song the old lyrics jumped to their top. They count as still loading instead.
    private var lyricsFollowTheSong: Bool {
        let itemID = player.currentTrack?.id
        return accounts.currentServerKind == .subsonic
            ? subsonicLyricsLoader?.follows(itemID) ?? false : lyricsLoader.follows(itemID)
    }
    private var lyrics: Lyrics? {
        guard supportsLyrics, lyricsFollowTheSong else { return nil }
        return accounts.currentServerKind == .subsonic ? subsonicLyricsLoader?.lyrics : lyricsLoader.lyrics
    }
    private var lyricsState: NowPlayingLyricsLoader.State {
        guard lyricsFollowTheSong else { return .idle }
        return accounts.currentServerKind == .subsonic ? subsonicLyricsLoader?.state ?? .idle : lyricsLoader.state
    }
    /// Timing can be nudged for lyrics that follow the song.
    private var canAdjustTiming: Bool { lyrics.map { $0.timing != .plain && !$0.lines.isEmpty } ?? false }
    private var lyricsAreLoading: Bool {
        guard supportsLyrics else { return false }
        let isLoading =
            accounts.currentServerKind == .subsonic ? subsonicLyricsLoader?.isLoading == true : lyricsLoader.isLoading
        return (lyricsFollowTheSong && isLoading) || (lyricsState == .idle && player.currentTrack != nil)
    }
    private var showsLyrics: Bool { mode == .lyrics }
    private var showsQueue: Bool { mode == .queue }
    private var queueIsOnScreen: Bool { presentedPane == .queue }
    private var queueHeaderTrack: PlayableTrack? { queuePresentation.queue?.current?.track ?? player.currentTrack }
    private var isPhoneLandscape: Bool { verticalSizeClass == .compact && !isPadDevice }
    /// The phone's player, whose pieces move between a cover page, half and full lyrics. An iPad uses it in a narrow
    /// window. The largest text sizes keep a page that scrolls, and a wide window has its own layout.
    private var usesStage: Bool { !wideLayoutIsActive && !dynamicTypeSize.isAccessibilitySize }
    private var stageSize: NowPlayingStageSize {
        guard mode.isCompact, !(mode == .lyrics && songLacksLyrics) else { return .cover }
        return paneIsFull ? .full : .half
    }
    private var stageBarIsShown: Bool { stageSize == .full && !(showsLyrics && controlsAreHidden) }
    private var usesNextCardLayout: Bool { usesStage }
    private var usesRetainedCoverLayout: Bool { usesNextCardLayout && !reduceMotion }
    private var paneControlsHeight: CGFloat {
        usesRetainedCoverLayout ? portraitPaneControlsHeight ?? controlsHeight : controlsHeight
    }
    private var landscapeCoverIsHidden: Bool { isPhoneLandscape && showsLyrics && coverWasManuallyHidden }
    private var usesScrollingLandscapeLayout: Bool { isPhoneLandscape && dynamicTypeSize >= .xxLarge }
    private var canChooseLyrics: Bool {
        AllstarrPresentation.supports(
            AllstarrFixDestination.wrongLyrics.feature,
            isAllstarr: accounts.currentConnection?.isAllstarr == true,
            capabilities: accounts.currentCapabilities
        )
    }
    private var canAnnouncePlaybackFailure: Bool {
        isVisible && voiceOverIsRunning && scenePhase == .active && !lyricsAreBrowsing
            && !showsSleepTimer && !showsFavoriteError && songMenuPresentation == nil && songMenuDestination == nil
    }
    /// On screen and not closing, for work put off until after opening (`NowPlayingClosing`).
    private var staysOpen: Bool { isVisible && !NowPlayingClosing.hasBegun }
    /// A finger is on the screen or on a panel control.
    private var isTouching: Bool { touch.fingerIsDown || touch.controlIsHeld }
    /// The controls make room only for lyrics to read; over a loading, failed or offline message they stay
    /// (offline, the controls hid over "Lyrics failed").
    /// Only while audio is really playing: a song still loading, buffering or waiting for its connection keeps the
    /// controls up, where the listener is watching for it to start.
    private var canHideControls: Bool {
        isVisible && mode == .lyrics && (!usesStage || stageSize == .full)
            && player.isPlaying && player.status == .playing && !player.isWaitingForConnection
            && scenePhase == .active
            && lyrics?.lines.isEmpty == false
            && !wideLayoutIsActive
            && !dynamicTypeSize.isAccessibilitySize && !voiceOverIsRunning && !switchControlIsRunning
            && !showsSleepTimer && songMenuPresentation == nil && songMenuDestination == nil
    }
    private var canManuallyHideControls: Bool {
        isVisible && showsLyrics && !wideLayoutIsActive && scenePhase == .active && (!usesStage || stageSize == .full)
            && !showsSleepTimer && songMenuPresentation == nil && songMenuDestination == nil
    }
    private var writtenBy: [String] {
        var seen: Set<String> = []
        return (detail?.credits ?? []).flatMap { credit -> [String] in
            let role = credit.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let roles = role.split { !$0.isLetter }
            let isWritingCredit =
                ["written by", "lyrics by", "composed by"].contains(role)
                || roles.contains(where: { ["composer", "lyricist", "writer", "songwriter"].contains(String($0)) })
            guard isWritingCredit else { return [] }
            return credit.names.compactMap { name in
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { return nil }
                return name
            }
        }
    }
    private var facts: ItemFacts? { player.currentTrack.flatMap { factsStore?.facts(for: $0.id) } }
    private var isFavorite: Bool {
        guard let track = player.currentTrack else { return false }
        return favoriteOverride ?? factsStore?.isFavorite(for: track.id)
            ?? detail?.song.isFavorite ?? false
    }
    private var opensInLyrics: Bool {
        let defaults = UserDefaults.standard
        guard let accountId = accounts.currentAccountId,
            let value = defaults.object(forKey: "nowPlaying.opensInLyrics.\(accountId.uuidString)") as? Bool
        else {
            return defaults.object(forKey: "nowPlaying.opensInLyrics") as? Bool ?? true
        }
        return value
    }

    init(initiallyShowsLyrics: Bool? = nil, onSearch: @escaping @MainActor () -> Void = {}) {
        self.initiallyShowsLyrics = initiallyShowsLyrics
        self.onSearch = onSearch
    }

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingView")
        #if DEBUG
        // `-SongbirdDebugPlayerChanges`: what made each redraw of the whole player, with the time, for the app log.
        let _ = NowPlayingDebugChanges.isOn ? DebugHitchProbe.note("player body") : ()
        let _ = NowPlayingDebugChanges.isOn ? Self._printChanges() : ()
        #endif
        let connection = accounts.currentMusicConnection
        let request = NowPlayingRequest(
            trackID: player.currentTrack?.id,
            albumID: player.currentTrack?.albumId,
            source: LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection),
            richLyrics: accounts.currentCapabilities?.supports(.lyricsRich) == true
        )
        let lyricsRequest = fallbackLyricsRequest
        // Split in two so the modifier chain type-checks in reasonable time.
        observedScreen
            .onChange(of: songMenuRouter.path) {
                if let artist = songMenuRouter.path.last?.base as? ArtistSummary {
                    songMenuDestination = .artist(artist)
                } else if let album = songMenuRouter.path.last?.base as? AlbumSummary {
                    songMenuDestination = .album(album)
                } else {
                    return
                }
                songMenuRouter.path = []
            }
            .onChange(of: facts?.saved) {
                if favoriteRequest == nil, favoriteOverride == facts?.saved { favoriteOverride = nil }
            }
            .onChange(of: factsStore?.generation) {
                favoriteOverride = nil
                favoriteRequest = nil
                showsFavoriteError = false
            }
            .task(id: NowPlayingFactsRequest(itemId: player.currentTrack?.id, generation: factsStore?.generation)) {
                guard let itemId = player.currentTrack?.id else { return }
                prepareNowPlayingBatch(player: player, accounts: accounts)
                factsStore?.request([itemId])
                await factsStore?.loadSupplemental(for: itemId)
            }
            .task(id: request) {
                await load(request, connection: connection)
            }
            .task(id: lyricsRequest) {
                guard sharedLyricsLoader == nil, !Task.isCancelled, let lyricsRequest else { return }
                prepareNowPlayingBatch(player: player, accounts: accounts)
                lyricsLoader.update(lyricsRequest, connection: connection?.jellyfin, prefetcher: lyricsPrefetcher)
            }
            .task(
                id: NowPlayingPaletteRequest(
                    url: player.currentTrack?.artworkURL,
                    cover: ArtworkPipeline.shared.currentCover(player.currentTrack?.artworkURL),
                    isActive: isVisible && scenePhase == .active
                )
            ) {
                guard isVisible, scenePhase == .active else { return }
                #if DEBUG
                debugArtworkIsReady = false
                #endif
                let url = player.currentTrack?.artworkURL
                let loaded: ArtworkPalette
                if let prefetchedPalette, prefetchedPalette.url == url,
                    prefetchedPalette.cover == ArtworkPipeline.shared.currentCover(url)
                {
                    loaded = prefetchedPalette.palette
                } else {
                    loaded = await ArtworkPalette.load(from: url)?.nowPlaying ?? .nowPlayingFallback
                }
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 1.5)) {
                    palette = loaded
                }
                #if DEBUG
                // The palette load shares the artwork cache and doesn't wait for lyrics.
                debugArtworkIsReady = true
                #endif
            }
            .task(id: upcomingRequest(source: request.source)) {
                await prefetchUpcoming(upcomingRequest(source: request.source), connection: connection)
            }
            .task(
                id: NowPlayingPaletteRequest(
                    url: palettePrefetchURL,
                    cover: ArtworkPipeline.shared.currentCover(palettePrefetchURL),
                    isActive: isVisible && scenePhase == .active
                )
            ) {
                let cover = ArtworkPipeline.shared.currentCover(palettePrefetchURL)
                guard isVisible, scenePhase == .active,
                    let url = palettePrefetchURL, prefetchedPalette?.url != url || prefetchedPalette?.cover != cover
                else { return }
                let loaded = await ArtworkPalette.load(from: url)
                guard !Task.isCancelled else { return }
                prefetchedPalette = NowPlayingPrefetchedPalette(
                    url: url, cover: cover, palette: loaded?.nowPlaying ?? .nowPlayingFallback)
            }
            #if DEBUG
        .onChange(of: debugRouteIsReady, initial: true) {
            if debugRouteIsReady, let route = UITestSupport.route {
                UITestRouteSession.shared.loaded(route.name)
            }
        }
        .task {
            guard UITestSupport.route?.name == "sleep-timer" else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            showsSleepTimer = true
        }
            #endif
            .sheet(isPresented: $showsSleepTimer) {
                SleepTimerView(palette: palette)
                    .preferredColorScheme(.dark)
                    #if DEBUG
                .debugRouteLoaded("sleep-timer")
                    #endif
            }
            .sheet(item: $songMenuPresentation) { presentation in
                switch presentation.destination {
                case .playlist:
                    AddToPlaylistSheet(songs: [presentation.song])
                case .details:
                    SongDetailsSheet(song: presentation.song, style: .nowPlaying)
                        .environment(songMenuRouter)
                case .wrongSong:
                    AllstarrFixSheet(track: presentation.song.track, destination: .wrongSong)
                case .wrongLyrics:
                    AllstarrFixSheet(track: presentation.song.track, destination: .wrongLyrics)
                case .report:
                    AllstarrFixSheet(track: presentation.song.track, destination: .report)
                }
            }
            .sheet(item: $songMenuDestination) { destination in
                NowPlayingBrowseView(destination: destination)
                    .environment(playbackCoordinator ?? songPlaybackCoordinator)
            }
            .alert("Couldn't save favorite", isPresented: $showsFavoriteError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Your change wasn't saved. Try again.")
            }
            .sensoryFeedback(.impact(weight: .light), trigger: playPauseFeedback)
            .accessibilityAction(.escape) { dismiss() }
            .background {
                Button("Search") {
                    dismiss()
                    onSearch()
                }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
                .accessibilityHidden(true)
            }
            .preferredColorScheme(.dark)
    }

    private var observedScreen: some View {
        GeometryReader { geometry in
            ZStack {
                palette.background.ignoresSafeArea()
                if !NowPlayingDebugSkip.skips("background") {
                    AmbientBackground(
                        artworkURL: player.currentTrack?.artworkURL,
                        palette: palette,
                        isPlaying: player.isPlaying,
                        dimming: showsQueue ? 0.10 : 0.08,
                        legibilityRegion: legibilityRegion(
                            width: geometry.size.width, isSideways: stageIsSideways(geometry.size)),
                        crossfadePalette: crossfadePalette,
                        crossfade: ambientCrossfade,
                        levels: colorsMoveWithMusic ? NowPlayingBeatLevels.following(player) : nil,
                        place: .shared, spreadsFromCard: showsQueue || upNextCardShows
                    )
                }
                if usesTabletLayout, geometry.size.width >= 700, !dynamicTypeSize.isAccessibilitySize {
                    tabletScreen
                        .ignoresSafeArea(.container)
                } else if usesStage {
                    stageScreen(size: geometry.size, safeArea: geometry.safeAreaInsets)
                } else if usesScrollingLandscapeLayout {
                    if showsQueue {
                        accessibleScreen(size: geometry.size)
                    } else {
                        accessibleLandscapeScreen(size: geometry.size)
                    }
                } else if dynamicTypeSize.isAccessibilitySize {
                    accessibleScreen(size: geometry.size)
                } else {
                    phoneScreen(size: geometry.size, bottomInset: geometry.safeAreaInsets.bottom)
                }
            }
            .overlay(alignment: .bottom) {
                if showsLyrics, !wideLayoutIsActive, !usesStage || stageSize == .full {
                    // Clear of the Home indicator's swipe zone: the old hint sat inside it and swipes went Home. It
                    // stays in the tree and rides the panel: it travels as far as the panel does, on the panel's own
                    // curve, so it is carried up ahead of the returning panel's top edge while it fades, and set
                    // back down as the panel leaves. On a curve of its own it moved slower than the panel, which
                    // slid over it.
                    NowPlayingControlsHandle(
                        isShown: controlsAreHidden,
                        travel: usesStage ? 36 : controlsHeight + geometry.safeAreaInsets.bottom + 16,
                        bottomInset: geometry.safeAreaInsets.bottom, color: foreground, onShowControls: showControls
                    )
                }
            }
            .onChange(
                of: usesTabletLayout && geometry.size.width >= 700 && !dynamicTypeSize.isAccessibilitySize,
                initial: true
            ) { _, value in
                wideLayoutIsActive = value
                settleMode()
            }
        }
        .foregroundStyle(foreground)
        .environment(songMenuRouter)
        .environment(songSwipe)
        .environment(\.lyricsArtworkPalette, palette)
        .environment(\.lyricsAnnouncementsAreSuppressed, failureAnnouncements.isAnnouncing)
        .environment(\.lyricsViewportSnapshot, lyricsViewport)
        .environment(\.nowPlayingStillness, stillness)
        .environment(\.nowPlayingScrubPreview, scrubPreview)
        .onAppear {
            isVisible = true
            NowPlayingClosing.hasBegun = false
            songSwipe.willArrive = { [queuePresentation] in queuePresentation.arrivesBySwipe = true }
            switchControlIsRunning = UIAccessibility.isSwitchControlRunning
            lyricsWaitForOpening = true
            hiddenPanesWaitForOpening = true
            setInitialMode((initiallyShowsLyrics ?? opensInLyrics) ? .lyrics : .cover)
            // Opening in lyrics, Up next waits until the rows' entrance has played.
            mountHiddenPanesAfterOpening(delay: .milliseconds(presentedPane == .lyrics ? 1600 : 450))
            revealLyricsAfterOpening()
            #if DEBUG
            applyDebugRouteMode()
            DebugFrameRecorder.startIfRequested(player: player)
            // `-SongbirdDebugTimingBar`: opens the timing bar once the lyrics are in, for screenshots of it.
            if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTimingBar") {
                Task {
                    for _ in 0..<40 where !canAdjustTiming { try? await Task.sleep(for: .milliseconds(250)) }
                    if canAdjustTiming { showTimingPill() }
                }
            }
            debugModeCycleTask?.cancel()
            debugModeCycleTask = Task { await cycleDebugModes() }
            #endif
            restartIdleTimer()
        }
        .onChange(of: opensInLyrics) { selectMode(opensInLyrics ? .lyrics : .cover) }
        .onChange(of: supportsLyrics) {
            if !supportsLyrics, mode == .lyrics { selectMode(.cover) }
        }
        .onChange(of: player.currentTrack?.id) {
            stillness.moved()
            songSwipe.songChanged(to: player.currentTrack?.id)
            showControls()
            if player.currentTrack == nil { dismiss() }
        }
        .modifier(
            QueuePresentationSync(
                presentation: queuePresentation, queue: player.queue, isLoadingAutoplay: player.isLoadingAutoplay,
                isPresented: queueIsOnScreen, reduceMotion: reduceMotion
            )
        )
        .onChange(of: canHideControls) {
            if canHideControls { restartIdleTimer() } else { showControls() }
        }
        .modifier(KaraokeIdleTimerReset(controls: karaokeControls) { restartIdleTimer() })
        // What the pages under Now Playing say in their pill, said here too, since this cover hides it: an add to
        // the library ("Adding …", added, couldn't add) and what the player did by itself (a song it couldn't
        // play and skipped, a weaker line). An add started from the player showed nothing until it was closed.
        .additionNotice(factsStore?.additionUpdate, playback: player.playbackNotice)
        .onChange(of: player.playbackFailure) {
            // Playback that stopped shows an alert, which VoiceOver reads by itself.
            guard voiceOverIsRunning, let failure = player.playbackFailure, failure.skipped else { return }
            failureAnnouncements.receive(id: failure.id, message: failure.message)
            announcePlaybackFailure()
        }
        .modifier(NowPlayingFailureAlert(isActive: isVisible))
        .onChange(of: canAnnouncePlaybackFailure) {
            announcePlaybackFailure()
        }
        .onChange(of: voiceOverIsRunning) {
            if !voiceOverIsRunning { failureAnnouncements = PlaybackFailureAnnouncements() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.announcementDidFinishNotification)) {
            notification in
            guard let message = notification.userInfo?[UIAccessibility.announcementStringValueUserInfoKey] as? String
            else { return }
            failureAnnouncements.announcementFinished(message)
            announcePlaybackFailure()
        }
        .onChange(of: reduceMotion) { settleMode() }
        .onChange(of: isPhoneLandscape) { settlePhoneRotation() }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.switchControlStatusDidChangeNotification))
        { _ in
            switchControlIsRunning = UIAccessibility.isSwitchControlRunning
        }
        .modifier(
            NowPlayingPanelTouchHandling(
                touch: touch, panelIsVisible: !controlsAreHidden || (usesStage && stageSize != .full),
                onTouchChange: { isActive in updateTouching { touch.fingerIsDown = isActive } }
            )
        )
        .gesture(NowPlayingEdgeDismiss { dismiss() })
        .simultaneousGesture(
            DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { value in
                guard controlsAreHidden, touch.revealStripBounds.contains(value.startLocation) else { return }
                handleLyricsControlsEvent(.bottomEdgeSwipe(upwardTravel: -value.translation.height))
            },
            including: controlsAreHidden ? .all : .subviews
        )
        .onDisappear {
            isVisible = false
            modeTask?.cancel()
            headerTask?.cancel()
            lyricsOpeningTask?.cancel()
            hiddenPanesTask?.cancel()
            idleTask?.cancel()
            #if DEBUG
            debugModeCycleTask?.cancel()
            #endif
        }
    }

    private var tabletScreen: some View {
        NowPlayingTabletLayout(color: foreground, onDismiss: { dismiss() }) { side in
            if let track = player.currentTrack {
                VStack(alignment: .leading, spacing: 20) {
                    if queueIsOnScreen {
                        Button {
                            selectMode(.details)
                        } label: {
                            ArtworkImage(
                                url: (queueHeaderTrack ?? track).artworkURL, cornerRadius: SongbirdRadius.coverHeroLarge
                            )
                            .frame(width: side, height: side)
                            .id(queuePresentation.queue?.current?.id)
                            .transition(QueueSongTransition(presentation: queuePresentation, isHeader: true))
                        }
                        .buttonStyle(.plain)
                        .shadow(color: .black.opacity(0.5), radius: 30, y: 30)
                        .accessibilityLabel("Show liner notes")
                    } else {
                        NowPlayingArtworkView(
                            track: track, detail: detail, lyrics: lyrics, isLoading: detailIsLoading,
                            palette: palette, showsNotes: .constant(false), side: side, isTabletLayout: true,
                            onActivate: { selectMode(mode == .details ? tabletContentMode : .details) }
                        )
                        .cover(side: side)
                    }
                    header(track, compact: false, tablet: true)
                    NowPlayingTabletTransport(
                        playbackID: player.queue.current?.id, track: track,
                        duration: player.duration, quality: detail?.quality,
                        isPlaying: player.isPlaying,
                        canGoNext: player.queue.peekNext() != nil || player.queue.repeatMode == .all,
                        color: foreground, onSeek: player.seek, onPrevious: player.previous,
                        onTogglePlayPause: {
                            player.togglePlayPause()
                            playPauseFeedback.toggle()
                        }, onNext: player.next
                    )
                }
            }
        } panel: {
            paneContent
        } modes: {
            NowPlayingTabletModes(
                showsLyrics: tabletContentMode == .lyrics, color: foreground,
                background: palette.background,
                onLyrics: { selectMode(.lyrics) },
                onQueue: { selectMode(.queue) },
                palette: palette,
                sleepTimer: player.sleepTimer,
                onWrongLyrics: canChooseLyrics ? presentWrongLyrics : nil,
                onAdjustTiming: canAdjustTiming ? showTimingPill : nil,
                supportsLyrics: supportsLyrics
            )
        }
    }

    private func legibilityRegion(width: CGFloat, isSideways: Bool) -> CGRect {
        if usesTabletLayout, width >= 700, !dynamicTypeSize.isAccessibilitySize {
            return CGRect(x: 0.47, y: 0.12, width: 0.53, height: 0.88)
        }
        if usesStage, stageSize != .full {
            return isSideways
                ? CGRect(x: 0.47, y: 0, width: 0.53, height: 1) : CGRect(x: 0, y: 0.52, width: 1, height: 0.48)
        }
        let textFillsThePage = showsLyrics || showsQueue || dynamicTypeSize.isAccessibilitySize
        return CGRect(x: 0, y: textFillsThePage ? 0.14 : 0.52, width: 1, height: textFillsThePage ? 0.86 : 0.48)
    }

    // MARK: The phone's stage

    private func stageGeometry(size: CGSize, bottomInset: CGFloat) -> NowPlayingStageGeometry {
        NowPlayingStageGeometry(
            size: CGSize(width: size.width, height: size.height + bottomInset), bottomInset: bottomInset,
            isSideways: stageIsSideways(size), nameHeight: stageNameHeight
        )
    }

    /// An iPad's narrow window can still be wider than it is tall.
    private func stageIsSideways(_ size: CGSize) -> Bool { isPhoneLandscape || (isPadDevice && size.width > size.height) }

    private func stageScreen(size: CGSize, safeArea: EdgeInsets) -> some View {
        let geometry = stageGeometry(size: size, bottomInset: safeArea.bottom)
        let barHeight = stageBarIsShown ? stageBarHeight : nil
        return ZStack(alignment: .top) {
            if let track = player.currentTrack {
                stageHost(track, geometry: geometry, barHeight: barHeight)
                stageUpNextCard(geometry.placement(stageSize == .cover ? .half : stageSize).pane)
                if songLacksLyrics, showsLyrics {
                    let name = geometry.placement(.cover).name
                    Text("No lyrics for this song")
                        .font(.body)
                        .foregroundStyle(foreground.opacity(0.6))
                        .frame(width: name.width, alignment: .leading)
                        .offset(x: name.midX - geometry.size.width / 2, y: name.maxY + 18)
                        .transition(.opacity)
                }
            }
            NowPlayingGrabber(color: foreground, dismiss: { dismiss() })
                .padding(.top, -5)
                .offset(y: geometry.isSideways ? -8 : -NowPlayingGrabber.portraitRaise)
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        .overlay(alignment: .bottom) {
            if let karaokeControls, karaokeControls.modelAvailable {
                KaraokeMixerCard(controls: karaokeControls, foreground: foreground)
                    .frame(maxWidth: 420)
                    .modifier(KaraokePanelControls(foreground: foreground))
                    .padding(.horizontal, 16)
                    .padding(.bottom, max(12, safeArea.bottom) + (barHeight.map { $0 + 8 } ?? 0))
            }
        }
        .overlay(alignment: .bottom) {
            if stageSize == .full, controlsAreHidden {
                // A swipe up that starts in this band, above the Home indicator's zone, brings the controls back.
                Color.clear
                    .frame(height: 110)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .global)
                    } action: {
                        touch.revealStripBounds = $0
                    }
                    // The surrounding gestures observe this strip without covering the follow button.
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(NowPlayingTransition.fade, value: songLacksLyrics && showsLyrics)
        .ignoresSafeArea(.container, edges: .bottom)
        .sheet(isPresented: $showsPlayOn) { PlayOnSheet(track: player.currentTrack, palette: palette) }
        .fullScreenCover(isPresented: $showsDrivingMode) { DrivingModeView() }
        .onChange(of: stageLyricsResolution, initial: true) { _, resolution in
            // The page keeps its shape while the next song's lyrics are looked up.
            switch resolution {
            case .loading: break
            case .none: songLacksLyrics = true
            case .some: songLacksLyrics = false
            }
        }
    }

    private enum StageLyricsResolution { case loading, none, some }

    private var stageLyricsResolution: StageLyricsResolution {
        if lyricsAreLoading { return .loading }
        guard lyricsState != .failed, lyricsState != .waiting else { return .some }
        let hasWords = lyrics?.lines.contains { !$0.text.allSatisfy(\.isWhitespace) } == true
        return hasWords ? .some : .none
    }

    private func stageHost(
        _ track: PlayableTrack, geometry: NowPlayingStageGeometry, barHeight: CGFloat?
    ) -> some View {
        let headerTrack = queueIsOnScreen ? queueHeaderTrack ?? track : track
        let isReadAloud = voiceOverIsRunning || switchControlIsRunning
        return NowPlayingStageHost(
            state: NowPlayingStageState(
                geometry: geometry, size: stageSize, showsQueue: stagePaneIsQueue,
                showsCoverControls: !coverControlsAreHidden || isReadAloud, showsBar: stageBarIsShown,
                barHeight: stageBarHeight, isTurned: showsNotes, canPull: stagePaneIsQueue || !songLacksLyrics,
                reduceMotion: reduceMotion
            ),
            look: stageLook,
            actions: NowPlayingStageActions(
                onSize: resizeStage, onTurn: { showsNotes = $0 }, onControlsFrame: { touch.controlsBounds = $0 }
            ),
            cover: NowPlayingStageCover(
                track: track, detail: detail, lyrics: lyrics, isLoading: detailIsLoading, palette: palette,
                showsNotes: showsNotes, isSmall: stageSize == .full, look: stageLook, onTap: tapStageCover,
                onTurn: { showsNotes.toggle() }
            )
            .simultaneousGesture(portraitHeaderDismiss),
            coverControls: NowPlayingStageCoverControls(
                controls: stageControls(color: .white, look: stageLook), look: stageLook, onTap: tapStageCover
            )
            .simultaneousGesture(portraitHeaderDismiss),
            name: NowPlayingStageName(
                track: headerTrack, entryID: queuePresentation.queue?.current?.id, presentation: queuePresentation,
                detail: detail, color: foreground, artistMenu: stageArtistMenu(headerTrack),
                onHeightChange: { stageNameHeight = $0 }
            )
            .simultaneousGesture(portraitHeaderDismiss),
            buttons: stageButtons(headerTrack),
            lyrics: stageLyrics(geometry, barHeight: barHeight),
            queue: stageQueue,
            bar: NowPlayingStageBar(
                controls: stageControls(color: foreground), background: palette.background,
                onHeightChange: { stageBarHeight = $0 }
            )
        )
        // In an iPad's narrow window the pieces look and behave as they do on a phone.
        .environment(\.isPadDevice, false)
        .environment(\.usesTabletLayout, false)
        .environment(
            \.reportsControlHold, controlHold.reporting { isHeld in updateTouching { touch.controlIsHeld = isHeld } }
        )
        .onDisappear { touch.controlsBounds = .zero }
    }

    /// On the cover page, the pane last shown waits out of sight, so it is there when a pull brings it in.
    private var stagePaneIsQueue: Bool {
        mode == .queue || (!mode.isCompact && tabletContentMode == .queue) || !supportsLyrics
    }

    private func stageControls(color: Color, look: NowPlayingStageLook? = nil) -> NowPlayingStageControls {
        NowPlayingStageControls(
            playbackID: player.queue.current?.id, duration: player.duration, quality: detail?.quality,
            isPlaying: player.isPlaying,
            canGoNext: player.queue.peekNext() != nil || player.queue.repeatMode == .all,
            showsLyrics: showsLyrics, showsQueue: showsQueue, supportsLyrics: supportsLyrics,
            track: player.currentTrack, color: color, look: look, onSeek: player.seek, onPrevious: player.previous,
            onTogglePlayPause: {
                player.togglePlayPause()
                playPauseFeedback.toggle()
            },
            onNext: player.next,
            // Either button, once lit, leaves only the cover.
            onToggleLyrics: { selectMode(showsLyrics ? .cover : .lyrics) },
            onToggleQueue: { selectMode(showsQueue ? .cover : .queue) },
            onWrongLyrics: canChooseLyrics ? presentWrongLyrics : nil,
            onAdjustTiming: canAdjustTiming ? showTimingPill : nil
        )
    }

    private func stageArtistMenu(_ track: PlayableTrack) -> NowPlayingArtistMenu {
        NowPlayingArtistMenu(
            artist: MediaTitleFormatting.artist(track.artist), onArtist: artistAction(for: track),
            onAlbum: albumAction(for: track), onSource: sourceAction(), artistLinks: artistLinks(for: track),
            albumTitle: ((detail?.song.track.id == track.id ? detail?.albumTitle : nil) ?? track.album)
                .map(MediaTitleFormatting.album),
            sourceTitle: player.queue.context?.title, limitsLines: true
        )
    }

    private func stageButtons(_ track: PlayableTrack) -> some View {
        let menu = songMenu(for: track)
        return NowPlayingStageButtons(
            title: track.title, isFavorite: isFavorite, favoriteLabel: menu.favoriteLabel,
            favoriteIsUpdating: menu.favoriteIsUpdating, keep: menu.keep, palette: palette, onFavorite: toggleFavorite
        ) {
            stageMenuItems
            songMenuItems(menu)
        }
    }

    /// What used to be a row of small buttons under the transport.
    @ViewBuilder
    private var stageMenuItems: some View {
        Section {
            Button(
                showsNotes ? String(localized: "Show Cover") : String(localized: "Liner Notes"),
                systemImage: "text.document"
            ) {
                if stageSize == .full { resizeStage(.half) }
                showsNotes.toggle()
            }
            Button(
                player.remoteDeviceName.map { String(localized: "Playing on \($0)") } ?? String(localized: "Play On…"),
                systemImage: "airplay.audio"
            ) { showsPlayOn = true }
            if let karaokeControls, karaokeControls.modelAvailable {
                Button("Karaoke", systemImage: "music.microphone") { karaokeControls.tapMicrophone() }
                if karaokeControls.isOn {
                    Button("Turn Karaoke Off", systemImage: "microphone.slash") { karaokeControls.holdMicrophone() }
                }
            }
            Button {
                showsSleepTimer = true
            } label: {
                Label("Sleep Timer", systemImage: player.sleepTimer == nil ? "moon" : "moon.fill")
                if let timer = player.sleepTimer { Text(sleepTimerSummary(timer)) }
            }
            Button("Driving Mode", systemImage: "car") { showsDrivingMode = true }
        }
    }

    private func sleepTimerSummary(_ timer: SleepTimer) -> String {
        switch timer.end {
        case .date: NowPlayingTime.string((timer.remaining(at: .now) ?? 0).rounded(.up))
        case .endOfTrack: String(localized: "End of song")
        case .endOfAlbum: String(localized: "End of album")
        }
    }

    @ViewBuilder
    private func stageLyrics(_ geometry: NowPlayingStageGeometry, barHeight: CGFloat?) -> some View {
        if supportsLyrics, lyricsPane.isMounted, !NowPlayingDebugSkip.skips("lyrics") {
            let scale = geometry.placement(stageSize == .cover ? .half : stageSize).lyricsScale
            lyricsContent(
                overlayHeight: geometry.hiddenLyricsHeight(stageSize, barHeight: barHeight),
                topInset: upNextLyricsInset / scale
            )
            .environment(\.lyricsAreOnStage, presentedPane == .lyrics && stageSize != .cover)
            .environment(
                \.lyricsPaneStyle, LyricsPaneStyle(textScale: geometry.isSideways ? 1.33 : 1.09, buttonsScale: 1 / scale)
            )
        }
    }

    @ViewBuilder
    private var stageQueue: some View {
        if queuePane.isMounted {
            NowPlayingRetainedQueue(
                palette: palette, isPresented: queueIsOnScreen, presentation: queuePresentation, showsNextCard: true
            )
            .equatable()
        }
    }

    /// Over the lyrics' first lines, at its own size while the lyrics under it are scaled.
    private func stageUpNextCard(_ pane: CGRect) -> some View {
        let width = pane.width + 48
        return LyricsUpNextCard(
            isActive: presentedPane == .lyrics && stageSize != .cover && player.queue.repeatMode != .one,
            onOpenQueue: { selectMode(.queue) },
            onShowingChange: { shows in
                if upNextCardShows != shows { upNextCardShows = shows }
            },
            onLyricsTopInsetChange: { inset in
                if upNextLyricsInset != inset { upNextLyricsInset = inset }
            }
        )
        .frame(width: width, height: pane.height, alignment: .topTrailing)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .offset(x: pane.minX - 24, y: pane.minY)
    }

    private func tapStageCover() {
        if stageSize == .full {
            resizeStage(.half)
        } else if showsNotes {
            showsNotes = false
        } else {
            coverControlsAreHidden.toggle()
        }
    }

    /// A pull, or a tap on the small cover, changed how much of the page the lyrics or Up next take.
    private func resizeStage(_ size: NowPlayingStageSize) {
        if size == .cover {
            selectMode(.cover)
            return
        }
        paneIsFull = size == .full
        if paneIsFull { showsNotes = false }
        if !mode.isCompact { selectMode(stagePaneIsQueue ? .queue : .lyrics) }
        // Filling the screen is asking for the lyrics alone; the controls are a tap away.
        controlsAreHidden = canHideControls
        if !controlsAreHidden { restartIdleTimer() }
    }

    private func selectStage(_ destination: NowPlayingMode, from source: NowPlayingMode) {
        mode = destination.isCompact ? destination : .cover
        if destination.isCompact { tabletContentMode = destination }
        if destination == .details {
            showsNotes = true
        } else if !(source.isCompact && destination.isCompact) || paneIsFull {
            showsNotes = false
        }
        lyricsReveal = .immediate
        lyricsPane.isMounted = true
        queuePane.isMounted = true
        showControls()
    }

    private func phoneScreen(size: CGSize, bottomInset: CGFloat) -> some View {
        VStack(spacing: 0) {
            NowPlayingGrabber(color: foreground, dismiss: { dismiss() })
                .padding(.top, -5)
                .offset(y: isPhoneLandscape ? 0 : -NowPlayingGrabber.portraitRaise)
                .zIndex(1)
            if let track = player.currentTrack {
                GeometryReader { stage in
                    if usesRetainedCoverLayout {
                        retainedPortraitStage(track, size: stage.size)
                    } else if reduceMotion && !isPhoneLandscape {
                        reducedMotionStage(track, size: stage.size)
                    } else {
                        phoneStage(track, size: stage.size)
                    }
                }
                .onGeometryChange(for: CGSize.self) {
                    $0.size
                } action: {
                    phoneStageSize = $0
                    if mode == .cover || mode == .details { artworkStageHeight = $0.height }
                }
                .padding(.top, -20)
                .padding(.horizontal, isPhoneLandscape ? 24 : 0)
            } else {
                Spacer(minLength: 0)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Room for the panel outside lyrics view. The panel itself always sits in the overlay, so switching
            // views moves and resizes one panel instead of fading out one copy while another fades in.
            if player.currentTrack != nil, !isPhoneLandscape {
                Color.clear
                    .frame(
                        height: usesRetainedCoverLayout || showsLyrics || (usesNextCardLayout && showsQueue)
                            ? 0 : controlsHeight
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if player.currentTrack != nil, !isPhoneLandscape || showsLyrics || showsQueue,
                !NowPlayingDebugSkip.skips("controls")
            {
                phoneControls(bottomInset: bottomInset)
                    .frame(width: isPhoneLandscape ? landscapeColumnWidth(for: size) : nil)
                    .padding(.trailing, isPhoneLandscape ? 24 : 0)
            }
            if controlsAreHidden {
                // A swipe up that starts in this band, above the Home indicator's zone, brings the controls back.
                Color.clear
                    .frame(height: 110)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .global)
                    } action: {
                        touch.revealStripBounds = $0
                    }
                    // The surrounding gestures observe this strip without covering the follow button.
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        // No animation of our own on rotation: the system already animates the new layout, and a second
        // curve on top made everything jitter and overshoot its place.
        .animation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel, value: landscapeCoverIsHidden)
    }

    private func phoneControls(bottomInset: CGFloat) -> some View {
        controls
            .padding(.horizontal, isPhoneLandscape ? 0 : 16)
            .padding(.top, 12)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: { height in
                // The first measurement lands before anything is drawn, and a rotation brings its own animation;
                // other changes follow the panel's own spring.
                let rotated = controlsHeightWasLandscape != isPhoneLandscape
                withAnimation(
                    isPadDevice || !controlsHeightIsMeasured || rotated
                        ? nil : (reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.resize)
                ) {
                    controlsHeight = height
                }
                controlsHeightIsMeasured = true
                controlsHeightWasLandscape = isPhoneLandscape
                if usesRetainedCoverLayout,
                    portraitPaneControlsHeight == nil || (paneCoverTransition == nil && headerTask == nil)
                {
                    portraitPaneControlsHeight = height
                }
            }
            .opacity(controlsAreHidden ? 0 : 1)
            .offset(y: controlsAreHidden && !reduceMotion ? controlsHeight + bottomInset + 16 : 0)
            .animation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel, value: controlsAreHidden)
            .allowsHitTesting(!controlsAreHidden)
            .accessibilityHidden(controlsAreHidden)
    }

    private func retainedPortraitStage(_ track: PlayableTrack, size: CGSize) -> some View {
        let headerHeight = max(NowPlayingCoverGeometry.compactSide, compactHeaderRowHeight)
        let artworkHeight = max(1, size.height - paneControlsHeight)
        let geometry = NowPlayingCoverGeometry(
            width: size.width, stageHeight: artworkHeight,
            compactHeight: headerHeight, expandedHeight: expandedHeaderHeight
        )
        return ZStack(alignment: .top) {
            paneContent(height: max(1, size.height - headerHeight))
                .frame(width: size.width, height: max(1, size.height - headerHeight), alignment: .top)
                .padding(.top, headerHeight)
            NowPlayingCoverHost(
                geometry: geometry, isCompact: coverIsCompact,
                compactOpacity: compactHeaderOpacity, expandedOpacity: expandedHeaderOpacity,
                transition: paneCoverTransition,
                cover: NowPlayingArtworkView(
                    track: track, detail: detail, lyrics: lyrics, isLoading: detailIsLoading,
                    palette: palette, showsNotes: notesBinding, side: geometry.coverSide,
                    isCompact: headerIsCompact,
                    cornerRadius: headerIsCompact
                        ? NowPlayingCoverGeometry.compactCornerRadius * geometry.coverSide
                            / NowPlayingCoverGeometry.compactSide : SongbirdRadius.coverHero,
                    flipAnimation: mode.isCompact ? .easeInOut(duration: 0.4) : .spring(duration: 0.5, bounce: 0.12),
                    onActivate: { selectMode(headerIsCompact ? .cover : (showsNotes ? .cover : .details)) },
                    allowsSongSwipe: true
                )
                .cover(side: geometry.coverSide)
                .simultaneousGesture(portraitHeaderDismiss),
                compact: header(track, compact: true, includesArtwork: false)
                    .frame(minHeight: NowPlayingCoverGeometry.compactSide)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        compactHeaderRowHeight = $0
                    }
                    .simultaneousGesture(portraitHeaderDismiss),
                expanded: expandedPhoneHeader(track, landscapeHeight: size.height)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        expandedHeaderHeight = $0
                    }
                    .simultaneousGesture(portraitHeaderDismiss)
            )
            .frame(height: artworkHeight)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    private var portraitHeaderDismiss: some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .global).onEnded { value in
            let swipe = value.translation
            guard swipe.height > 60 || value.predictedEndTranslation.height > 160,
                swipe.height > abs(swipe.width)
            else { return }
            dismiss()
        }
    }

    private func phoneStage(_ track: PlayableTrack, size: CGSize) -> some View {
        let keepsCompactPanes = usesNextCardLayout && headerIsCompact
        let paneHeight = max(1, size.height - max(NowPlayingCoverGeometry.compactSide, compactHeaderRowHeight))
        let side = isPhoneLandscape ? landscapeCoverSide(for: size) : min(330, max(1, size.width - 60))
        let columnLeading = landscapeCoverIsHidden ? 0 : side + 24
        let columnWidth = max(1, size.width - columnLeading)
        let layout =
            isPhoneLandscape && !showsQueue
            ? AnyLayout(
                NowPlayingPhoneLandscapeStageLayout(
                    size: size, columnLeading: columnLeading,
                    headerHeight: landscapeCoverIsHidden ? 52 : landscapeHeaderHeight
                ))
            : AnyLayout(VStackLayout(spacing: 0))
        let coverScale =
            showsQueue
            ? 48 / side : isPhoneLandscape ? 1 : (coverIsCompact ? NowPlayingCoverGeometry.compactSide / side : 1)
        let headerLayout = AnyLayout(
            NowPlayingHeaderLayout(
                compactProgress: headerIsCompact ? 1 : 0, coverProgress: coverIsCompact ? 1 : 0,
                coverSide: side, isPhoneLandscape: isPhoneLandscape,
                landscapeStageHeight: size.height, landscapeColumnLeading: columnLeading,
                landscapeHiddenProgress: landscapeCoverIsHidden ? 1 : 0,
                stageHeight: isPhoneLandscape ? 0 : artworkStageHeight ?? size.height
            ))
        return ScrollView {
            layout {
                Group {
                    if showsQueue || (usesNextCardLayout && headerIsCompact && compactHeaderOpacity == 1) {
                        // NowPlayingHeaderLayout's compact cover and header sit 24 pt in; matching them keeps the
                        // swap between lyrics and Up next from moving the header.
                        header(track, compact: true)
                            .onGeometryChange(for: CGFloat.self) {
                                $0.size.height
                            } action: {
                                compactHeaderRowHeight = $0
                            }
                            .padding(.horizontal, 24)
                    } else {
                        headerLayout {
                            Group {
                                NowPlayingArtworkView(
                                    track: track, detail: detail, lyrics: lyrics, isLoading: detailIsLoading,
                                    palette: palette, showsNotes: notesBinding, side: side,
                                    isCompact: isPhoneLandscape ? false : headerIsCompact,
                                    cornerRadius: isPhoneLandscape
                                        ? SongbirdRadius.coverHero
                                        : (headerIsCompact
                                            ? NowPlayingCoverGeometry.compactCornerRadius * side
                                                / NowPlayingCoverGeometry.compactSide : 14),
                                    flipAnimation: mode.isCompact
                                        ? .easeInOut(duration: 0.4) : .spring(duration: 0.5, bounce: 0.12),
                                    onActivate: {
                                        if landscapeCoverIsHidden {
                                            showControls()
                                        } else {
                                            selectMode(
                                                isPhoneLandscape
                                                    ? (showsNotes ? .cover : .details)
                                                    : (headerIsCompact ? .cover : (showsNotes ? .cover : .details)))
                                        }
                                    },
                                    // In landscape lyrics a swipe left on the cover hides it instead.
                                    allowsSongSwipe: !(isPhoneLandscape && showsLyrics)
                                )
                                .cover(side: side)
                            }
                            .scaleEffect(coverScale, anchor: .topLeading)
                            .frame(width: showsQueue ? 48 : nil, height: showsQueue ? 48 : nil, alignment: .topLeading)
                            // In landscape lyrics, swiping the cover left hides it with the panel, as swiping the
                            // panel down does.
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 20).onEnded { value in
                                    let swipe = value.translation
                                    guard swipe.width < -50 || value.predictedEndTranslation.width < -120,
                                        abs(swipe.width) > abs(swipe.height)
                                    else { return }
                                    hideControls(manually: true, hidesCover: true)
                                },
                                including: isPhoneLandscape && showsLyrics && !landscapeCoverIsHidden ? .all : .subviews
                            )
                            .allowsHitTesting(!landscapeCoverIsHidden)
                            .accessibilityHidden(landscapeCoverIsHidden)
                            .zIndex(1)
                            header(track, compact: true, includesArtwork: !showsQueue && landscapeCoverIsHidden)
                                .onGeometryChange(for: CGFloat.self) {
                                    $0.size.height
                                } action: {
                                    compactHeaderRowHeight = $0
                                }
                                .opacity(
                                    showsQueue
                                        ? 1 : isPhoneLandscape ? (landscapeCoverIsHidden ? 1 : 0) : compactHeaderOpacity
                                )
                                .allowsHitTesting(
                                    showsQueue
                                        || (isPhoneLandscape
                                            ? landscapeCoverIsHidden : compactHeaderOpacity > 0 && headerIsCompact)
                                )
                                .accessibilityHidden(
                                    !showsQueue
                                        && (isPhoneLandscape
                                            ? !landscapeCoverIsHidden : compactHeaderOpacity == 0 || !headerIsCompact)
                                )
                            expandedPhoneHeader(track, landscapeHeight: size.height)
                                .onGeometryChange(for: CGFloat.self) {
                                    $0.size.height
                                } action: { height in
                                    if isPhoneLandscape, mode.isCompact, !landscapeCoverIsHidden {
                                        landscapeHeaderHeight = height
                                    }
                                }
                                .opacity(
                                    showsQueue
                                        ? 0
                                        : isPhoneLandscape ? (landscapeCoverIsHidden ? 0 : 1) : expandedHeaderOpacity
                                )
                                .allowsHitTesting(
                                    !showsQueue
                                        && (isPhoneLandscape
                                            ? !landscapeCoverIsHidden : expandedHeaderOpacity > 0 && !headerIsCompact)
                                )
                                .accessibilityHidden(
                                    showsQueue
                                        || (isPhoneLandscape
                                            ? landscapeCoverIsHidden : expandedHeaderOpacity == 0 || headerIsCompact)
                                )
                        }
                    }
                }
                // A swipe down anywhere on the cover or header closes the player. The zoom transition's
                // own swipe didn't reach here past the stage's gestures.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 20, coordinateSpace: .global).onEnded { value in
                        let swipe = value.translation
                        guard swipe.height > 60 || value.predictedEndTranslation.height > 160,
                            swipe.height > abs(swipe.width)
                        else { return }
                        dismiss()
                    },
                    including: isPhoneLandscape ? .subviews : .all
                )
                .zIndex(1)
                paneContent(height: keepsCompactPanes ? paneHeight : 0)
                    .frame(width: isPhoneLandscape && !showsQueue ? columnWidth : nil)
                    // The pane takes its final height at once rather than following the shrinking header: measuring
                    // the header every frame re-laid the whole lyrics view out each frame, which jittered.
                    .frame(
                        height: keepsCompactPanes
                            ? paneHeight
                            : showsQueue
                                ? max(
                                    1,
                                    size.height - max(NowPlayingCoverGeometry.compactSide, compactHeaderRowHeight) - 14)
                                : isPhoneLandscape
                                    ? max(1, size.height - (landscapeCoverIsHidden ? 52 : landscapeHeaderHeight) - 12)
                                    : (headerIsCompact
                                        ? max(
                                            1,
                                            size.height
                                                - max(NowPlayingCoverGeometry.compactSide, compactHeaderRowHeight) - 30)
                                        : nil), alignment: .top
                    )
                    .animation(nil, value: headerIsCompact)
                    .padding(
                        .top, keepsCompactPanes ? 0 : showsQueue ? 14 : !isPhoneLandscape && headerIsCompact ? 30 : 0
                    )
                    .padding(.bottom, !showsQueue && !isPhoneLandscape && !headerIsCompact ? 30 : 0)
            }
            // A child's ideal width must not widen the lyrics viewport beyond the stage.
            .frame(width: size.width, alignment: .leading)
            // The header layout centers artwork view itself, from the final expanded height: centering here
            // re-centered on every animation frame and slid the whole block up while the cover grew.
            .frame(minHeight: size.height, alignment: .top)
        }
        .scrollBounceBehavior(.basedOnSize)
        // In portrait the stage always fits, and a scrollable stage kept a drag down on the cover or header
        // from collapsing the player.
        .scrollDisabled(showsQueue || !isPhoneLandscape)
        .scrollIndicators(.hidden)
        .scrollPosition($stageScrollPosition)
    }

    private func landscapeCoverSide(for size: CGSize) -> CGFloat {
        min(300, max(1, size.height - 24), max(1, (size.width - 24) * 0.44))
    }

    private func landscapeColumnWidth(for size: CGSize) -> CGFloat {
        let stage =
            abs(phoneStageSize.width - (size.width - 48)) < 1
            ? phoneStageSize
            : CGSize(width: max(1, size.width - 48), height: max(1, size.height - 24))
        return max(1, stage.width - landscapeCoverSide(for: stage) - 24)
    }

    @ViewBuilder
    private func expandedPhoneHeader(_ track: PlayableTrack, landscapeHeight: CGFloat) -> some View {
        if isPhoneLandscape, !mode.isCompact {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    header(track, compact: false, includesArtwork: false)
                    NowPlayingMetadata(
                        track: track, detail: detail, albumTrackCount: albumTrackCount, color: foreground)
                    Spacer(minLength: 4)
                    controls
                }
                // Clear of the close handle, which sits over this column's top.
                .padding(.top, 10)
                .frame(minHeight: landscapeHeight, alignment: .top)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: landscapeHeight)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                header(track, compact: false, includesArtwork: false)
                if !isPhoneLandscape {
                    NowPlayingMetadata(
                        track: track, detail: detail, albumTrackCount: albumTrackCount, color: foreground)
                }
            }
            .padding(.top, isPhoneLandscape ? 10 : 0)
        }
    }

    private func reducedMotionStage(_ track: PlayableTrack, size: CGSize) -> some View {
        let paneHeight = max(1, size.height - max(NowPlayingCoverGeometry.compactSide, compactHeaderRowHeight))
        return ZStack(alignment: .top) {
            if mode.isCompact {
                VStack(spacing: usesNextCardLayout ? 0 : showsQueue ? 14 : 30) {
                    header(track, compact: true)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            if usesNextCardLayout { compactHeaderRowHeight = $0 }
                        }
                        .padding(.horizontal, usesNextCardLayout ? 24 : showsQueue ? 20 : 24)
                    paneContent(height: usesNextCardLayout ? paneHeight : 0)
                        .frame(height: usesNextCardLayout ? paneHeight : nil, alignment: .top)
                }
                .transition(.opacity)
            } else {
                artworkStage(track, side: min(330, max(1, size.width - 60)), height: isPadDevice ? nil : size.height)
                    .padding(.top, isPadDevice ? 25 : 0)
                    .transition(.opacity)
            }
        }
        .animation(NowPlayingTransition.fade, value: mode.isCompact)
    }

    private var paneContent: some View { paneContent(height: 0) }

    private func paneContent(height: CGFloat) -> some View {
        ZStack(alignment: .top) {
            if supportsLyrics, lyricsPane.isMounted, !NowPlayingDebugSkip.skips("lyrics") {
                lyricsPaneContent(height: height)
                    .allowsHitTesting(presentedPane == .lyrics)
                    .accessibilityHidden(presentedPane != .lyrics)
                    .transition(.identity)
                    .overlay(alignment: .topTrailing) {
                        // Phones in portrait: the card sits under the title, over the lyrics' first lines.
                        if !isPadDevice, !isPhoneLandscape, !wideLayoutIsActive {
                            LyricsUpNextCard(
                                isActive: presentedPane == .lyrics && player.queue.repeatMode != .one,
                                onOpenQueue: { selectMode(.queue) },
                                onShowingChange: { shows in
                                    if upNextCardShows != shows { upNextCardShows = shows }
                                },
                                onLyricsTopInsetChange: { inset in
                                    if upNextLyricsInset != inset { upNextLyricsInset = inset }
                                }
                            )
                        }
                    }
            }
            if queuePane.isMounted {
                queuePaneContent(height: height)
                    .allowsHitTesting(presentedPane == .queue)
                    .accessibilityHidden(presentedPane != .queue)
                    .transition(.identity)
            }
            if wideLayoutIsActive, notesPane.isMounted, let track = player.currentTrack {
                NowPlayingArtworkView(
                    track: track, detail: detail, lyrics: lyrics, isLoading: detailIsLoading,
                    palette: palette, showsNotes: .constant(false), isTabletLayout: true
                )
                .linerNotes
                .modifier(NowPlayingPaneEffect(presentation: notesPane, reduceMotion: reduceMotion))
                .allowsHitTesting(presentedPane == .details)
                .accessibilityHidden(presentedPane != .details)
                .transition(.identity)
            }
        }
    }

    @ViewBuilder
    private func lyricsPaneContent(height: CGFloat) -> some View {
        let content =
            lyricsContent
            .padding(.top, height > 0 ? 30 : 0)
            .environment(\.lyricsAreOnStage, presentedPane == .lyrics || wideLayoutIsActive)
        let presentation = lyricsReveal.animates ? NowPlayingPanePresentation.visible : lyricsPane
        if !isPadDevice, !dynamicTypeSize.isAccessibilitySize, !reduceMotion {
            NowPlayingPaneHost(
                pane: .lyrics, presentation: usesNextCardLayout ? presentation : .visible, height: height,
                riseID: usesNextCardLayout ? paneRiseID : nil,
                coverTransition: usesRetainedCoverLayout ? paneCoverTransition : nil,
                isInteractive: presentedPane == .lyrics
            ) { content }
            // Keep the same host across rotation, with the existing effect in landscape.
            .modifier(
                NowPlayingPaneEffect(presentation: usesNextCardLayout ? .visible : presentation, reduceMotion: false))
        } else {
            content.modifier(
                NowPlayingPaneEffect(
                    presentation: presentation, reduceMotion: reduceMotion,
                    scaleAnchor: height > 0 ? UnitPoint(x: 0.5, y: 0.3) : .center
                ))
        }
    }

    @ViewBuilder
    private func queuePaneContent(height: CGFloat) -> some View {
        // Beside the controls in phone landscape: above them, there was no room left for a single song.
        let sitsBesideControls = isPhoneLandscape && !usesScrollingLandscapeLayout
        let content = NowPlayingRetainedQueue(
            palette: palette, isPresented: queueIsOnScreen,
            presentation: queuePresentation, showsNextCard: usesNextCardLayout
        )
        .equatable()
        .padding(.top, height > 0 ? 14 : 0)
        .padding(.bottom, usesNextCardLayout ? paneControlsHeight : 0)
        .padding(
            .trailing,
            sitsBesideControls ? max(0, phoneStageSize.width - landscapeCoverSide(for: phoneStageSize)) : 0)
        if !isPadDevice, !dynamicTypeSize.isAccessibilitySize, !reduceMotion {
            NowPlayingPaneHost(
                pane: .queue, presentation: usesNextCardLayout ? queuePane : .visible, height: height,
                riseID: usesNextCardLayout ? paneRiseID : nil,
                coverTransition: usesRetainedCoverLayout ? paneCoverTransition : nil,
                isInteractive: presentedPane == .queue
            ) { content }
            .modifier(
                NowPlayingPaneEffect(
                    presentation: usesNextCardLayout ? .visible : queuePane, reduceMotion: false, height: height))
        } else {
            content.modifier(NowPlayingPaneEffect(presentation: queuePane, reduceMotion: reduceMotion, height: height))
        }
    }

    private var lyricsContent: some View {
        lyricsContent(
            overlayHeight: (showsLyrics || usesNextCardLayout) && !wideLayoutIsActive
                && !dynamicTypeSize.isAccessibilitySize && !usesScrollingLandscapeLayout && !controlsAreHidden
                ? paneControlsHeight : 0,
            topInset: isPhoneLandscape || wideLayoutIsActive ? 0 : upNextLyricsInset)
    }

    /// `overlayHeight`: how much of the lyrics' lower part is covered or out of sight.
    private func lyricsContent(overlayHeight: CGFloat, topInset: CGFloat) -> some View {
        NowPlayingLyricsContent(
            lyrics: lyrics, isLoading: lyricsAreLoading, color: foreground,
            // A line tapped under a timing nudge plays where it shows.
            onSeek: { player.seek(to: max(0, $0 - player.lyricsClock.offset)) },
            hasFailed: lyricsState == .failed,
            isWaitingForConnection: lyricsState == .waiting,
            writtenBy: writtenBy,
            onBrowsingChange: { browsing in
                lyricsAreBrowsing = browsing
                if isPhoneLandscape, !usesStage, browsing { hideControls() }
                restartIdleTimer()
            },
            onScroll: { handleLyricsControlsEvent(.scroll($0)) },
            onEmptySpaceTap: {
                // A tap elsewhere puts the timing pill away first.
                if showsTimingPill {
                    hideTimingPill()
                } else {
                    handleLyricsControlsEvent(.tap(.emptySpace))
                }
            },
            // The timing bar sits on top of the controls, so the current line stays above both.
            controlsOverlayHeight: overlayHeight + (showsTimingPill ? timingBarHeight + 8 : 0),
            reveal: lyricsReveal,
            topInset: topInset,
            actionsKey: isPhoneLandscape ? 1 : 0
        )
        .equatable()
        .id(player.playbackID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if showsTimingPill, showsLyrics || wideLayoutIsActive {
                NowPlayingLyricsTimingBar(
                    color: foreground, onCommit: setTimingOffset, onDone: hideTimingPill,
                    onHeightChange: { timingBarHeight = max(LyricsTimingBar.totalHeight, $0) }
                )
                .padding(.horizontal, 24)
                .padding(.bottom, overlayHeight + 6)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? NowPlayingTransition.fade : SongbirdMotion.list, value: showsTimingPill)
        .onChange(of: canAdjustTiming) { if !canAdjustTiming { showsTimingPill = false } }
        .onChange(of: mode) { if mode != .lyrics, !wideLayoutIsActive { showsTimingPill = false } }
    }

    private func showTimingPill() {
        if mode != .lyrics { selectMode(.lyrics) }
        // The timing bar lies over the lyrics, which have the room for it when they fill the page.
        if usesStage { paneIsFull = true }
        // Open first, so showing the controls doesn't start their auto-hide.
        showsTimingPill = true
        showControls()
    }

    private func hideTimingPill() {
        showsTimingPill = false
        restartIdleTimer()
    }

    private func setTimingOffset(_ offset: TimeInterval) {
        player.setLyricsOffset(offset + LyricsDeviceDelays.delay(for: LyricsDeviceDelays.current))
        guard let lyrics, let itemId = player.currentTrack?.id else { return }
        LyricsTimingOffsets.setOffset(
            offset, for: LyricsTimingOffsets.key(accountId: accounts.currentAccountId, itemId: itemId, lyrics: lyrics)
        )
    }

    private func announcePlaybackFailure() {
        guard let message = failureAnnouncements.nextAnnouncement(isAllowed: canAnnouncePlaybackFailure) else { return }
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private var notesBinding: Binding<Bool> {
        Binding(get: { showsNotes }, set: { selectMode($0 ? .details : .cover) })
    }

    private func artworkStage(_ track: PlayableTrack, side: CGFloat, height: CGFloat? = nil) -> some View {
        ScrollView {
            artworkContent(track, side: side)
                .padding(.top, height == nil ? 0 : 30)
                .frame(minHeight: height, alignment: .center)
        }
        .scrollIndicators(.hidden)
    }

    private func artworkContent(_ track: PlayableTrack, side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            NowPlayingArtworkView(
                track: track,
                detail: detail,
                lyrics: lyrics,
                isLoading: detailIsLoading,
                palette: palette,
                showsNotes: notesBinding,
                side: side
            )
            header(track, compact: false)
                .padding(.top, 26)
            NowPlayingMetadata(track: track, detail: detail, albumTrackCount: albumTrackCount, color: foreground)
                .padding(.top, 10)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 30)
    }

    private func accessibleScreen(size: CGSize) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                NowPlayingGrabber(color: foreground, dismiss: { dismiss() })
                if let track = player.currentTrack {
                    ZStack(alignment: .top) {
                        if reduceMotion ? mode.isCompact : headerIsCompact {
                            VStack(spacing: showsQueue ? 14 : 30) {
                                header(track, compact: true)
                                    .padding(.horizontal, showsQueue ? 20 : 24)
                                paneContent
                                    .frame(
                                        height: showsQueue ? max(400, size.height * 0.65) : max(350, size.height * 0.5))
                            }
                            .transition(.opacity)
                        } else {
                            artworkContent(track, side: min(320, max(0, size.width - 56)))
                                .transition(.opacity)
                        }
                    }
                    if isPadDevice || !controlsAreHidden {
                        controls
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func accessibleLandscapeScreen(size: CGSize) -> some View {
        VStack(spacing: 0) {
            NowPlayingGrabber(color: foreground, dismiss: { dismiss() })
                .padding(.top, -5)
            if let track = player.currentTrack {
                HStack(alignment: .center, spacing: 24) {
                    if !landscapeCoverIsHidden {
                        let side = landscapeCoverSide(for: CGSize(width: size.width - 48, height: size.height - 44))
                        NowPlayingArtworkView(
                            track: track, detail: detail, lyrics: lyrics, isLoading: detailIsLoading,
                            palette: palette, showsNotes: notesBinding, side: side
                        )
                        .cover(side: side)
                        .frame(width: side)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            header(track, compact: landscapeCoverIsHidden, includesArtwork: landscapeCoverIsHidden)
                            if mode.isCompact {
                                paneContent
                                    .frame(height: showsQueue ? max(400, size.height) : max(350, size.height))
                            } else {
                                NowPlayingMetadata(
                                    track: track, detail: detail, albumTrackCount: albumTrackCount, color: foreground)
                            }
                            if !controlsAreHidden { controls }
                        }
                        .padding(.bottom, 16)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 24)
            }
        }
        .animation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel, value: landscapeCoverIsHidden)
    }

    /// What a song's ••• menu and star need, the same in every layout.
    private struct SongMenu {
        let song: LibraryTrack
        let favoriteTitle: String
        let favoriteLabel: String
        let favoriteIsUpdating: Bool
        let isUnavailable: Bool
        let keep: ItemFacts.Keep?
    }

    private func songMenu(for track: PlayableTrack) -> SongMenu {
        let song: LibraryTrack = {
            var song = detail?.song ?? LibraryTrack(track: track)
            song.track = track
            // The ••• menu's Go to Artist and Go to Album open the same pages as the artist menu.
            let ids = browseIDs(for: track)
            song.track.artistId = ids.artist
            song.track.albumId = ids.album
            song.isFavorite = isFavorite
            return song
        }()
        let favoriteTitle = isFavorite ? String(localized: "Unfavorite") : String(localized: "Favorite")
        let keep = facts?.isExternal == true ? facts?.keep : nil
        let favoriteLabel =
            isFavorite && (keep?.state == .kept || keep?.state == .inProgress)
            ? SongSaveGlyph.label(isSaved: true, keep: keep) : favoriteTitle
        // Waits only for a save in flight or a state nobody knows yet. With no server the star is kept and sent
        // later, as the song menus do; the star was greyed out offline even when the phone knew the song's state.
        let favoriteIsKnown = favoriteOverride != nil || factsStore?.isFavorite(for: track.id) != nil || detail != nil
        let favoriteIsUpdating = favoriteRequest != nil || !favoriteIsKnown
        // The song menus' rule: offline, downloads and songs kept from listening play. Without the second, Add to
        // Queue was greyed here for a song the row menus let through.
        let cachedSongs = CachedSongsIndex.shared
        let isUnavailable =
            downloads.accountId == accounts.currentAccountId && downloads.isOffline && !downloads.isDownloaded(track.id)
            && !(cachedSongs.accountId == accounts.currentAccountId && cachedSongs.contains(track.id))
        return SongMenu(
            song: song, favoriteTitle: favoriteTitle, favoriteLabel: favoriteLabel,
            favoriteIsUpdating: favoriteIsUpdating, isUnavailable: isUnavailable, keep: keep)
    }

    private func songMenuItems(_ menu: SongMenu) -> some View {
        SongMenuItems(
            song: menu.song, favoriteTitle: menu.favoriteTitle, favoriteLabel: menu.favoriteLabel,
            canToggleFavorite: !menu.favoriteIsUpdating, isUnavailable: menu.isUnavailable,
            toggleFavorite: toggleFavorite,
            present: { songMenuPresentation = NowPlayingSongMenuPresentation(destination: $0, song: menu.song) }
        )
    }

    private func header(
        _ track: PlayableTrack, compact: Bool, tablet: Bool = false, includesArtwork: Bool = true
    ) -> some View {
        let track = queueIsOnScreen ? queueHeaderTrack ?? track : track
        let menu = songMenu(for: track)
        let favoriteLabel = menu.favoriteLabel
        let favoriteIsUpdating = menu.favoriteIsUpdating
        let keep = menu.keep
        return Group {
            // One header for lyrics and Up next on a phone in portrait, so switching between them moves nothing:
            // two header views cross-fading drew the title and cover twice, a point or two apart.
            if (compact && !tablet && !isPhoneLandscape) || (queueIsOnScreen && (compact || tablet)) {
                NowPlayingQueueHeader(
                    track: track, entryID: queuePresentation.queue?.current?.id,
                    presentation: queuePresentation, detail: detail, palette: palette,
                    isFavorite: isFavorite, favoriteLabel: favoriteLabel,
                    favoriteIsUpdating: favoriteIsUpdating, keep: keep, tablet: tablet,
                    includesArtwork: !tablet && includesArtwork, onArtwork: { selectMode(.cover) },
                    onFavorite: toggleFavorite,
                    onArtist: artistAction(for: track), onAlbum: albumAction(for: track), onSource: sourceAction(),
                    artistLinks: artistLinks(for: track), sourceTitle: player.queue.context?.title
                ) {
                    songMenuItems(menu)
                }
            } else {
                NowPlayingTrackHeader(
                    track: track,
                    detail: detail,
                    compact: compact,
                    isFavorite: isFavorite,
                    favoriteIsUpdating: favoriteIsUpdating,
                    palette: palette,
                    onFavorite: toggleFavorite,
                    isTabletLayout: tablet,
                    includesArtwork: includesArtwork,
                    onArtwork: {
                        if landscapeCoverIsHidden { showControls() } else { selectMode(.cover) }
                    },
                    artworkSide: isPhoneLandscape ? 52 : NowPlayingCoverGeometry.compactSide,
                    usesStaticArtwork: landscapeCoverIsHidden,
                    onArtist: artistAction(for: track),
                    onAlbum: albumAction(for: track),
                    onSource: sourceAction(),
                    artistLinks: artistLinks(for: track),
                    sourceTitle: player.queue.context?.title
                ) {
                    songMenuItems(menu)
                }
            }
        }
        .contentShape(.rect)
        .gesture(
            TapGesture().onEnded { handleLyricsControlsEvent(.tap(.emptySpace)) },
            including: showsLyrics ? .all : .subviews
        )
        // Sideways, the title follows the finger and the neighbouring song's comes in beside it; the cover goes
        // with it. Left is the next song, right the previous one (not the start of this one, which the previous
        // button gives).
        .modifier(NowPlayingSongSwipeGesture(travel: NowPlayingSongSwipe.titleTravel, isEnabled: !tablet))
    }

    /// The artist and album ids the browse pages can open. Songs that arrive through allstarr's own reads (Autoplay,
    /// the Now Playing batch) carry its reference ids (`art_…`, `alb_…`), which the pages' Jellyfin routes answer with
    /// 403: "Couldn't load artist" (found on a test phone). For a library song the loaded details hold the
    /// server's own ids, which are used instead. Allstarr now sends an id the pages can open on the reference itself
    /// (the library's, or a service item's older id); a credit made from a name alone has only allstarr's id and gets
    /// no entry rather than a page that can't load.
    private func browseIDs(for track: PlayableTrack) -> (artist: String?, album: String?) {
        let loaded = detail?.song.track.id == track.id ? detail?.song.track : nil
        func pick(_ first: String?, _ second: String?) -> String? {
            [first, second].compactMap { $0 }.first { !$0.hasPrefix("art_") && !$0.hasPrefix("alb_") }
        }
        return (pick(loaded?.artistId, track.artistId), pick(loaded?.albumId, track.albumId))
    }

    private func artistAction(for track: PlayableTrack) -> (@MainActor () -> Void)? {
        guard let id = browseIDs(for: track).artist else { return nil }
        let artist = ArtistSummary(id: id, name: track.artist)
        return { songMenuDestination = .artist(artist) }
    }

    private func albumAction(for track: PlayableTrack) -> (@MainActor () -> Void)? {
        guard let id = browseIDs(for: track).album else { return nil }
        let album = AlbumSummary(
            id: id, title: detail?.albumTitle ?? track.album ?? track.title, artist: track.artist,
            artworkURL: track.artworkURL
        )
        return { songMenuDestination = .album(album) }
    }

    /// A song by several artists offers each of them by name; the track itself only knows the
    /// first one's id and the names joined together.
    private func artistLinks(for track: PlayableTrack) -> [NowPlayingArtistLink] {
        guard let detail, detail.song.id == track.id, detail.artists.count > 1 else { return [] }
        return detail.artists.map { artist in
            NowPlayingArtistLink(name: MediaTitleFormatting.artist(artist.name)) {
                songMenuDestination = .artist(artist)
            }
        }
    }

    /// The playlist the queue was started from, for the artist menu's last entry.
    private func sourceAction() -> (@MainActor () -> Void)? {
        guard let context = player.queue.context, context.kind == .playlist, let id = context.id else { return nil }
        let playlist = PlaylistSummary(id: id, name: context.title, songCount: 0, duration: 0)
        return { songMenuDestination = .playlist(playlist) }
    }

    private var controls: some View {
        NowPlayingControls(
            playbackID: player.queue.current?.id,
            duration: player.duration,
            quality: detail?.quality,
            isPlaying: player.isPlaying,
            canGoNext: player.queue.peekNext() != nil || player.queue.repeatMode == .all,
            showsLyrics: showsLyrics,
            showsQueue: showsQueue,
            nextTrack: player.queue.peekNext(),
            context: nextContext,
            sleepTimer: player.sleepTimer,
            palette: palette,
            onSeek: player.seek,
            onPrevious: player.previous,
            onTogglePlayPause: {
                player.togglePlayPause()
                playPauseFeedback.toggle()
            },
            onNext: player.next,
            // The lyrics trade places with the cover; Up next closes back to what it was opened over.
            onToggleLyrics: { selectMode(showsLyrics ? lyricsReturnMode : .lyrics) },
            onToggleQueue: { selectMode(showsQueue ? pageTrail.under ?? .cover : .queue) },
            onSleepTimer: { showsSleepTimer = true },
            onHideControls: { hideControls(manually: true, hidesCover: true) },
            onPanelSwipe: { hideControls(manually: true, hidesCover: isPhoneLandscape) },
            track: player.currentTrack,
            onWrongLyrics: canChooseLyrics ? presentWrongLyrics : nil,
            onAdjustTiming: canAdjustTiming ? showTimingPill : nil,
            actionsKey: isPhoneLandscape ? 1 : 0,
            // Without it a server with no lyrics still showed the button, and tapping it did nothing.
            supportsLyrics: supportsLyrics
        )
        .equatable()
        .environment(
            \.reportsControlHold, controlHold.reporting { isHeld in updateTouching { touch.controlIsHeld = isHeld } }
        )
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: {
            touch.controlsBounds = $0
        }
        .onDisappear { touch.controlsBounds = .zero }
    }

    private func presentWrongLyrics() {
        guard canChooseLyrics, let track = player.currentTrack else { return }
        var song = detail?.song ?? LibraryTrack(track: track)
        song.track = track
        song.isFavorite = isFavorite
        songMenuPresentation = NowPlayingSongMenuPresentation(destination: .wrongLyrics, song: song)
    }

    private var presentedPane: NowPlayingMode? {
        if wideLayoutIsActive { return mode == .cover ? .queue : mode }
        return mode.isCompact ? mode : nil
    }

    private func selectMode(_ requestedMode: NowPlayingMode) {
        let destination = requestedMode == .lyrics && !supportsLyrics ? NowPlayingMode.cover : requestedMode
        guard destination != mode else { return }
        if destination == .lyrics { lyricsReturnMode = mode == .queue ? .queue : .cover }
        #if DEBUG
        StallContext.note("\(mode) to \(destination)")
        #endif
        stillness.moved()
        pageTrail.move(
            from: mode.isCompact ? mode : nil, to: destination.isCompact ? destination : nil, overlay: .queue
        )
        lyricsOpeningTask?.cancel()
        lyricsWaitForOpening = false
        if hiddenPanesWaitForOpening {
            // This switch builds what it shows; anything still unbuilt follows once it has played.
            hiddenPanesWaitForOpening = false
            mountHiddenPanesAfterOpening(delay: .milliseconds(1200))
        }
        let source = mode
        let sourcePane = presentedPane
        let lyricsReadyAt = ContinuousClock.now.advanced(
            by: .milliseconds(source == .details ? 600 : sourcePane == .queue ? 120 : 220)
        )
        modeTask?.cancel()
        if usesStage {
            selectStage(destination, from: source)
            return
        }
        if usesRetainedCoverLayout, !wideLayoutIsActive, !source.isCompact || !destination.isCompact {
            selectPortraitCoverMode(destination)
            return
        }
        if usesNextCardLayout, !reduceMotion, source.isCompact, destination.isCompact,
            headerIsCompact, usesRetainedCoverLayout || compactHeaderOpacity == 1
        {
            // The hosts set their model layers once; the render server runs the entire spring.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                mode = destination
                paneCoverTransition = nil
                tabletContentMode = destination
                lyricsReveal = .immediate
                lyricsPane = NowPlayingRisePane.lyrics.presentation(isVisible: destination == .lyrics)
                queuePane = NowPlayingRisePane.queue.presentation(isVisible: destination == .queue)
                paneRiseID = UUID()
            }
            showControls()
            return
        }
        withAnimation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.movement) {
            paneCoverTransition = nil
            paneRiseID = nil
            mode = destination
            if destination != .details { tabletContentMode = destination == .lyrics ? .lyrics : .queue }
        }
        showControls()
        let pane = presentedPane
        if pane == .lyrics || sourcePane == .lyrics {
            lyricsReveal = reduceMotion || sourcePane == .queue || pane == .queue ? .immediate : .hidden
        }
        modeTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            if reduceMotion {
                preparePane(pane, offset: 0, scale: 1)
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(NowPlayingTransition.fade) {
                    headerIsCompact = destination.isCompact
                    showsNotes = !wideLayoutIsActive && destination == .details
                }
                fadePanes(except: pane, animation: NowPlayingTransition.fade)
                revealPane(pane, animation: NowPlayingTransition.fade, lyricsReadyAt: lyricsReadyAt)
                guard await waitForMode(.milliseconds(200)) else { return }
            } else if isPhoneLandscape {
                let shift = sourcePane != nil && pane != nil ? paneShift(toward: pane) : 0
                preparePane(pane, offset: 0, scale: shift == 0 ? 0.97 : 1, shift: shift)
                fadePanes(
                    except: pane, scale: shift == 0 ? 0.97 : nil, shift: -shift, animation: NowPlayingTransition.pane)
                withAnimation(.spring(duration: 0.5, bounce: 0.12)) {
                    showsNotes = destination == .details
                    headerIsCompact = destination.isCompact
                    coverIsCompact = destination.isCompact
                    compactHeaderOpacity = destination.isCompact ? 1 : 0
                    expandedHeaderOpacity = destination.isCompact ? 0 : 1
                }
                guard await waitForMode(.milliseconds(120)) else { return }
                revealPane(pane, animation: NowPlayingTransition.pane, lyricsReadyAt: lyricsReadyAt)
                guard await waitForMode(.milliseconds(350)) else { return }
            } else if wideLayoutIsActive {
                preparePane(pane, offset: 0, scale: 0.97)
                fadePanes(except: pane, scale: 0.97, animation: NowPlayingTransition.pane)
                guard await waitForMode(.milliseconds(120)) else { return }
                revealPane(pane, animation: NowPlayingTransition.pane, lyricsReadyAt: lyricsReadyAt)
                guard await waitForMode(.milliseconds(350)) else { return }
            } else if destination.isCompact {
                if showsNotes {
                    coverReadyAt = ContinuousClock.now.advanced(by: .milliseconds(340))
                    withAnimation(.easeInOut(duration: 0.4)) { showsNotes = false }
                }
                // A second mode tap keeps the remaining flip time instead of starting it again.
                if let ready = coverReadyAt {
                    let remaining = ContinuousClock.now.duration(to: ready)
                    if remaining > .zero {
                        guard await waitForMode(remaining) else { return }
                    }
                    coverReadyAt = nil
                }
                let fromCover = !headerIsCompact
                let shift = fromCover ? 0 : paneShift(toward: pane)
                preparePane(pane, offset: fromCover ? 28 : 0, scale: 1, shift: shift)
                fadePanes(
                    except: pane, shift: fromCover ? nil : -shift,
                    animation: fromCover ? NowPlayingTransition.fade : NowPlayingTransition.paneOut
                )
                if fromCover {
                    // The cover starts shrinking the moment the button is tapped (there was a delay between the tap
                    // and the shrink); the pane shows 120 ms into it. Panes stay built, so revealing one no longer
                    // costs a first layout that had to happen before the motion.
                    moveHeader(to: true)
                    revealPane(pane, animation: NowPlayingTransition.collapse.delay(0.12), lyricsReadyAt: lyricsReadyAt)
                    guard await waitForMode(.milliseconds(380)) else { return }
                } else {
                    // Lyrics and Up next trade places sideways, toward the button that was tapped (lyrics at the
                    // left, Up next at the right), overlapping instead of leaving the stage empty in between.
                    guard await waitForMode(.milliseconds(60)) else { return }
                    revealPane(pane, animation: NowPlayingTransition.pane, lyricsReadyAt: lyricsReadyAt)
                    guard await waitForMode(.milliseconds(300)) else { return }
                }
            } else {
                // The pane, the small title and the growing cover all move at once.
                fadePanes(except: nil, animation: NowPlayingTransition.fade)
                if headerIsCompact {
                    moveHeader(to: false)
                    guard await waitForMode(.milliseconds(360)) else { return }
                    discardPanes(except: nil)
                }
                if showsNotes != (destination == .details) {
                    coverReadyAt = destination == .cover ? ContinuousClock.now.advanced(by: .milliseconds(340)) : nil
                    withAnimation(.spring(duration: 0.5, bounce: 0.12)) { showsNotes = destination == .details }
                    guard await waitForMode(.milliseconds(550)) else { return }
                }
            }
            discardPanes(except: pane)
        }
    }

    private func selectPortraitCoverMode(_ destination: NowPlayingMode) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        // Every transaction here is one more pass over the whole player, about 16 ms each on the phone, and a switch
        // ran four before anything moved (`-SongbirdDebugPlayerChanges`). With nothing to wait for and Up
        // next already resting under the stage, the panes start in the same pass as the mode.
        let queueRests =
            queuePane.opacity > 0 || queuePane.isAt(NowPlayingRisePane.queue.presentation(isVisible: false))
        let startsAtOnce = queueRests && !(destination.isCompact && (showsNotes || coverReadyAt != nil))
        withTransaction(transaction) {
            mode = destination
            if destination != .details { tabletContentMode = destination == .lyrics ? .lyrics : .queue }
            paneRiseID = nil
            // Cover switches fade the retained surface, without restarting each lyric row's entrance.
            lyricsReveal = .immediate
            if startsAtOnce {
                startCoverSwitchPanes(to: destination)
            } else {
                lyricsPane.isMounted = true
                // Up next waits under the stage whenever it is out of sight, so it always has somewhere to slide from.
                if queuePane.opacity == 0 { queuePane = NowPlayingRisePane.queue.presentation(isVisible: false) }
                queuePane.isMounted = true
            }
        }
        showControls()
        modeTask = Task { @MainActor in
            if !startsAtOnce {
                if destination.isCompact, showsNotes {
                    coverReadyAt = ContinuousClock.now.advanced(by: .milliseconds(340))
                    withAnimation(.easeInOut(duration: 0.4)) { showsNotes = false }
                }
                if destination.isCompact, let ready = coverReadyAt {
                    let remaining = ContinuousClock.now.duration(to: ready)
                    if remaining > .zero, !(await waitForMode(remaining)) { return }
                    coverReadyAt = nil
                }
                guard !Task.isCancelled else { return }
                withTransaction(transaction) { startCoverSwitchPanes(to: destination) }
            }
            guard !Task.isCancelled else { return }
            let movesHeader = headerIsCompact != destination.isCompact
            // The retained header fades and moves on its own layers, so both can ride one transaction.
            if movesHeader { moveHeader(to: destination.isCompact, inOnePass: true) }
            if destination.isCompact || movesHeader {
                guard await waitForMode(.milliseconds(destination.isCompact ? 500 : 360)) else { return }
            }
            if !destination.isCompact, showsNotes != (destination == .details) {
                coverReadyAt = destination == .cover ? ContinuousClock.now.advanced(by: .milliseconds(340)) : nil
                withAnimation(.spring(duration: 0.5, bounce: 0.12)) { showsNotes = destination == .details }
                guard await waitForMode(.milliseconds(550)) else { return }
            }
            if !destination.isCompact, movesHeader {
                guard await waitForMode(.milliseconds(140)) else { return }
            }
            withTransaction(transaction) {
                paneCoverTransition = nil
            }
        }
    }

    /// Fades both headers out while the cover changes size on one curve, then fades the destination's header in
    /// at its final place, so nothing waits for anything else.
    /// The panes' part of a cover switch: where each ends up, and the transition their hosts run to get there.
    private func startCoverSwitchPanes(to destination: NowPlayingMode) {
        lyricsPane = NowPlayingPanePresentation(isMounted: true, opacity: destination == .lyrics ? 1 : 0)
        queuePane = NowPlayingRisePane.queue.presentation(isVisible: destination == .queue)
        paneCoverTransition = NowPlayingCoverTransition(isCompact: destination.isCompact)
    }

    /// `inOnePass`: the header's fade shares the move's transaction, for the retained portrait header, whose host
    /// fades its two halves on their own layers in 0.15 s whatever the transaction says.
    private func moveHeader(to compact: Bool, inOnePass: Bool = false) {
        headerTask?.cancel()
        let move = compact ? NowPlayingTransition.collapse : NowPlayingTransition.expand
        withAnimation(inOnePass ? move : .easeOut(duration: 0.15)) {
            compactHeaderOpacity = 0
            expandedHeaderOpacity = 0
            guard inOnePass else { return }
            headerIsCompact = compact
            coverIsCompact = compact
            if compact { stageScrollPosition.scrollTo(edge: .top) }
        }
        if !inOnePass {
            withAnimation(move) {
                headerIsCompact = compact
                coverIsCompact = compact
                if compact { stageScrollPosition.scrollTo(edge: .top) }
            }
        }
        headerTask = Task { @MainActor in
            guard await waitForMode(.milliseconds(compact ? 230 : 210)) else { return }
            withAnimation(.easeOut(duration: 0.15)) {
                compactHeaderOpacity = compact ? 1 : 0
                expandedHeaderOpacity = compact ? 0 : 1
            }
            guard await waitForMode(.milliseconds(200)) else { return }
            headerTask = nil
        }
    }

    private func waitForMode(_ duration: Duration) async -> Bool {
        do {
            try await Task.sleep(for: duration)
            return !Task.isCancelled
        } catch {
            return false
        }
    }

    /// Lyrics enter from the left and Up next from the right, matching their buttons.
    private func paneShift(toward pane: NowPlayingMode?) -> CGFloat {
        switch pane {
        case .lyrics: -32
        case .queue: 32
        default: 0
        }
    }

    private func preparePane(_ pane: NowPlayingMode?, offset: CGFloat, scale: CGFloat, shift: CGFloat = 0) {
        let presentation = NowPlayingPanePresentation(
            isMounted: true, opacity: 0, scale: scale, offset: offset, shift: shift)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            // A mounted pane retains its presentation when a new tap reverses its fade.
            switch pane {
            case .lyrics where !lyricsPane.isMounted: lyricsPane = presentation
            case .queue where !queuePane.isMounted: queuePane = presentation
            case .details where !notesPane.isMounted: notesPane = presentation
            default: break
            }
        }
    }

    private func fadePanes(
        except pane: NowPlayingMode?, scale: CGFloat? = nil, shift: CGFloat? = nil, animation: Animation
    ) {
        withAnimation(animation) {
            if pane != .lyrics {
                lyricsPane.opacity = 0
                if let scale { lyricsPane.scale = scale }
                if let shift { lyricsPane.shift = shift }
            }
            if pane != .queue {
                queuePane.opacity = 0
                if let scale { queuePane.scale = scale }
                if let shift { queuePane.shift = shift }
            }
            if pane != .details {
                notesPane.opacity = 0
                if let scale { notesPane.scale = scale }
                if let shift { notesPane.shift = shift }
            }
        }
    }

    private func revealPane(
        _ pane: NowPlayingMode?, animation: Animation, lyricsReadyAt: ContinuousClock.Instant,
        animatesLyricsOnMount: Bool = false
    ) {
        withAnimation(animation) {
            switch pane {
            case .lyrics:
                lyricsPane = .visible
                if lyricsReveal.animates {
                    let remaining = ContinuousClock.now.duration(to: lyricsReadyAt).components
                    let delay = max(0, Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
                    lyricsReveal = LyricsReveal(
                        isShown: true, delay: delay, rise: 28, animatesOnMount: animatesLyricsOnMount)
                }
            case .queue: queuePane = .visible
            case .details: notesPane = .visible
            default: break
            }
        }
    }

    /// Lyrics and Up next stay built while Now Playing is open, just hidden: a device trace showed rebuilding them was
    /// most of what each switch cost. Hidden lyrics rest through their reveal, so they don't draw behind Up next.
    private func discardPanes(except pane: NowPlayingMode?) {
        if pane != .lyrics, lyricsPane.isMounted {
            lyricsPane = NowPlayingPanePresentation(isMounted: true, scale: usesNextCardLayout ? 0.93 : 1)
        }
        if pane != .queue, queuePane.isMounted {
            queuePane = NowPlayingPanePresentation(isMounted: true, rise: usesNextCardLayout ? 1 : 0)
        }
        if pane != .details { notesPane = NowPlayingPanePresentation() }
    }

    private func setInitialMode(_ requestedMode: NowPlayingMode) {
        let destination = requestedMode == .lyrics && !supportsLyrics ? NowPlayingMode.cover : requestedMode
        modeTask?.cancel()
        headerTask?.cancel()
        headerTask = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            paneRiseID = nil
            paneCoverTransition = nil
            mode = destination
            if usesStage {
                // What a pull brings in beside the cover: the lyrics, until Up next is chosen.
                tabletContentMode = destination == .queue ? .queue : .lyrics
            } else if destination != .details {
                tabletContentMode = destination == .lyrics ? .lyrics : .queue
            }
            headerIsCompact = destination.isCompact
            coverIsCompact = destination.isCompact
            compactHeaderOpacity = destination.isCompact ? 1 : 0
            expandedHeaderOpacity = destination.isCompact ? 0 : 1
            coverReadyAt = nil
            stageScrollPosition.scrollTo(edge: .top)
            showsNotes = !wideLayoutIsActive && destination == .details
            let showsLyricsNow = presentedPane == .lyrics && !lyricsWaitForOpening
            let keepsHiddenPanes = usesNextCardLayout && !hiddenPanesWaitForOpening
            lyricsPane =
                showsLyricsNow
                ? .visible
                : NowPlayingPanePresentation(
                    isMounted: keepsHiddenPanes && !lyricsWaitForOpening, scale: usesNextCardLayout ? 0.93 : 1
                )
            lyricsReveal = showsLyricsNow ? .immediate : .hidden
            queuePane =
                presentedPane == .queue
                ? .visible
                : NowPlayingPanePresentation(
                    isMounted: keepsHiddenPanes, rise: usesNextCardLayout ? 1 : 0
                )
            notesPane = presentedPane == .details ? .visible : NowPlayingPanePresentation()
        }
    }

    /// Building the lyrics was about 85 ms of the ~190 ms before Now Playing's first frame (device runs leaving
    /// parts out), so opening in lyrics shows the cover, title and controls at once and the lyrics rise in once the
    /// sheet is up, the entrance they use after a late load. Reduce Motion uses only its short fade;
    /// the wide iPad layout, landscape and opening on another view build them as before.
    private func revealLyricsAfterOpening() {
        guard lyricsWaitForOpening else { return }
        guard presentedPane == .lyrics, !wideLayoutIsActive, !isPhoneLandscape || usesStage else {
            lyricsWaitForOpening = false
            settleMode()
            return
        }
        lyricsOpeningTask?.cancel()
        lyricsOpeningTask = Task { @MainActor in
            let isReady = await LyricsReveal.afterOpening {
                lyricsWaitForOpening = false
                // A tap on another view in the meantime already chose what shows; its own switch builds lyrics later.
                guard staysOpen, presentedPane == .lyrics, !lyricsPane.isMounted else { return false }
                preparePane(.lyrics, offset: 0, scale: 1)
                return true
            }
            guard isReady, !Task.isCancelled, staysOpen, presentedPane == .lyrics else { return }
            // The layout can turn wide (an iPad's first layout pass) or landscape while the lyrics wait. Its own
            // settling ran while they were still waiting and left them hidden, and this skipped those layouts, so
            // the iPad's lyrics side stayed empty, and the Lyrics button, already on, couldn't bring it back.
            guard !wideLayoutIsActive, !isPhoneLandscape || usesStage else {
                settleMode()
                return
            }
            guard lyricsReveal.animates else { return }
            revealPane(.lyrics, animation: NowPlayingTransition.fade, lyricsReadyAt: .now, animatesLyricsOnMount: true)
        }
    }

    /// Building the lyrics and Up next that wait out of sight was about a quarter of the 290–380 ms the phone stalled
    /// when Now Playing opened (device trace). They are built once the sheet is up instead, one after the
    /// other; a tap on either button before then builds them with its switch, as every switch once did.
    private func mountHiddenPanesAfterOpening(delay: Duration) {
        hiddenPanesTask?.cancel()
        hiddenPanesTask = Task { @MainActor in
            guard (try? await Task.sleep(for: delay)) != nil, staysOpen else { return }
            hiddenPanesWaitForOpening = false
            var transaction = Transaction()
            transaction.disablesAnimations = true
            if usesNextCardLayout, !queuePane.isMounted {
                withTransaction(transaction) { queuePane.isMounted = true }
                guard (try? await Task.sleep(for: .milliseconds(150))) != nil, staysOpen else { return }
            }
            if usesNextCardLayout, !lyricsWaitForOpening, !lyricsPane.isMounted {
                withTransaction(transaction) { lyricsPane.isMounted = true }
            }
        }
    }

    private func settleMode() {
        setInitialMode(mode)
        showControls()
    }

    private func settlePhoneRotation() {
        guard !isPadDevice else { return }
        // The stage carries its pieces over to the other layout itself.
        guard !usesStage else { return }
        paneRiseID = nil
        paneCoverTransition = nil
        modeTask?.cancel()
        headerTask?.cancel()
        headerTask = nil
        // Rotation changes placement while preserving the mounted pane and its browsing state. These ride the
        // rotation's own animation rather than starting a second one.
        headerIsCompact = mode.isCompact
        coverIsCompact = mode.isCompact
        compactHeaderOpacity = mode.isCompact ? 1 : 0
        expandedHeaderOpacity = mode.isCompact ? 0 : 1
        showsNotes = mode == .details
        coverReadyAt = nil
        if mode == .lyrics { lyricsPane = .visible }
        if mode == .queue { queuePane = .visible }
        // Hidden, not animating: the pane stays transparent and its timelines rest until lyrics are chosen again.
        lyricsReveal =
            presentedPane == .lyrics || wideLayoutIsActive
            ? .immediate : LyricsReveal(isShown: false, rise: 0, animates: false)
        discardPanes(except: presentedPane)
    }

    /// The idle timer waits while a finger is down. Touches aren't view state: they change on every tap, and nothing
    /// on screen shows them.
    private func updateTouching(_ change: () -> Void) {
        let wasTouching = isTouching
        change()
        guard isTouching != wasTouching else { return }
        if isTouching { idleTask?.cancel() } else { restartIdleTimer() }
    }

    private func restartIdleTimer() {
        idleTask?.cancel()
        // Keep the panel available while timing or karaoke controls are in use.
        guard canHideControls, !controlsAreHidden, !isTouching, !lyricsAreBrowsing, !showsTimingPill,
            karaokeControls?.showsSliders != true, karaokeControls?.isLoading != true
        else { return }
        let idleStartedAt = ContinuousClock.now
        idleTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            handleLyricsControlsEvent(.idleElapsed(idleStartedAt.duration(to: .now)))
        }
    }

    private func handleLyricsControlsEvent(_ event: LyricsControlsPolicy.Event) {
        let hidden = LyricsControlsPolicy.controlsAreHidden(
            after: event, currentlyHidden: controlsAreHidden,
            touching: isTouching, browsing: lyricsAreBrowsing, canHide: canHideControls
        )
        if hidden { hideControls() } else { showControls() }
    }

    private func hideControls(manually: Bool = false, hidesCover: Bool = false) {
        guard manually ? canManuallyHideControls : canHideControls else { return }
        idleTask?.cancel()
        karaokeControls?.hideSliders()
        withAnimation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel) {
            showsTimingPill = false
            controlsAreHidden = true
            if hidesCover { coverWasManuallyHidden = true }
        }
    }

    private func showControls() {
        withAnimation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel) {
            controlsAreHidden = false
            coverWasManuallyHidden = false
        }
        restartIdleTimer()
    }

    private var nextContext: QueueContext? {
        let queue = player.queue
        guard queue.repeatMode != .one, queue.playingNext.isEmpty else { return nil }
        return !queue.continuePlaying.isEmpty || queue.repeatMode == .all ? queue.context : nil
    }

    private func load(_ request: NowPlayingRequest, connection: MusicAccountConnection?) async {
        activeRequest = request
        if albumCountsSource != request.source {
            albumCounts = [:]
            albumCountsSource = request.source
        }
        albumTrackCount = request.albumID.flatMap { albumCounts[$0] }
        // Shown until the fresh details replace it.
        detail = upcomingDetail.flatMap {
            $0.trackID == request.trackID && $0.source == request.source ? $0.detail : nil
        }
        favoriteOverride = nil
        favoriteRequest = nil
        if wideLayoutIsActive, mode == .details { selectMode(.cover) }
        #if DEBUG
        applyDebugRouteMode()
        #endif
        showsFavoriteError = false
        detailIsLoading = detail == nil
        guard let trackID = request.trackID, let connection else {
            detailIsLoading = false
            return
        }
        let library = connection.musicLibrary
        async let detailLoad: Void = loadDetail(library, trackID: trackID, request: request)
        async let albumLoad: Void = loadAlbum(library, request: request)
        _ = await (detailLoad, albumLoad)
    }

    private func loadDetail(_ library: any MusicLibraryClient, trackID: String, request: NowPlayingRequest) async {
        let loaded = try? await library.songDetail(id: trackID)
        guard !Task.isCancelled, activeRequest == request else { return }
        detail = loaded
        detailIsLoading = false
    }

    private func upcomingRequest(source: LibrarySourceID) -> NowPlayingUpcomingRequest {
        let next = NowPlayingSongSwipe.neighbour(step: 1, in: player.queue)
        return NowPlayingUpcomingRequest(
            trackID: next?.id, albumID: next?.albumId, source: source, isActive: isVisible && scenePhase == .active)
    }

    /// Loads the next song's details and its album's size, a moment after the playing song's own.
    private func prefetchUpcoming(_ upcoming: NowPlayingUpcomingRequest, connection: MusicAccountConnection?) async {
        guard upcoming.isActive, let trackID = upcoming.trackID, let connection else { return }
        do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
        let library = connection.musicLibrary
        if upcomingDetail?.trackID != trackID || upcomingDetail?.source != upcoming.source,
            let loaded = try? await library.songDetail(id: trackID), !Task.isCancelled
        {
            upcomingDetail = NowPlayingUpcomingDetail(trackID: trackID, source: upcoming.source, detail: loaded)
        }
        guard let albumID = upcoming.albumID, albumCountsSource == upcoming.source, albumCounts[albumID] == nil,
            let count = (try? await library.album(id: albumID))?.songCount, count > 0, !Task.isCancelled
        else { return }
        albumCounts[albumID] = count
    }

    private func loadAlbum(_ library: any MusicLibraryClient, request: NowPlayingRequest) async {
        guard let albumID = request.albumID, albumCounts[albumID] == nil else { return }
        let loaded = try? await library.album(id: albumID)
        guard !Task.isCancelled, activeRequest == request, let count = loaded?.songCount, count > 0 else { return }
        albumCounts[albumID] = count
        albumTrackCount = count
    }

    #if DEBUG
    private func cycleDebugModes() async {
        // `-SongbirdDebugOpenArtist` / `-SongbirdDebugOpenAlbum`: what the artist menu's entries do, for a screenshot.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-SongbirdDebugOpenArtist") || arguments.contains("-SongbirdDebugOpenAlbum") {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let track = player.currentTrack else { return }
            (arguments.contains("-SongbirdDebugOpenArtist") ? artistAction(for: track) : albumAction(for: track))?()
            return
        }
        if arguments.contains("-SongbirdDebugSongSwipe") {
            await songSwipe.debugPlay(player: player)
            return
        }
        // `-SongbirdDebugAutoplayToggle`: turns Autoplay off and on every 3.5 s, to record both motions in Up next.
        if arguments.contains("-SongbirdDebugAutoplayToggle") {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(3500)) } catch { return }
                player.setAutoplay(!player.queue.isAutoplayOn)
            }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTour"),
            !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugOpenClose")
        {
            // Once per launch: the stress tour reopens Now Playing, which must not start this part again.
            guard !Self.debugTourHasRun else { return }
            Self.debugTourHasRun = true
            await runDebugTour()
            return
        }
        // With `-SongbirdDebugTour`, the tour runs its own timed mode cycle instead.
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugModeCycle"),
            !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTour")
        else { return }
        // `-SongbirdDebugModeCycleLyricsQueue`: straight between lyrics and Up next, the switch seen to glitch.
        // `-SongbirdDebugModeCycleFlip`: the cover's flip to the liner notes and back, as a tap on the big cover does.
        let modes: [NowPlayingMode] =
            ProcessInfo.processInfo.arguments.contains("-SongbirdDebugModeCycleLyricsQueue")
            ? [.lyrics, .queue]
            : ProcessInfo.processInfo.arguments.contains("-SongbirdDebugModeCycleFlip")
                ? [.cover, .details, .cover, .details] : [.lyrics, .cover, .queue, .cover]
        DebugHitchProbe.startIfRequested()
        do {
            try await Task.sleep(for: .seconds(2))
            for step in 0..<(modes.count * 2) {
                if step > 0 { try await Task.sleep(for: .milliseconds(2500)) }
                guard !Task.isCancelled, isVisible else { return }
                DebugHitchProbe.mark("to \(modes[step % modes.count])")
                selectMode(modes[step % modes.count])
            }
            try await Task.sleep(for: .milliseconds(2500))
            for _ in 0..<4 {
                DebugHitchProbe.mark("play/pause")
                player.togglePlayPause()
                try await Task.sleep(for: .milliseconds(1500))
            }
            DebugHitchProbe.mark("done")
        } catch {
            return
        }
    }

    /// `-SongbirdDebugTour` (with MainView's half): the cover, lyrics with line changes (and jumps when
    /// `-SongbirdDebugLyricJumps` is also set), Up next, back to lyrics, the timing bar, Wrong lyrics, and the cover
    /// again, so a device trace covers Now Playing's interactions without a finger.
    @MainActor private static var debugTourHasRun = false

    private func runDebugTour() async {
        func pause(_ seconds: Double) async throws { try await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }
        // With `-SongbirdDebugStress`: everything Now Playing does, hard and fast, each part timed on its own.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStress") {
            do {
                try await pause(1.5)
                let cycle: [(String, NowPlayingMode)] = [
                    ("cover to lyrics", .lyrics), ("lyrics to cover", .cover), ("cover to Up next", .queue),
                    ("Up next to lyrics", .lyrics), ("lyrics to Up next", .queue), ("Up next to cover", .cover),
                ]
                for (name, destination) in cycle {
                    DebugHitchProbe.mark(name)
                    selectMode(destination)
                    try await pause(1.2)
                }
                DebugHitchProbe.mark("rapid lyrics toggles")
                for toggle in 0..<16 {
                    selectMode(toggle.isMultiple(of: 2) ? .lyrics : .cover)
                    try await pause(0.25)
                }
                try await pause(1)
                selectMode(.lyrics)
                try await pause(1.5)
                DebugHitchProbe.mark("rapid play/pause")
                for _ in 0..<8 {
                    player.togglePlayPause()
                    try await pause(0.4)
                }
                try await pause(1)
                DebugHitchProbe.mark("seeks")
                if let duration = player.duration, duration > 30 {
                    for fraction in [0.2, 0.6, 0.35, 0.8, 0.5, 0.25] {
                        player.seek(to: duration * fraction)
                        try await pause(0.8)
                    }
                }
                try await pause(1)
                DebugHitchProbe.mark("skipping forward")
                for _ in 0..<3 {
                    player.next()
                    try await pause(1.5)
                }
                DebugHitchProbe.mark("skipping back")
                for _ in 0..<3 {
                    player.previous()
                    try await pause(1.5)
                }
                DebugHitchProbe.mark("Wrong lyrics open and close")
                for _ in 0..<2 {
                    presentWrongLyrics()
                    try await pause(3)
                    songMenuPresentation = nil
                    try await pause(1.5)
                }
                DebugHitchProbe.mark("timing bar")
                for _ in 0..<2 {
                    showTimingPill()
                    try await pause(1.5)
                    hideTimingPill()
                    try await pause(1)
                }
                selectMode(.cover)
                try await pause(1)
                DebugHitchProbe.mark("Now Playing stress done")
            } catch {}
            return
        }
        // With `-SongbirdDebugQueueSpam` too, the tour is the Up next button pressed again and again, as a thumb does
        // it, which lagged and took about two seconds to settle.
        // First each opening and each closing timed on its own, then rounds of faster presses, each followed by the
        // quiet seconds in which it settles.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugQueueSpam") {
            do {
                try await pause(2)
                // `-SongbirdDebugQueueSpamLong`: one opening to build what the first one builds, then half a minute
                // of steady presses and nothing else, for a call-stack sample taken in the middle.
                if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugQueueSpamLong") {
                    selectMode(.queue)
                    try await pause(1.5)
                    selectMode(.cover)
                    try await pause(7.5)
                    DebugHitchProbe.mark("Up next pressed every 300 ms, for the sample")
                    for press in 0..<100 {
                        selectMode(press.isMultiple(of: 2) ? .queue : .cover)
                        try await pause(0.3)
                    }
                    DebugHitchProbe.mark("Up next presses done")
                    return
                }
                for press in 1...6 {
                    DebugHitchProbe.mark("Up next opens #\(press)")
                    selectMode(.queue)
                    try await pause(0.6)
                    DebugHitchProbe.mark("Up next closes #\(press)")
                    selectMode(.cover)
                    try await pause(0.6)
                }
                for gap in [0.3, 0.2, 0.12] {
                    DebugHitchProbe.mark("Up next pressed every \(Int(gap * 1000)) ms")
                    for press in 0..<20 {
                        selectMode(press.isMultiple(of: 2) ? .queue : .cover)
                        try await pause(gap)
                    }
                    selectMode(.cover)
                    DebugHitchProbe.mark("first second after presses every \(Int(gap * 1000)) ms")
                    try await pause(1)
                    DebugHitchProbe.mark("second second after presses every \(Int(gap * 1000)) ms")
                    try await pause(1)
                    DebugHitchProbe.mark("third second after presses every \(Int(gap * 1000)) ms")
                    try await pause(1)
                }
                DebugHitchProbe.mark("Up next presses done")
            } catch {}
            return
        }
        // With `-SongbirdDebugSkips` too, the tour is just skips, each timed on its own: four with the lyrics showing,
        // four on the cover and two back. `-SongbirdDebugSkips 6` waits that many seconds between them (2 otherwise).
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSkips") {
            let gap = max(1, UserDefaults.standard.double(forKey: "SongbirdDebugSkips"))
            do {
                try await pause(2)
                selectMode(.lyrics)
                try await pause(3)
                // `-SongbirdDebugSkipsPairs`: some seconds on a song (the gap, at least five), then two skips a second
                // apart, three times: the quick second skip that was silent far from the server.
                // `-SongbirdDebugSkipsTwice`: on the cover, a second skip at three points in the first's half turn
                // (before and after it is edge-on), to watch the cover follow both.
                if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSkipsTwice") {
                    selectMode(.cover)
                    for (round, second) in [0.08, 0.2, 0.35].enumerated() {
                        try await pause(3)
                        DebugHitchProbe.mark("skip twice #\(round + 1) first")
                        player.next()
                        try await pause(second)
                        DebugHitchProbe.mark("skip twice #\(round + 1) second")
                        player.next()
                    }
                    try await pause(3)
                    DebugHitchProbe.mark("skips done")
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSkipsPairs") {
                    for round in 1...3 {
                        try await pause(max(5, gap))
                        DebugHitchProbe.mark("skip pair #\(round) first")
                        player.next()
                        try await pause(1)
                        DebugHitchProbe.mark("skip pair #\(round) second")
                        player.next()
                    }
                    try await pause(max(5, gap))
                    DebugHitchProbe.mark("skips done")
                    return
                }
                for round in 1...4 {
                    DebugHitchProbe.mark("skip in lyrics #\(round)")
                    player.next()
                    try await pause(max(2, gap))
                }
                // `-SongbirdDebugSkipsReturn`: only those four, then back to the song the run began on, so the
                // next run (with another part left out) times the same four songs.
                if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSkipsReturn") {
                    DebugHitchProbe.mark("going back")
                    for _ in 1...4 {
                        player.previous()
                        try await pause(0.5)
                    }
                    DebugHitchProbe.mark("skips done")
                    return
                }
                selectMode(.cover)
                try await pause(2)
                for round in 1...4 {
                    DebugHitchProbe.mark("skip on the cover #\(round)")
                    player.next()
                    try await pause(max(2, gap))
                }
                for round in 1...2 {
                    DebugHitchProbe.mark("skip back #\(round)")
                    player.previous()
                    try await pause(max(2, gap))
                }
                DebugHitchProbe.mark("skips done")
            } catch {}
            return
        }
        // With `-SongbirdDebugModeCycle` too, the tour is just the mode switches, three rounds, each timed on its own.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugModeCycle") {
            let rounds: [(String, NowPlayingMode)] = [
                ("cover to lyrics", .lyrics), ("lyrics to cover", .cover), ("cover to Up next", .queue),
                ("Up next to lyrics", .lyrics), ("lyrics to Up next", .queue), ("Up next to cover", .cover),
            ]
            do {
                try await pause(2)
                for round in 1...3 {
                    for (name, destination) in rounds {
                        DebugHitchProbe.mark("\(name) #\(round)")
                        selectMode(destination)
                        try await pause(1.6)
                    }
                }
                // Then the lyrics button pressed rapidly, as a listener might: sixteen toggles, four a second.
                DebugHitchProbe.mark("rapid lyrics toggles")
                for toggle in 0..<16 {
                    selectMode(toggle.isMultiple(of: 2) ? .lyrics : .cover)
                    try await pause(0.25)
                }
                try await pause(1.5)
                DebugHitchProbe.mark("mode cycle done")
            } catch {}
            return
        }
        do {
            try await pause(2)
            DebugHitchProbe.mark("cover to lyrics")
            selectMode(.lyrics)
            try await pause(1)
            DebugHitchProbe.mark("lyrics playing")
            try await pause(5)
            DebugHitchProbe.mark("lyrics to Up next")
            selectMode(.queue)
            try await pause(1)
            DebugHitchProbe.mark("Up next open")
            try await pause(2)
            DebugHitchProbe.mark("Up next to lyrics")
            selectMode(.lyrics)
            try await pause(2)
            DebugHitchProbe.mark("timing bar")
            showTimingPill()
            try await pause(3)
            DebugHitchProbe.mark("timing bar closing")
            hideTimingPill()
            try await pause(1)
            DebugHitchProbe.mark("Wrong lyrics opening")
            presentWrongLyrics()
            try await pause(5)
            DebugHitchProbe.mark("Wrong lyrics closing")
            songMenuPresentation = nil
            try await pause(2)
            DebugHitchProbe.mark("lyrics to cover")
            selectMode(.cover)
            try await pause(2)
            DebugHitchProbe.mark("cover to lyrics again")
            selectMode(.lyrics)
            try await pause(2)
            DebugHitchProbe.mark("lyrics settled")
        } catch {
            return
        }
    }

    private func applyDebugRouteMode() {
        switch UITestSupport.route?.name {
        case "now-playing-lyrics":
            setInitialMode(.lyrics)
        case "now-playing-artwork":
            setInitialMode(.cover)
        case "now-playing-notes":
            setInitialMode(.details)
        case "now-playing-queue":
            setInitialMode(.queue)
        default: break
        }
    }

    private var debugRouteIsReady: Bool {
        guard let track = player.currentTrack else { return false }
        switch UITestSupport.route?.name {
        case "now-playing-artwork":
            return !showsLyrics && !showsQueue && !showsNotes && debugArtworkIsReady
        case "now-playing-notes":
            return (usesStage || mode == .details) && (wideLayoutIsActive ? notesPane.isMounted : showsNotes)
                && activeRequest?.trackID == track.id && !detailIsLoading
        case "now-playing-queue":
            return showsQueue
        case "now-playing-lyrics":
            return showsLyrics && !showsQueue && activeRequest?.trackID == track.id && !lyricsAreLoading
        default:
            return false
        }
    }
    #endif

    private func toggleFavorite() {
        // With no server found the star is kept on the phone and sent later (`KeptLibraryWrites`).
        guard favoriteRequest == nil, let track = player.currentTrack,
            let accountId = accounts.currentAccountId
        else { return }
        let request = UUID()
        let previous = isFavorite
        let favorite = !previous
        let source = LibrarySourceID(accountID: accountId, musicConnection: accounts.currentMusicConnection)
        let factsGeneration = factsStore?.generation
        favoriteRequest = request
        favoriteOverride = favorite
        Task { @MainActor in
            do {
                try await SongFavorites.setFavorite(
                    favorite, for: track, source: source, accounts: accounts, factsStore: factsStore)
                guard favoriteRequest == request, accounts.currentAccountId == accountId,
                    player.currentTrack?.id == track.id, factsStore?.generation == factsGeneration
                else { return }
                favoriteRequest = nil
                if factsStore?.isFavorite(for: track.id) != nil { favoriteOverride = nil }
            } catch {
                guard favoriteRequest == request, accounts.currentAccountId == accountId,
                    player.currentTrack?.id == track.id, factsStore?.generation == factsGeneration
                else { return }
                favoriteOverride = previous
                favoriteRequest = nil
                showsFavoriteError = true
            }
        }
    }
}

/// Artwork, title and artist enter and leave as one lightweight view, independent of List cells.
struct NowPlayingQueueHeader<MenuItems: View>: View {
    let track: PlayableTrack
    let entryID: UUID?
    let presentation: QueuePresentation
    let detail: SongDetail?
    let palette: ArtworkPalette
    let isFavorite: Bool
    let favoriteLabel: String
    let favoriteIsUpdating: Bool
    let keep: ItemFacts.Keep?
    let tablet: Bool
    let includesArtwork: Bool
    let onArtwork: @MainActor () -> Void
    let onFavorite: @MainActor () -> Void
    let onArtist: (@MainActor () -> Void)?
    let onAlbum: (@MainActor () -> Void)?
    var onSource: (@MainActor () -> Void)? = nil
    var artistLinks: [NowPlayingArtistLink] = []
    var sourceTitle: String? = nil
    @ViewBuilder let menuItems: @MainActor () -> MenuItems
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @ScaledMetric(relativeTo: .title) private var tabletTitleSize: CGFloat = 26
    // The lyrics header's sizes (NowPlayingTrackHeader, compact), so switching between lyrics and Up next moves nothing.
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var artistSize: CGFloat = 15

    private var matchingDetail: SongDetail? { detail?.song.track.id == track.id ? detail : nil }

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: tablet ? 10 : 12))
        layout {
            ZStack(alignment: .leading) {
                trackContent
                    .id(entryID)
                    .transition(QueueSongTransition(presentation: presentation, isHeader: true))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                Button(action: onFavorite) {
                    SongSaveGlyph(
                        isSaved: isFavorite, keep: keep, size: 22, weight: .semibold, controlSize: 44,
                        badgeBackground: .white, badgeForeground: palette.background
                    )
                }
                .buttonStyle(NowPlayingGlyphButtonStyle())
                .accessibilityLabel(favoriteLabel)
                // A copy kept on the server names itself in the label, which then doesn't say what a tap does.
                .accessibilityHint(isFavorite && keep != nil ? String(localized: "Removes it from your favorites") : "")
                .disabled(favoriteIsUpdating)
                Menu {
                    menuItems()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .menuStyle(.button)
                .buttonStyle(NowPlayingGlyphButtonStyle())
                .accessibilityLabel("More actions for \(MediaTitleFormatting.song(track.title))")
            }
        }
        .foregroundStyle(palette.primaryText)
    }

    private var trackContent: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if includesArtwork {
                Button(action: onArtwork) {
                    ArtworkImage(
                        url: track.artworkURL, item: track.coverItem,
                        cornerRadius: NowPlayingCoverGeometry.compactCornerRadius
                    )
                    .frame(width: NowPlayingCoverGeometry.compactSide, height: NowPlayingCoverGeometry.compactSide)
                    .shadow(color: .black.opacity(0.3), radius: 7, y: 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show cover")
            }
            NowPlayingSwipeTitles { neighbour in titles(neighbour) }
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The title and artist of the header's own song, or of the neighbour a swipe is bringing in.
    private func titles(_ neighbour: PlayableTrack?) -> some View {
        let shown = neighbour ?? track
        let isExplicit =
            factsStore?.facts(for: shown.id)?.explicit
            ?? (neighbour == nil ? matchingDetail?.song.isExplicit : nil) ?? false
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(MediaTitleFormatting.song(shown.title))
                    .font(.system(size: tablet ? tabletTitleSize : titleSize, weight: tablet ? .heavy : .semibold))
                    .lineLimit(tablet || dynamicTypeSize.isAccessibilitySize ? nil : 1)
                if !tablet, isExplicit {
                    ExplicitBadge()
                        .fixedSize()
                }
            }
            .accessibilityAddTraits(.isHeader)
            Group {
                if neighbour == nil {
                    artistLine
                } else {
                    NowPlayingArtistMenu(
                        artist: MediaTitleFormatting.artist(shown.artist),
                        limitsLines: !tablet && !dynamicTypeSize.isAccessibilitySize
                    )
                }
            }
            .font(tablet ? .title3 : .system(size: artistSize))
            .foregroundStyle(palette.primaryText.opacity(tablet ? 0.7 : 0.72))
        }
    }

    private var artistLine: some View {
        NowPlayingArtistMenu(
            artist: MediaTitleFormatting.artist(track.artist), onArtist: onArtist, onAlbum: onAlbum, onSource: onSource,
            artistLinks: artistLinks,
            albumTitle: (matchingDetail?.albumTitle ?? track.album).map(MediaTitleFormatting.album),
            sourceTitle: sourceTitle, limitsLines: !tablet && !dynamicTypeSize.isAccessibilitySize
        )
    }
}

private struct NowPlayingQueuePreview: View {
    @State private var queue = Self.makeQueue()
    @State private var presentation = QueuePresentation()
    @State private var isFavorite = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private let palette = ArtworkPalette.nowPlayingFallback

    var body: some View {
        VStack(spacing: 14) {
            if let entry = presentation.queue?.current ?? queue.current {
                NowPlayingQueueHeader(
                    track: entry.track, entryID: entry.id,
                    presentation: presentation,
                    detail: nil, palette: palette, isFavorite: isFavorite,
                    favoriteLabel: isFavorite ? "Unfavorite" : "Favorite", favoriteIsUpdating: false,
                    keep: nil, tablet: false, includesArtwork: true, onArtwork: {},
                    onFavorite: { isFavorite.toggle() }, onArtist: nil, onAlbum: nil
                ) { EmptyView() }
                .padding(.horizontal, 20)
            }
            QueueContent(
                queue: queue, color: palette.primaryText, background: palette.background,
                onJump: { queue.jump(to: $0) }, onRemove: { queue.remove([$0]) },
                onMove: { queue.move($0, to: $1, at: $2) }, onClear: { queue.clearPlayingNext() },
                onShuffle: { queue.setShuffle($0) }, onRepeat: { queue.setRepeat($0) },
                onAutoplay: { queue.setAutoplay($0) }, presentation: presentation,
                showsNextCard: !isPadDevice && verticalSizeClass != .compact && !dynamicTypeSize.isAccessibilitySize
            )
            HStack {
                Button("Previous", systemImage: "backward.end.fill") { queue.previous() }
                Button("Next", systemImage: "forward.end.fill") { queue.advance(userInitiated: true) }
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .padding(.bottom, 16)
        }
        .padding(.top, 16)
        .background(palette.background)
        .foregroundStyle(palette.primaryText)
        .preferredColorScheme(.dark)
        .onChange(of: queue, initial: true) {
            presentation.update(queue, isPresented: true, reduceMotion: reduceMotion)
        }
    }

    private static func makeQueue() -> PlayQueue {
        func track(_ id: String, _ title: String, _ artist: String) -> PlayableTrack {
            PlayableTrack(id: id, title: title, artist: artist, album: "Paper Moons")
        }
        var queue = PlayQueue()
        queue.start(
            [
                track("current", "Two Moons Over Ohio", "Juno Reyes & Ada Mirren"),
                track("context-1", "Paper Moons", "Juno Reyes"),
                track("context-2", "Cartographer", "Juno Reyes"),
            ], context: QueueContext(kind: .album, title: "Paper Moons"))
        queue.playLast([
            track("next-1", "Northern Lights", "Ada Mirren"), track("next-2", "Ember Season", "The Lantern Choir"),
        ])
        queue.appendAutoplay([
            track("autoplay-1", "Half Moon Bay", "The Tidelines"),
            track("autoplay-2", "Evening Tide", "The Tidelines"),
            track("autoplay-3", "The Long Way Home", "Ada Mirren"),
        ])
        return queue
    }
}

#Preview("Up next") {
    NowPlayingQueuePreview()
}

#Preview("Up next · Large text") {
    NowPlayingQueuePreview()
        .dynamicTypeSize(.accessibility5)
}

private struct NowPlayingSongMenuPresentation: Identifiable {
    let destination: SongMenuPresentation
    let song: LibraryTrack

    var id: String { destination.id }
}

private enum NowPlayingBrowseDestination: Identifiable {
    case artist(ArtistSummary)
    case album(AlbumSummary)
    case playlist(PlaylistSummary)

    var id: String {
        switch self {
        case .artist(let artist): "artist:\(artist.id)"
        case .album(let album): "album:\(album.id)"
        case .playlist(let playlist): "playlist:\(playlist.id)"
        }
    }
}

private struct NowPlayingBrowseView: View {
    let destination: NowPlayingBrowseDestination
    @State private var router = BrowseRouter()

    var body: some View {
        NavigationStack(path: $router.path) {
            Group {
                switch destination {
                case .artist(let artist): ArtistView(summary: artist)
                case .album(let album): AlbumView(summary: album)
                case .playlist(let playlist): PlaylistView(summary: playlist)
                }
            }
            .browseDestinations()
        }
        .additionNoticeInSheet()
        .environment(router)
    }
}

private struct NowPlayingPhoneLandscapeStageLayout: Layout, Sendable {
    let size: CGSize
    let columnLeading: CGFloat
    let headerHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
        let top = headerHeight + 12
        subviews[1].place(
            at: CGPoint(x: bounds.minX + columnLeading, y: bounds.minY + top),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: max(1, bounds.width - columnLeading), height: max(1, size.height - top))
        )
    }
}

/// The artwork and controls stay beside the independently scrolling lyrics or queue on iPad.
struct NowPlayingTabletLayout<Artwork: View, Panel: View, Modes: View>: View {
    let color: Color
    let onDismiss: @MainActor () -> Void
    @ViewBuilder let artwork: @MainActor (CGFloat) -> Artwork
    @ViewBuilder let panel: @MainActor () -> Panel
    @ViewBuilder let modes: @MainActor () -> Modes

    var body: some View {
        GeometryReader { geometry in
            let margin: CGFloat = geometry.size.width >= 1_000 ? 70 : 32
            let gap: CGFloat = geometry.size.width >= 1_000 ? 90 : 40
            let side = min(420, (geometry.size.width - margin * 2 - gap) * 0.436)
            ZStack(alignment: .top) {
                HStack(alignment: .top, spacing: gap) {
                    ScrollView {
                        artwork(side)
                            .padding(.bottom, 32)
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                    .frame(width: side)
                    panel()
                        .padding(.top, 40)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, margin)
                .padding(.top, 90)
                .padding(.bottom, 32)
                HStack {
                    Spacer(minLength: 0)
                    modes()
                }
                .padding(.trailing, 28)
                .padding(.top, 26)
                NowPlayingGrabber(color: color, dismiss: onDismiss, handleWidth: 44)
                    .offset(y: -5)
            }
        }
    }
}

/// Reads the lyrics offset itself: the player republishes the lyrics clock twice a second while playing, and only
/// the bar needs to follow it.
/// The timing bar for this song, or, while headphones, a car or a speaker play, for every song on that device:
/// a switch above the bar picks which. The player's offset is always the two added together.
private struct NowPlayingLyricsTimingBar: View {
    let color: Color
    let onCommit: @MainActor (TimeInterval) -> Void
    let onDone: @MainActor () -> Void
    let onHeightChange: @MainActor (CGFloat) -> Void
    @Environment(PlayerController.self) private var player
    @State private var device = LyricsDeviceDelays.current
    @State private var adjustsDevice = false

    private var deviceDelay: TimeInterval { LyricsDeviceDelays.delay(for: device) }
    /// The song's own nudge: what the player runs, less the device's saved one.
    private var songOffset: TimeInterval { LyricsTimingOffsets.clamped(player.lyricsClock.offset - deviceDelay) }

    var body: some View {
        VStack(spacing: 8) {
            if let device {
                Picker(String(localized: "Timing for"), selection: $adjustsDevice) {
                    Text("This Song").tag(false)
                    Text(verbatim: device.name).tag(true)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                .transition(.opacity)
            }
            if adjustsDevice, let device {
                // While the device's ruler moves, the song's nudge stays as it was when the switch was made.
                DeviceTimingBar(
                    device: device, songOffset: songOffset, color: color, onDone: onDone,
                    setOffset: { player.setLyricsOffset($0) }
                )
                // A new song brings its own nudge to keep under the device's.
                .id("\(device.id)|\(player.currentTrack?.id ?? "")")
            } else {
                LyricsTimingBar(
                    offset: songOffset, color: color,
                    onChange: { player.setLyricsOffset($0 + deviceDelay) }, onCommit: onCommit, onDone: onDone
                )
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            onHeightChange($0)
        }
        .onReceive(LyricsDeviceDelays.routeChanges) {
            let now = LyricsDeviceDelays.current
            guard now != device else { return }
            device = now
            if now == nil { adjustsDevice = false }
        }
    }
}

private struct DeviceTimingBar: View {
    let device: LyricsDeviceDelays.Device
    let color: Color
    let onDone: @MainActor () -> Void
    let setOffset: @MainActor (TimeInterval) -> Void
    @State private var songOffset: TimeInterval
    @State private var delay: TimeInterval

    init(
        device: LyricsDeviceDelays.Device, songOffset: TimeInterval, color: Color,
        onDone: @escaping @MainActor () -> Void,
        setOffset: @escaping @MainActor (TimeInterval) -> Void
    ) {
        self.device = device
        self.color = color
        self.onDone = onDone
        self.setOffset = setOffset
        _songOffset = State(initialValue: songOffset)
        _delay = State(initialValue: LyricsDeviceDelays.delay(for: device))
    }

    var body: some View {
        LyricsTimingBar(
            offset: delay, color: color,
            onChange: { setOffset(songOffset + $0) },
            onCommit: { value in
                delay = value
                setOffset(songOffset + value)
                LyricsDeviceDelays.setDelay(value, for: device)
            },
            onDone: onDone
        )
    }
}

/// The controls stay up while the mixer is open or loading; each change starts their hide timer again. Its own
/// modifier, as the screen's modifier chain is already at the type checker's limit.
private struct KaraokeIdleTimerReset: ViewModifier {
    let controls: KaraokeControlsState?
    let restart: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: controls?.showsSliders) { restart() }
            .onChange(of: controls?.isLoading) { restart() }
    }
}

/// A small glass handle above the Home indicator's zone that brings the hidden controls back. It doesn't bounce;
/// its place and its leaving are animated where it is shown.
struct NowPlayingControlsHint: View {
    let color: Color
    let onShowControls: @MainActor () -> Void

    var body: some View {
        Button(action: onShowControls) {
            Image(systemName: "chevron.up")
                .font(.footnote.weight(.bold))
                .foregroundStyle(color.opacity(0.85))
                .frame(width: 72, height: 32)
                .glassEffect(.regular.tint(color.opacity(0.06)), in: .capsule)
                .frame(width: 120, height: 44)
                .contentShape(.rect)
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        // A swipe up on the handle brings the controls back too.
        .simultaneousGesture(
            DragGesture(minimumDistance: 8).onEnded { value in
                if value.translation.height < -8 { onShowControls() }
            }
        )
        .accessibilityLabel("Show controls")
    }
}

/// The handle in its place under the lyrics. When the panel returns the handle rides it: it travels as far as the
/// panel does, on the panel's own curve, so it is carried up ahead of the panel's top edge while it fades; on a
/// curve of its own it moved slower than the panel, which slid over it. When the panel leaves,
/// the handle is set back unseen and fades in where it rests; riding the panel down, it hung over the lyrics on the
/// way (simulator recording). One view for the player and the fixture screen, so a recording shows what the phone
/// does.
struct NowPlayingControlsHandle: View {
    /// Shown while the panel is hidden.
    let isShown: Bool
    /// How far the panel travels when it hides.
    let travel: CGFloat
    let bottomInset: CGFloat
    let color: Color
    let onShowControls: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NowPlayingControlsHint(color: color, onShowControls: onShowControls)
            .padding(.bottom, bottomInset + 6)
            .offset(y: isShown || reduceMotion ? 0 : -travel)
            .animation(isShown ? nil : NowPlayingTransition.panel, value: isShown)
            .opacity(isShown ? 1 : 0)
            .animation(isShown ? .easeOut(duration: 0.25).delay(0.2) : .easeOut(duration: 0.16), value: isShown)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(.container, edges: .bottom)
    }
}

/// Equatable on what it shows, like Up next's rows: its actions reach the player and Now Playing's own state, which
/// stay the same, so Now Playing redrawing for play/pause, the scrubber or the header no longer rebuilds the lyrics.
struct NowPlayingLyricsContent: View, Equatable {
    let lyrics: Lyrics?
    /// A fixed position for previews and fixtures; nil follows the player's lyrics clock.
    var position: TimeInterval? = nil
    let isLoading: Bool
    let color: Color
    let onSeek: @MainActor (TimeInterval) -> Void
    var hasFailed = false
    /// Offline or the server didn't answer; the loader tries again by itself.
    var isWaitingForConnection = false
    var writtenBy: [String] = []
    var onBrowsingChange: @MainActor (Bool) -> Void = { _ in }
    var onScroll: @MainActor (LyricsControlsPolicy.ScrollDirection) -> Void = { _ in }
    var onEmptySpaceTap: @MainActor () -> Void = {}
    var controlsOverlayHeight: CGFloat = 0
    var reveal: LyricsReveal = .shown
    /// Extra room at the trailing edge, for the timing pill.
    var trailingInset: CGFloat = 0
    /// Extra room above the first line, for the up-next card.
    var topInset: CGFloat = 0
    /// What the actions read from Now Playing besides its state (phone landscape), so a skipped redraw never keeps
    /// actions made for another layout.
    var actionsKey: Int = 0

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.actionsKey == rhs.actionsKey && lhs.lyrics == rhs.lyrics && lhs.position == rhs.position
            && lhs.isLoading == rhs.isLoading
            && lhs.color == rhs.color && lhs.hasFailed == rhs.hasFailed
            && lhs.isWaitingForConnection == rhs.isWaitingForConnection && lhs.writtenBy == rhs.writtenBy
            && lhs.controlsOverlayHeight == rhs.controlsOverlayHeight
            && lhs.reveal == rhs.reveal && lhs.trailingInset == rhs.trailingInset && lhs.topInset == rhs.topInset
    }

    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @State private var loadingStartedAt: Date?
    @State private var frozenAt: Date?
    @State private var firstRow: LyricsFirstRowFrame?
    @State private var loadingReveal: LyricsLoadingReveal?
    @State private var loadingDotMotion = LyricsLoadingDotMotion()
    @State private var cueOpacity = 0.0
    @State private var cueScale: CGFloat = 1
    @State private var merge: CGFloat = 0
    @State private var stretch: CGFloat = 0
    @State private var dissolve: CGFloat = 0
    @State private var messageOpacity = 1.0

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingLyricsContent")
        content
            .background {
                if usableLyrics == nil {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { onEmptySpaceTap() }
                }
            }
            .overlayPreferenceValue(LyricsFirstRowPreference.self) { anchor in
                loadingOverlay(anchor)
            }
            .modifier(KaraokeLyricsControls())
            .task(id: LoadingRequest(resolution: resolution, reduceMotion: reduceMotion)) {
                do { try await updateLoadingPresentation() } catch { return }
            }
    }

    private var content: some View {
        Group {
            if let lyrics = usableLyrics {
                LyricsView(
                    lyrics: lyrics, position: position, onSeek: { onSeek($0) },
                    writtenBy: writtenBy, onBrowsingChange: onBrowsingChange, onScroll: onScroll,
                    onEmptySpaceTap: onEmptySpaceTap, controlsOverlayHeight: controlsOverlayHeight,
                    reveal: reveal,
                    loadingReveal: loadingReveal, trailingInset: trailingInset, topInset: topInset
                )
            } else {
                placeholder
                    .opacity(reveal.isShown ? 1 : 0)
                    .animation(placeholderAnimation, value: reveal)
            }
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if isLoading {
            Color.clear
        } else {
            Text(
                isWaitingForConnection
                    ? String(localized: "Lyrics will load when you're back online")
                    : hasFailed
                        ? String(localized: "Couldn't load lyrics") : String(localized: "No lyrics for this song")
            )
            .font(.body.weight(.semibold))
            .foregroundStyle(color.opacity(0.6))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The controls cover most of a sideways phone's lyrics area, and hid the message centered in it.
            .padding(.bottom, isPhoneLandscape ? controlsOverlayHeight : 0)
            .opacity(messageOpacity)
        }
    }

    private func loadingOverlay(_ anchor: LyricsFirstRowAnchor?) -> some View {
        GeometryReader { geometry in
            let frame = anchor.map { LyricsFirstRowFrame(bounds: geometry[$0.bounds], interlude: $0.interlude) }
            Group {
                if let loadingStartedAt {
                    LyricsLoadingIndicator(
                        startedAt: loadingStartedAt, position: position ?? 0, motion: loadingDotMotion,
                        firstRow: firstRow, frozenAt: frozenAt, handoff: loadingReveal?.handoff,
                        merge: merge, stretch: stretch, dissolve: dissolve,
                        cueScale: cueScale, isLoading: usableLyrics == nil && isLoading,
                        stageIsVisible: reveal.isShown && cueOpacity > 0.001
                    )
                    .opacity(cueOpacity)
                    .opacity(reveal.isShown ? 1 : 0)
                    .animation(placeholderAnimation, value: reveal)
                }
            }
            // Only the loading cue uses the first row; following it otherwise wrote state on every scroll frame.
            .onChange(of: frame, initial: true) { _, frame in
                if loadingStartedAt != nil { firstRow = frame }
            }
        }
    }

    private var usableLyrics: Lyrics? {
        lyrics.flatMap { lyrics in
            lyrics.lines.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ? lyrics : nil
        }
    }

    private var resolution: LoadingResolution {
        if usableLyrics != nil { return .lyrics }
        return isLoading ? .loading : .empty
    }

    private func updateLoadingPresentation() async throws {
        switch resolution {
        case .loading:
            guard loadingStartedAt == nil else { return }
            try await Task.sleep(for: .milliseconds(300))
            try Task.checkCancellation()
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                loadingStartedAt = .now
                frozenAt = nil
                firstRow = nil
                loadingReveal = LyricsLoadingReveal()
                loadingDotMotion.state.reset()
                cueOpacity = 0
                cueScale = reduceMotion ? 1 : 0.5
                merge = 0
                stretch = 0
                dissolve = 0
                messageOpacity = 0
            }
            withAnimation(reduceMotion ? SongbirdMotion.quickOut : .smooth(duration: 0.5)) {
                cueOpacity = 1
                cueScale = 1
            }
        case .lyrics:
            guard let loadingStartedAt else {
                if loadingReveal?.isComplete == false {
                    loadingReveal?.firstRowProgress = 1
                    loadingReveal?.followingRowsAreShown = true
                    loadingReveal?.isComplete = true
                }
                return
            }
            do {
                try await handOffToLyrics(from: loadingStartedAt)
            } catch {
                // Interrupted part way (the lyrics loading again after a reconnect, or Now Playing going away): the
                // cue must never stay over the lyrics, so the handoff finishes at once.
                finishHandoff()
                throw error
            }
        case .empty:
            guard loadingStartedAt != nil else { return }
            frozenAt = .now
            if reduceMotion {
                withAnimation(SongbirdMotion.quickOut) {
                    cueOpacity = 0
                    messageOpacity = 1
                }
                try await Task.sleep(for: .milliseconds(200))
                loadingStartedAt = nil
            } else {
                withAnimation(.easeOut(duration: 0.3)) {
                    cueOpacity = 0
                    cueScale = 0
                }
                try await Task.sleep(for: .milliseconds(300))
                loadingStartedAt = nil
                withAnimation(SongbirdMotion.quickOut) { messageOpacity = 1 }
            }
        }
    }

    private func handOffToLyrics(from loadingStartedAt: Date) async throws {
        // The hidden text still renders to publish its first visual line's anchor.
        if !reduceMotion {
            for _ in 0..<10 where firstRow == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try Task.checkCancellation()
        // The cue becomes the first row only when the song is still before it. Past it (a song resumed part way),
        // the stage shows another line, maybe an interlude with its own dots, and the cue showed beside it,
        // so it fades instead.
        let playhead = player?.lyricsClock.position(at: LyricsFrameTime.hostTime) ?? position ?? 0
        let isPastFirstRow = usableLyrics?.lines.first(where: { $0.start != nil })?.start.map { playhead > $0 } ?? false
        if reduceMotion || firstRow == nil || isPastFirstRow {
            withAnimation(SongbirdMotion.quickOut) {
                cueOpacity = 0
                loadingReveal?.firstRowProgress = 1
                loadingReveal?.followingRowsAreShown = true
            }
            try await Task.sleep(for: .milliseconds(200))
        } else if firstRow?.interlude != nil {
            loadingReveal?.handoff = LyricsLoadingHandoff(
                startedAt: loadingStartedAt, handedOffAt: .now,
                position: player?.lyricsClock.position(at: LyricsFrameTime.hostTime) ?? position ?? 0,
                motion: loadingDotMotion
            )
            // The intro's own dots take over in one frame, drawn the way the loading dots were, and relax into their
            // rhythm from there. Cross-fading the two sets showed both at once, at different sizes.
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) {
                cueOpacity = 0
                loadingReveal?.firstRowProgress = 1
            }
            self.loadingStartedAt = nil
            try await Task.sleep(for: .milliseconds(850))
            loadingReveal?.followingRowsAreShown = true
            try await Task.sleep(for: .milliseconds(550))
        } else {
            frozenAt = .now
            withAnimation(.easeOut(duration: 0.25)) { merge = 1 }
            try await Task.sleep(for: .milliseconds(250))
            withAnimation(.easeOut(duration: 0.35)) { stretch = 1 }
            try await Task.sleep(for: .milliseconds(300))
            withAnimation(.easeOut(duration: 0.4)) {
                dissolve = 1
                loadingReveal?.firstRowProgress = 1
            }
            try await Task.sleep(for: .milliseconds(300))
            loadingReveal?.followingRowsAreShown = true
            try await Task.sleep(for: .milliseconds(150))
            self.loadingStartedAt = nil
            try await Task.sleep(for: .milliseconds(400))
        }
        self.loadingStartedAt = nil
        loadingReveal?.isComplete = true
    }

    private func finishHandoff() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            cueOpacity = 0
            loadingStartedAt = nil
            loadingReveal?.firstRowProgress = 1
            loadingReveal?.followingRowsAreShown = true
            loadingReveal?.isComplete = true
        }
    }

    private enum LoadingResolution: Hashable {
        case loading
        case lyrics
        case empty
    }

    private struct LoadingRequest: Hashable {
        let resolution: LoadingResolution
        let reduceMotion: Bool
    }

    private var placeholderAnimation: Animation? {
        guard reveal.animates else { return nil }
        let duration = reveal.isShown && !reduceMotion ? 0.38 : 0.2
        return .easeOut(duration: duration).delay(reveal.isShown && !reduceMotion ? reveal.delay : 0)
    }
}

/// Says why playback stopped, or a radio didn't start, over the player: the pages underneath leave it to this cover, and
/// without it the music just stopped. A skipped song has its own pill.
private struct NowPlayingFailureAlert: ViewModifier {
    let isActive: Bool
    @Environment(PlayerController.self) private var player
    @State private var alert: Message?

    private struct Message: Equatable {
        let title: String
        let message: String
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: player.playbackFailure) {
                guard isActive, !DrivingModeView.isShowing, let failure = player.playbackFailure, !failure.skipped
                else { return }
                alert = Message(title: String(localized: "Playback stopped"), message: failure.message)
            }
            .onChange(of: player.radioFailure) {
                guard isActive, let failure = player.radioFailure else { return }
                alert = Message(title: String(localized: "Couldn't start radio"), message: failure.message)
            }
            .alert(
                alert?.title ?? "",
                isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } }), presenting: alert
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { alert in
                Text(alert.message)
            }
    }
}

/// Whether Now Playing has begun to close. Its view stays on screen, and `onDisappear` waits, until the closing
/// animation is over, so the work it puts off until after opening asks this as well: closed before then, it built Up
/// next (and could bring the lyrics in) during the closing animation only to throw them away, a stall of 70–150 ms in
/// the simulator.
@MainActor
enum NowPlayingClosing {
    static var hasBegun = false
}

enum NowPlayingTransition {
    static let coverID = "nowPlayingCover"
    // Snappy: every duration here is about 20% shorter than before.
    static let movement = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.45)
    /// The cover growing back to artwork view. It starts gently: `movement`'s steep start doubled the
    /// thumbnail in the first frame.
    static let expand = Animation.timingCurve(0.3, 0, 0.2, 1, duration: 0.35)
    /// The cover shrinking into the lyrics or Up next header, at the same pace.
    static let collapse = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.38)
    static let pane = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.3)
    /// The outgoing pane between lyrics and Up next, gone before the incoming one settles.
    static let paneOut = Animation.easeOut(duration: 0.18)
    /// The panel growing or shrinking (the Up next line, the folding row), and the room kept for it.
    static let resize = Animation.spring(response: 0.34, dampingFraction: 0.9)
    // The same both ways, so hiding and showing the controls feel like one motion.
    static let panel = Animation.smooth(duration: 0.45)
    static let fade = Animation.easeOut(duration: 0.2)
}

private enum NowPlayingMode: Equatable, Sendable {
    case cover, lyrics, queue, details

    var isCompact: Bool { self == .lyrics || self == .queue }
}

/// Hands the controls one closure for a held scrubber or button, made once. A new closure on each redraw changed the
/// environment and rebuilt the whole panel every time Now Playing redrew (5-8 times a view switch); this one calls
/// the latest handler instead.
@MainActor
private final class NowPlayingControlHold {
    private var handler: @MainActor (Bool) -> Void = { _ in }
    private lazy var report: @MainActor (Bool) -> Void = { [weak self] isHeld in self?.handler(isHeld) }

    func reporting(_ handler: @escaping @MainActor (Bool) -> Void) -> @MainActor (Bool) -> Void {
        self.handler = handler
        return report
    }
}

private struct NowPlayingRetainedQueue: View, Equatable {
    let palette: ArtworkPalette
    let isPresented: Bool
    let presentation: QueuePresentation
    let showsNextCard: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.palette == rhs.palette && lhs.isPresented == rhs.isPresented
            && lhs.presentation === rhs.presentation && lhs.showsNextCard == rhs.showsNextCard
    }

    var body: some View {
        QueueView(palette: palette, isPresented: isPresented, presentation: presentation, showsNextCard: showsNextCard)
    }
}

private struct NowPlayingPaneEffect: ViewModifier {
    let presentation: NowPlayingPanePresentation
    let reduceMotion: Bool
    var height: CGFloat = 0
    var scaleAnchor: UnitPoint = .center

    func body(content: Content) -> some View {
        content
            .opacity(presentation.opacity)
            .scaleEffect(reduceMotion ? 1 : presentation.scale, anchor: scaleAnchor)
            .offset(
                x: reduceMotion ? 0 : presentation.shift,
                y: reduceMotion ? 0 : presentation.offset + height * presentation.rise)
    }
}

/// Facts about touches and frames that only touch and gesture handlers read. They change on every tap and on every
/// frame of a panel slide; as view state, each change redrew the whole screen.
@MainActor
private final class NowPlayingTouchState {
    var fingerIsDown = false
    /// A panel control is being held for scrubbing or volume adjustment.
    var controlIsHeld = false
    var controlsBounds = CGRect.zero
    var revealStripBounds = CGRect.zero
}

private struct NowPlayingPanelTouchHandling: ViewModifier {
    let touch: NowPlayingTouchState
    let panelIsVisible: Bool
    let onTouchChange: @MainActor (Bool) -> Void
    /// Held here so a touch on the panel redraws only this modifier.
    @State private var panelTouchIsActive = false

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(panelTouchIsActive)
            .gesture(
                NowPlayingTouchObserver { isActive, startLocation in
                    var panelTouch = panelTouchIsActive
                    if let startLocation {
                        panelTouch = panelIsVisible && touch.controlsBounds.contains(startLocation)
                    } else if !isActive {
                        panelTouch = false
                    }
                    if panelTouch != panelTouchIsActive { panelTouchIsActive = panelTouch }
                    onTouchChange(isActive)
                })
    }
}

/// A swipe in from the leading edge collapses the player, like going back.
private struct NowPlayingEdgeDismiss: UIGestureRecognizerRepresentable {
    let onDismiss: @MainActor () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        recognizer.edges = UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        guard recognizer.state == .ended, let view = recognizer.view else { return }
        let sign: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        if sign * recognizer.translation(in: view).x > 60 || sign * recognizer.velocity(in: view).x > 500 {
            onDismiss()
        }
    }
}

private struct NowPlayingTouchObserver: UIGestureRecognizerRepresentable {
    let onTouchChange: @MainActor (Bool, CGPoint?) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> NowPlayingTouchRecognizer {
        let recognizer = NowPlayingTouchRecognizer(target: nil, action: nil)
        recognizer.delegate = context.coordinator
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.onTouchChange = onTouchChange
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: NowPlayingTouchRecognizer, context: Context) {
        recognizer.onTouchChange = onTouchChange
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }
    }
}

@MainActor
private final class NowPlayingTouchRecognizer: UIGestureRecognizer {
    var onTouchChange: @MainActor (Bool, CGPoint?) -> Void = { _, _ in }
    private var activeTouches = Set<UITouch>()

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    // Keep observing until lift even when a scrubber or slider recognizes its own drag.
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        let firstTouch = activeTouches.isEmpty ? touches.min { $0.timestamp < $1.timestamp } : nil
        activeTouches.formUnion(touches)
        if let firstTouch { onTouchChange(true, firstTouch.location(in: nil)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        finishTouches(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        finishTouches(touches)
    }

    override func reset() {
        super.reset()
        activeTouches.removeAll()
        onTouchChange(false, nil)
    }

    private func finishTouches(_ touches: Set<UITouch>) {
        activeTouches.subtract(touches)
        if activeTouches.isEmpty {
            onTouchChange(false, nil)
            // Observing touches must never recognize or delay a tap or scroll.
            state = .failed
        }
    }
}

private struct NowPlayingRequest: Hashable {
    let trackID: String?
    let albumID: String?
    let source: LibrarySourceID
    let richLyrics: Bool
}

private struct NowPlayingUpcomingRequest: Hashable {
    let trackID: String?
    let albumID: String?
    let source: LibrarySourceID
    let isActive: Bool
}

private struct NowPlayingUpcomingDetail {
    let trackID: String
    let source: LibrarySourceID
    let detail: SongDetail
}

private struct NowPlayingFactsRequest: Hashable {
    let itemId: String?
    let generation: UUID?
}

/// The cover's newest address is part of the request: a newer version found while the song plays brings its own
/// colors. The moving field already followed it, and the colors caught up only when the app came back from the
/// background.
private struct NowPlayingPaletteRequest: Hashable {
    let url: URL?
    let cover: URL?
    let isActive: Bool
}

private struct NowPlayingPrefetchedPalette {
    let url: URL
    let cover: URL?
    let palette: ArtworkPalette
}

/// Only the opening mode can differ between two values of the player; its search action always does the same thing.
extension NowPlayingView: Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.initiallyShowsLyrics == rhs.initiallyShowsLyrics
    }
}

#if DEBUG
enum NowPlayingDebugChanges {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPlayerChanges")
}
#endif
