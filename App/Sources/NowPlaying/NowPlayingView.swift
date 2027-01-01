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
    /// The page to open on; nil leaves it to the listener's setting.
    let initialMode: NowPlayingMode?
    let onSearch: @MainActor () -> Void
    /// Closes the player and opens an artist, an album or a playlist on the tab behind it.
    let onBrowse: @MainActor (AnyHashable) -> Void
    @Environment(PlayerController.self) private var player
    @Environment(PagesUnderPlayer.self) private var pagesUnderPlayer: PagesUnderPlayer?
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(LyricsPrefetcher.self) private var lyricsPrefetcher: LyricsPrefetcher?
    @Environment(NowPlayingLyricsLoader.self) private var sharedLyricsLoader: NowPlayingLyricsLoader?
    @Environment(SubsonicLyricsLoader.self) private var subsonicLyricsLoader: SubsonicLyricsLoader?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverIsRunning
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.lyricsKaraokeControls) private var karaokeControls
    @State private var mode = NowPlayingMode.lyrics
    /// Where turning lyrics off goes: back to the queue when they were opened from it, otherwise the cover.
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
    @State private var showsNotes = false
    /// Whether the phone's lyrics and Up next last filled the screen or sat beside the cover.
    @AppStorage("nowPlaying.paneIsFull") private var paneIsFull = false
    /// The page as the listener arranged it for a phone on its side.
    @State private var sideways = NowPlayingSidewaysSettings.saved(
        isPad: UIDevice.current.userInterfaceIdiom == .pad)
    @State private var isArranging = false
    /// An iPad's narrow window can still be wider than it is tall.
    @State private var padStageIsWide = false
    /// The last answer on whether the song has lyrics, which counts while the next song's load.
    @State private var lastSongLackedLyrics = false
    /// The song that has had its moment for lyrics from LRCLIB.
    @State private var lrclibHadItsMoment: String?
    @State private var stageLook = NowPlayingStageLook()
    @State private var stagePaneButtons = LyricsPaneButtonsSlot()
    @State private var stageNameHeight: CGFloat = 51
    /// Known once an iPad's bar has shown a name.
    @State private var stageNameWidth: CGFloat?
    @State private var stageControlsHeight: CGFloat = 104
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
    @State private var queuePresentation = QueuePresentation()
    @State private var modeTask: Task<Void, Never>?
    @State private var coverReadyAt: ContinuousClock.Instant?
    @State private var tabletContentMode = NowPlayingMode.lyrics
    @State private var showsTimingPill = false
    /// The timing bar's measured height; it grows past its usual height only at accessibility text sizes.
    @State private var timingBarHeight = LyricsTimingBar.totalHeight
    @State private var controlsAreHidden = false
    /// Put away by hand the phone's bar stays away, until it is asked for or the page changes.
    @State private var barWasPutAway = false
    @State private var coverWasManuallyHidden = false
    @State private var lyricsViewport = LyricsViewportSnapshot()
    @State private var scrubPreview = NowPlayingScrubPreview()
    @State private var touch = NowPlayingTouchState()
    @State private var controlHold = NowPlayingControlHold()
    @State private var idleTask: Task<Void, Never>?
    @State private var switchControlIsRunning = UIAccessibility.isSwitchControlRunning
    /// True from the start: set as the page appeared, it drew the whole player again before its first frame.
    @State private var isVisible = true
    @State private var lyricsAreBrowsing = false
    @State private var failureAnnouncements = PlaybackFailureAnnouncements()
    @State private var showsSleepTimer = false
    @State private var fallbackLyricsLoader = NowPlayingLyricsLoader()
    @State private var loadedDetail: NowPlayingSongDetail?
    @State private var detailIsLoading = true
    @State private var albumTrackCount: Int?
    @State private var albumCounts: [String: Int] = [:]
    /// The next song's details, loaded while this one plays: a skip shows the album's year and "of N" straight
    /// away instead of adding them half a second later.
    @State private var upcomingDetail: NowPlayingSongDetail?
    @State private var albumCountsSource: LibrarySourceID?
    @State private var palette = ArtworkPalette.nowPlayingFallback
    @State private var prefetchedPalette: NowPlayingPrefetchedPalette?
    @State private var activeRequest: NowPlayingRequest?
    @State private var favoriteOverride: Bool?
    @State private var favoriteRequest: UUID?
    @State private var showsFavoriteError = false
    @State private var songMenuPresentation: NowPlayingSongMenuPresentation?
    @State private var songMenuRouter = BrowseRouter()
    /// What Song Details asked to open. The player can't close under a sheet that is still closing, so the page waits here
    /// until the sheet has gone.
    @State private var songDetailsRouter = BrowseRouter()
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
        let sameAlbum = player.currentTrack?.isOnSameAlbum(as: next) ?? false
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
                && itemId.map { downloads.isDownloaded($0) } == true,
            lrclib: accounts.lrclibSong(for: player.currentTrack)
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
    private var showsLyrics: Bool { usesStage ? presentedPane == .lyrics : mode == .lyrics }
    private var showsQueue: Bool { usesStage ? presentedPane == .queue : mode == .queue }
    private var queueIsOnScreen: Bool { presentedPane == .queue }
    private var queueHeaderTrack: PlayableTrack? { queuePresentation.queue?.current?.track ?? player.currentTrack }
    private var isPhoneLandscape: Bool { verticalSizeClass == .compact && !isPadDevice }
    /// The player whose pieces move between a big cover with some lyrics and a page full of them. The largest text
    /// sizes keep a page that scrolls.
    private var usesStage: Bool { !dynamicTypeSize.isAccessibilitySize }
    private var stageSize: NowPlayingStageSize { stagePage(isSideways: stageLiesSideways).size }
    /// Each way of holding the phone keeps its own size.
    private func stagePage(isSideways: Bool) -> NowPlayingStagePage {
        let request: NowPlayingStagePage.Request =
            switch mode {
            case .lyrics: .lyrics
            case .cover: .cover
            default: .queue
            }
        return NowPlayingStagePage(
            request, isSideways: isSideways, isFull: isSideways ? sideways.hidesCover : paneIsFull,
            hasLyrics: supportsLyrics && !songLacksLyrics)
    }
    private var stageLiesSideways: Bool { isPadDevice ? padStageIsWide : isPhoneLandscape }
    /// An iPad window with room for everything beside each other. A narrow one has the phone's page.
    private func stageIsTablet(width: CGFloat) -> Bool { usesTabletLayout && width >= 700 }
    private func stageLiesWide(_ size: CGSize) -> Bool {
        isPadDevice && (size.width > size.height || stageIsTablet(width: size.width))
    }
    private var landscapeCoverIsHidden: Bool { isPhoneLandscape && showsLyrics && coverWasManuallyHidden }
    private var canChooseLyrics: Bool {
        AllstarrPresentation.supports(
            AllstarrFixDestination.wrongLyrics.feature,
            isAllstarr: accounts.currentConnection?.isAllstarr == true,
            capabilities: accounts.currentCapabilities
        ) && !OfflinePages.isOffline(accounts: accounts)
    }
    private var canAnnouncePlaybackFailure: Bool {
        isVisible && voiceOverIsRunning && scenePhase == .active && !lyricsAreBrowsing
            && !showsSleepTimer && !showsFavoriteError && songMenuPresentation == nil
    }
    /// On screen and not closing, for work put off until after opening (`NowPlayingClosing`).
    private var staysOpen: Bool { isVisible && !NowPlayingClosing.hasBegun }
    /// A finger is on the screen or on a panel control.
    private var isTouching: Bool { touch.fingerIsDown || touch.controlIsHeld }
    /// The controls make room only for lyrics to read; over a loading, failed or offline message they stay
    /// (offline, the controls hid over "Lyrics failed").
    /// Only while audio is really playing: a song still loading, buffering or waiting for its connection keeps the
    /// controls up, where the listener is watching for it to start.
    /// On the phone's own page they leave lyrics that fill it. Beside the big cover they stay until they are put away.
    private var canHideControls: Bool {
        controlsCanRest && mode == .lyrics && (!usesStage || (barCanGo && showsLyrics && stageSize == .full))
            && lyrics?.lines.isEmpty == false
    }
    /// Sideways the controls keep their places and turn faint while nobody needs them, unless the listener has asked
    /// for more contrast. Those on the cover leave it altogether, so the whole picture shows. Under Up next without
    /// the cover they stay: there is no picture to uncover, and the list is there to work with. Under the cover they
    /// stay too: they are in the way of nothing there, and faint ones looked switched off.
    private var canDimControls: Bool {
        controlsCanRest && usesStage && stageLiesSideways && !(showsQueue && stageSize == .full) && !isArranging
            && !controlsAreUnderCover && colorSchemeContrast != .increased
    }
    private var controlsAreUnderCover: Bool { stageSize == .half && sideways.layout.controls == .underCover }
    private struct ControlRules: Equatable {
        let canHide: Bool
        let canDim: Bool
        let isStage: Bool
    }
    private var controlRules: ControlRules {
        ControlRules(canHide: canHideControls, canDim: canDimControls, isStage: usesStage)
    }
    /// A song plays, and nothing on the page or over it is being worked with. Never on an iPad: its controls have room
    /// of their own and cover nothing, so making them faint or taking them away gained nothing.
    private var controlsCanRest: Bool {
        !isPadDevice && isVisible && player.isPlaying && player.status == .playing && !player.isWaitingForConnection
            && scenePhase == .active
            && !dynamicTypeSize.isAccessibilitySize && !voiceOverIsRunning && !switchControlIsRunning
            && !showsSleepTimer && !showsPlayOn && songMenuPresentation == nil
    }
    /// Up next is worked with the controls in reach, and sideways they have places of their own.
    private var barCanGo: Bool { usesStage && !showsQueue && !stageLiesSideways }
    private var barIsAway: Bool { controlsAreHidden && barCanGo }
    private var canManuallyHideControls: Bool {
        isVisible && showsLyrics && scenePhase == .active && !usesStage
            && !showsSleepTimer && songMenuPresentation == nil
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

    init(
        initialMode: NowPlayingMode? = nil, onSearch: @escaping @MainActor () -> Void = {},
        onBrowse: @escaping @MainActor (AnyHashable) -> Void = { _ in }
    ) {
        self.initialMode = initialMode
        self.onSearch = onSearch
        self.onBrowse = onBrowse
    }

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingView")
        #if DEBUG
        // `-SongbirdDebugPlayerChanges`: what made each redraw of the whole player, with the time, for the app log.
        let _ = NowPlayingDebugChanges.isOn ? DebugHitchProbe.note("player body") : ()
        let _ = NowPlayingDebugChanges.isOn ? Self._printChanges() : ()
        #endif
        let _ = queuePresentation.begin(with: player, reduceMotion: reduceMotion)
        let connection = accounts.currentMusicConnection
        let request = NowPlayingRequest(
            trackID: player.currentTrack?.id,
            albumID: player.currentTrack?.albumId,
            source: LibrarySourceID(accountID: accounts.currentAccountId, musicConnection: connection),
            richLyrics: accounts.currentCapabilities?.supports(.lyricsRich) == true
        )
        let lyricsRequest = fallbackLyricsRequest
        // Split in two so the modifier chain type-checks in reasonable time, and behind a type of its own (`Screen`).
        Screen(page: { self })
            .onChange(of: songMenuRouter.path) {
                guard let page = songMenuRouter.path.last else { return }
                songMenuRouter.path = []
                onBrowse(page)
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
                    .darkSheet()
                    #if DEBUG
                .debugRouteLoaded("sleep-timer")
                    #endif
            }
            .sheet(item: $songMenuPresentation, onDismiss: browseFromSongDetails) { presentation in
                switch presentation.destination {
                case .playlist:
                    AddToPlaylistSheet(songs: [presentation.song], style: .nowPlaying)
                case .details:
                    SongDetailsSheet(song: presentation.song, style: .nowPlaying)
                        .environment(songDetailsRouter)
                case .playFrom:
                    AllstarrFixSheet(track: presentation.song.track, destination: .playFrom)
                case .wrongSong:
                    AllstarrFixSheet(track: presentation.song.track, destination: .wrongSong)
                case .wrongLyrics:
                    AllstarrFixSheet(track: presentation.song.track, destination: .wrongLyrics)
                case .report:
                    AllstarrFixSheet(track: presentation.song.track, destination: .report)
                case .lyricsPicture:
                    LyricsPictureSheet(song: presentation.song, line: presentation.lyricsLine)
                }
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
                        // One value on the phone, where changing it drew the field twice for the length of its fade.
                        dimming: usesStage ? 0.09 : showsQueue ? 0.10 : 0.08,
                        legibilityRegion: legibilityRegion,
                        crossfadePalette: crossfadePalette,
                        crossfade: ambientCrossfade,
                        levels: colorsMoveWithMusic ? NowPlayingBeatLevels.following(player) : nil,
                        place: .shared, cardInFront: cardInFront,
                        song: player.queue.current?.id, nextSong: player.queue.nextEntry?.id
                    )
                }
                if usesStage {
                    StageScreen(page: { self }, size: geometry.size, safeArea: geometry.safeAreaInsets)
                } else if isPhoneLandscape, !showsQueue {
                    AccessibleLandscapeScreen(page: { self }, size: geometry.size)
                } else {
                    AccessibleScreen(page: { self }, size: geometry.size)
                }
            }
            .overlay(alignment: .bottom) {
                if usesStage || showsLyrics {
                    // Clear of the Home indicator's swipe zone: the old hint sat inside it and swipes went Home. It
                    // stays in the tree and moves on the bar's own curve, so the two never cross.
                    NowPlayingControlsHandle(
                        isShown: usesStage ? barIsAway : controlsAreHidden, travel: 36,
                        bottomInset: geometry.safeAreaInsets.bottom, color: foreground, onShowControls: showControls
                    )
                }
            }
            .onChange(of: stageIsTablet(width: geometry.size.width), initial: true) {
                padStageIsWide = stageLiesWide(geometry.size)
                settleMode()
            }
        }
        .foregroundStyle(foreground)
        .environment(songMenuRouter)
        .environment(songSwipe)
        .playerPalette(palette)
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
            setInitialMode(initialMode ?? (opensInLyrics ? .lyrics : .cover))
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
            if !barWasPutAway { showControls() }
            if player.currentTrack == nil { dismiss() }
        }
        .modifier(
            QueuePresentationSync(
                presentation: queuePresentation, queue: player.queue, isLoadingAutoplay: player.isLoadingAutoplay,
                isPresented: queueIsOnScreen, reduceMotion: reduceMotion
            )
        )
        .onChange(of: controlRules) { old, _ in followControlRules(after: old) }
        .modifier(KaraokeIdleTimerReset(controls: karaokeControls) { restartIdleTimer() })
        // What the pages under Now Playing say in their pill, said here too, since this cover hides it: an add to
        // the library ("Adding …", added, couldn't add) and what the player did by itself (a song it couldn't
        // play and skipped, a weaker line). An add started from the player showed nothing until it was closed.
        .additionNotice(factsStore?.additionUpdates ?? [], playback: player.playbackNotice)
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
                touch: touch, panelIsVisible: !controlsAreHidden || usesStage,
                onTouchChange: { isActive in updateTouching { touch.fingerIsDown = isActive } }
            )
        )
        .gesture(NowPlayingEdgeDismiss { dismiss() })
        .onDisappear {
            isVisible = false
            modeTask?.cancel()
            lyricsOpeningTask?.cancel()
            hiddenPanesTask?.cancel()
            idleTask?.cancel()
            #if DEBUG
            debugModeCycleTask?.cancel()
            #endif
        }
    }

    private var legibilityRegion: CGRect {
        // One area for the phone's page at every size and turned either way: a new one is faded to for over a second,
        // with the whole background drawn twice, just while the pieces move.
        if usesStage { return CGRect(x: 0, y: 0.14, width: 1, height: 0.86) }
        let textFillsThePage = showsLyrics || showsQueue || dynamicTypeSize.isAccessibilitySize
        return CGRect(x: 0, y: textFillsThePage ? 0.14 : 0.52, width: 1, height: textFillsThePage ? 0.86 : 0.48)
    }

    // MARK: The phone's stage

    private func stageGeometry(size: CGSize, bottomInset: CGFloat) -> NowPlayingStageGeometry {
        NowPlayingStageGeometry(
            size: CGSize(width: size.width, height: size.height + bottomInset), bottomInset: bottomInset,
            isSideways: stageLiesSideways, nameHeight: stageNameHeight, controlsHeight: stageControlsHeight,
            smallButtonCount: stageSmallButtons(isSideways: stageLiesSideways).count,
            sidewaysLayout: sideways.layout, isTablet: stageIsTablet(width: size.width), nameWidth: stageNameWidth,
            hasLyricsButton: supportsLyrics, sleepTimerRuns: isPadDevice && player.sleepTimer != nil
        )
    }

    private func stageScreen(size: CGSize, safeArea: EdgeInsets) -> some View {
        let geometry = stageGeometry(size: size, bottomInset: safeArea.bottom)
        let pane = geometry.placement(stageSize).pane
        return ZStack(alignment: .top) {
            if let track = player.currentTrack {
                stageHost(track, geometry: geometry)
            }
            ZStack(alignment: .top) {
                if player.currentTrack != nil {
                    stageUpNextCard(pane)
                        .modifier(NowPlayingStageHidesWhileMoving(look: stageLook))
                }
                NowPlayingGrabber(color: foreground, dismiss: { dismiss() })
                    .padding(.top, -5)
                    .offset(y: geometry.isSideways ? -8 : -NowPlayingGrabber.portraitRaise)
                    .opacity(isArranging ? 0 : 1)
            }
            .modifier(NowPlayingShrinksWithPage(isOn: isArranging, geometry: geometry))
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        .overlay(alignment: .top) {
            if let karaokeControls, karaokeControls.isOffered {
                NowPlayingStageMixer(
                    controls: karaokeControls, foreground: foreground, pane: pane, geometry: geometry
                )
                .modifier(NowPlayingShrinksWithPage(isOn: isArranging, geometry: geometry))
            }
        }
        .overlay(alignment: .top) { stageTimingBar(pane, geometry: geometry) }
        .modifier(
            NowPlayingArranging(
                isOn: isArranging, settings: $sideways, geometry: geometry,
                smallButtonCount: stageSmallButtons(isSideways: false).count, track: player.currentTrack,
                palette: palette, onDone: { arrange(false) })
        )
        .onChange(of: stageLiesSideways) { isArranging = false }
        .onChange(of: showsQueue) {
            // A song without lyrics can bring Up next in before it was built.
            if showsQueue, !queuePane.isMounted { queuePane = .visible }
        }
        .onChange(of: stageLiesWide(size), initial: true) { padStageIsWide = $1 }
        // As when the player opens.
        .onChange(of: size.height > size.width) { if isPadDevice { sideways.hidesCover = false } }
        .ignoresSafeArea(.container, edges: .bottom)
        .sheet(isPresented: $showsPlayOn) { PlayOnSheet(track: player.currentTrack, palette: palette) }
        .fullScreenCover(isPresented: $showsDrivingMode) { DrivingModeView() }
        .onChange(of: sideways) { sideways.save() }
        .onChange(of: stageSize) { _, size in
            // The small cover has no room for the notes, also when the next song brings its lyrics by itself.
            if size == .full { showsNotes = false }
            // The big cover comes with its controls, also for a song without lyrics after some that filled the page.
            if size == .half { showControls() }
        }
        .onChange(of: songLacksLyrics, initial: true) { lastSongLackedLyrics = songLacksLyrics }
        .task(id: songWaitingForLrclib) {
            guard let song = songWaitingForLrclib else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            lrclibHadItsMoment = song
        }
    }

    /// The playing song has no lyrics: Up next shows in their place. The page keeps its shape while the next song's are
    /// looked up. Read from the lyrics themselves: SwiftUI skips a second change within one frame, and lyrics loaded
    /// ahead come with the song, so the lyrics button stayed off for a song that has some.
    private var songLacksLyrics: Bool {
        guard usesStage else { return false }
        return switch stageLyricsResolution {
        case .loading: lastSongLackedLyrics
        case .none: lastSongLackedLyrics || songWaitingForLrclib == nil
        case .some: false
        }
    }

    /// The song without lyrics that LRCLIB is being asked about. The page says so at once, but keeps its shape a moment
    /// longer: LRCLIB's lyrics mostly come within half a second, and the cover grew and shrank again for them.
    private var songWaitingForLrclib: String? {
        guard usesStage, stageLyricsResolution == .none, let track = player.currentTrack,
            lrclibHadItsMoment != track.id,
            let song = accounts.lrclibSong(for: track), !LrclibLyrics.shared.isSettled(song, beside: nil)
        else { return nil }
        return track.id
    }

    private enum StageLyricsResolution { case loading, none, some }

    private var stageLyricsResolution: StageLyricsResolution {
        // A saved copy already shows while the server is asked for a newer one.
        if lyrics?.lines.contains(where: { !$0.text.allSatisfy(\.isWhitespace) }) == true { return .some }
        if lyricsAreLoading { return .loading }
        return lyricsState == .failed || lyricsState == .waiting ? .some : .none
    }

    private func stageHost(_ track: PlayableTrack, geometry: NowPlayingStageGeometry) -> some View {
        let headerTrack = queueIsOnScreen ? queueHeaderTrack ?? track : track
        let onFullScreen = stageSize == .half ? fillStage : nil
        let hasBar = geometry.isTablet && !geometry.isStacked
        var onNameWidth: (@MainActor (CGFloat) -> Void)?
        if hasBar { onNameWidth = { stageNameWidth = $0 } }
        // What only the notes on its back show would have the cover drawn again as it loads.
        let wantsNotes = showsNotes || stageLook.notesAreWanted
        let cover = NowPlayingStageCover(
            track: track, detail: wantsNotes ? detail : nil, lyrics: wantsNotes ? lyrics : nil,
            isLoading: wantsNotes && detailIsLoading, palette: palette, showsNotes: showsNotes,
            isSmall: stageSize == .full, side: geometry.coverSide, look: stageLook,
            onTap: tapStageCover,
            onTurn: { showsNotes.toggle() }, onFullScreen: onFullScreen
        )
        let name = NowPlayingStageName(
            // The list's own copy of the queue follows a moment later, and only matters while the list shows: read here
            // always, a skip built the title twice, first under the last song's id.
            track: headerTrack,
            entryID: queueIsOnScreen ? queuePresentation.queue?.current?.id : player.queue.current?.id,
            presentation: queuePresentation, detail: detail, color: foreground,
            artistMenu: stageArtistMenu(headerTrack), isWithQueue: queueIsOnScreen,
            onFullScreen: onFullScreen, onWidthChange: onNameWidth,
            onHeightChange: { stageNameHeight = $0 }
        )
        let controls = stageControls
        return NowPlayingStageHost(
            song: player.queue.current?.id,
            state: NowPlayingStageState(
                geometry: geometry, size: stageSize, showsQueue: showsQueue, isTurned: showsNotes,
                reduceMotion: reduceMotion, isArranging: isArranging, barIsAway: barIsAway,
                paneScrolls: showsQueue || stageLyricsResolution != .none, frameColor: palette.primaryText
            ),
            look: stageLook,
            actions: NowPlayingStageActions(
                onSize: resizeStage, onTurn: { showsNotes = $0 },
                onCoverShare: { sideways.layout.coverShare = $0 }, onLyricsSize: { sideways.layout.lyricsSize = $0 },
                onHold: { arrange(true) }, onArranged: { arrange(false) }, onBarAway: putBarAway,
                onSong: { songSwipe.follow($0, player: player, reduceMotion: reduceMotion) },
                // The page behind catches up with a turn of the device before it shows.
                onSlantedPull: { $0 ? pagesUnderPlayer?.reveal() : pagesUnderPlayer?.hide() },
                onClose: { dismiss() },
                onControlsFrame: { touch.controlsBounds = $0 }
            ),
            cover: NowPlayingStagePiece(key: StagePieceKey(piece: cover, size: stageSize)) {
                cover.equatable()
            },
            name: NowPlayingStagePiece(key: StagePieceKey(piece: name, size: stageSize)) {
                name.equatable()
            },
            buttons: stageButtons(headerTrack, followsName: hasBar),
            lyrics: stageLyrics(geometry),
            queue: stageQueue,
            followButton: NowPlayingStagePiece(key: foreground) {
                NowPlayingStageFollowButton(slot: stagePaneButtons, color: foreground)
            },
            controls: NowPlayingStagePiece(key: StagePieceKey(piece: controls, size: stageSize)) {
                controls.equatable()
                    // A thumb that sinks while it scrubs doesn't close the player. Upright the bar goes down instead.
                    .simultaneousGesture(
                        headerDismiss(in: .local) { [stageLook, stageSize] in
                            stageLook.isSideways && stageSize == .half && !stageLook.scrubberFrame.contains($0)
                        })
            },
            smallButtons: NowPlayingStageSmallButtons(
                shown: stageSmallButtons(isSideways: geometry.isSideways), track: player.currentTrack, palette: palette,
                sleepTimer: player.sleepTimer, showsLyrics: showsLyrics, liesSideways: geometry.isSideways,
                isTablet: geometry.isTablet, slot: stagePaneButtons, quality: detail?.quality,
                onSleepTimer: { showsSleepTimer = true }
            )
        )
        // In an iPad's narrow window the pieces look and behave as they do on a phone.
        .environment(\.isPadDevice, false)
        .environment(\.usesTabletLayout, false)
        .environment(\.playerIsWide, geometry.isTablet)
        .environment(
            \.reportsControlHold, controlHold.reporting { isHeld in updateTouching { touch.controlIsHeld = isHeld } }
        )
        .onDisappear { touch.controlsBounds = .zero }
    }

    /// The ones there is a use for; sideways, none in a layout without room for them.
    private func stageSmallButtons(isSideways: Bool) -> [NowPlayingSmallButton] {
        NowPlayingSmallButton.allCases.filter { button in
            switch button {
            case .playOn, .sleepTimer: break
            case .karaoke: guard karaokeControls?.isOffered == true else { return false }
            case .translate: guard supportsLyrics else { return false }
            }
            return !isSideways || !sideways.hidesSmallButtons
        }
    }

    /// Sideways, the small buttons without a place on the page: they are in the ••• menu.
    private var putAwayButtons: [NowPlayingSmallButton] {
        stageLiesSideways && sideways.hidesSmallButtons ? stageSmallButtons(isSideways: false) : []
    }

    private var stageControls: NowPlayingStageControls {
        NowPlayingStageControls(
            playbackID: player.queue.current?.id, duration: player.duration, quality: detail?.quality,
            isPlaying: player.isPlaying,
            canGoNext: player.queue.peekNext() != nil || player.queue.repeatMode == .all,
            showsLyrics: showsLyrics, showsQueue: showsQueue, supportsLyrics: supportsLyrics,
            hasLyrics: !songLacksLyrics, track: player.currentTrack, color: foreground, look: stageLook,
            liesSideways: stageLiesSideways, onSeek: player.seek,
            onPrevious: player.previous,
            onTogglePlayPause: {
                player.togglePlayPause()
                playPauseFeedback.toggle()
            },
            onNext: player.next,
            // Once lit, either button makes what it shows larger and smaller; upright, Up next goes away again.
            onLyrics: { pressStageButton(.lyrics) },
            onQueue: { pressStageButton(.queue) },
            onWrongLyrics: canChooseLyrics ? presentWrongLyrics : nil,
            onAdjustTiming: canAdjustTiming ? showTimingPill : nil,
            lrclib: lrclibSwitch,
            onHeightChange: { if stageControlsHeight != $0 { stageControlsHeight = $0 } }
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

    private struct StagePieceKey<Piece: Equatable>: Equatable {
        let piece: Piece
        let size: NowPlayingStageSize
    }

    private struct StageButtonsKey: Equatable {
        let menu: SongMenu
        let isFavorite: Bool
        let palette: ArtworkPalette
        let showsNotes: Bool
        let showsLyrics: Bool
        let size: NowPlayingStageSize
        let liesSideways: Bool
        let putAway: [NowPlayingSmallButton]
        let followsName: Bool
    }

    private func stageButtons(_ track: PlayableTrack, followsName: Bool) -> some View & Equatable {
        let menu = songMenu(for: track)
        return NowPlayingStagePiece(
            key: StageButtonsKey(
                menu: menu, isFavorite: isFavorite, palette: palette, showsNotes: showsNotes, showsLyrics: showsLyrics,
                size: stageSize, liesSideways: stageLiesSideways, putAway: putAwayButtons, followsName: followsName)
        ) {
            NowPlayingStageButtons(
                title: track.title, isFavorite: isFavorite, favoriteLabel: menu.favoriteLabel,
                favoriteIsUpdating: menu.favoriteIsUpdating, keep: menu.keep, palette: palette,
                followsName: followsName, onFavorite: toggleFavorite
            ) {
                // The song's own menu first, in the order it has on every row; the page's rows follow.
                songMenuItems(menu)
                stageMenuItems
            }
        }
    }

    /// What has no button of its own on the page.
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
            ForEach(putAwayButtons, id: \.self) { stageMenuItem($0) }
            Button("Driving Mode", systemImage: "car") { showsDrivingMode = true }
            if stageLiesSideways {
                Button("Arrange This Page", systemImage: "rectangle.leadinghalf.inset.filled") { arrange(true) }
            }
        }
    }

    private func arrange(_ isOn: Bool) {
        if isOn { showsNotes = false }
        withAnimation(
            reduceMotion ? NowPlayingTransition.fade : .smooth(duration: NowPlayingStageGeometry.arrangingSpring)
        ) { isArranging = isOn }
    }

    @ViewBuilder
    private func stageMenuItem(_ button: NowPlayingSmallButton) -> some View {
        switch button {
        case .playOn:
            Button(
                player.remoteDeviceName.map { String(localized: "Playing on \($0)") } ?? String(localized: "Play On…"),
                systemImage: "airplay.audio"
            ) { showsPlayOn = true }
        case .karaoke:
            if let karaokeControls {
                Button("Karaoke", systemImage: "music.microphone") { karaokeControls.tapMicrophone() }
                if karaokeControls.isOn {
                    Button("Turn Karaoke Off", systemImage: "microphone.slash") { karaokeControls.holdMicrophone() }
                }
            }
        case .translate:
            if showsLyrics, let buttons = stagePaneButtons.buttons, buttons.showsTranslationButton {
                Button(
                    buttons.isOn ? String(localized: "Hide translations") : String(localized: "Show translations"),
                    systemImage: "translate"
                ) { stagePaneButtons.onToggle() }
            }
        case .sleepTimer:
            Button {
                showsSleepTimer = true
            } label: {
                Label("Sleep Timer", systemImage: player.sleepTimer == nil ? "moon" : "moon.fill")
                if let timer = player.sleepTimer { Text(sleepTimerSummary(timer)) }
            }
        }
    }

    /// The time it ends rather than what is left of it: a menu's rows don't count down.
    private func sleepTimerSummary(_ timer: SleepTimer) -> String {
        switch timer.end {
        case .date(let end): String(localized: "Ends at \(end.formatted(date: .omitted, time: .shortened))")
        case .endOfTrack: String(localized: "End of song")
        case .endOfAlbum: String(localized: "End of album")
        }
    }

    private struct StageLyricsKey: Equatable {
        let isMounted: Bool
        let words: NowPlayingLyricsContent
        let playbackID: UUID?
        let style: LyricsPaneStyle
        let mode: NowPlayingMode
        let areShown: Bool
        let liesSideways: Bool
        let canAdjustTiming: Bool
    }

    private func stageLyrics(_ geometry: NowPlayingStageGeometry) -> some View & Equatable {
        let isMounted = supportsLyrics && lyricsPane.isMounted && !NowPlayingDebugSkip.skips("lyrics")
        // Out of sight behind Up next they keep the size they come back in, rather than following the list's.
        let size: NowPlayingStageSize =
            showsQueue && !geometry.isSideways ? (paneIsFull ? .full : .half) : stageSize
        let placement = geometry.placement(size)
        let overlayHeight = geometry.hiddenLyricsHeight(size)
        let topInset = upNextLyricsInset / placement.lyricsScale
        let style = LyricsPaneStyle(
            textScale: NowPlayingStageGeometry.lyricsTextScale,
            fadeHeight: NowPlayingStageGeometry.paneFade(placement.pane.height) / placement.lyricsScale,
            centerShift: geometry.lyricsCenterShift(size), mayBeSmall: geometry.isSideways,
            size: placement.pane.size, scale: placement.lyricsScale)
        // Read out here: read inside the piece, the player and the loader redrew it by themselves in the middle of a skip.
        let words = lyricsWords(
            overlayHeight: overlayHeight, topInset: topInset, scale: placement.lyricsScale,
            withoutLyrics: withoutLyrics(showsFacts: geometry.isSideways || geometry.isTablet))
        let (playbackID, canAdjustTiming) = (player.playbackID, canAdjustTiming)
        return NowPlayingStagePiece(
            key: StageLyricsKey(
                isMounted: isMounted, words: words, playbackID: playbackID, style: style, mode: mode,
                areShown: showsLyrics, liesSideways: isPhoneLandscape, canAdjustTiming: canAdjustTiming)
        ) {
            if isMounted {
                lyricsContent(words, playbackID: playbackID, canAdjustTiming: canAdjustTiming, holdsTimingBar: false)
                    .environment(\.lyricsAreOnStage, showsLyrics)
                    .environment(\.lyricsPaneStyle, style)
                    .environment(\.lyricsPaneButtons, stagePaneButtons)
            }
        }
    }

    /// Nil for a song that has lyrics, or may have: the queue's changes then leave the lyrics alone.
    private func withoutLyrics(showsFacts: Bool) -> SongWithoutLyrics? {
        guard stageLyricsResolution == .none, let track = player.currentTrack else { return nil }
        return SongWithoutLyrics(
            track: track, detail: detail?.song.track.id == track.id ? detail : nil, next: player.queue.nextEntry,
            following: player.queue.peekUpcoming(2).dropFirst().first,
            waitsForSkip: player.queue.repeatMode == .one, showsFacts: showsFacts, offer: lrclibOffer)
    }

    private var lrclibOffer: LrclibOffer? {
        guard supportsLyrics, stageLyricsResolution == .none else { return nil }
        return LrclibOffer(
            track: player.currentTrack, accounts: accounts,
            isOffline: downloads.accountId == accounts.currentAccountId && downloads.isOffline)
    }

    private func answerLrclibOffer(_ offer: LrclibOffer, _ isAccepted: Bool) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
            switch offer {
            case .switchOn:
                if isAccepted { LrclibLyrics.shared.switchOn(true) } else { LrclibLyrics.shared.declineOffer() }
            case .bringBack: useLrclib(true)
            }
        }
    }

    private var lrclibSwitch: NowPlayingLrclibSwitch? {
        guard LrclibLyrics.shared.isOn, accounts.canUseLrclib, let accountID = accounts.currentAccountId,
            let itemID = player.currentTrack?.id
        else { return nil }
        let isSetAside = LrclibLyrics.shared.isSetAside(itemID: itemID, accountID: accountID)
        guard isSetAside || lyrics?.isFromLrclib == true else { return nil }
        return NowPlayingLrclibSwitch(isOn: !isSetAside, change: useLrclib)
    }

    private func useLrclib(_ isUsed: Bool) {
        guard let accountID = accounts.currentAccountId, let itemID = player.currentTrack?.id else { return }
        Task { await LrclibLyrics.shared.setAside(!isUsed, itemID: itemID, accountID: accountID) }
    }

    /// The page's card for the coming song, which that song's colors grow out of.
    private var cardInFront: AmbientPlace.Page? {
        if showsQueue { return .upNext }
        let standsForLyrics =
            usesStage && showsLyrics && songLacksLyrics && player.queue.nextEntry != nil && lrclibOffer != .switchOn
        return upNextCardShows || standsForLyrics ? .lyrics : nil
    }

    private struct StageQueueKey: Equatable {
        let isMounted: Bool
        let list: NowPlayingRetainedQueue
    }

    private var stageQueue: some View & Equatable {
        let isMounted = queuePane.isMounted
        let list = NowPlayingRetainedQueue(
            palette: palette, isPresented: queueIsOnScreen, presentation: queuePresentation, showsNextCard: true)
        return NowPlayingStagePiece(key: StageQueueKey(isMounted: isMounted, list: list)) {
            if isMounted { list.equatable() }
        }
    }

    /// Over the lyrics' first lines, at its own size while the lyrics under it are scaled.
    private func stageUpNextCard(_ pane: CGRect) -> some View {
        let width = pane.width + 48
        return LyricsUpNextCard(
            // Without lyrics the next song's card stands on the page already.
            isActive: showsLyrics && !songLacksLyrics && player.queue.repeatMode != .one,
            // For a line of two rows, as the lyrics place it. Those without times stay where they were scrolled to.
            sungLineTop: lyrics?.timing == .plain ? .infinity : (pane.height - 90) * 0.3,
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

    /// For actions, which can run from a copy of this view made before the phone turned.
    private var stagePageNow: NowPlayingStagePage { stagePage(isSideways: stageLook.isSideways) }

    private func tapStageCover() {
        if stagePageNow.size == .full {
            resizeStage(.half)
        } else if showsNotes {
            showsNotes = false
        } else if stageLook.isSideways {
            stageLook.coverIsClear.toggle()
        }
    }

    /// A pull, the lit button or a tap on the small cover changed how much of the page the lyrics or Up next take.
    private func resizeStage(_ size: NowPlayingStageSize) {
        if size == .full { showsNotes = false }
        let showedQueue = stagePageNow.showsQueue
        // The size chosen for lyrics is kept for the next song that has some.
        let lacksLyrics = supportsLyrics && songLacksLyrics
        if lacksLyrics, !showedQueue, size == .full {
            // There are none to fill the page with.
            selectMode(.queue)
            if stageLook.isSideways { sideways.hidesCover = true }
            return
        }
        guard !stageLook.isSideways else {
            sideways.hidesCover = size == .full
            stageLook.coverIsClear = false
            return
        }
        if lacksLyrics, showedQueue, size == .half {
            selectMode(.cover)
            return
        }
        paneIsFull = size == .full
        // Upright, the big cover has the lyrics with it, never Up next.
        if size == .half, showedQueue { selectMode(.cover) }
        if size == .full, mode == .cover { selectMode(supportsLyrics ? .lyrics : .queue) }
        // The big cover comes with its controls.
        if size == .half { showControls() }
    }

    private func pressStageButton(_ pane: NowPlayingMode) {
        let page = stagePageNow
        guard page.showsQueue == (pane == .queue) else { return selectMode(pane) }
        if page.showsQueue, supportsLyrics, !stageLook.isSideways || songLacksLyrics {
            // Upright, Up next has only one size: the lit button goes back to the lyrics, in the size they had. So it
            // does sideways for a song without any, whose cover then has the page.
            selectMode(.lyrics)
        } else {
            resizeStage(page.size == .full ? .half : .full)
        }
    }

    private func fillStage() { resizeStage(.full) }

    private func selectStage(_ destination: NowPlayingMode) {
        if destination == .details {
            resizeStage(.half)
            showsNotes = true
        } else {
            mode = destination
            tabletContentMode = destination == .lyrics ? .lyrics : .queue
        }
        lyricsReveal = .immediate
        lyricsPane.isMounted = true
        queuePane.isMounted = true
        showControls()
    }

    /// Down from the big cover or the name closes the player. The small cover comes down into the big one instead.
    private func headerDismiss(
        in space: some CoordinateSpaceProtocol, startingWhere mayStart: @escaping @MainActor (CGPoint) -> Bool
    ) -> some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: space).onEnded { value in
            let swipe = value.translation
            guard mayStart(value.startLocation), swipe.height > 60 || value.predictedEndTranslation.height > 160,
                swipe.height > abs(swipe.width)
            else { return }
            dismiss()
        }
    }

    private func landscapeCoverSide(for size: CGSize) -> CGFloat {
        min(300, max(1, size.height - 24), max(1, (size.width - 24) * 0.44))
    }

    private var paneContent: some View {
        ZStack(alignment: .top) {
            if supportsLyrics, lyricsPane.isMounted, !NowPlayingDebugSkip.skips("lyrics") {
                lyricsPaneContent
                    .allowsHitTesting(presentedPane == .lyrics)
                    .accessibilityHidden(presentedPane != .lyrics)
                    .transition(.identity)
                    .overlay(alignment: .topTrailing) {
                        // Phones in portrait: the card sits under the title, over the lyrics' first lines.
                        if !isPadDevice, !isPhoneLandscape {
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
                queuePaneContent
                    .allowsHitTesting(presentedPane == .queue)
                    .accessibilityHidden(presentedPane != .queue)
                    .transition(.identity)
            }
        }
    }

    private var lyricsPaneContent: some View {
        let topInset = isPhoneLandscape ? 0 : upNextLyricsInset
        return lyricsContent(
            lyricsWords(overlayHeight: 0, topInset: topInset), playbackID: player.playbackID,
            canAdjustTiming: canAdjustTiming, holdsTimingBar: true
        )
        .environment(\.lyricsAreOnStage, presentedPane == .lyrics)
        .modifier(
            NowPlayingPaneEffect(
                presentation: lyricsReveal.animates ? .visible : lyricsPane, reduceMotion: reduceMotion))
    }

    private var queuePaneContent: some View {
        NowPlayingRetainedQueue(
            palette: palette, isPresented: queueIsOnScreen, presentation: queuePresentation, showsNextCard: false
        )
        .equatable()
        .modifier(NowPlayingPaneEffect(presentation: queuePane, reduceMotion: reduceMotion))
    }

    /// `overlayHeight`: how much of the lyrics' lower part is covered or out of sight, in their own layout, which is
    /// shown `scale` times as large.
    private func lyricsWords(
        overlayHeight: CGFloat, topInset: CGFloat, scale: CGFloat = 1, withoutLyrics: SongWithoutLyrics? = nil
    ) -> NowPlayingLyricsContent {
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
            controlsOverlayHeight: overlayHeight + (showsTimingPill ? (timingBarHeight + 8) / scale : 0),
            reveal: lyricsReveal,
            topInset: topInset,
            withoutLyrics: withoutLyrics, onSkip: { player.next() },
            onHoldLine: { line in
                guard !isArranging, let track = player.currentTrack else { return }
                songMenuPresentation = NowPlayingSongMenuPresentation(
                    destination: .lyricsPicture, song: songMenu(for: track).song, lyricsLine: line)
            },
            // Where the page has no pane of its own for a song without lyrics.
            offer: withoutLyrics == nil ? lrclibOffer : nil, onOffer: answerLrclibOffer,
            actionsKey: (isPhoneLandscape ? 1 : 0) + (scenePhase == .active ? 2 : 0) + (voiceOverIsRunning ? 4 : 0)
        )
    }

    /// `holdsTimingBar`: false where the lyrics are shown scaled, which would scale the bar with them.
    private func lyricsContent(
        _ words: NowPlayingLyricsContent, playbackID: UUID?, canAdjustTiming: Bool, holdsTimingBar: Bool
    ) -> some View {
        words
            .equatable()
            .id(playbackID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { if holdsTimingBar { timingBar.padding(.horizontal, 24) } }
            .animation(reduceMotion ? NowPlayingTransition.fade : SongbirdMotion.list, value: showsTimingPill)
            .onChange(of: canAdjustTiming) { if !canAdjustTiming { showsTimingPill = false } }
            .onChange(of: mode) { if mode != .lyrics { showsTimingPill = false } }
    }

    /// Over the lower edge of the lyrics.
    @ViewBuilder private var timingBar: some View {
        if showsTimingPill, showsLyrics {
            NowPlayingLyricsTimingBar(
                color: foreground, onCommit: setTimingOffset, onDone: hideTimingPill,
                onHeightChange: { timingBarHeight = max(LyricsTimingBar.totalHeight, $0) }
            )
            .padding(.bottom, 6)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// At its own size while the lyrics under it are scaled.
    private func stageTimingBar(_ pane: CGRect, geometry: NowPlayingStageGeometry) -> some View {
        ZStack(alignment: .bottom) { timingBar }
            .frame(width: pane.width, height: max(1, pane.maxY), alignment: .bottom)
            .offset(x: pane.midX - geometry.size.width / 2)
            .animation(reduceMotion ? NowPlayingTransition.fade : SongbirdMotion.list, value: showsTimingPill)
            .modifier(NowPlayingStageHidesWhileMoving(look: stageLook))
            .modifier(NowPlayingShrinksWithPage(isOn: isArranging, geometry: geometry))
    }

    private func showTimingPill() {
        if mode != .lyrics { selectMode(.lyrics) }
        // The timing bar lies over the lyrics, which have the room for it when they fill the page.
        if usesStage { fillStage() }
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
        NowPlayingLargeTextPage(controlsStay: !isPhoneLandscape) {
            NowPlayingGrabber(color: foreground, dismiss: { dismiss() })
            if let track = player.currentTrack {
                ZStack(alignment: .top) {
                    if reduceMotion ? mode.isCompact : headerIsCompact {
                        VStack(spacing: showsQueue ? 14 : 30) {
                            header(track, compact: true)
                                .padding(.horizontal, showsQueue ? 20 : 24)
                            // On its side the page has no room of its own for the lyrics or the queue.
                            paneContent
                                .frame(minHeight: isPhoneLandscape ? 400 : 260, maxHeight: .infinity)
                        }
                        .transition(.opacity)
                    } else {
                        artworkContent(track, side: min(320, max(0, size.width - 56)))
                            .transition(.opacity)
                    }
                }
            }
        } controls: {
            if player.currentTrack != nil, isPadDevice || !controlsAreHidden {
                controls
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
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
                            if mode.isCompact {
                                // First, and shorter than the page: a finger on the pane scrolls the lyrics or the
                                // rows, so what stands below it must stay within reach.
                                paneContent
                                    .frame(height: max(200, size.height - 120))
                            }
                            header(track, compact: landscapeCoverIsHidden, includesArtwork: landscapeCoverIsHidden)
                                .accessibilitySortPriority(1)
                            if !mode.isCompact {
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
    private struct SongMenu: Equatable {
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
            let artists = track.artists ?? song.track.artists
            song.track = track
            song.track.artists = artists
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
            present: { songMenuPresentation = NowPlayingSongMenuPresentation(destination: $0, song: menu.song) },
            takesFeedback: true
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
                    artworkSide: isPhoneLandscape ? 52 : NowPlayingHeaderCover.side,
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

    private func browseFromSongDetails() {
        guard let page = songDetailsRouter.path.last else { return }
        songDetailsRouter.path = []
        onBrowse(page)
    }

    private func artistAction(for track: PlayableTrack) -> (@MainActor () -> Void)? {
        guard let id = browseIDs(for: track).artist else { return nil }
        let artist = ArtistSummary(id: id, name: track.artist)
        return { onBrowse(AnyHashable(artist)) }
    }

    private func albumAction(for track: PlayableTrack) -> (@MainActor () -> Void)? {
        guard let id = browseIDs(for: track).album else { return nil }
        let album = AlbumSummary(
            id: id, title: detail?.albumTitle ?? track.album ?? track.title, artist: track.artist,
            artworkURL: track.artworkURL
        )
        return { onBrowse(AnyHashable(album)) }
    }

    /// A song by several artists offers each of them by name, from the track itself until its details have loaded.
    private func artistLinks(for track: PlayableTrack) -> [NowPlayingArtistLink] {
        var artists = (track.artists ?? []).map { ArtistSummary(id: $0.id, name: $0.name) }
        if let detail, detail.song.id == track.id, detail.artists.count > 1 { artists = detail.artists }
        guard artists.count > 1 else { return [] }
        return artists.map { artist in
            NowPlayingArtistLink(name: MediaTitleFormatting.artist(artist.name)) {
                onBrowse(AnyHashable(artist))
            }
        }
    }

    /// The playlist the queue was started from, for the artist menu's last entry.
    private func sourceAction() -> (@MainActor () -> Void)? {
        guard let context = player.queue.context, context.kind == .playlist, let id = context.id else { return nil }
        let playlist = PlaylistSummary(id: id, name: context.title, songCount: 0, duration: 0)
        return { onBrowse(AnyHashable(playlist)) }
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
            // The lyrics trade places with the cover, or with the Up next they were opened from; Up next closes back to
            // what it was opened over.
            onToggleLyrics: {
                if showsLyrics { selectMode(pageTrail.back ?? .cover, closes: true) } else { selectMode(.lyrics) }
            },
            onToggleQueue: { selectMode(showsQueue ? pageTrail.under ?? .cover : .queue) },
            onSleepTimer: { showsSleepTimer = true },
            onHideControls: { hideControls(manually: true, hidesCover: true) },
            onPanelSwipe: { hideControls(manually: true, hidesCover: isPhoneLandscape) },
            track: player.currentTrack,
            onWrongLyrics: canChooseLyrics ? presentWrongLyrics : nil,
            onAdjustTiming: canAdjustTiming ? showTimingPill : nil,
            lrclib: lrclibSwitch,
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
        if usesStage { return stagePage(isSideways: stageLiesSideways).showsQueue ? .queue : .lyrics }
        return mode.isCompact ? mode : nil
    }

    /// What a request for a page comes to: no lyrics from a server without them, and on the phone always something
    /// with the cover, if there is anything.
    private func shownMode(_ requested: NowPlayingMode, isSideways: Bool) -> NowPlayingMode {
        let mode = requested == .lyrics && !supportsLyrics ? .cover : requested
        guard usesStage, mode == .cover else { return mode }
        if isSideways { return .queue }
        return supportsLyrics ? .lyrics : .cover
    }

    /// - Parameter closes: The page on screen was turned off, rather than another one opened.
    private func selectMode(_ requestedMode: NowPlayingMode, closes: Bool = false) {
        let destination = shownMode(requestedMode, isSideways: stageLook.isSideways)
        guard destination != mode else { return }
        #if DEBUG
        StallContext.note("\(mode) to \(destination)")
        #endif
        stillness.moved()
        pageTrail.move(
            from: mode.isCompact ? mode : nil, to: destination.isCompact ? destination : nil, overlay: .queue,
            closes: closes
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
            selectStage(destination)
            return
        }
        withAnimation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.movement) {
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
                    showsNotes = destination == .details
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
                }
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
                    withAnimation(NowPlayingTransition.collapse) { headerIsCompact = true }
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
                    withAnimation(NowPlayingTransition.expand) { headerIsCompact = false }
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
            default: break
            }
        }
    }

    /// Lyrics and Up next stay built while Now Playing is open, just hidden: a device trace showed rebuilding them was
    /// most of what each switch cost. Hidden lyrics rest through their reveal, so they don't draw behind Up next.
    private func discardPanes(except pane: NowPlayingMode?) {
        if pane != .lyrics, lyricsPane.isMounted {
            lyricsPane = NowPlayingPanePresentation(isMounted: true)
        }
        if pane != .queue, queuePane.isMounted {
            queuePane = NowPlayingPanePresentation(isMounted: true)
        }
    }

    private func setInitialMode(_ requestedMode: NowPlayingMode) {
        let destination = shownMode(requestedMode, isSideways: stageLiesSideways)
        modeTask?.cancel()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            // The notes are the cover's back, with the page beside it as it was.
            mode = usesStage && destination == .details ? tabletContentMode : destination
            // Opening without the lyrics means opening on the big cover.
            if usesStage, requestedMode == .cover, !stageLiesSideways { paneIsFull = false }
            if destination.isCompact {
                tabletContentMode = destination
            } else if destination != .details {
                tabletContentMode = destination == .lyrics ? .lyrics : .queue
            }
            headerIsCompact = destination.isCompact
            coverReadyAt = nil
            showsNotes = destination == .details
            let showsLyricsNow = presentedPane == .lyrics && !lyricsWaitForOpening
            let keepsHiddenPanes = usesStage && !hiddenPanesWaitForOpening
            lyricsPane =
                showsLyricsNow
                ? .visible
                : NowPlayingPanePresentation(isMounted: keepsHiddenPanes && !lyricsWaitForOpening)
            // Lyrics that wait under Up next come as they are, without an entrance of their own.
            lyricsReveal = showsLyricsNow || (usesStage && lyricsPane.isMounted) ? .immediate : .hidden
            queuePane =
                presentedPane == .queue
                ? .visible
                : NowPlayingPanePresentation(isMounted: keepsHiddenPanes)
        }
    }

    /// Building the lyrics was about 85 ms of the ~190 ms before Now Playing's first frame (device runs leaving
    /// parts out), so opening in lyrics shows the cover, title and controls at once and the lyrics rise in once the
    /// sheet is up, the entrance they use after a late load. Reduce Motion uses only its short fade;
    /// the wide iPad layout, landscape and opening on another view build them as before.
    private func revealLyricsAfterOpening() {
        guard lyricsWaitForOpening else { return }
        guard presentedPane == .lyrics, !isPhoneLandscape || usesStage else {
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
            guard !isPhoneLandscape || usesStage else {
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
            if usesStage, !queuePane.isMounted {
                withTransaction(transaction) { queuePane.isMounted = true }
                guard (try? await Task.sleep(for: .milliseconds(150))) != nil, staysOpen else { return }
            }
            if usesStage, !lyricsWaitForOpening, !lyricsPane.isMounted {
                withTransaction(transaction) {
                    lyricsPane.isMounted = true
                    if presentedPane != .lyrics { lyricsReveal = .immediate }
                }
            }
        }
    }

    private func settleMode() {
        // On the stage the notes are the back of the cover rather than a mode: open ones stay open.
        setInitialMode(usesStage && showsNotes ? .details : mode)
        showControls()
    }

    private func settlePhoneRotation() {
        guard !isPadDevice else { return }
        // The stage carries its pieces over to the other layout itself, and back upright has its bar.
        guard !usesStage else {
            if controlsAreHidden { showControls() }
            return
        }
        modeTask?.cancel()
        // Rotation changes placement while preserving the mounted pane and its browsing state. These ride the
        // rotation's own animation rather than starting a second one.
        headerIsCompact = mode.isCompact
        showsNotes = mode == .details
        coverReadyAt = nil
        if mode == .lyrics { lyricsPane = .visible }
        if mode == .queue { queuePane = .visible }
        // Hidden, not animating: the pane stays transparent and its timelines rest until lyrics are chosen again.
        lyricsReveal =
            presentedPane == .lyrics
            ? .immediate : LyricsReveal(isShown: false, rise: 0, animates: false)
        discardPanes(except: presentedPane)
    }

    /// The idle timer waits while a finger is down. Touches aren't view state: they change on every tap, and nothing
    /// on screen shows them.
    private func updateTouching(_ change: () -> Void) {
        let wasTouching = isTouching
        change()
        guard isTouching != wasTouching else { return }
        if isTouching {
            idleTask?.cancel()
            stageLook.controlsAreDim = false
        } else {
            restartIdleTimer()
        }
    }

    private func followControlRules(after old: ControlRules) {
        let rules = controlRules
        if !rules.canDim {
            stageLook.controlsAreDim = false
            stageLook.coverIsClear = false
        }
        // The page for the largest text has no way back for a bar that was put away on the other one.
        if rules.isStage != old.isStage || (old.canHide && !rules.canHide && !barWasPutAway) {
            showControls()
        } else {
            // Also when they may neither leave nor turn faint: a timer already running knows the page as it was, and
            // turned the upright controls faint after a turn.
            restartIdleTimer()
        }
    }

    private func restartIdleTimer() {
        idleTask?.cancel()
        // Keep the panel available while timing or karaoke controls are in use.
        guard canDimControls || (canHideControls && !controlsAreHidden), !isTouching, !lyricsAreBrowsing,
            !showsTimingPill, karaokeControls?.showsSliders != true, karaokeControls?.isLoading != true
        else { return }
        let idleStartedAt = ContinuousClock.now
        idleTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            if canDimControls {
                stageLook.controlsAreDim = true
                stageLook.coverIsClear = true
            } else {
                handleLyricsControlsEvent(.idleElapsed(idleStartedAt.duration(to: .now)))
            }
        }
    }

    private func handleLyricsControlsEvent(_ event: LyricsControlsPolicy.Event) {
        // Put away by hand they wait for the arrow, and beside the big cover they don't leave by themselves.
        guard !barWasPutAway, !usesStage || canHideControls else { return }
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

    /// A swipe down put the phone's bar away.
    private func putBarAway() {
        idleTask?.cancel()
        karaokeControls?.hideSliders()
        barWasPutAway = true
        withAnimation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel) {
            showsTimingPill = false
            controlsAreHidden = true
        }
    }

    private func showControls() {
        barWasPutAway = false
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

    /// The playing song's own from the moment it plays, when they were loaded ahead: swapped in just after it, they
    /// had the name, the buttons and the cover drawn twice for every song.
    private var detail: SongDetail? {
        guard let trackID = player.currentTrack?.id else { return nil }
        if let loadedDetail, loadedDetail.trackID == trackID { return loadedDetail.detail }
        return upcomingDetail?.trackID == trackID ? upcomingDetail?.detail : nil
    }

    private func load(_ request: NowPlayingRequest, connection: MusicAccountConnection?) async {
        activeRequest = request
        if albumCountsSource != request.source {
            albumCounts = [:]
            albumCountsSource = request.source
        }
        albumTrackCount = request.albumID.flatMap { albumCounts[$0] }
        if upcomingDetail?.source != request.source { upcomingDetail = nil }
        // Shown until the fresh details replace it.
        loadedDetail = upcomingDetail?.trackID == request.trackID ? upcomingDetail : nil
        favoriteOverride = nil
        favoriteRequest = nil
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
        if let loaded {
            loadedDetail = NowPlayingSongDetail(trackID: trackID, source: request.source, detail: loaded)
            player.credit(loaded.trackArtists, to: trackID)
        }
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
            upcomingDetail = NowPlayingSongDetail(trackID: trackID, source: upcoming.source, detail: loaded)
            player.credit(loaded.trackArtists, to: trackID)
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
    /// The tours' "cover" is the page with the big cover, and their lyrics and Up next the ones that fill the page.
    private func debugSelect(_ mode: NowPlayingMode) {
        guard usesStage, mode != .details else { return selectMode(mode) }
        if mode != .cover { selectMode(mode) }
        resizeStage(mode == .cover ? .half : .full)
    }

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
                debugSelect(modes[step % modes.count])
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
                    debugSelect(destination)
                    try await pause(1.2)
                }
                DebugHitchProbe.mark("rapid lyrics toggles")
                for toggle in 0..<16 {
                    debugSelect(toggle.isMultiple(of: 2) ? .lyrics : .cover)
                    try await pause(0.25)
                }
                try await pause(1)
                debugSelect(.lyrics)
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
                debugSelect(.cover)
                try await pause(1)
                DebugHitchProbe.mark("Now Playing stress done")
            } catch {}
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPlayerAudit") {
            try? await runPlayerAudit()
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
                    debugSelect(.queue)
                    try await pause(1.5)
                    debugSelect(.cover)
                    try await pause(7.5)
                    DebugHitchProbe.mark("Up next pressed every 300 ms, for the sample")
                    for press in 0..<100 {
                        debugSelect(press.isMultiple(of: 2) ? .queue : .cover)
                        try await pause(0.3)
                    }
                    DebugHitchProbe.mark("Up next presses done")
                    return
                }
                for press in 1...6 {
                    DebugHitchProbe.mark("Up next opens #\(press)")
                    debugSelect(.queue)
                    try await pause(0.6)
                    DebugHitchProbe.mark("Up next closes #\(press)")
                    debugSelect(.cover)
                    try await pause(0.6)
                }
                for gap in [0.3, 0.2, 0.12] {
                    DebugHitchProbe.mark("Up next pressed every \(Int(gap * 1000)) ms")
                    for press in 0..<20 {
                        debugSelect(press.isMultiple(of: 2) ? .queue : .cover)
                        try await pause(gap)
                    }
                    debugSelect(.cover)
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
                debugSelect(.lyrics)
                try await pause(3)
                // `-SongbirdDebugSkipsPairs`: some seconds on a song (the gap, at least five), then two skips a second
                // apart, three times: the quick second skip that was silent far from the server.
                // `-SongbirdDebugSkipsTwice`: on the cover, a second skip at three points in the first's half turn
                // (before and after it is edge-on), to watch the cover follow both.
                if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSkipsTwice") {
                    debugSelect(.cover)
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
                debugSelect(.cover)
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
                // Back to the song the run began on: a test leaves the listener's queue where it was.
                for _ in 1...6 {
                    player.skipToPrevious()
                    try await pause(0.5)
                }
                player.pause()
            } catch {}
            return
        }
        // `-SongbirdDebugTurns`: only the phone's turns, with every line of the lyrics built, four each way.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTurns") {
            do {
                try await pause(1)
                debugSelect(.lyrics)
                try await pause(7)
                for round in 1...4 {
                    for (name, orientations) in [
                        ("turn sideways", UIInterfaceOrientationMask.landscapeRight), ("turn upright", .portrait),
                    ] {
                        DebugHitchProbe.mark("\(name) #\(round)")
                        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                            scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations))
                        }
                        try await pause(2.2)
                    }
                }
                DebugHitchProbe.mark("turns done")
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
                        debugSelect(destination)
                        try await pause(1.6)
                    }
                }
                // Then the lyrics button pressed rapidly, as a listener might: sixteen toggles, four a second.
                DebugHitchProbe.mark("rapid lyrics toggles")
                for toggle in 0..<16 {
                    debugSelect(toggle.isMultiple(of: 2) ? .lyrics : .cover)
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
            debugSelect(.lyrics)
            try await pause(1)
            DebugHitchProbe.mark("lyrics playing")
            try await pause(5)
            DebugHitchProbe.mark("lyrics to Up next")
            debugSelect(.queue)
            try await pause(1)
            DebugHitchProbe.mark("Up next open")
            try await pause(2)
            DebugHitchProbe.mark("Up next to lyrics")
            debugSelect(.lyrics)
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
            debugSelect(.cover)
            try await pause(2)
            DebugHitchProbe.mark("cover to lyrics again")
            debugSelect(.lyrics)
            try await pause(2)
            DebugHitchProbe.mark("lyrics settled")
        } catch {
            return
        }
    }

    /// With `-SongbirdDebugPlayerAudit`: everything a hand does to the page, each kind timed on its own. Upright,
    /// then on its side, with the turns in between.
    private func runPlayerAudit() async throws {
        func pause(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
        func turn(_ orientations: UIInterfaceOrientationMask, _ name: String) async throws {
            DebugHitchProbe.mark(name)
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations))
            }
            try await pause(2200)
        }
        func taps(_ way: String) async throws {
            for pane in [NowPlayingMode.queue, .lyrics] {
                for count in 1...3 {
                    DebugHitchProbe.mark("\(way): \(count) quick on \(pane)")
                    for _ in 1...count {
                        pressStageButton(pane)
                        try await pause(140)
                    }
                    try await pause(1300)
                }
            }
            // Each before the last one's motion is over.
            DebugHitchProbe.mark("\(way): from one to the other, mid-way")
            for step in 0..<12 {
                pressStageButton(step.isMultiple(of: 2) ? .queue : .lyrics)
                try await pause(180)
            }
            try await pause(1300)
        }
        func drags(_ way: String, _ steps: [NowPlayingStageController.DebugDrag]) async throws {
            for step in steps {
                DebugHitchProbe.mark("\(way): \(step.rawValue)")
                try await NowPlayingStageController.debugCurrent?.debugPlay(step)
            }
        }
        func menu(_ way: String) async throws {
            for round in 1...3 {
                DebugHitchProbe.mark("\(way): menu opens #\(round)")
                let opened = NowPlayingStageController.debugCurrent?.debugOpenMenu() == true
                try await pause(1200)
                DebugHitchProbe.mark(opened ? "\(way): menu closes #\(round)" : "\(way): no menu button found")
                NowPlayingStageController.debugCurrent?.debugCloseMenu()
                try await pause(900)
            }
        }
        try await pause(2500)
        selectMode(.lyrics)
        resizeStage(.half)
        try await pause(2500)
        try await menu("upright")
        // With `-SongbirdDebugPlayerMenus`: only that.
        if ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPlayerMenus") {
            DebugHitchProbe.mark("player audit done")
            return
        }
        try await taps("upright")
        resizeStage(.half)
        try await pause(1200)
        try await drags(
            "upright", [.turn, .turnCaught, .turnBack, .pullUp, .pullDownCaught, .pullDown, .pullLeft, .pullRight])
        for round in 1...2 {
            try await turn(.landscapeRight, "turn to its side #\(round)")
            try await turn(.portrait, "turn upright #\(round)")
        }
        try await turn(.landscapeRight, "turn to its side #3")
        try await taps("sideways")
        resizeStage(.half)
        try await pause(1200)
        for round in 1...2 {
            stageLook.coverIsClear = false
            try await pause(700)
            DebugHitchProbe.mark("sideways: controls leave the cover #\(round)")
            stageLook.coverIsClear = true
            try await pause(1000)
            DebugHitchProbe.mark("sideways: controls come back #\(round)")
            stageLook.coverIsClear = false
            try await pause(700)
        }
        try await menu("sideways")
        try await drags("sideways", [.turn, .turnBack, .lineIn, .lineOut, .lineAway, .lineBack, .pullUp, .pullDown])
        DebugHitchProbe.mark("arrange opens")
        let kept = sideways
        arrange(true)
        try await pause(1500)
        for ready in NowPlayingReadyLayout.allCases + [.balanced] {
            DebugHitchProbe.mark("arrange: \(ready)")
            let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
            sideways.use(ready, on: stageGeometry(size: screen?.bounds.size ?? .zero, bottomInset: 0))
            try await pause(1400)
        }
        DebugHitchProbe.mark("arrange: larger lyrics")
        sideways.resizeLyrics(by: 0.2)
        try await pause(1400)
        DebugHitchProbe.mark("arrange closes")
        sideways = kept
        arrange(false)
        try await pause(1500)
        try await turn(.portrait, "turn upright #3")
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .allButUpsideDown))
        }
        DebugHitchProbe.mark("player audit done")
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
            return (usesStage ? stageSize == .half : !showsLyrics && !showsQueue) && !showsNotes
                && debugArtworkIsReady
        case "now-playing-notes":
            return (usesStage || mode == .details) && showsNotes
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

    /// At accessibility sizes the name stands under the cover. The buttons take the empty room beside the cover then:
    /// in a row of their own they cost the lyrics a line.
    private var buttonsStandBesideCover: Bool { dynamicTypeSize.isAccessibilitySize && includesArtwork }

    var body: some View {
        let layout =
            buttonsStandBesideCover
            ? AnyLayout(ZStackLayout(alignment: .topTrailing))
            : dynamicTypeSize.isAccessibilitySize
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
                    // The star's size: growing with the text, it was wider than its button and ran over the page's edge.
                    Image(systemName: "ellipsis")
                        .font(.system(size: 22, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .menuStyle(.button)
                .buttonStyle(NowPlayingGlyphButtonStyle())
                .accessibilityLabel("More actions for \(MediaTitleFormatting.song(track.title))")
                // On the player's dark page the menu is dark as well, in light mode too.
                .environment(\.colorScheme, .dark)
            }
            .frame(height: buttonsStandBesideCover ? NowPlayingHeaderCover.side : nil)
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
                        cornerRadius: NowPlayingHeaderCover.cornerRadius
                    )
                    .frame(width: NowPlayingHeaderCover.side, height: NowPlayingHeaderCover.side)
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
                Group {
                    if tablet || dynamicTypeSize.isAccessibilitySize {
                        Text(MediaTitleFormatting.song(shown.title))
                    } else {
                        GlidingLine(text: MediaTitleFormatting.song(shown.title), moves: neighbour == nil)
                    }
                }
                .font(.system(size: tablet ? tabletTitleSize : titleSize, weight: tablet ? .heavy : .semibold))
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
                        limitsLines: !tablet && !dynamicTypeSize.isAccessibilitySize, glides: false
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
                onMove: { queue.move($0, to: $1, at: $2) }, onClear: { queue.clear($0) },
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
    /// The line that was held to open the lyrics picture.
    var lyricsLine: Int?

    var id: String { destination.id }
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
    /// What a song without lyrics has in their place, where the page has a pane for it.
    var withoutLyrics: SongWithoutLyrics? = nil
    var onSkip: @MainActor () -> Void = {}
    /// A line was held, by its place in the lyrics.
    var onHoldLine: (@MainActor (Int) -> Void)?
    /// What LRCLIB can do about it, under the words that say so. On a page with a pane it is part of `withoutLyrics`.
    var offer: LrclibOffer? = nil
    var onOffer: @MainActor (LrclibOffer, Bool) -> Void = { _, _ in }
    /// What the actions read from Now Playing besides its state (phone landscape, whether the app is active,
    /// VoiceOver), so a skipped redraw never keeps actions made for another moment.
    var actionsKey: Int = 0

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.actionsKey == rhs.actionsKey && lhs.lyrics == rhs.lyrics && lhs.position == rhs.position
            && lhs.isLoading == rhs.isLoading
            && lhs.color == rhs.color && lhs.hasFailed == rhs.hasFailed
            && lhs.isWaitingForConnection == rhs.isWaitingForConnection && lhs.writtenBy == rhs.writtenBy
            && lhs.controlsOverlayHeight == rhs.controlsOverlayHeight
            && lhs.reveal == rhs.reveal && lhs.trailingInset == rhs.trailingInset && lhs.topInset == rhs.topInset
            && lhs.withoutLyrics == rhs.withoutLyrics && lhs.offer == rhs.offer
    }

    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isPhoneLandscape) private var isPhoneLandscape
    @Environment(\.lyricsPaneStyle) private var paneStyle
    @State private var loadingStartedAt: Date?
    @State private var frozenAt: Date?
    @State private var firstRow: LyricsFirstRowFrame?
    @State private var loadingReveal: LyricsLoadingReveal?
    /// The cue is on its way into the first row. It ends with the lyrics it was meant for.
    @State private var isHandingOff = false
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
            .overlayPreferenceValue(LyricsFirstRowPreference.self) { firstRowMeasure($0) }
            // Drawn with the page itself. Inside the measuring layer the dots could miss the end of the swap while the
            // page was being arranged, and stayed over the lyrics until something else on the page changed.
            .overlay { loadingCue }
            .modifier(KaraokeLyricsControls())
            .task(
                id: LoadingRequest(
                    resolution: resolution, lyrics: usableLyrics, reduceMotion: reduceMotion)
            ) {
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
                    loadingReveal: loadingReveal, trailingInset: trailingInset, topInset: topInset,
                    onHoldLine: onHoldLine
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
        } else if let withoutLyrics, !withoutLyrics.isEmpty, let paneStyle, paneStyle.size.width > 0 {
            SongWithoutLyricsView(
                content: withoutLyrics, color: color, onSkip: onSkip, onOffer: onOffer,
                sampleRemaining: player == nil ? 156 : nil
            )
            .modifier(SongWithoutLyricsPlace(pane: paneStyle))
            .opacity(messageOpacity)
        } else if let offer, !isWaitingForConnection, !hasFailed {
            offerPage(offer).opacity(messageOpacity)
        } else {
            Text(
                isWaitingForConnection
                    ? String(localized: "Lyrics will load when you're back online")
                    : hasFailed
                        ? String(localized: "Couldn't load lyrics") : String(localized: "No lyrics for this song")
            )
            .font(.body.weight(.semibold))
            .foregroundStyle(color.dimmed(0.6))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Centered in the part that shows: the lyrics are laid out for the whole page, also when half of it or
            // the controls hide the rest.
            .padding(.bottom, isPhoneLandscape || paneStyle != nil ? controlsOverlayHeight : 0)
            .offset(x: paneStyle?.centerShift ?? 0)
            // Goes with the pane as it changes size, rather than ahead of it.
            .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: paneStyle)
            .opacity(messageOpacity)
        }
    }

    /// At the largest text sizes, where it can be higher than the page.
    private func offerPage(_ offer: LrclibOffer) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("No lyrics for this song")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(color.dimmed(0.6))
                switch offer {
                case .switchOn: LrclibOfferView(color: color) { onOffer(.switchOn, $0) }
                case .bringBack: Button("Use LRCLIB") { onOffer(.bringBack, true) }.buttonStyle(.glass)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private var loadingCue: some View {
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

    private func firstRowMeasure(_ anchor: LyricsFirstRowAnchor?) -> some View {
        GeometryReader { geometry in
            let frame = anchor.map { LyricsFirstRowFrame(bounds: geometry[$0.bounds], interlude: $0.interlude) }
            Color.clear
                // Only the loading cue uses the first row; following it otherwise wrote state on every scroll frame.
                .onChange(of: frame, initial: true) { _, frame in
                    guard loadingStartedAt != nil else { return }
                    // Rows that are built anew have no place for a moment, and the cue goes on to where the line was.
                    if merge > 0, frame?.isTextLine != true { return }
                    firstRow = frame
                }
        }
        .allowsHitTesting(false)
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
            // Other lyrics came while the cue was on its way into the first row of the ones before.
            guard !isHandingOff else { return finishHandoff() }
            isHandingOff = true
            do {
                try await handOffToLyrics(from: loadingStartedAt)
                isHandingOff = false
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
            for _ in 0..<10 where firstRow?.isMeasured != true {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try Task.checkCancellation()
        // The cue becomes the first row only when the song is still before it. Past it (a song resumed part way),
        // the stage shows another line, maybe an interlude with its own dots, and the cue showed beside it,
        // so it fades instead.
        let playhead = player?.lyricsClock.position(at: LyricsFrameTime.hostTime) ?? position ?? 0
        let isPastFirstRow = usableLyrics?.lines.first(where: { $0.start != nil })?.start.map { playhead > $0 } ?? false
        if reduceMotion || firstRow?.isMeasured != true || isPastFirstRow {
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
            isHandingOff = false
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

    private struct LoadingRequest: Equatable {
        let resolution: LoadingResolution
        let lyrics: Lyrics?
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

/// Whether the player lies over the pages, for what moves on them by itself. The pages stay alive under it, and only
/// the small view that reads this is drawn again when it changes.
@MainActor
@Observable
final class NowPlayingPresence {
    static let shared = NowPlayingPresence()
    var coversPages = false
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

enum NowPlayingMode: Equatable, Sendable {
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

/// Where the lyrics, Up next or the liner notes are on their way in or out, in the layouts that cross-fade them.
private struct NowPlayingPanePresentation {
    var isMounted = false
    var opacity = 0.0
    var scale: CGFloat = 1
    var offset: CGFloat = 0
    var shift: CGFloat = 0

    static let visible = NowPlayingPanePresentation(isMounted: true, opacity: 1)
}

private struct NowPlayingPaneEffect: ViewModifier {
    let presentation: NowPlayingPanePresentation
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(presentation.opacity)
            .scaleEffect(reduceMotion ? 1 : presentation.scale)
            .offset(x: reduceMotion ? 0 : presentation.shift, y: reduceMotion ? 0 : presentation.offset)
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

private struct NowPlayingSongDetail {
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

/// Parts of the page behind types of their own. Without them the whole player is one type, some sixty layers deep, and
/// Swift works out each layer from the full name of everything inside it, on the main thread, as the player first
/// opens after a launch. The layouts for an iPad and for the largest text sizes would be part of that type as well;
/// here they cost nothing until they show.
///
/// A part asks for the page instead of holding it: two values of the page count as equal (`Equatable`, below), and
/// SwiftUI would never draw a part again that held one.
extension NowPlayingView {
    private struct Screen: View {
        let page: @MainActor () -> NowPlayingView

        var body: some View {
            let _ = DebugBodyCount.tick("NowPlayingView.Screen")
            page().observedScreen
        }
    }

    private struct StageScreen: View {
        let page: @MainActor () -> NowPlayingView
        let size: CGSize
        let safeArea: EdgeInsets

        var body: some View {
            let _ = DebugBodyCount.tick("NowPlayingView.StageScreen")
            page().stageScreen(size: size, safeArea: safeArea)
        }
    }

    private struct AccessibleScreen: View {
        let page: @MainActor () -> NowPlayingView
        let size: CGSize

        var body: some View { page().accessibleScreen(size: size) }
    }

    private struct AccessibleLandscapeScreen: View {
        let page: @MainActor () -> NowPlayingView
        let size: CGSize

        var body: some View { page().accessibleLandscapeScreen(size: size) }
    }
}

/// Only the opening mode can differ between two values of the player; its search action always does the same thing.
extension NowPlayingView: Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.initialMode == rhs.initialMode
    }
}

#if DEBUG
enum NowPlayingDebugChanges {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugPlayerChanges")
}
#endif
