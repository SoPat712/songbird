import DesignSystem
import LyricsKit
import PlaybackEngine
import Player
import SwiftUI
import UIKit
import os

/// The timed-lyrics experiment. Release builds retain the existing renderer.
struct LyricsStage: View {
    /// The default timed-lyrics renderer since it held 120 Hz on an iPhone 17 Pro; `-SongbirdLyricsClassic`
    /// brings back the list renderer for comparison.
    static var isEnabled: Bool {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-SongbirdLyricsClassic")
        #else
        true
        #endif
    }

    let lyrics: Lyrics
    var position: TimeInterval?
    let onSeek: (TimeInterval) -> Void
    var writtenBy: [String] = []
    var onBrowsingChange: @MainActor (Bool) -> Void = { _ in }
    /// A drag through the lyrics began, toward later or earlier lines.
    var onScroll: @MainActor (LyricsControlsPolicy.ScrollDirection) -> Void = { _ in }
    var onEmptySpaceTap: @MainActor () -> Void = {}
    var controlsOverlayHeight: CGFloat = 0
    var reveal: LyricsReveal = .shown
    var loadingReveal: LyricsLoadingReveal?
    var trailingInset: CGFloat = 0

    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.lyricsAreOnStage) private var isOnStage
    @Environment(\.lyricsArtworkPalette) private var artworkPalette
    @Environment(\.lyricsAnnouncementsAreSuppressed) private var announcementsAreSuppressed
    @Environment(\.lyricsViewportSnapshot) private var viewportSnapshot
    @Environment(\.nowPlayingStillness) private var stillness
    @Environment(\.nowPlayingScrubPreview) private var scrubPreview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverIsRunning
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage("lyricsShowsTranslations") private var showsTranslations = false
    #if DEBUG
    @Environment(\.lyricsUsesFakeTranslations) private var usesFakeTranslations
    #endif
    @State private var scene: LyricsStageScene?
    @State private var symbolIndices: [Int] = []
    @State private var firstSymbolsAreReady = false
    /// Translation dictionaries live in the plain scene; only their replacement invalidates symbol inputs.
    @State private var translationRevision = 0
    @State private var fallbackTimelineID = UUID()
    @State private var following = LyricsStageFollowingState()
    @State private var isVisible = false
    @State private var switchControlIsRunning = UIAccessibility.isSwitchControlRunning
    @State private var resumeTask: Task<Void, Never>?
    @State private var skimTask: Task<Void, Never>?
    @State private var skim: LyricsSkim?
    @State private var motionIsRunning = false
    @State private var userIsScrolling = false
    @State private var needsResumeAfterScroll = false
    @State private var viewportSize = CGSize.zero
    @State private var overlayWasLandscape = false
    @State private var presentedPlaybackID: UUID?
    @State private var previousReveal: LyricsReveal?
    @State private var entranceOrder: [Int: Int]? = [:]
    @State private var entranceHasStarted = true
    /// The rows are entering because the song changed, whatever the pane's own reveal says about entrances.
    @State private var entersSong = false
    @State private var translationsAreAvailable = false
    @State private var translationsAreShown = false
    @State private var translationPhase = LyricsTranslationPhase.idle
    @State private var translationToggleFeedback = 0
    @State private var translationFailureFeedback = 0
    @State private var translationViewport = LyricsTranslationViewport()

    private var isTabletLayout: Bool { usesTabletLayout && !dynamicTypeSize.isAccessibilitySize }
    private var isPhoneLandscape: Bool { verticalSizeClass == .compact && !isPadDevice }
    private var startsLyricsAtTop: Bool { !isPadDevice && !isTabletLayout && !dynamicTypeSize.isAccessibilitySize }
    private var lyricScale: CGFloat { isPhoneLandscape ? 0.78 : 1 }
    private var leadingPadding: CGFloat { isTabletLayout ? 0 : 24 }
    private var trailingPadding: CGFloat { (isTabletLayout ? 0 : 22) + trailingInset }
    private var groupSpacing: CGFloat { isTabletLayout ? 26 : 26 * lyricScale }
    private var loadingIsActive: Bool { loadingReveal != nil && loadingReveal?.isComplete == false }
    private var followingIsPaused: Bool { !isVisible || !isOnStage || !reveal.isShown || scenePhase != .active }
    private var accessibilityInteractionIsActive: Bool { voiceOverIsRunning || switchControlIsRunning }
    private var lineAnimation: Animation { reduceMotion ? LyricsLineTransition.fade : LyricsLineTransition.animation }
    private var rowsReveal: LyricsReveal {
        guard let loadingReveal, !loadingReveal.isComplete else { return reveal }
        return LyricsReveal(
            isShown: reveal.isShown && loadingReveal.followingRowsAreShown, rise: reveal.rise,
            animatesOnMount: reveal.animatesOnMount
        )
    }
    private var clockSource: LyricsClockSource {
        LyricsClockSource(player: player, fixed: fixedClock, skim: skim, scrubPreview: scrubPreview)
    }
    private var fixedClock: LyricsClock? {
        #if DEBUG
        if LyricsDebug.fixturePlays {
            return LyricsClock(anchor: PlaybackTimingAnchor(
                position: position ?? 0, hostTime: LyricsDebug.fixtureStart, rate: 1, timelineID: fallbackTimelineID
            ), perceptualLead: 0)
        }
        #endif
        guard player == nil else { return nil }
        return LyricsClock(anchor: PlaybackTimingAnchor(position: position ?? 0, timelineID: fallbackTimelineID), perceptualLead: 0)
    }

    var body: some View {
        let _ = DebugBodyCount.tick("LyricsStage")
        let _ = translationRevision
        #if DEBUG
        let _ = LyricsDebug.printsChanges ? Self._printChanges() : ()
        #endif
        observingChanges(GeometryReader { geometry in
            let columnWidth = LyricsLayoutMetrics.columnWidth(
                viewportWidth: geometry.size.width, leadingPadding: leadingPadding, trailingPadding: trailingPadding
            )
            ZStack(alignment: .topLeading) {
                if let scene {
                    surface(scene, columnWidth: columnWidth)
                    LyricsStageInteraction(
                        scene: scene, isEnabled: isVisible && isOnStage && reveal.isShown,
                        isTabletLayout: isTabletLayout,
                        onPanBegan: beginPan, onPanEnded: endPan,
                        onTap: tap, onAccessibilityFocus: focus,
                        onAccessibilityScroll: accessibilityScroll,
                        onAccessibilityActivate: activateLine
                    )
                    if loadingIsActive, firstSymbolsAreReady, let first = scene.entries.first,
                       scene.model.frame(at: 0).intersects(CGRect(origin: .zero, size: geometry.size)) {
                        firstRowAnchor(first, scene: scene, columnWidth: columnWidth)
                    }
                    controls(scene)
                }
            }
            .background {
                LyricsClockTimeline(source: clockSource, paused: followingIsPaused) { frame, _ in
                    let clock = frame.clock
                    let clockPosition = clock.position(at: LyricsFrameTime.hostTime)
                    let value = scene?.presentation.selectionPosition(at: clockPosition) ?? clockPosition
                    let selection = scene?.presentation.selection(
                        at: value, timelineID: clock.anchor.timelineID, scrub: frame.scrub
                    )
                    Color.clear.onChange(of: selection, initial: true) { old, selection in
                        if let selection { select(selection, after: old, at: value, clock: clock) }
                    }
                }
            }
            .background {
                LyricsTranslationHost(
                    lyrics: lyrics, songID: player?.currentTrack?.id ?? "lyrics-preview", accountID: player?.accountId,
                    isEnabled: isVisible && isOnStage && reveal.isShown && !loadingIsActive,
                    showsTranslations: showsTranslations, usesFakeTranslator: fakeTranslationsAreRequested,
                    onAvailabilityChange: { translationsAreAvailable = $0 },
                    onTranslationsChange: updateTranslations, onPhaseChange: updateTranslationPhase
                )
            }
            .sensoryFeedback(.selection, trigger: translationToggleFeedback)
            .sensoryFeedback(.error, trigger: translationFailureFeedback)
            .onChange(of: geometry.size, initial: true) { _, size in
                viewportSize = size
                updateViewport(size)
            }
            .onAppear(perform: appear)
            .onDisappear(perform: disappear)
        })
    }

    /// Settings and accessibility observers, kept out of `body` so the type checker sees two short chains.
    private func observingChanges(_ content: some View) -> some View {
        content
            .onChange(of: controlsOverlayHeight) {
                let rotated = overlayWasLandscape != isPhoneLandscape
                overlayWasLandscape = isPhoneLandscape
                updateViewport(viewportSize, animated: startsLyricsAtTop && !rotated)
            }
            .onChange(of: dynamicTypeSize) {
                updateViewport(viewportSize)
                updateAppearance(immediate: true)
            }
            .onChange(of: isTabletLayout) { updateViewport(viewportSize) }
            .onChange(of: trailingInset) { updateViewport(viewportSize) }
            .onChange(of: writtenBy) { updateCredits() }
            .onChange(of: reduceMotion) { updateAppearance(immediate: true); follow(motion: .immediate) }
            .onChange(of: colorSchemeContrast) { updateAppearance(immediate: true) }
            .onChange(of: followingIsPaused) { _, paused in
                scene?.isOutOfSight = paused
                if paused { scene?.selectionIsStale = true; scene?.model.stop(at: now) }
                else {
                    #if DEBUG
                    if LyricsCostTrace.isOn, symbolIndices.isEmpty { print("ROWS first screen at once (came into sight)") }
                    #endif
                    if let scene { mountFirstSymbols(of: scene) }
                    wake()
                }
            }
            .onChange(of: voiceOverIsRunning) { if voiceOverIsRunning { resumeTask?.cancel() } }
            .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.switchControlStatusDidChangeNotification)) { _ in
                switchControlIsRunning = UIAccessibility.isSwitchControlRunning
                if switchControlIsRunning { resumeTask?.cancel() }
            }
            .task(id: lyrics) {
                prepareLyrics()
                // Another song's lyrics, handed to the same view with nothing in between (they were on the phone
                // already): they enter like lyrics that had to be waited for.
                if previousReveal != nil, entersForAnotherSong, rowsReveal.isShown, !loadingIsActive {
                    entersSong = true
                    await playEntrance(waitsForFirstLayout: true)
                } else if previousReveal != nil, entranceOrder == nil, rowsReveal.isShown {
                    // An entrance cut short by these lyrics (a better version of the same song's arriving a moment
                    // after the first) must not leave the rows hidden.
                    entranceOrder = [:]
                    entranceHasStarted = true
                }
            }
            .task(id: scene?.id) { await mountSymbols() }
            .task(id: rowsReveal) { await prepareReveal() }
            #if DEBUG
            .task(id: lyrics) { await debugLyricJumps() }
            .task(id: lyrics) { await debugTranslateToggle() }
            #endif
    }

    private var now: TimeInterval { PlaybackTimingAnchor.currentHostTime }

    @ViewBuilder
    private func surface(_ scene: LyricsStageScene, columnWidth: CGFloat) -> some View {
        if LyricsStageDebug.usesLayers {
            let source = clockSource
            let _ = scene.revealPlans = Dictionary(uniqueKeysWithValues: symbolIndices.map { index in
                (index, revealPlan(for: scene.entries[index]))
            })
            LyricsLayerStageSurface(
                scene: scene, mounted: symbolIndices, clockSource: clockSource, paused: followingIsPaused,
                motionIsRunning: motionIsRunning, onTransportChange: wake,
                contentKey: LyricsLayerContentKey(
                    // The translations' fade is the layers' own (`LyricsTranslationWave`), so it changes no content.
                    scene: scene.id, translationRevision: translationRevision, translationsAreShown: true,
                    columnWidth: columnWidth, color: artworkPalette?.primaryText, contrast: colorSchemeContrast,
                    clock: .init(fixed: source.fixed, skim: source.skim), stageIsVisible: !followingIsPaused,
                    isTabletLayout: isTabletLayout, lyricScale: lyricScale, dynamicTypeSize: dynamicTypeSize,
                    loadingReveal: loadingReveal, writtenBy: writtenBy
                )
            ) { index, part in
                AnyView(
                    rowSymbol(scene.entries[index], scene: scene, columnWidth: columnWidth, parts: part)
                        .environment(\.lyricsFrameDriver, scene.frameDriver)
                )
            }
        } else {
            canvasSurface(scene, columnWidth: columnWidth)
        }
    }

    private func canvasSurface(_ scene: LyricsStageScene, columnWidth: CGFloat) -> some View {
        let _ = DebugBodyCount.tick("LyricsStage.surface")
        // The symbols are outside the display-frame closure. A line boundary changes only active symbols.
        let symbols = ForEach(symbolIndices, id: \.self) { index in
            let entry = scene.entries[index]
            let hasSinger = entry.showsSinger && entry.row?.singerLabel != nil
            let hasTranslation = entry.row.flatMap { scene.presentation.translations[$0.index] } != nil
            rowSymbol(
                entry, scene: scene, columnWidth: columnWidth,
                parts: hasSinger || hasTranslation ? .text : .all
            )
            .tag(index)
            if hasSinger {
                rowSymbol(entry, scene: scene, columnWidth: columnWidth, parts: .singer)
                    .tag(LyricsStageSymbolID(order: index, parts: .singer))
            }
            if hasTranslation {
                rowSymbol(entry, scene: scene, columnWidth: columnWidth, parts: .translation)
                    .tag(LyricsStageSymbolID(order: index, parts: .translation))
            }
        }
        return LyricsStageSurface(
            scene: scene, clockSource: clockSource, paused: followingIsPaused, motionIsRunning: motionIsRunning,
            onTransportChange: wake, symbols: symbols
        )
    }

    private func rowSymbol(
        _ entry: LyricsStageEntry, scene: LyricsStageScene, columnWidth: CGFloat,
        parts: LyricsLineContent.Parts
    ) -> some View {
        let _ = DebugBodyCount.tick("LyricsStage.rowSymbol")
        let source = clockSource
        // The layer renderer plays the entrance on Core Animation, so the hosted row is drawn fully shown.
        let effect = LyricsStageDebug.usesLayers ? LyricsRevealEffect(isShown: true) : revealEffect(for: entry)
        let isCredits = entry.order == scene.entries.count - 1
        return LyricsStageSymbol(
            generation: scene.id, order: entry.order, entry: entry,
            // On the layer renderer only the translation's own layer holds it, room and all: that layer is laid out
            // with the line above it and gives the row its height, and the line's layer stays as it was.
            translation: LyricsStageDebug.usesLayers && !parts.contains(.translation)
                ? nil : entry.row.flatMap { scene.presentation.translations[$0.index] },
            translationIsShown: LyricsStageDebug.usesLayers || translationsAreShown,
            columnWidth: columnWidth, rowState: entry.state,
            color: entry.row != nil && LyricsStyle.current == .soft && colorSchemeContrast != .increased
                ? .white : (artworkPalette?.primaryText ?? .white),
            clockSource: source,
            clockKey: .init(fixed: source.fixed, skim: source.skim),
            stageIsVisible: !followingIsPaused,
            usesWordTiming: lyrics.timing == .word, isTabletLayout: isTabletLayout, lyricScale: lyricScale,
            dynamicTypeSize: dynamicTypeSize, loadingReveal: entry.order == 0 ? loadingReveal : nil,
            revealEffect: effect,
            revealKey: .init(isShown: effect.isShown, offset: effect.offset, opacity: effect.opacityAnimation, movement: effect.movementAnimation),
            writtenBy: isCredits ? writtenBy : [], sourceName: isCredits ? lyrics.sourceName : nil, timing: lyrics.timing,
            parts: parts
        )
        .equatable()
        .padding(.top, LyricsDrawingRoom.top)
        .padding(.bottom, LyricsDrawingRoom.bottom)
        .padding(.leading, LyricsDrawingRoom.leading)
        .padding(.trailing, LyricsDrawingRoom.trailing)
    }

    private func controls(_ scene: LyricsStageScene) -> some View {
        let showsTranslation = (translationsAreAvailable || translationPhase == .translating) && !loadingIsActive && reveal.isShown
        return VStack {
            KaraokeSplittingIndicator(foreground: artworkPalette?.primaryText ?? .white)
                .padding(.top, 8)
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                LyricsStageFollowIndicator(following: following) { symbol in
                    LyricsFollowTranslationPill(
                        showsFollowButton: following.isBrowsing, currentLineSymbol: symbol,
                        showsTranslationButton: showsTranslation, isOn: showsTranslations, phase: translationPhase,
                        toggleFeedback: translationToggleFeedback, failureFeedback: translationFailureFeedback,
                        foreground: artworkPalette?.primaryText ?? .white,
                        onFollow: { resumeFollowing(explicitly: true) },
                        onToggle: toggleTranslations
                    )
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, controlsOverlayHeight + 16)
        // The buttons sit on the panel, so they rise and settle with it instead of jumping.
        .animation(reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel, value: controlsOverlayHeight)
        .animation(LyricsFollowTranslationPill.animation(reduceMotion: reduceMotion), value: following.isBrowsing)
        .animation(LyricsFollowTranslationPill.animation(reduceMotion: reduceMotion), value: showsTranslation)
    }

    @ViewBuilder private func firstRowAnchor(_ entry: LyricsStageEntry, scene: LyricsStageScene, columnWidth: CGFloat) -> some View {
        LyricsStageFirstRowLayout(frame: scene.model.frame(at: 0)) {
            if let row = entry.row {
                LyricsLineContent(
                    row: row, translation: scene.presentation.translations[row.index], translationIsShown: translationsAreShown,
                    columnWidth: columnWidth, isTrailing: entry.isTrailing, showSinger: entry.showsSinger,
                    isEmphasized: true, isActive: true, opacity: 1, blurRadius: 0, color: .clear,
                    clockSource: clockSource, stageIsVisible: !followingIsPaused, isTimed: true,
                    usesWordTiming: lyrics.timing == .word, isTabletLayout: isTabletLayout, lyricScale: lyricScale,
                    reportsFirstRow: true, loadingProgress: loadingReveal?.firstRowProgress
                )
                // Transparent ink still runs the first-glyph reporter while the loading cue is visible.
            } else if case .interlude(let interlude) = entry.kind {
                LyricsInterludeRow(
                    interlude: interlude, clockSource: clockSource, stageIsVisible: false, isTabletLayout: isTabletLayout
                )
                    .frame(width: columnWidth)
                    .hidden()
                    .anchorPreference(key: LyricsFirstRowPreference.self, value: .bounds) {
                        LyricsFirstRowAnchor(bounds: $0, interlude: interlude)
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func prepareLyrics() {
        resetTranslationTransition()
        resumeTask?.cancel()
        skimTask?.cancel()
        scene?.settleTask?.cancel()
        following.resetAnnouncements()
        symbolIndices = []
        firstSymbolsAreReady = false
        let scene = LyricsStageScene(lyrics: lyrics, groupSpacing: groupSpacing, backgroundSpacing: 6 * lyricScale)
        scene.translationViewport = translationViewport
        scene.viewportSnapshot = viewportSnapshot
        scene.playbackID = player?.playbackID
        scene.selectionIsStale = self.scene?.selectionIsStale ?? followingIsPaused
        scene.isOutOfSight = followingIsPaused
        self.scene = scene
        updateCredits()
        let position = clockSource.clock.position(at: LyricsFrameTime.hostTime)
        scene.selectionPosition = scene.presentation.selectionPosition(at: position)
        scene.updateRowStates()
        updateViewport(viewportSize)
        updateAppearance(immediate: true)
        follow(motion: .immediate)
        if following.isBrowsing, let offset = viewportSnapshot?.scrollOffset {
            scene.model.restoreScrollOffset(offset, at: now)
        }
        needsResumeAfterScroll = following.isBrowsing
        scene.updateAccessibility(current: scene.presentation.currentLineIndex(at: scene.selectionPosition))
        announce(scene.presentation.currentLineIndex(at: scene.selectionPosition))
        wake()
    }

    private func mountSymbols() async {
        guard let scene else { return }
        // Out of sight (the cover or Up next is up), a new song's rows wait until its arrival has played; coming into
        // sight before then builds them at once (see the change of `followingIsPaused`).
        if followingIsPaused {
            guard (try? await Task.sleep(for: .milliseconds(400))) != nil, self.scene === scene else { return }
            guard await waitForStillness(of: scene) else { return }
        }
        let center: Int
        let firstRowEnters = scene.entries.indices.contains(firstSymbolsCenter(of: scene))
            && !revealPlan(for: scene.entries[firstSymbolsCenter(of: scene)]).isShown
        if LyricsFirstRows.areSpread, firstRowEnters || loadingIsActive, !followingIsPaused {
            // Hidden until their entrance (another song's lyrics, or the first of an opened player), the first
            // screen's rows can arrive one a frame: nobody sees them come, and the entrance waits for them. Their
            // own plan says so whichever way the entrance began: the same view handed another song's lyrics
            // (`entranceOrder` nil) or a new one, whose first reveal hasn't been prepared yet. Under the loading
            // cue the first row is drawn at the cue's progress and the rest wait for it, so none is seen arriving
            // either. A second run of this task for the same scene goes on from the rows already there.
            #if DEBUG
            if LyricsCostTrace.isOn { print("ROWS first screen one a frame (from \(symbolIndices.count))") }
            #endif
            guard let spreadCenter = await mountFirstSymbolsOneAFrame(of: scene) else { return }
            center = spreadCenter
        } else {
            #if DEBUG
            if LyricsCostTrace.isOn {
                print("ROWS first screen at once (spread \(LyricsFirstRows.areSpread), enters \(firstRowEnters), "
                    + "mounted \(symbolIndices.count), out of sight \(followingIsPaused), loading \(loadingIsActive), "
                    + "order \(entranceOrder.map { "\($0.count)" } ?? "nil"), started \(entranceHasStarted), "
                    + "previous \(previousReveal != nil), another \(entersForAnotherSong), entersSong \(entersSong), "
                    + "animates \(rowsReveal.animates), shown \(rowsReveal.isShown))")
            }
            #endif
            center = mountFirstSymbols(of: scene)
        }
        guard await LyricsReveal.waitForLayout(), !Task.isCancelled, self.scene === scene else { return }
        firstSymbolsAreReady = true
        // The first screen reaches the display before preparing distant text on a long song, nearest rows first and a
        // few per frame: batches of 20 cost 22–32 ms each on the phone and hitched the first line (up to 227 ms).
        // Six every 34 ms: each batch's hosted rows are laid out together when the frame commits, and in the simulator
        // that is a late frame of 60–120 ms per batch, eight in a row after every skip (2026-11-19). Two every 16 ms
        // halved each late frame (median 55 against 103 ms) and left their sum where it was (7.3 against 6.8 s over
        // ten skips), so the cost is each row's own and the batches stay as they were until the phone says otherwise
        // (`LyricsRowBatches`).
        let mounted = Set(symbolIndices)
        let remaining = scene.entries.indices.filter { !mounted.contains($0) }.sorted { abs($0 - center) < abs($1 - center) }
        let size = LyricsRowBatches.size
        for first in stride(from: 0, to: remaining.count, by: size) {
            guard !Task.isCancelled, self.scene === scene, await waitForStillness(of: scene) else { return }
            let batch = remaining[first..<min(remaining.count, first + size)]
            symbolIndices.append(contentsOf: batch)
            for index in batch { scene.mount(index..<index + 1) }
            do { try await Task.sleep(for: .milliseconds(LyricsRowBatches.pause)) } catch { return }
        }
        wake()
    }

    /// Out of sight, rows are built only while Now Playing is left alone (`NowPlayingStillness`): a batch costs the
    /// phone 14–42 ms, and under a switch between the cover and Up next that is a visible stutter for rows nobody
    /// can see (pressing Up next again and again lagged for about two seconds). Coming into sight
    /// ends the wait at once. False when the rows are no longer wanted.
    private func waitForStillness(of scene: LyricsStageScene) async -> Bool {
        guard let stillness else { return true }
        while scene.isOutOfSight, !stillness.isStill() {
            guard (try? await Task.sleep(for: .milliseconds(80))) != nil else { return false }
        }
        return !Task.isCancelled && self.scene === scene
    }

    /// Builds the rows a screen shows at first, around the returned row: two before the current line and six from it.
    /// Every row is a hosted view that is laid out when the surface first measures it, so the first batch is what one
    /// main-thread turn pays for; the rest follow in `mountSymbols`'s batches (`LyricsRowBatches`). It was 32 rows, then
    /// 16 (2026-11-18), neither of which the phone's skips showed a gain from; the lower rows arrive a frame or two later.
    @discardableResult
    private func mountFirstSymbols(of scene: LyricsStageScene) -> Int {
        let center = firstSymbolsCenter(of: scene)
        guard symbolIndices.isEmpty else { return center }
        let initial = LyricsFirstRows.range(around: center, count: scene.entries.count)
        symbolIndices = Array(initial)
        scene.mount(initial)
        return center
    }

    /// `mountFirstSymbols` spread over display frames, one row each, nearest the current line first
    /// (`LyricsFirstRows`). Nil when the rows are no longer wanted.
    private func mountFirstSymbolsOneAFrame(of scene: LyricsStageScene) async -> Int? {
        let center = firstSymbolsCenter(of: scene)
        let initial = LyricsFirstRows.range(around: center, count: scene.entries.count)
        for index in LyricsFirstRows.order(of: initial, around: center) where !symbolIndices.contains(index) {
            guard !Task.isCancelled, self.scene === scene else { return nil }
            symbolIndices.append(index)
            scene.mount(index..<index + 1)
            guard await LyricsReveal.waitForLayout(frames: 1), self.scene === scene else { return nil }
        }
        return center
    }

    private func firstSymbolsCenter(of scene: LyricsStageScene) -> Int {
        following.isBrowsing ? scene.firstVisibleRow : (scene.currentRow ?? 0)
    }

    /// Until the first screen's rows are built and laid out (`mountSymbols`), with a limit, so an entrance picks the
    /// rows it lets in by where they really are. False when the entrance is no longer wanted.
    private func waitForFirstSymbols() async -> Bool {
        let deadline = ContinuousClock.now + LyricsFirstRows.longestWait
        while !firstSymbolsAreReady, !followingIsPaused, ContinuousClock.now < deadline {
            guard await LyricsReveal.waitForLayout(frames: 1), !Task.isCancelled else { return false }
        }
        return !Task.isCancelled
    }

    private func updateCredits() {
        guard let scene else { return }
        let credits = LyricsCredits(writtenBy: writtenBy, sourceName: lyrics.sourceName, timing: lyrics.timing, color: .white)
        scene.creditsLabel = [credits.writerCredit, credits.sourceCredit].compactMap { $0 }.joined(separator: ", ")
        scene.accessibilityRevision += 1
        scene.updateAccessibility(current: scene.presentation.currentLineIndex(at: scene.selectionPosition))
    }

    private func updateViewport(_ size: CGSize, animated: Bool = false) {
        guard let scene, size.width > 0, size.height > 0 else { return }
        let visibleFraction = (startsLyricsAtTop || isPhoneLandscape)
            ? min(1, max(44, size.height - controlsOverlayHeight) / size.height) : 1
        let readingHeight = isPhoneLandscape ? max(44, size.height - controlsOverlayHeight) : size.height
        scene.updateViewport(
            size: size, leading: leadingPadding, trailing: trailingPadding,
            top: startsLyricsAtTop ? 12 : readingHeight * 0.33,
            bottom: size.height * 0.65, readingFraction: (startsLyricsAtTop ? 0.30 : 0.33) * visibleFraction,
            accessibilityTopInset: dynamicTypeSize.isAccessibilitySize ? 56 : nil,
            controlsHeight: controlsOverlayHeight, startsAtTop: startsLyricsAtTop, at: now
        )
        scene.updateSpacing(groupSpacing: groupSpacing, backgroundSpacing: 6 * lyricScale)
        scene.invalidateMeasurements()
        scene.model.finishMeasurements(at: now, animated: animated && !reduceMotion)
        if !following.isBrowsing { follow(motion: animated && !reduceMotion ? .follow : .immediate) }
        wake()
    }

    private func select(_ selection: LyricsLineSelection, after old: LyricsLineSelection?, at value: TimeInterval, clock: LyricsClock) {
        guard let scene else { return }
        let resets = old?.timelineID != selection.timelineID
        let targetID = scene.presentation.scrollID(at: value)
        let previousID = scene.presentation.scrollID(at: scene.selectionPosition)
        let startsScrub = selection.scrub.isPreviewing && old?.scrub.id != selection.scrub.id
        let finishesScrub = selection.scrub.lands(after: old?.scrub)
        let landsScrub = finishesScrub && targetID == previousID
        let cancelsScrub = old?.scrub.isPreviewing == true && selection.scrub.phase == .inactive
        let keepsScrubScroll = landsScrub || (old?.scrub.isPreviewing == true && selection.scrub.isPreviewing && targetID == previousID)
        if startsScrub {
            resumeTask?.cancel()
            skimTask?.cancel()
            skim = nil
            let wasBrowsing = following.isBrowsing
            following.followPlayback()
            if wasBrowsing { onBrowsingChange(false) }
        }
        let landsTap = resets && scene.tapTarget != nil && scene.tapTarget == targetID
        if resets {
            scene.tapTarget = nil
            following.resetAnnouncements()
        }
        let hostTime = now
        let response = LyricsLineTransition.springResponse(after: scene.lastLineChangeTime.map { hostTime - $0 })
        if old?.currentIndex != selection.currentIndex, !landsTap, !landsScrub {
            #if DEBUG
            if let index = selection.currentIndex { DebugHitchProbe.mark("line \(index)") }
            #endif
            scene.lastLineChangeTime = hostTime
        }
        let catchesUp = scene.selectionIsStale
        scene.selectionIsStale = false
        let resetsFollowing = resets && !finishesScrub
        let followsScrub = selection.scrub.isPreviewing || finishesScrub
        // A drag on the slider passes many lines a second; a wave for each one piled up and threw the lyrics all over
        // the place. While previewing they just follow; letting go lands normally.
        let ripples = !catchesUp && !resetsFollowing && !cancelsScrub && !landsScrub && !reduceMotion
            && !selection.scrub.isPreviewing
            && !following.isBrowsing && !userIsScrolling && (clock.anchor.rate > 0 || followsScrub)
            && (value > scene.selectionPosition || followsScrub) && targetID != previousID && debugAllowsRipple
        let glides = !catchesUp && !finishesScrub && !landsTap && !reduceMotion
            && (cancelsScrub || (resets && old != nil))
        let motion: LyricsStageModel.Motion
        if catchesUp || reduceMotion || (resetsFollowing && !glides) { motion = .immediate }
        else if glides { motion = .jump }
        else if ripples {
            motion = .wave(currentRow: scene.row(at: value) ?? 0, firstVisibleRow: scene.firstVisibleRow, response: response)
        } else { motion = .follow }
        #if DEBUG
        if LyricsDebug.tracesSelection {
            print("LYRSEL \(Int(hostTime * 1000) % 100_000) ms value \(String(format: "%.2f", value)) was \(String(format: "%.2f", scene.selectionPosition)) line \(selection.currentIndex.map(String.init) ?? "-") resets \(resets) landsTap \(landsTap) glides \(glides) ripples \(ripples) motion \(motion) rate \(clock.anchor.rate)")
        }
        #endif
        scene.selectionPosition = value
        withAnimation(catchesUp || reduceMotion ? nil : lineAnimation) { scene.updateRowStates() }
        scene.currentRow = scene.row(at: value)
        scene.currentScrollID = scene.presentation.followID(at: value)
        updateAppearance(immediate: catchesUp)
        if !following.isBrowsing, !landsTap, !keepsScrubScroll,
           catchesUp || startsScrub || cancelsScrub || resets || targetID != previousID {
            follow(motion: motion)
        }
        if resets { scene.lastLineChangeTime = nil }
        scene.updateAccessibility(current: selection.currentIndex)
        wake()
        announce(selection.currentIndex)
    }

    private func updateAppearance(immediate: Bool = false) {
        guard let scene else { return }
        let current = scene.presentation.currentLineIndex(at: scene.selectionPosition)
        let reference = current ?? scene.presentation.firstUpcomingLead(at: scene.selectionPosition)
        let hostTime = now
        for entry in scene.entries {
            guard let row = entry.row else { continue }
            let active = entry.state.isActive
            var target = LyricsStageModel.targets(
                distance: reference.flatMap { index in entry.group.flatMap { scene.presentation.distance(from: $0, to: index) } },
                isActive: active, isBackground: row.line.part == .background,
                isBrowsing: following.isBrowsing, reduceMotion: reduceMotion,
                increasedContrast: colorSchemeContrast == .increased, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                style: LyricsStyle.current
            )
            #if DEBUG
            if !LyricsDebug.blursLines { target.blur = 0 }
            #endif
            scene.model.setAppearance(
                target, for: entry.order, at: hostTime,
                style: LyricsStyle.current, isActive: active, reduceMotion: reduceMotion, immediate: immediate
            )
        }
    }

    private var debugAllowsRipple: Bool {
        #if DEBUG
        LyricsDebug.ripples
        #else
        true
        #endif
    }

    private func follow(motion: LyricsStageModel.Motion) {
        #if DEBUG
        guard LyricsDebug.scrolls else { return }
        #endif
        guard let scene, let id = scene.presentation.followID(at: scene.selectionPosition), let range = scene.ranges[id] else { return }
        scene.currentRow = scene.row(at: scene.selectionPosition)
        scene.currentScrollID = id
        scene.model.follow(firstRow: range.lowerBound, lastRow: range.upperBound - 1, at: now, motion: motion)
    }

    private func beginPan(_ direction: LyricsControlsPolicy.ScrollDirection) {
        onScroll(direction)
        resumeTask?.cancel()
        userIsScrolling = true
        needsResumeAfterScroll = true
        beginBrowsing()
        scene?.model.beginPan(at: now)
        wake()
    }

    private func endPan() {
        userIsScrolling = false
        needsResumeAfterScroll = true
        wake()
    }

    private func beginBrowsing() {
        let wasBrowsing = following.isBrowsing
        following.beginBrowsing()
        if !wasBrowsing { onBrowsingChange(true) }
        viewportSnapshot?.following = following.snapshot
        updateAppearance()
    }

    private func tap(_ point: CGPoint) {
        guard let scene, let index = scene.model.hitTest(point), let row = scene.entries[index].row, let start = row.line.start else {
            onEmptySpaceTap()
            return
        }
        let entry = scene.entries[index]
        let local = entry.wordGeometry.textPoint(point, rowFrame: scene.model.frame(at: index))
        // The line being sung, or failing one the position itself, says which lines are already sung.
        let playing = scene.presentation.currentLineIndex(at: scene.selectionPosition)
            .flatMap { lyrics.lines.indices.contains($0) ? lyrics.lines[$0].start : nil } ?? scene.selectionPosition
        let wordStart = lyrics.timing == .word
            ? LyricsWordHit.seekTime(at: local, frames: entry.wordFrames.frames, lineStart: start, playingLineStart: playing)
            : start
        seek(to: wordStart, lineStart: start, skims: lyrics.timing == .word && wordStart != start)
    }

    private func seek(to time: TimeInterval, lineStart: TimeInterval?, skims: Bool) {
        if skims {
            skimTask?.cancel()
            let drawn = clockSource.clock.position(at: LyricsFrameTime.hostTime)
            skim = reduceMotion ? nil : LyricsSkim(from: max(drawn, lineStart ?? drawn), to: time, at: LyricsFrameTime.hostTime)
            if let duration = skim?.duration {
                skimTask = Task { @MainActor in
                    do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                    skim = nil
                }
            }
        } else if lyrics.timing == .word {
            skimTask?.cancel()
            skim = nil
        }
        resumeFollowing(at: time, explicitly: true)
        Task { @MainActor in onSeek(time) }
    }

    private func activateLine(_ index: Int) -> Bool {
        guard let scene, scene.entries.indices.contains(index), let start = scene.entries[index].row?.line.start else { return false }
        seek(to: start, lineStart: start, skims: false)
        return true
    }

    private func resumeFollowing(at time: TimeInterval? = nil, explicitly: Bool) {
        guard let scene else { return }
        resumeTask?.cancel()
        needsResumeAfterScroll = false
        let wasBrowsing = following.isBrowsing
        if explicitly { following.followPlayback() }
        else if !following.resumeAutomatically(accessibilityInteractionIsActive: accessibilityInteractionIsActive) { return }
        if wasBrowsing { onBrowsingChange(false) }
        let position = time ?? clockSource.clock.position(at: LyricsFrameTime.hostTime)
        #if DEBUG
        if LyricsDebug.tracesSelection {
            print("LYRTAP \(Int(now * 1000) % 100_000) ms to \(time.map { String(format: "%.2f", $0) } ?? "playback") from \(String(format: "%.2f", scene.selectionPosition)) clock \(String(format: "%.2f", clockSource.clock.position(at: LyricsFrameTime.hostTime)))")
        }
        #endif
        let animation = time != nil ? (reduceMotion ? LyricsLineTransition.fade : LyricsLineTransition.jump)
            : (reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel)
        scene.selectionPosition = scene.presentation.selectionPosition(at: position)
        withAnimation(animation) { scene.updateRowStates() }
        if time != nil { scene.tapTarget = scene.presentation.scrollID(at: scene.selectionPosition) }
        updateAppearance()
        follow(motion: reduceMotion ? .immediate : time != nil ? .jump : .follow)
        viewportSnapshot?.following = following.snapshot
        scene.updateAccessibility(current: scene.presentation.currentLineIndex(at: scene.selectionPosition))
        wake()
        if explicitly { announce(scene.presentation.currentLineIndex(at: scene.selectionPosition)) }
    }

    private func wake() {
        guard isVisible, let scene else { return }
        if following.isBrowsing { following.updateCurrentLineSymbol(scene.currentLineSymbol) }
        if !motionIsRunning { motionIsRunning = true }
        guard scene.settleTask == nil || scene.settleTask?.isCancelled == true else { return }
        scene.settleTask = Task { @MainActor in
            // A cancelled task may already have a replacement after a quick reappearance.
            defer { if !Task.isCancelled { scene.settleTask = nil } }
            // Reading settled state off the draw path avoids an observable write in a Canvas callback.
            repeat {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                if needsResumeAfterScroll, !userIsScrolling, !scene.model.isDecelerating {
                    needsResumeAfterScroll = false
                    if following.isBrowsing { scheduleResume(since: scene.model.scrollingIdleSince ?? now) }
                }
            } while clockSource.clock.anchor.rate != 0 || scene.model.isMoving || userIsScrolling
            if following.isBrowsing { following.updateCurrentLineSymbol(scene.currentLineSymbol) }
            if motionIsRunning { motionIsRunning = false }
        }
    }

    private func scheduleResume(since idleSince: TimeInterval) {
        resumeTask?.cancel()
        guard !accessibilityInteractionIsActive else { return }
        let delay = max(0, 4 - (now - idleSince))
        resumeTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard isVisible, !userIsScrolling, scene?.model.isDecelerating != true else { return }
            resumeFollowing(explicitly: false)
        }
    }

    private func focus(_ index: Int) {
        guard accessibilityInteractionIsActive, let scene else { return }
        resumeTask?.cancel()
        beginBrowsing()
        let frame = scene.model.frame(at: index)
        let visibleHeight = max(44, viewportSize.height - controlsOverlayHeight)
        let delta = frame.minY < 56 ? 56 - frame.minY : frame.maxY > visibleHeight ? visibleHeight - frame.maxY : 0
        if delta != 0 {
            scene.model.beginPan(at: now)
            scene.model.pan(translation: delta, at: now)
            scene.model.endPan(velocity: 0, at: now)
        }
        wake()
    }

    private func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard direction == .up || direction == .down, let scene else { return false }
        beginBrowsing()
        scene.model.beginPan(at: now)
        scene.model.pan(translation: max(44, viewportSize.height - controlsOverlayHeight) * (direction == .up ? 0.8 : -0.8), at: now)
        scene.model.endPan(velocity: 0, at: now)
        needsResumeAfterScroll = true
        wake()
        return true
    }

    private func announce(_ index: Int?) {
        guard !announcementsAreSuppressed, let index, let scene, lyrics.lines.indices.contains(index),
              following.shouldAnnounce(index, voiceOverIsRunning: voiceOverIsRunning, isVisible: !followingIsPaused) else { return }
        let line = lyrics.lines[index]
        let original = LyricsRow.singerLabel(for: line.singer).map { "\($0), \(line.text)" } ?? line.text
        let label = scene.presentation.translations[index].map { String(localized: "\(original), translation: \($0)") } ?? original
        UIAccessibility.post(notification: .announcement, argument: label)
    }

    private func appear() {
        presentedPlaybackID = player?.playbackID
        if let viewportSnapshot {
            if viewportSnapshot.playbackID == presentedPlaybackID { following.restore(viewportSnapshot.following) }
            else { viewportSnapshot.reset(for: presentedPlaybackID) }
        }
        isVisible = true
        switchControlIsRunning = UIAccessibility.isSwitchControlRunning
        onBrowsingChange(following.isBrowsing)
        wake()
        #if DEBUG
        if LyricsDebug.startsBrowsing {
            Task { @MainActor in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard isVisible else { return }
                beginBrowsing()
                wake()
            }
        }
        #endif
    }

    private func disappear() {
        if viewportSnapshot?.playbackID == presentedPlaybackID { viewportSnapshot?.following = following.snapshot }
        isVisible = false
        scene?.model.stop(at: now)
        resetTranslationTransition()
        resumeTask?.cancel()
        scene?.settleTask?.cancel()
        skimTask?.cancel()
        onBrowsingChange(false)
    }
}

private extension LyricsStage {
    /// Lyrics of another song than the one whose lyrics last came on screen here: going to the next song or back
    /// to the one before, with its lyrics ready at once, showed them without their entrance.
    /// Only once some song's lyrics have been on screen here: the first lyrics of an opened player come in with
    /// the player or its pane, as before.
    var entersForAnotherSong: Bool {
        guard let viewportSnapshot, let playback = player?.playbackID,
              let entered = viewportSnapshot.enteredPlaybackID else { return false }
        return entered != playback
    }

    func prepareReveal() async {
        let isFirstReveal = previousReveal == nil
        // Mounted already shown, the rows were there before: unless they are to enter on mounting, or are
        // another song's.
        let entersAnotherSong = isFirstReveal && rowsReveal.isShown && entersForAnotherSong && !loadingIsActive
        let wasShown = previousReveal?.isShown ?? (rowsReveal.isShown && !rowsReveal.animatesOnMount && !entersAnotherSong)
        previousReveal = rowsReveal
        // What the pane does next is the pane's: a song's own entrance is over or beginning now.
        entersSong = entersAnotherSong
        guard rowsReveal.isShown else {
            entranceOrder = nil
            entranceHasStarted = false
            return
        }
        guard rowsReveal.animates || entersAnotherSong else {
            entranceOrder = [:]
            entranceHasStarted = true
            viewportSnapshot?.enteredPlaybackID = player?.playbackID
            return
        }
        guard !wasShown else {
            viewportSnapshot?.enteredPlaybackID = player?.playbackID
            return
        }
        await playEntrance(waitsForFirstLayout: isFirstReveal)
    }

    /// The rows on screen enter in reading order: hidden without animation, laid out, then let in one after
    /// another.
    func playEntrance(waitsForFirstLayout: Bool) async {
        viewportSnapshot?.enteredPlaybackID = player?.playbackID
        var transaction = Transaction()
        transaction.disablesAnimations = true
        if waitsForFirstLayout {
            withTransaction(transaction) {
                entranceOrder = nil
                entranceHasStarted = false
            }
            guard await LyricsReveal.waitForLayout(), !Task.isCancelled else { return }
        }
        // The first screen's rows may still be arriving, one a frame (`LyricsFirstRows`): the rows let in are picked
        // by where they really are.
        guard await waitForFirstSymbols() else { return }
        withTransaction(transaction) {
            let visible = scene.map { scene in scene.entries.filter { entry in
                entry.row != nil && (!loadingIsActive || entry.order != 0)
                    && scene.model.frame(at: entry.order).intersects(CGRect(origin: .zero, size: viewportSize))
            } } ?? []
            entranceOrder = Dictionary(uniqueKeysWithValues: visible.enumerated().map { ($0.element.order, $0.offset) })
            entranceHasStarted = false
        }
        guard await LyricsReveal.waitForLayout(), !Task.isCancelled else { return }
        entranceHasStarted = true
    }

    func revealEffect(for entry: LyricsStageEntry) -> LyricsRevealEffect { revealPlan(for: entry).effect }

    /// A row's entrance as data: the Canvas surface turns it into SwiftUI animations, and the layer renderer plays it
    /// on Core Animation, so its rows can be snapshotted (and blurred) before they fade in.
    func revealPlan(for entry: LyricsStageEntry) -> LyricsRevealPlan {
        if entry.order == 0, loadingIsActive {
            return LyricsRevealPlan(isShown: reveal.isShown, opacity: .easeOut(duration: 0.2))
        }
        let fadesOnly = entry.row == nil
        guard rowsReveal.isShown else {
            return LyricsRevealPlan(
                isShown: false, offset: loadingIsActive && !fadesOnly && !reduceMotion ? rowsReveal.rise : 0,
                opacity: .easeOut(duration: 0.2)
            )
        }
        // Another song's lyrics enter by the standard rise, whatever the pane's reveal says about entrances: the
        // pane's is often "none", because the rows came in with the pane.
        let entersNow = entersSong || (previousReveal == nil && entersForAnotherSong && !loadingIsActive)
        guard rowsReveal.animates || entersNow else { return LyricsRevealPlan(isShown: true) }
        let rise = entersNow ? LyricsReveal.shown.rise : rowsReveal.rise
        if previousReveal == nil, rowsReveal.animatesOnMount || entersNow {
            return LyricsRevealPlan(isShown: false, offset: fadesOnly || reduceMotion ? 0 : rise)
        }
        let order = entranceOrder?[entry.order]
        let participates = fadesOnly || order != nil
        let isShown = entranceOrder != nil && (!participates || entranceHasStarted)
        let staggerOrder = fadesOnly ? max(0, (entranceOrder?.count ?? 0) - 1) : (order ?? 0)
        let delay = reduceMotion ? 0 : (entersNow ? 0 : rowsReveal.delay) + Double(staggerOrder) * 0.05
        return LyricsRevealPlan(
            isShown: isShown, offset: !isShown && !fadesOnly && !reduceMotion ? rise : 0,
            opacity: participates ? .easeOut(duration: reduceMotion ? 0.2 : 0.38, delay: delay) : nil,
            movement: entranceHasStarted && !fadesOnly && !reduceMotion ? .entrance(delay: delay) : nil
        )
    }

    var fakeTranslationsAreRequested: Bool {
        #if DEBUG
        usesFakeTranslations || ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFakeTranslations")
        #else
        false
        #endif
    }

    func toggleTranslations() {
        translationToggleFeedback += 1
        showsTranslations.toggle()
        translationPhase = showsTranslations ? .translating : .idle
        if !showsTranslations { updateTranslations([:]) }
    }

    func updateTranslationPhase(_ phase: LyricsTranslationPhase) {
        guard showsTranslations || phase == .idle else { return }
        translationPhase = phase
        if phase == .failed {
            showsTranslations = false
            translationFailureFeedback += 1
            updateTranslations([:])
        }
    }

    func updateTranslations(_ translations: [Int: String]) {
        let translations = showsTranslations ? translations : [:]
        guard let scene, scene.presentation.lyrics == lyrics else { return }
        translationViewport.requestedTranslations = translations
        guard translationViewport.transitionTask == nil, scene.presentation.translations != translations else { return }
        let revision = translationViewport.revision
        translationViewport.transitionTask = Task { @MainActor in await transitionTranslations(revision: revision) }
    }

    func transitionTranslations(revision: UUID) async {
        defer {
            if translationViewport.revision == revision {
                translationViewport.transitionTask = nil
                translationViewport.anchor = nil
            }
        }
        while !Task.isCancelled, translationViewport.revision == revision, let scene, scene.presentation.lyrics == lyrics {
            guard scene.presentation.translations != translationViewport.requestedTranslations else { return }
            await setTranslationsShown(false, in: scene)
            guard !Task.isCancelled, translationViewport.revision == revision else { return }
            let translations = translationViewport.requestedTranslations
            if !following.isBrowsing, !userIsScrolling,
               let id = translationViewport.currentFrame.id, let bounds = translationViewport.currentFrame.bounds {
                translationViewport.anchor = .init(id: id, frame: bounds, lineIndex: translationViewport.currentFrame.lineIndex)
            }
            // Heights change only after the old text disappears. The model keeps the selected group anchored.
            scene.presentation.translations = translations
            scene.accessibilityRevision += 1
            scene.measurementsAnimate = !reduceMotion
            scene.invalidateMeasurements()
            translationRevision += 1
            scene.updateAccessibility(current: scene.presentation.currentLineIndex(at: scene.selectionPosition))
            wake()
            guard await LyricsReveal.waitForLayout(), !Task.isCancelled, translationViewport.revision == revision else { return }
            // Measured once more now that every row has laid out its new text, in case a row's size arrived late.
            scene.measurementsAnimate = !reduceMotion
            scene.invalidateMeasurements()
            wake()
            guard await LyricsReveal.waitForLayout(), !Task.isCancelled, translationViewport.revision == revision else { return }
            translationViewport.anchor = nil
            guard translations == translationViewport.requestedTranslations else { continue }
            await setTranslationsShown(!translations.isEmpty, in: scene)
        }
    }

    /// Brings the translations in, or fades them out and returns once they are gone. The layer renderer plays this
    /// on the translations' own layers; the canvas fades them inside its rows.
    func setTranslationsShown(_ shown: Bool, in scene: LyricsStageScene) async {
        guard LyricsStageDebug.usesLayers else {
            await LyricsTranslationViewport.animate(LyricsLineTransition.fade) { translationsAreShown = shown }
            return
        }
        if shown {
            // The wave starts at the line being sung, or at the top of the screen while browsing elsewhere.
            let origin = following.isBrowsing ? scene.firstVisibleRow : (scene.currentRow ?? scene.firstVisibleRow)
            scene.translationWave.show(from: origin, at: now, reduceMotion: reduceMotion)
            wake()
        } else {
            let leaving = scene.translationWave.hide(at: now)
            guard leaving > 0 else { return }
            wake()
            try? await Task.sleep(for: .seconds(leaving))
        }
    }

    func resetTranslationTransition() {
        translationViewport.transitionTask?.cancel()
        translationViewport.anchorMovement?.cancel()
        translationViewport.revision = UUID()
        translationViewport.transitionTask = nil
        translationViewport.anchorMovement = nil
        translationViewport.requestedTranslations = [:]
        translationViewport.anchor = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        scene?.translationWave.reset()
        withTransaction(transaction) {
            translationsAreShown = false
            scene?.presentation.translations = [:]
            translationRevision += 1
        }
    }

    #if DEBUG
    /// `-SongbirdDebugTranslateToggle`: presses the translate button every 3 s, to record translations arriving
    /// and leaving on the simulator.
    func debugTranslateToggle() async {
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugTranslateToggle") else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            if isVisible { toggleTranslations() }
        }
    }

    func debugLyricJumps() async {
        let arguments = ProcessInfo.processInfo.arguments
        let nextOnly = arguments.contains("-SongbirdDebugLyricJumpsNext")
        let alternates = arguments.contains("-SongbirdDebugLyricJumpsAlternate")
        guard nextOnly || alternates || arguments.contains("-SongbirdDebugLyricJumps") else { return }
        let leads = lyrics.lines.indices.filter { lyrics.lines[$0].part == .lead && lyrics.lines[$0].start != nil }
        guard leads.count > 6 else { return }
        var forward = true
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(alternates ? 1_200 : 2_500)) } catch { return }
            guard isVisible else { continue }
            let current = scene.flatMap { $0.presentation.currentLineIndex(at: $0.selectionPosition) } ?? leads[0]
            let position = leads.firstIndex { $0 >= current } ?? 0
            let step = nextOnly ? 1 : alternates ? (forward ? 1 : -1) : (forward ? 3 : -3)
            let index = leads[min(leads.count - 1, max(0, position + step))]
            guard let time = lyrics.lines[index].start else { continue }
            let playing = clockSource.clock.anchor.rate != 0
            DebugHitchProbe.mark((step > 0 ? "line forward" : "line back") + (playing ? "" : " paused"))
            resumeFollowing(at: time, explicitly: true)
            Task { @MainActor in
                let started = ContinuousClock.now
                onSeek(time)
                let held = started.duration(to: .now) / .milliseconds(1)
                print("SEEK \(Int(held.rounded())) ms \(playing ? "playing" : "paused")")
                DebugHitchProbe.note("seek returned after \(Int(held.rounded())) ms")
            }
            forward.toggle()
        }
    }
    #endif
}

struct LyricsStageEntry {
    enum Kind {
        case lyric(LyricsRow)
        case interlude(LyricInterlude)
        case credits
    }

    let order: Int
    let kind: Kind
    let group: LyricsGroup?
    let spacingAfter: CGFloat
    let wordFrames: LyricsWordFrameStore
    let wordGeometry: LyricsStageWordGeometry
    let state: LyricsStageRowState

    @MainActor init(order: Int, kind: Kind, group: LyricsGroup?, spacingAfter: CGFloat) {
        self.order = order
        self.kind = kind
        self.group = group
        self.spacingAfter = spacingAfter
        wordFrames = LyricsWordFrameStore()
        wordGeometry = LyricsStageWordGeometry()
        if case .lyric(let row) = kind {
            state = LyricsStageRowState(
                index: row.index, groupID: group?.id, isBackground: row.line.part == .background, start: row.line.start
            )
        } else {
            state = LyricsStageRowState()
        }
    }

    var row: LyricsRow? {
        if case .lyric(let row) = kind { row } else { nil }
    }
    var isTrailing: Bool { group?.isTrailing ?? false }
    var showsSinger: Bool { group?.lead.index == row?.index && group?.showsSinger == true }
    var isInterlude: Bool {
        if case .interlude = kind { true } else { false }
    }
}

/// All mutable drawing state stays on the main actor; Canvas uses its synchronous renderer.
@MainActor
final class LyricsStageScene {
    let id = UUID()
    let model = LyricsStageModel()
    /// Frames for the current line's word sweep from the layered surface's display link.
    let frameDriver = LyricsFrameDriver()
    var presentation: LyricsPresentation
    let entries: [LyricsStageEntry]
    let ranges: [LyricsScrollID: Range<Int>]
    let lyricRows: [Int: Int]
    var currentRow: Int?
    var currentScrollID: LyricsScrollID?
    var selectionPosition: TimeInterval = 0
    var selectionIsStale = false
    /// The cover or Up next is up instead; kept here so the row-building task reads it as it is now.
    var isOutOfSight = false
    var lastLineChangeTime: TimeInterval?
    var tapTarget: LyricsScrollID?
    var settleTask: Task<Void, Never>?
    var creditsLabel = ""
    /// Each mounted row's entrance, which the layer renderer plays.
    var revealPlans: [Int: LyricsRevealPlan] = [:]
    var accessibilityRevision = 0
    var needsMeasurement: [Bool]
    private var mounted: [Bool]
    var measurementsAnimate = false
    var translationViewport: LyricsTranslationViewport?
    /// The translations' arrival and leaving, which the layer renderer plays on their own layers.
    var translationWave = LyricsTranslationWave()
    var viewportSnapshot: LyricsViewportSnapshot?
    var playbackID: UUID?
    weak var interactionView: LyricsStageInteractionView?
    private(set) var viewport = CGSize.zero
    private(set) var controlsHeight: CGFloat = 0
    private(set) var startsAtTop = false
    private var maskPath = Path()
    private var topPath = Path()
    private var bottomPath = Path()
    private var topShading = GraphicsContext.Shading.color(.clear)
    private var bottomShading = GraphicsContext.Shading.color(.clear)

    init(lyrics: Lyrics, groupSpacing: CGFloat, backgroundSpacing: CGFloat) {
        let presentation = LyricsPresentation(lyrics: lyrics)
        self.presentation = presentation
        var entries: [LyricsStageEntry] = []
        var ranges: [LyricsScrollID: Range<Int>] = [:]
        var lyricRows: [Int: Int] = [:]
        for entry in presentation.entries {
            let first = entries.count
            switch entry {
            case .group(let group):
                let rows = [group.lead] + group.backgrounds
                for (offset, row) in rows.enumerated() {
                    lyricRows[row.index] = entries.count
                    entries.append(.init(
                        order: entries.count, kind: .lyric(row), group: group,
                        spacingAfter: offset == rows.count - 1 ? groupSpacing : backgroundSpacing
                    ))
                }
            case .interlude(let interlude):
                entries.append(.init(order: entries.count, kind: .interlude(interlude), group: nil, spacingAfter: groupSpacing))
            }
            ranges[entry.id] = first..<entries.count
        }
        if let last = entries.popLast() {
            entries.append(.init(order: last.order, kind: last.kind, group: last.group, spacingAfter: 26))
        }
        entries.append(.init(order: entries.count, kind: .credits, group: nil, spacingAfter: 0))
        self.entries = entries
        self.ranges = ranges
        self.lyricRows = lyricRows
        needsMeasurement = Array(repeating: false, count: entries.count)
        mounted = Array(repeating: false, count: entries.count)
        model.configure(rows: entries.map { .init(spacingAfter: $0.spacingAfter) })
        for entry in entries {
            model.setHeight(entry.row?.line.part == .background ? 24 : 44, at: entry.order)
        }
    }

    var firstVisibleRow: Int {
        for entry in entries where model.frame(at: entry.order).maxY > 0 { return entry.order }
        return max(0, entries.count - 1)
    }

    var currentLineSymbol: String {
        guard let currentRow else { return "arrow.down.to.line" }
        let frame = model.frame(at: currentRow)
        let height = max(0, viewport.height - controlsHeight)
        if frame.minY < 0 { return "arrow.up.to.line" }
        if frame.maxY > height { return "arrow.down.to.line" }
        return frame.midY < height * 0.5 ? "arrow.up.to.line" : "arrow.down.to.line"
    }

    func row(at position: TimeInterval) -> Int? {
        if let index = presentation.currentLineIndex(at: position), let row = lyricRows[index] { return row }
        return presentation.followID(at: position).flatMap { ranges[$0]?.lowerBound }
    }

    func updateRowStates() {
        let current = presentation.currentLineIndex(at: selectionPosition)
        let currentGroupID = current.flatMap { presentation.groupID(for: $0) }
        let upcoming = presentation.firstUpcomingLead(at: selectionPosition)
        let intro = current == nil && presentation.interlude(at: selectionPosition) == nil
            && upcoming == presentation.groups.first?.id ? upcoming : nil
        for entry in entries {
            let wasActive = entry.state.isActive
            entry.state.update(
                current: current, currentGroupID: currentGroupID, intro: intro,
                position: selectionPosition, timeline: presentation.timeline
            )
            if wasActive != entry.state.isActive { needsMeasurement[entry.order] = true }
        }
    }

    func mount(_ range: Range<Int>) {
        for index in range where mounted.indices.contains(index) {
            mounted[index] = true
            needsMeasurement[index] = true
        }
    }

    func invalidateMeasurements() {
        for index in needsMeasurement.indices { needsMeasurement[index] = mounted[index] }
    }

    func updateSpacing(groupSpacing: CGFloat, backgroundSpacing: CGFloat) {
        for entry in entries {
            let spacing: CGFloat
            if entry.order == entries.count - 1 { spacing = 0 }
            else if entry.order == entries.count - 2 { spacing = 26 }
            else if let row = entry.row, let group = entry.group {
                spacing = row.index == (group.backgrounds.last?.index ?? group.lead.index) ? groupSpacing : backgroundSpacing
            } else { spacing = groupSpacing }
            model.setSpacing(spacing, after: entry.order)
        }
    }

    func updateViewport(
        size: CGSize, leading: CGFloat, trailing: CGFloat, top: CGFloat, bottom: CGFloat,
        readingFraction: CGFloat, accessibilityTopInset: CGFloat?, controlsHeight: CGFloat,
        startsAtTop: Bool, at time: TimeInterval
    ) {
        viewport = size
        self.controlsHeight = controlsHeight
        self.startsAtTop = startsAtTop
        model.setViewport(
            size: size, leadingPadding: leading, columnWidth: max(0, size.width - leading - trailing),
            topPadding: top, bottomPadding: bottom, readingFraction: readingFraction,
            accessibilityTopInset: accessibilityTopInset, at: time
        )
        let bottomFadeHeight = max(86, controlsHeight)
        let fadeScale = min(1, size.height / (56 + bottomFadeHeight))
        let topFadeHeight = 56 * fadeScale
        let bottomFade = bottomFadeHeight * fadeScale
        let side = max(LyricsDrawingRoom.leading, LyricsDrawingRoom.trailing)
        let width = size.width + side * 2
        maskPath = Path(CGRect(x: -side, y: 0, width: width, height: size.height))
        topPath = Path(CGRect(x: -side, y: 0, width: width, height: topFadeHeight))
        bottomPath = Path(CGRect(x: -side, y: size.height - bottomFade, width: width, height: bottomFade))
        topShading = .linearGradient(
            Gradient(colors: [.black, .clear]), startPoint: .zero, endPoint: CGPoint(x: 0, y: topFadeHeight)
        )
        bottomShading = .linearGradient(
            Gradient(colors: [.clear, .black]), startPoint: CGPoint(x: 0, y: size.height - bottomFade),
            endPoint: CGPoint(x: 0, y: size.height)
        )
    }

    func draw(in context: inout GraphicsContext, at time: TimeInterval) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        measure(at: time) { index in context.resolveSymbol(id: index)?.size.height }
        model.advance(to: time)
        context.translateBy(x: max(LyricsDrawingRoom.leading, LyricsDrawingRoom.trailing), y: 0)
        #if DEBUG
        let masksEdges = LyricsDebug.masksEdges
        #else
        let masksEdges = true
        #endif
        if masksEdges {
            context.clipToLayer { mask in
                mask.fill(maskPath, with: .color(.black))
                mask.blendMode = .destinationOut
                mask.opacity = startsAtTop ? Double(min(1, max(0, model.scrollOffset / 24))) : 1
                mask.fill(topPath, with: topShading)
                mask.opacity = 1
                mask.fill(bottomPath, with: bottomShading)
            }
        }
        let margin = max(80, LyricsDrawingRoom.top + LyricsDrawingRoom.bottom)
        for index in entries.indices {
            let frame = model.frame(at: index)
            guard frame.maxY > -margin, frame.minY < viewport.height + margin,
                  let symbol = context.resolveSymbol(id: index) else { continue }
            let appearance = model.appearance(at: index)
            let entry = entries[index]
            if entry.showsSinger, entry.row?.singerLabel != nil,
               let singer = context.resolveSymbol(id: LyricsStageSymbolID(order: index, parts: .singer)) {
                draw(singer, in: &context, frame: frame, opacity: 1, blur: appearance.blur)
            }
            draw(symbol, in: &context, frame: frame, opacity: appearance.opacity, blur: appearance.blur)
            if let row = entry.row, presentation.translations[row.index] != nil,
               let translation = context.resolveSymbol(id: LyricsStageSymbolID(order: index, parts: .translation)) {
                draw(translation, in: &context, frame: frame, opacity: appearance.opacity, blur: appearance.blur)
            }
        }
        finishFrame()
    }

    /// Reads the drawn height (drawing room included) of each row waiting to be measured; nil means not drawn yet.
    func measure(at time: TimeInterval, drawnHeight: (Int) -> CGFloat?) {
        var measured = false
        for index in needsMeasurement.indices where needsMeasurement[index] {
            guard let height = drawnHeight(index) else { continue }
            measured = model.setHeight(max(0, height - LyricsDrawingRoom.top - LyricsDrawingRoom.bottom), at: index) || measured
            needsMeasurement[index] = false
        }
        guard measured else { return }
        model.finishMeasurements(at: time, animated: measurementsAnimate)
        if let anchor = translationViewport?.anchor, let currentRow, anchor.id == currentScrollID,
           anchor.lineIndex == entries[currentRow].row?.index {
            model.preserveAnchor(row: currentRow, screenY: anchor.frame.minY, at: time, animated: measurementsAnimate)
            translationViewport?.anchor = nil
        }
        measurementsAnimate = false
    }

    /// Publishes this frame's geometry to accessibility, translations and the viewport snapshot.
    func finishFrame() {
        interactionView?.updateFrames()
        if let currentRow {
            let lineIndex = entries[currentRow].row?.index
            translationViewport?.currentFrame = .init(id: currentScrollID, bounds: model.frame(at: currentRow), lineIndex: lineIndex)
        }
        translationViewport?.scrollOffset = model.scrollOffset
        if viewportSnapshot?.playbackID == playbackID { viewportSnapshot?.scrollOffset = model.scrollOffset }
    }

    /// The drawing (opacity, blur) of one part of a row this frame, matching today's renderer.
    func partAppearance(at index: Int, part: LyricsLineContent.Parts) -> (opacity: Double, blur: CGFloat) {
        let appearance = model.appearance(at: index)
        // An intro's dots move every frame, so a blurred copy of them is always of another moment: blended with the
        // live row it showed two sets of dots at different sizes. They stay sharp instead.
        if entries[index].isInterlude { return (appearance.opacity, 0) }
        if part == .singer { return (1, appearance.blur) }
        // A translation belongs to its line: it dims and blurs with it. Left sharp, the translations of far lines
        // were easier to read than the lyrics above them.
        return (appearance.opacity, appearance.blur)
    }

    /// Whether the row is a line being sung now.
    func isCurrent(at index: Int) -> Bool { entries.indices.contains(index) && entries[index].state.isActive }

    /// The parts drawn separately for a row. A lyric line's text is always a part of its own, so a translation
    /// coming or going never replaces the layer that draws the line, and with it the line's word sweep and blurred
    /// copies (pressing translate made the lines that got a translation stutter; a row went from
    /// one part to two and back, so its layer was made again each time).
    func parts(at index: Int) -> [LyricsLineContent.Parts] {
        let entry = entries[index]
        guard entry.row != nil else { return [.all] }
        let hasSinger = entry.showsSinger && entry.row?.singerLabel != nil
        let hasTranslation = entry.row.flatMap { presentation.translations[$0.index] } != nil
        return [.text] + (hasSinger ? [.singer] : []) + (hasTranslation ? [.translation] : [])
    }

    private func draw(
        _ symbol: GraphicsContext.ResolvedSymbol, in context: inout GraphicsContext,
        frame: CGRect, opacity: Double, blur: CGFloat
    ) {
        context.drawLayer { layer in
            layer.opacity = opacity
            if blur > 0 { layer.addFilter(.blur(radius: blur)) }
            layer.translateBy(x: frame.minX - LyricsDrawingRoom.leading, y: frame.minY - LyricsDrawingRoom.top)
            layer.draw(symbol, at: .zero, anchor: .topLeading)
        }
    }

    func updateAccessibility(current: Int?) {
        interactionView?.updateLabels(current: current)
    }
}

private struct LyricsStageFollowIndicator<Content: View>: View {
    let following: LyricsStageFollowingState
    @ViewBuilder let content: @MainActor (String) -> Content

    var body: some View {
        let _ = DebugBodyCount.tick("LyricsStageFollowIndicator")
        content(following.currentLineSymbol)
    }
}

/// Frame-rate experiments, measured on the phone before either becomes the default.
/// How the rows beyond the first screen are built: `size` rows, then `pause` milliseconds for a frame to pass.
/// `-SongbirdDebugRowBatch 2` (debug builds) builds two every 16 ms instead, to compare on the phone.
enum LyricsRowBatches {
    static let size: Int = {
        #if DEBUG
        let asked = UserDefaults.standard.integer(forKey: "SongbirdDebugRowBatch")
        if asked > 0 { return asked }
        #endif
        return 6
    }()

    static var pause: Int { size > 2 ? 34 : 16 }
}

enum LyricsStageDebug {
    #if DEBUG
    /// `-SongbirdDebugStageAsync`: the canvas rasterizes off the main thread.
    static let rendersAsynchronously = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStageAsync")
    /// `-SongbirdDebugStage120`: holds the display at 120 Hz while the lyrics move.
    static let holds120Hz = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugStage120")
    /// Rows are hosted views moved as layers; `-SongbirdLyricsCanvas` draws them on one canvas instead (60 Hz on the phone).
    static let usesLayers = !ProcessInfo.processInfo.arguments.contains("-SongbirdLyricsCanvas")
    #else
    static let rendersAsynchronously = false
    static let holds120Hz = false
    static let usesLayers = true
    #endif
}

private struct LyricsStageSurface<Symbols: View>: View {
    let scene: LyricsStageScene
    let clockSource: LyricsClockSource
    let paused: Bool
    let motionIsRunning: Bool
    let onTransportChange: @MainActor () -> Void
    let symbols: Symbols

    var body: some View {
        let _ = DebugBodyCount.tick("LyricsStageSurface")
        let clock = clockSource.clock
        let isPaused = paused || (clock.anchor.rate == 0 && !motionIsRunning)
        TimelineView(.animation(paused: isPaused)) { timeline in
            Canvas(rendersAsynchronously: LyricsStageDebug.rendersAsynchronously) { context, _ in
                _ = timeline.date
                scene.draw(in: &context, at: PlaybackTimingAnchor.currentHostTime)
            } symbols: {
                symbols
            }
        }
        .highFrameRate(isActive: !isPaused && LyricsStageDebug.holds120Hz)
        .padding(.horizontal, -max(LyricsDrawingRoom.leading, LyricsDrawingRoom.trailing))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: clock.anchor.rate) { onTransportChange() }
    }
}

/// Only the opening row has an anchor preference; display-frame movement has no layout work.
private struct LyricsStageFirstRowLayout: Layout {
    let frame: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first else { return }
        first.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                    proposal: ProposedViewSize(width: frame.width, height: nil))
    }
}

struct LyricsStageSymbolClock: Equatable, Sendable {
    let fixed: LyricsClock?
    let skim: LyricsSkim?
}

private struct LyricsStageSymbolReveal: Equatable, Sendable {
    let isShown: Bool
    let offset: CGFloat
    let opacity: Animation?
    let movement: Animation?
}

struct LyricsStageSymbolID: Hashable {
    let order: Int
    let parts: LyricsLineContent.Parts
}

private struct LyricsStageSymbol: View, Equatable {
    let generation: UUID
    let order: Int
    let entry: LyricsStageEntry
    let translation: String?
    let translationIsShown: Bool
    let columnWidth: CGFloat
    let rowState: LyricsStageRowState
    let color: Color
    let clockSource: LyricsClockSource
    let clockKey: LyricsStageSymbolClock
    let stageIsVisible: Bool
    let usesWordTiming: Bool
    let isTabletLayout: Bool
    let lyricScale: CGFloat
    let dynamicTypeSize: DynamicTypeSize
    let loadingReveal: LyricsLoadingReveal?
    let revealEffect: LyricsRevealEffect
    let revealKey: LyricsStageSymbolReveal
    let writtenBy: [String]
    let sourceName: String?
    let timing: Lyrics.Timing
    let parts: LyricsLineContent.Parts

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var currentSize: CGFloat = 33
    @ScaledMetric(relativeTo: .largeTitle) private var tabletCurrentSize: CGFloat = 42
    @ScaledMetric(relativeTo: .title) private var lineSize: CGFloat = 30
    @ScaledMetric(relativeTo: .largeTitle) private var tabletLineSize: CGFloat = 34
    @ScaledMetric(relativeTo: .title3) private var backgroundSize: CGFloat = 19
    @ScaledMetric(relativeTo: .title2) private var tabletBackgroundSize: CGFloat = 24
    @ScaledMetric(relativeTo: .caption2) private var singerSize: CGFloat = 10
    @ScaledMetric(relativeTo: .caption2) private var tabletSingerSize: CGFloat = 11
    @ScaledMetric(relativeTo: .largeTitle) private var currentLineHeight: CGFloat = 39
    @ScaledMetric(relativeTo: .largeTitle) private var tabletCurrentLineHeight: CGFloat = 50
    @ScaledMetric(relativeTo: .title3) private var backgroundLineHeight: CGFloat = 24
    @ScaledMetric(relativeTo: .title2) private var tabletBackgroundLineHeight: CGFloat = 30

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generation == rhs.generation && lhs.order == rhs.order && lhs.parts == rhs.parts
            && lhs.translation == rhs.translation && lhs.translationIsShown == rhs.translationIsShown
            && lhs.columnWidth == rhs.columnWidth && lhs.rowState === rhs.rowState
            && lhs.color == rhs.color && lhs.stageIsVisible == rhs.stageIsVisible
            && lhs.usesWordTiming == rhs.usesWordTiming && lhs.isTabletLayout == rhs.isTabletLayout
            && lhs.lyricScale == rhs.lyricScale && lhs.dynamicTypeSize == rhs.dynamicTypeSize
            && lhs.loadingReveal == rhs.loadingReveal && lhs.writtenBy == rhs.writtenBy
            && lhs.sourceName == rhs.sourceName && lhs.timing == rhs.timing
            && lhs.revealKey == rhs.revealKey && lhs.clockKey == rhs.clockKey
    }

    var body: some View {
        let _ = DebugBodyCount.tick("LyricsStageSymbol")
        #if DEBUG
        let _ = LyricsDebug.printsRowChanges ? Self._printChanges() : ()
        #endif
        #if DEBUG
        let _ = DebugBodyCount.isEnabled ? DebugBodyCount.tick("LyricsStageSymbol \(order) parts \(parts.rawValue)") : ()
        #endif
        Group {
            switch entry.kind {
            case .lyric(let row):
                // Reduce Motion's fixed-size cross-fade includes the singer above the text.
                let fadesSinger = parts.contains(.singer) && reduceMotion && row.line.part != .background
                let isActive = (parts.contains(.text) || (fadesSinger && LyricsStyle.current == .soft)) && rowState.isActive
                let isEmphasized = (parts.contains(.text) || fadesSinger) && LyricsStyle.current != .soft && rowState.isEmphasized
                let color = self.color == .white ? self.color : (rowState.isCurrent ? .white : self.color)
                LyricsLineContent(
                    row: row, translation: translation, translationIsShown: translationIsShown,
                    columnWidth: columnWidth, isTrailing: entry.isTrailing, showSinger: entry.showsSinger,
                    isEmphasized: isEmphasized, isActive: isActive, opacity: 1, blurRadius: 0, color: color,
                    clockSource: clockSource, stageIsVisible: stageIsVisible && parts.contains(.text), isTimed: true,
                    usesWordTiming: usesWordTiming, isTabletLayout: isTabletLayout, parts: parts, lyricScale: lyricScale,
                    loadingProgress: loadingReveal?.isComplete == false ? loadingReveal?.firstRowProgress : nil,
                    tracksAppearance: false, wordFrames: entry.wordFrames
                )
                .overlay(alignment: .topLeading) {
                    if parts.contains(.text), usesWordTiming, row.hasTimedWords {
                        wordGeometry(row, isActive: isActive, isEmphasized: isEmphasized)
                    }
                }
            case .interlude(let interlude):
                LyricsInterludeRow(
                    interlude: interlude, clockSource: clockSource, stageIsVisible: stageIsVisible,
                    isTabletLayout: isTabletLayout, loadingHandoff: loadingReveal?.handoff, isVisible: true
                )
                .opacity(Double(loadingReveal?.firstRowProgress ?? 1))
            case .credits:
                LyricsCredits(writtenBy: writtenBy, sourceName: sourceName, timing: timing, color: color)
            }
        }
        .frame(width: columnWidth, alignment: entry.isTrailing ? .trailing : .leading)
        .modifier(revealEffect)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func wordGeometry(_ row: LyricsRow, isActive: Bool, isEmphasized: Bool) -> some View {
        let isBackground = row.line.part == .background
        let fontSize = isTabletLayout ? (isBackground ? tabletBackgroundSize : tabletCurrentSize)
            : (isBackground ? backgroundSize : currentSize) * lyricScale
        let minimumHeight = isTabletLayout ? (isBackground ? tabletBackgroundLineHeight : tabletCurrentLineHeight)
            : (isBackground ? backgroundLineHeight : currentLineHeight) * lyricScale
        let restingScale = LyricsStyle.current == .soft ? LyricsStyle.softInactiveScale
            : isTabletLayout ? tabletLineSize / tabletCurrentSize : lineSize / currentSize
        let textScale = LyricsStyle.current == .soft ? (isActive ? 1 : restingScale)
            : (isBackground || isEmphasized ? 1 : restingScale)
        let hasSinger = entry.showsSinger && row.singerLabel != nil
        return LyricsStageWordOriginLayout(
            geometry: entry.wordGeometry, columnWidth: columnWidth, minimumHeight: minimumHeight,
            textScale: textScale, spacing: 4 * lyricScale, hasSinger: hasSinger, isTrailing: entry.isTrailing
        ) {
            if hasSinger, let singer = row.singerLabel {
                Text(singer.uppercased())
                    .font(.system(size: isTabletLayout ? tabletSingerSize : singerSize * lyricScale, weight: .bold))
                    .tracking(1.2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            row.text
                .font(.system(size: fontSize, weight: isBackground ? .bold : .heavy))
                .kerning(isBackground ? 0 : -0.3)
                .lineSpacing(lyricScale)
                .multilineTextAlignment(entry.isTrailing ? .trailing : .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

final class LyricsStageWordGeometry: Sendable {
    private struct Value: Sendable {
        var origin = CGPoint.zero
        var size = CGSize.zero
        var scale: CGFloat = 1
        var isTrailing = false
    }

    // Layout may measure on a worker thread; this lock protects the text-local hit geometry.
    private let value = OSAllocatedUnfairLock(initialState: Value())

    func update(origin: CGPoint, size: CGSize, scale: CGFloat, isTrailing: Bool) {
        value.withLock { $0 = Value(origin: origin, size: size, scale: scale, isTrailing: isTrailing) }
    }

    func textPoint(_ point: CGPoint, rowFrame: CGRect) -> CGPoint {
        let geometry = value.withLock { $0 }
        let origin = geometry.origin
        let scale = max(0.001, geometry.scale)
        let anchorX = origin.x + (geometry.isTrailing ? geometry.size.width : 0)
        let anchorY = origin.y + geometry.size.height / 2
        return CGPoint(
            x: anchorX + (point.x - rowFrame.minX - anchorX) / scale - origin.x,
            y: anchorY + (point.y - rowFrame.minY - anchorY) / scale - origin.y
        )
    }
}

/// Measures hit geometry only when a symbol is laid out, never as its Canvas position changes.
private struct LyricsStageWordOriginLayout: Layout {
    let geometry: LyricsStageWordGeometry
    let columnWidth: CGFloat
    let minimumHeight: CGFloat
    let textScale: CGFloat
    let spacing: CGFloat
    let hasSinger: Bool
    let isTrailing: Bool

    struct Cache {
        var singer = CGSize.zero
        var text = CGSize.zero
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let wrappingWidth = LyricsLayoutMetrics.wrappingWidth(columnWidth: columnWidth)
        cache.singer = hasSinger ? subviews.first?.sizeThatFits(.init(width: columnWidth, height: nil)) ?? .zero : .zero
        cache.text = subviews.last?.sizeThatFits(.init(width: wrappingWidth, height: nil)) ?? .zero
        return CGSize(width: columnWidth, height: cache.singer.height + (hasSinger ? spacing : 0) + max(minimumHeight, cache.text.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let x = isTrailing ? columnWidth - LyricsLayoutMetrics.wrappingWidth(columnWidth: columnWidth) : 0
        let y = cache.singer.height + (hasSinger ? spacing : 0) + max(0, minimumHeight - cache.text.height) / 2
        let width = LyricsLayoutMetrics.wrappingWidth(columnWidth: columnWidth)
        geometry.update(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: cache.text.height),
                        scale: textScale, isTrailing: isTrailing)
        // The measuring copies are hidden; placement still lets their environment finish updating.
        if hasSinger {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: columnWidth, height: nil))
        }
        subviews.last?.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), anchor: .topLeading,
                             proposal: .init(width: width, height: nil))
    }
}

private struct LyricsStageInteraction: UIViewRepresentable {
    let scene: LyricsStageScene
    let isEnabled: Bool
    let isTabletLayout: Bool
    let onPanBegan: @MainActor (LyricsControlsPolicy.ScrollDirection) -> Void
    let onPanEnded: @MainActor () -> Void
    let onTap: @MainActor (CGPoint) -> Void
    let onAccessibilityFocus: @MainActor (Int) -> Void
    let onAccessibilityScroll: @MainActor (UIAccessibilityScrollDirection) -> Bool
    let onAccessibilityActivate: @MainActor (Int) -> Bool

    func makeUIView(context: Context) -> LyricsStageInteractionView { LyricsStageInteractionView(frame: .zero) }

    func updateUIView(_ view: LyricsStageInteractionView, context: Context) {
        view.onPanBegan = onPanBegan
        view.onPanEnded = onPanEnded
        view.onTap = onTap
        view.onAccessibilityFocus = onAccessibilityFocus
        view.onAccessibilityScroll = onAccessibilityScroll
        view.onAccessibilityActivate = onAccessibilityActivate
        view.isUserInteractionEnabled = isEnabled
        view.accessibilityElementsHidden = !isEnabled
        view.hoverIsEnabled = isEnabled && isTabletLayout
        view.configure(scene)
    }

    static func dismantleUIView(_ view: LyricsStageInteractionView, coordinator: ()) {
        if view.scene?.interactionView === view { view.scene?.interactionView = nil }
        view.hoverIsEnabled = false
        view.scene = nil
    }
}

@MainActor
final class LyricsStageInteractionView: UIView, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    struct Element {
        let row: Int
        let value: LyricsStageAccessibilityElement
        var isVisible = false
    }

    weak var scene: LyricsStageScene?
    var onPanBegan: (@MainActor (LyricsControlsPolicy.ScrollDirection) -> Void)?
    var onPanEnded: (@MainActor () -> Void)?
    var onTap: (@MainActor (CGPoint) -> Void)?
    var onAccessibilityFocus: (@MainActor (Int) -> Void)?
    var onAccessibilityScroll: (@MainActor (UIAccessibilityScrollDirection) -> Bool)?
    var onAccessibilityActivate: (@MainActor (Int) -> Bool)?
    var hoverIsEnabled = false {
        didSet {
            guard hoverIsEnabled != oldValue else { return }
            pointerInteraction.isEnabled = hoverIsEnabled
            if !hoverIsEnabled { hoveredRow = nil; pointerRegion = nil; pointerLocation = nil }
        }
    }
    private var elements: [Element] = []
    private var labelRevision = -1
    private var selectedLine: Int?
    private let pointerPreview = UIView(frame: .zero)
    private lazy var pointerInteraction = UIPointerInteraction(delegate: self)
    private var hoveredRow: Int?
    private var pointerRegion: UIPointerRegion?
    private var pointerLocation: CGPoint?
    private var pointerUpdateIsPending = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isAccessibilityElement = false
        pointerPreview.isUserInteractionEnabled = false
        pointerPreview.isAccessibilityElement = false
        addSubview(pointerPreview)
        pointerInteraction.isEnabled = false
        addInteraction(pointerInteraction)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        tap.require(toFail: pan)
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { return nil }

    func configure(_ scene: LyricsStageScene) {
        if self.scene !== scene {
            self.scene?.interactionView = nil
            self.scene = scene
            labelRevision = -1
            selectedLine = nil
            hoveredRow = nil
            pointerRegion = nil
            pointerLocation = nil
            pointerUpdateIsPending = false
            pointerInteraction.invalidate()
            scene.interactionView = self
            elements = scene.entries.compactMap { entry in
                guard entry.row != nil || entry.order == scene.entries.count - 1 else { return nil }
                let element = LyricsStageAccessibilityElement(accessibilityContainer: self)
                element.row = entry.order
                element.owner = self
                element.accessibilityTraits = entry.row?.line.start == nil ? .staticText : .button
                element.accessibilityElementsHidden = true
                element.accessibilityHint = entry.row?.line.start == nil ? nil : String(localized: "Play from here")
                return Element(row: entry.order, value: element)
            }
            accessibilityElements = elements.map(\.value)
        }
        updateLabels(current: scene.currentRow.flatMap { scene.entries[$0].row?.index })
        updateFrames()
    }

    func updateLabels(current: Int?) {
        guard let scene else { return }
        let labelsChanged = labelRevision != scene.accessibilityRevision
        guard labelsChanged || selectedLine != current else { return }
        for element in elements {
            let entry = scene.entries[element.row]
            if let row = entry.row {
                if labelsChanged {
                    element.value.accessibilityLabel = row.accessibilityLabel(translation: scene.presentation.translations[row.index])
                }
                if labelsChanged || row.index == current || row.index == selectedLine {
                    element.value.accessibilityTraits = row.line.start == nil ? .staticText
                        : row.index == current ? [.button, .selected] : .button
                }
            } else if labelsChanged {
                element.value.accessibilityLabel = scene.creditsLabel
            }
        }
        labelRevision = scene.accessibilityRevision
        selectedLine = current
    }

    func updateFrames() {
        guard let scene else { return }
        for index in elements.indices {
            let frame = scene.model.frame(at: elements[index].row)
            let visible = frame.intersects(bounds)
            guard visible || elements[index].isVisible else { continue }
            let target = frame.insetBy(dx: 0, dy: -max(0, 44 - frame.height) / 2)
            if elements[index].value.accessibilityFrameInContainerSpace != target {
                elements[index].value.accessibilityFrameInContainerSpace = target
            }
            elements[index].value.accessibilityElementsHidden = !visible
            elements[index].isVisible = visible
        }
        if let hoveredRow {
            let frame = scene.model.frame(at: hoveredRow)
            if pointerPreview.frame != frame { pointerPreview.frame = frame }
        }
        // A stationary pointer can cross rows while lyrics move; only that boundary needs a new region.
        if hoverIsEnabled, let pointerLocation, !pointerUpdateIsPending, pointerRow(at: pointerLocation) != hoveredRow {
            pointerUpdateIsPending = true
            pointerInteraction.invalidate()
        }
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion
    ) -> UIPointerRegion? {
        pointerLocation = bounds.contains(request.location) ? request.location : nil
        pointerUpdateIsPending = false
        guard hoverIsEnabled, let scene, let row = pointerRow(at: request.location) else {
            hoveredRow = nil
            pointerRegion = nil
            return nil
        }
        let frame = scene.model.frame(at: row)
        if hoveredRow != row || pointerRegion?.rect != frame {
            hoveredRow = row
            pointerPreview.frame = frame
            pointerRegion = UIPointerRegion(rect: frame, identifier: row)
        }
        return pointerRegion
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard hoverIsEnabled, hoveredRow != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        let preview = UITargetedPreview(view: pointerPreview, parameters: parameters)
        return UIPointerStyle(effect: .highlight(preview))
    }

    func pointerInteraction(
        _ interaction: UIPointerInteraction, willExit region: UIPointerRegion, animator: any UIPointerInteractionAnimating
    ) {
        if region.identifier == hoveredRow.map(AnyHashable.init) {
            hoveredRow = nil
            pointerRegion = nil
            pointerLocation = nil
        }
    }

    private func pointerRow(at point: CGPoint) -> Int? {
        guard bounds.contains(point), let scene, let row = scene.model.hitTest(point),
              scene.entries[row].row?.line.start != nil, scene.model.frame(at: row).contains(point) else { return nil }
        return row
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let scrolled = onAccessibilityScroll?(direction) ?? false
        if scrolled { UIAccessibility.post(notification: .pageScrolled, argument: nil) }
        return scrolled
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self)
        return abs(velocity.y) > abs(velocity.x)
    }

    @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
        let time = PlaybackTimingAnchor.currentHostTime
        switch recognizer.state {
        case .began:
            // A finger moving up brings later lines in.
            onPanBegan?(recognizer.velocity(in: self).y < 0 ? .forward : .back)
        case .changed:
            scene?.model.pan(translation: recognizer.translation(in: self).y, at: time)
        case .ended:
            scene?.model.endPan(velocity: recognizer.velocity(in: self).y, at: time)
            onPanEnded?()
        case .cancelled, .failed:
            scene?.model.endPan(velocity: 0, at: time)
            onPanEnded?()
        default:
            break
        }
    }

    /// A touch that lands while the lyrics coast from a throw stops them, and is not also a tap on the line under
    /// it (stopping the scroll jumped the song to that line).
    private var caughtMomentum = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        if let model = scene?.model, model.isCoasting {
            model.catchMomentum(at: PlaybackTimingAnchor.currentHostTime)
            caughtMomentum = true
        } else {
            caughtMomentum = false
        }
    }

    @objc private func tap(_ recognizer: UITapGestureRecognizer) {
        guard !caughtMomentum else {
            caughtMomentum = false
            return
        }
        onTap?(recognizer.location(in: self))
    }
}

@MainActor
final class LyricsStageAccessibilityElement: UIAccessibilityElement {
    weak var owner: LyricsStageInteractionView?
    var row = 0

    override func accessibilityActivate() -> Bool {
        owner?.onAccessibilityActivate?(row) ?? false
    }

    override func accessibilityElementDidBecomeFocused() {
        super.accessibilityElementDidBecomeFocused()
        owner?.onAccessibilityFocus?(row)
    }
}

#Preview("Lyrics stage") {
    LyricsStage(
        lyrics: Lyrics(timing: .line, lines: [
            LyricLine(id: 0, start: 0, end: 5, text: "Drove all night with the windows down"),
            LyricLine(id: 1, start: 5, end: 10, text: "Two moons over Ohio", singer: "Juno"),
            LyricLine(id: 2, start: 10, end: 15, text: "I never learned the names of stars", singer: "Ada"),
            LyricLine(id: 3, start: 15, end: 20, text: "but I learned yours", singer: "Ada"),
        ]), position: 6, onSeek: { _ in }
    )
    .background(Color(red: 0.35, green: 0.09, blue: 0.19))
}
