import DesignSystem
import LyricsKit
import OSLog
import PlaybackEngine
import Player
import SwiftUI
import Translation
import UIKit

private struct LyricsArtworkPaletteKey: EnvironmentKey {
    static let defaultValue: ArtworkPalette? = nil
}

private struct LyricsAnnouncementsSuppressedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct LyricsViewportSnapshotKey: EnvironmentKey {
    static let defaultValue: LyricsViewportSnapshot? = nil
}

/// Retains presentation state when an accessible layout needs a different scroll container.
@MainActor
final class LyricsViewportSnapshot {
    var playbackID: UUID?
    var following = LyricsFollowingState()
    var scrollOffset: CGFloat?
    /// When the lyrics were last on screen.
    var leftSightAt: TimeInterval?
    /// The playback whose lyrics last came on screen. Another song's lyrics make their entrance even when they
    /// were ready at once; the same song's, coming back from another pane or arriving in a better version, don't
    /// enter twice. It outlives `reset`, which is about where the listener had scrolled to.
    var enteredPlaybackID: UUID?

    func reset(for playbackID: UUID?) {
        self.playbackID = playbackID
        following = LyricsFollowingState()
        scrollOffset = nil
        leftSightAt = nil
    }
}

extension EnvironmentValues {
    var lyricsViewportSnapshot: LyricsViewportSnapshot? {
        get { self[LyricsViewportSnapshotKey.self] }
        set { self[LyricsViewportSnapshotKey.self] = newValue }
    }

    /// The artwork colors supplied by the surrounding Now Playing stage.
    var lyricsArtworkPalette: ArtworkPalette? {
        get { self[LyricsArtworkPaletteKey.self] }
        set { self[LyricsArtworkPaletteKey.self] = newValue }
    }

    /// Holds lyric speech while a playback failure is being announced.
    var lyricsAnnouncementsAreSuppressed: Bool {
        get { self[LyricsAnnouncementsSuppressedKey.self] }
        set { self[LyricsAnnouncementsSuppressedKey.self] = newValue }
    }
}

extension View {
    /// The colors of the song that plays, for everything on the player: small text reads on a light ground too.
    func playerPalette(_ palette: ArtworkPalette) -> some View {
        environment(\.lyricsArtworkPalette, palette).environment(\.dimmedColorLift, palette.smallTextLift)
    }
}

/// Controls lyric row visibility independently of playback styling.
extension EnvironmentValues {
    /// Whether Now Playing shows the lyrics. Hidden behind the cover or Up next they stay built but rest: the sung
    /// line kept redrawing 120 times a second behind both (device trace).
    @Entry var lyricsAreOnStage = true
    /// Set by the phone's player, whose lyrics pane changes size; nil keeps the lyrics' own rules.
    @Entry var lyricsPaneStyle: LyricsPaneStyle?
    /// Where the lyrics leave their round buttons for the phone's player to draw; nil draws them over the lyrics.
    @Entry var lyricsPaneButtons: LyricsPaneButtonsSlot?
}

/// Back to the current line and Translate, as the lyrics last had them.
struct LyricsPaneButtons: Equatable {
    /// The song or stage the actions belong to: they are handed over again when it changes.
    var owner: UUID
    var showsFollowButton: Bool
    var currentLineIsAbove: Bool
    var showsTranslationButton: Bool
    var isOn: Bool
    var phase: LyricsTranslationPhase
    var toggleFeedback: Int
    var failureFeedback: Int
}

/// The player fades the lyrics out at their lower edge and shades the bar below. Drawn inside the lyrics, the buttons
/// were faded and shaded with them; the player draws them on top instead.
@MainActor
@Observable
final class LyricsPaneButtonsSlot {
    private(set) var buttons: LyricsPaneButtons?
    @ObservationIgnored private(set) var onFollow: @MainActor () -> Void = {}
    @ObservationIgnored private(set) var onToggle: @MainActor () -> Void = {}

    func show(
        _ buttons: LyricsPaneButtons, onFollow: @escaping @MainActor () -> Void,
        onToggle: @escaping @MainActor () -> Void
    ) {
        self.onFollow = onFollow
        self.onToggle = onToggle
        if self.buttons != buttons { self.buttons = buttons }
    }

    /// Lyrics that went away take their buttons with them, unless the next song's are already here.
    func clear(_ owner: UUID) {
        if buttons?.owner == owner { buttons = nil }
    }
}

/// Hands the buttons over to the player that shows these lyrics.
struct LyricsPaneButtonsPublisher: View {
    let slot: LyricsPaneButtonsSlot
    let buttons: LyricsPaneButtons
    let onFollow: @MainActor () -> Void
    let onToggle: @MainActor () -> Void

    var body: some View {
        Color.clear
            .onChange(of: buttons, initial: true) { old, new in
                if old.owner != new.owner { slot.clear(old.owner) }
                slot.show(new, onFollow: onFollow, onToggle: onToggle)
            }
            .onDisappear { slot.clear(buttons.owner) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The phone's player lays the lyrics out once, at their full size, and scales that layout with the pane.
struct LyricsPaneStyle: Equatable, Sendable {
    /// The words' size at full size, against the usual one.
    var textScale: CGFloat
    /// The pane's lower fade, in the lyrics' own layout.
    var fadeHeight: CGFloat
    /// From the middle of the lyrics' own layout to the middle of the pane, for a message in the lyrics' place.
    var centerShift: CGFloat = 0
    /// The pane can show the lyrics at less than half their own layout's size.
    var mayBeSmall = false
    /// The pane on screen, and how large the lyrics' own layout is drawn in it.
    var size = CGSize.zero
    var scale: CGFloat = 1
}

#if DEBUG
extension EnvironmentValues {
    /// Lets the translation preview run without installed language models.
    @Entry var lyricsUsesFakeTranslations = false
}
#endif

struct LyricsReveal: Equatable, Sendable {
    var isShown: Bool
    var delay: TimeInterval = 0
    var rise: CGFloat = 28
    var animates = true
    /// Covers lyrics arriving after the opening reveal but before the loading cue has appeared.
    var animatesOnMount = false

    /// Rows fade out together without moving.
    static let hidden = LyricsReveal(isShown: false)
    /// Visible rows enter in reading order when changing from hidden to shown.
    static let shown = LyricsReveal(isShown: true)
    /// Rows follow a surrounding pane transition without a separate entrance.
    static let immediate = LyricsReveal(isShown: true, rise: 0, animates: false)

    /// Builds hidden lyrics once the sheet is up, then lets their first layout reach the display.
    @MainActor
    static func afterOpening(mountHidden: () -> Bool) async -> Bool {
        do {
            try await Task.sleep(for: .milliseconds(400))
        } catch {
            return false
        }
        guard !Task.isCancelled, mountHidden() else { return false }
        return await waitForLayout()
    }

    /// A scheduler yield can resume before SwiftUI commits the hidden rows. Two display callbacks leave a committed
    /// frame between them; one only moves on to the next frame.
    @MainActor
    static func waitForLayout(frames: Int = 2) async -> Bool {
        let frame = LyricsRevealFrame(frames: frames)
        return await withTaskCancellationHandler {
            await frame.wait()
        } onCancel: {
            Task { @MainActor in frame.cancel() }
        }
    }
}

@MainActor
private final class LyricsRevealFrame: NSObject {
    private var displayLink: CADisplayLink?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var remainingFrames: Int

    init(frames: Int) {
        remainingFrames = max(1, frames)
        super.init()
    }

    func wait() async -> Bool {
        guard !Task.isCancelled else { return false }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            displayLink = link
            link.add(to: .main, forMode: .common)
        }
    }

    func cancel() {
        finish(false)
    }

    @objc private func tick(_ link: CADisplayLink) {
        // The first callback precedes the next display; the second leaves a committed hidden frame between them.
        remainingFrames -= 1
        if remainingFrames == 0 { finish(true) }
    }

    private func finish(_ completed: Bool) {
        displayLink?.invalidate()
        displayLink = nil
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(returning: completed)
    }
}

/// Where the lyrics read the playback clock. The player republishes the clock's anchor twice a second while playing
/// and a few times per seek; handed down by value, it rebuilt the whole lyrics view and every visible row each time.
struct LyricsClockSource {
    let player: PlayerController?
    /// Stands in for the player's clock in previews and fixtures.
    let fixed: LyricsClock?
    /// A word tap's catch-up sweep, applied on top of the clock.
    let skim: LyricsSkim?
    let scrubPreview: NowPlayingScrubPreview?

    struct Frame {
        let clock: LyricsClock
        let scrub: NowPlayingScrubState.Selection
    }

    /// Reading this follows the player's clock, so read it per frame or in a small view.
    @MainActor var frame: Frame {
        var clock = fixed ?? player?.lyricsClock ?? LyricsClock()
        let state = scrubPreview?.state ?? NowPlayingScrubState()
        let scrub = state.selection(
            playingPosition: clock.anchor.position, timelineID: clock.anchor.timelineID,
            entryID: player?.queue.current?.id
        )
        if scrub.isPreviewing, let position = state.position {
            let offset = clock.offset
            clock = LyricsClock(
                anchor: PlaybackTimingAnchor(
                    position: position, timelineID: state.timelineID ?? clock.anchor.timelineID),
                perceptualLead: fixed == nil ? LyricsClock.perceptualLead : 0
            )
            clock.offset = offset
        } else {
            clock.skim = skim
        }
        return Frame(clock: clock, scrub: scrub)
    }

    @MainActor var clock: LyricsClock { frame.clock }
}

/// A display-frame timeline that reads the lyrics clock itself, so only this small view rebuilds when the clock
/// changes. It pauses while the clock is stopped, unless `pausesWhenStopped` is false.
struct LyricsClockTimeline<Content: View>: View {
    let source: LyricsClockSource
    let paused: Bool
    var pausesWhenStopped = true
    /// Where in the song the content moves; nil moves throughout. Elsewhere it is redrawn only a few times a second.
    /// The player renews its clock twice a second, and each time this looks again.
    var movingRange: ClosedRange<TimeInterval>?
    @ViewBuilder let content: @MainActor (LyricsClockSource.Frame, Date) -> Content

    var body: some View {
        let sample = source.frame
        TimelineView(
            .animation(
                minimumInterval: rests(sample.clock) ? 0.25 : nil,
                paused: paused || (pausesWhenStopped && sample.clock.anchor.rate == 0))
        ) { frame in
            content(sample, frame.date)
        }
    }

    private func rests(_ clock: LyricsClock) -> Bool {
        // A fixture's clock is never renewed.
        guard let movingRange, source.fixed == nil else { return false }
        return !movingRange.contains(clock.position(at: LyricsFrameTime.hostTime))
    }
}

/// Timed lyrics follow playback, preserving accessibility browsing until an explicit follow action.
struct LyricsView: View {
    let lyrics: Lyrics
    /// A fixed position for previews and fixtures; nil follows the player's lyrics clock.
    var position: TimeInterval? = nil
    let onSeek: (TimeInterval) -> Void
    /// Songwriter names credited after the last line.
    var writtenBy: [String] = []
    /// Reports browsing by touch or accessibility focus until playback following resumes.
    var onBrowsingChange: @MainActor (Bool) -> Void = { _ in }
    var onScroll: @MainActor (LyricsControlsPolicy.ScrollDirection) -> Void = { _ in }
    /// Toggles the surrounding controls without changing playback following.
    var onEmptySpaceTap: @MainActor () -> Void = {}
    /// The controls floating over the bottom of the lyrics, or zero while hidden.
    var controlsOverlayHeight: CGFloat = 0
    /// Reveals only the rows visible when the entrance begins.
    var reveal: LyricsReveal = .shown
    @Environment(\.lyricsAreOnStage) private var isOnStage
    @Environment(\.lyricsPaneStyle) private var paneStyle
    @Environment(\.lyricsPaneButtons) private var paneButtons
    @State private var buttonsOwner = UUID()
    /// Lets the loading overlay reveal the first row before the remaining rows enter.
    var loadingReveal: LyricsLoadingReveal?
    /// Extra room at the trailing edge, for the timing pill.
    var trailingInset: CGFloat = 0
    /// Room above the first line on phones, where the up-next card stands after a switch.
    var topInset: CGFloat = 0
    /// A line was held, by its place in the lyrics; nil where holding one does nothing.
    var onHoldLine: (@MainActor (Int) -> Void)?
    /// The finger on the lyrics stopped them coasting, and rests there to read.
    @State private var caughtMomentum = false

    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.lyricsArtworkPalette) private var artworkPalette
    @Environment(\.lyricsAnnouncementsAreSuppressed) private var announcementsAreSuppressed
    @Environment(\.lyricsViewportSnapshot) private var viewportSnapshot
    @Environment(\.nowPlayingScrubPreview) private var scrubPreview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverIsRunning
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage("lyricsShowsTranslations") private var translatesLyrics = false
    /// This song couldn't be translated. The setting stays as it is: one such song turned translation off for all.
    @State private var translationFailed = false
    /// The listener asked for this song's translation by hand, so a failure is worth a tap of the haptics.
    @State private var translationWasAskedFor = false
    private var showsTranslations: Bool { translatesLyrics && !translationFailed }
    #if DEBUG
    @Environment(\.lyricsUsesFakeTranslations) private var usesFakeTranslations
    #endif
    @State private var translationsAreAvailable = false
    @State private var translationsAreShown = false
    @State private var translationPhase = LyricsTranslationPhase.idle
    @State private var translationToggleFeedback = 0
    @State private var translationFailureFeedback = 0
    @State private var translationViewport = LyricsTranslationViewport()
    @State private var presentation: LyricsPresentation?
    @State private var fallbackTimelineID = UUID()
    @State private var selectionPosition: TimeInterval = 0
    /// Set while the lyrics stop following the clock (hidden, off screen or in the background), so the first line
    /// change after waking jumps instead of waving.
    @State private var selectionIsStale = false
    @State private var isVisible = false
    @State private var following = LyricsFollowingState()
    @State private var switchControlIsRunning = UIAccessibility.isSwitchControlRunning
    @State private var resumeTask: Task<Void, Never>?
    @State private var skim: LyricsSkim?
    @State private var skimTask: Task<Void, Never>?
    @State private var scrollIsIdle = true
    @State private var userIsScrolling = false
    @State private var visibleRowIndices: Set<Int> = []
    @State private var visibleRippleRows: Set<Int> = []
    @State private var entranceOrder: [Int: Int]? = [:]
    @State private var entranceHasStarted = true
    @State private var previousReveal: LyricsReveal?
    @State private var settledScrollOffset: CGFloat?
    @State private var rippleOffset: CGFloat = 0
    @State private var rippleRows: Set<Int> = []
    @State private var rippleCurrentRow: Int?
    @State private var rippleResponse = LyricsLineTransition.response
    @State private var lastLineChangeTime: TimeInterval?
    /// Where a tap moved the lyrics, until its seek lands.
    @State private var tapTarget: LyricsScrollID?
    @State private var rippleIsPending = false
    @State private var viewportHeight: CGFloat = 0
    @State private var topFadeProgress: CGFloat = 0
    @State private var viewportScrollPosition = ScrollPosition()
    @State private var restoredScrollOffset: CGFloat?
    @State private var presentedPlaybackID: UUID?
    @State private var overlayWasLandscape = false
    /// The most of the lyrics that was covered at their lower end since they appeared.
    @State private var plainCoveredHeight: CGFloat = 0

    private var isTabletLayout: Bool { usesTabletLayout && !dynamicTypeSize.isAccessibilitySize }
    private var isPhoneLandscape: Bool { verticalSizeClass == .compact && !isPadDevice }
    private var startsLyricsAtTop: Bool {
        !isPadDevice && !isTabletLayout && !dynamicTypeSize.isAccessibilitySize && lyrics.timing != .plain
    }
    private var leadingPadding: CGFloat { isTabletLayout ? 0 : 24 }
    private var trailingPadding: CGFloat { (isTabletLayout ? 0 : 22) + trailingInset }
    /// Scrolls a line to the reading line with no horizontal component. The column's padding is
    /// uneven (24 / 22), so a centered anchor asked for a 1 pt sideways scroll at every line change,
    /// which the vertical scroll view then snapped back: the whole block flicked left and back.
    private var readingAnchor: UnitPoint {
        let padding = leadingPadding + trailingPadding
        let visibleFraction =
            (startsLyricsAtTop || isPhoneLandscape) && viewportHeight > 0
            ? max(44, viewportHeight - controlsOverlayHeight) / viewportHeight : 1
        let readingFraction: CGFloat = startsLyricsAtTop ? 0.30 : 0.33
        return UnitPoint(x: padding > 0 ? leadingPadding / padding : 0.5, y: readingFraction * min(1, visibleFraction))
    }
    private var lyricScale: CGFloat {
        paneStyle?.textScale ?? (isPhoneLandscape ? 0.78 : dynamicTypeSize.uprightLyricScale)
    }
    /// About 0.8 em between lines, as Apple Music-style lyrics space them; the iPad already used it.
    private var groupSpacing: CGFloat { isTabletLayout ? 26 : 26 * lyricScale }
    private var lineAnimation: Animation { reduceMotion ? LyricsLineTransition.fade : LyricsLineTransition.animation }
    private var isBrowsing: Bool { following.isBrowsing }
    private var accessibilityInteractionIsActive: Bool { voiceOverIsRunning || switchControlIsRunning }
    private var contrast: LyricsContrastStyle { LyricsContrastStyle(isIncreased: colorSchemeContrast == .increased) }
    private var loadingIsActive: Bool { loadingReveal != nil && loadingReveal?.isComplete == false }
    private var rowsReveal: LyricsReveal {
        guard let loadingReveal, !loadingReveal.isComplete else { return reveal }
        return LyricsReveal(
            isShown: reveal.isShown && loadingReveal.followingRowsAreShown, rise: reveal.rise,
            animatesOnMount: reveal.animatesOnMount
        )
    }
    /// Rows read the clock through this, never in the body: the player republishes it twice a second while playing.
    private var clockSource: LyricsClockSource {
        LyricsClockSource(player: player, fixed: fixedClock, skim: skim, scrubPreview: scrubPreview)
    }

    /// The clock as it reads now, for actions.
    private var playbackClock: LyricsClock { clockSource.clock }

    private var fixedClock: LyricsClock? {
        #if DEBUG
        // Fixture screens ignore the app's idle player and play from their own position to show motion.
        if LyricsDebug.fixturePlays {
            return LyricsClock(
                anchor: PlaybackTimingAnchor(
                    position: position ?? 0, hostTime: LyricsDebug.fixtureStart, rate: 1, timelineID: fallbackTimelineID
                ), perceptualLead: 0)
        }
        #endif
        guard player == nil else { return nil }
        return LyricsClock(
            anchor: PlaybackTimingAnchor(position: position ?? 0, timelineID: fallbackTimelineID), perceptualLead: 0
        )
    }

    var body: some View {
        if lyrics.timing != .plain, LyricsStage.isEnabled {
            LyricsStage(
                lyrics: lyrics, position: position, onSeek: onSeek, writtenBy: writtenBy,
                onBrowsingChange: onBrowsingChange, onScroll: onScroll, onEmptySpaceTap: onEmptySpaceTap,
                controlsOverlayHeight: controlsOverlayHeight,
                reveal: reveal, loadingReveal: loadingReveal, trailingInset: trailingInset, topInset: topInset,
                onHoldLine: onHoldLine
            )
        } else {
            currentRenderer
        }
    }

    @ViewBuilder
    private var currentRenderer: some View {
        let _ = DebugBodyCount.tick("LyricsView")
        #if DEBUG
        let _ = LyricsDebug.printsChanges ? Self._printChanges() : ()
        #endif
        let clockSource = self.clockSource
        GeometryReader { geometry in
            let columnWidth = LyricsLayoutMetrics.columnWidth(
                viewportWidth: geometry.size.width,
                leadingPadding: leadingPadding,
                trailingPadding: trailingPadding
            )
            let readingHeight =
                isPhoneLandscape
                ? max(44, geometry.size.height - controlsOverlayHeight) : geometry.size.height
            ScrollViewReader { proxy in
                let currentIndex = presentation?.currentLineIndex(at: selectionPosition)
                let upcomingIndex = presentation?.firstUpcomingLead(at: selectionPosition)

                ScrollView {
                    // Lines are built as they near the screen, so opening lyrics stays quick (building every line
                    // up front made opening and switching modes lag). Rows already built below the screen join the
                    // wave, and a row first built mid-wave fades in rather than landing on the rows still moving.
                    LazyVStack(alignment: .leading, spacing: groupSpacing) {
                        if let presentation {
                            ForEach(presentation.entries) { entry in
                                Group {
                                    switch entry {
                                    case .group(let group):
                                        lyricGroup(
                                            group, columnWidth: columnWidth, currentIndex: currentIndex,
                                            upcomingIndex: upcomingIndex, using: proxy)
                                    case .interlude(let interlude):
                                        LyricsInterludeRow(
                                            interlude: interlude,
                                            clockSource: clockSource,
                                            stageIsVisible: isVisible && isOnStage && reveal.isShown
                                                && scenePhase == .active,
                                            isTabletLayout: isTabletLayout,
                                            loadingHandoff: entry.id == presentation.entries.first?.id
                                                ? loadingReveal?.handoff : nil
                                        )
                                        // Like the lyric rows, only while the loading cue hands over to the first row.
                                        .modifier(
                                            LyricsFirstRowReporter(
                                                isFirstRow: entry.id == presentation.entries.first?.id, value: .bounds
                                            ) { anchor in
                                                loadingIsActive
                                                    ? LyricsFirstRowAnchor(bounds: anchor, interlude: interlude) : nil
                                            }
                                        )
                                        .opacity(
                                            entry.id == presentation.entries.first?.id
                                                ? Double(loadingReveal?.firstRowProgress ?? 1) : 1
                                        )
                                        .modifier(
                                            revealEffect(
                                                fadesOnly: true, isFirstRow: entry.id == presentation.entries.first?.id)
                                        )
                                        .modifier(rippleEffect(for: interlude.followingLineIndex, isInterlude: true))
                                        .modifier(LyricsArrivalFade(arrivesMidWave: waveIsMoving))
                                        .onScrollVisibilityChange(threshold: 0.01) {
                                            updateRippleVisibility(
                                                $0,
                                                order: presentation.interludeRowOrder(for: interlude.followingLineIndex)
                                            )
                                        }
                                        .onDisappear {
                                            updateRippleVisibility(
                                                false,
                                                order: presentation.interludeRowOrder(for: interlude.followingLineIndex)
                                            )
                                        }
                                    }
                                }
                                .id(entry.id)
                                .transformAnchorPreference(key: LyricsViewportBoundsPreference.self, value: .bounds) {
                                    bounds, anchor in
                                    bounds.entries[entry.id] = anchor
                                }
                            }
                            LyricsCredits(
                                writtenBy: writtenBy,
                                sourceName: lyrics.sourceName,
                                timing: lyrics.timing,
                                color: artworkPalette?.primaryText ?? .white
                            )
                            .padding(.top, 26 - groupSpacing)
                            .modifier(revealEffect(fadesOnly: true))
                            .modifier(rippleEffect())
                            .onScrollVisibilityChange(threshold: 0.01) {
                                updateRippleVisibility($0, order: presentation.creditsRowOrder)
                            }
                            .onDisappear { updateRippleVisibility(false, order: presentation.creditsRowOrder) }
                        }
                    }
                    .frame(width: columnWidth, alignment: .leading)
                    .padding(.leading, leadingPadding)
                    .padding(.trailing, trailingPadding)
                    // Text and renderer overflow must never widen or re-center the scroll content.
                    .frame(width: geometry.size.width, alignment: .leading)
                    .padding(
                        .top, lyrics.timing == .plain || startsLyricsAtTop ? 12 + topInset : readingHeight * 0.33
                    )
                    // Unsynced lyrics scroll their last line up clear of the controls, or of what a smaller pane
                    // hides, and of the buttons' column above them.
                    .padding(
                        .bottom,
                        lyrics.timing == .plain
                            ? max(plainCoveredHeight, controlsOverlayHeight) + Self.plainButtonsRoom + 24
                            : geometry.size.height * 0.65
                    )
                    .background {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture { onEmptySpaceTap() }
                    }
                }
                // Accessibility rows still align near the top, below the edge mask.
                .contentMargins(
                    .top, lyrics.timing != .plain && dynamicTypeSize.isAccessibilitySize ? 56 : 0, for: .scrollContent
                )
                .scrollIndicators(.hidden)
                .scrollPosition($viewportScrollPosition)
                .scrollClipDisabled()
                .modifier(LyricsEdgeMask(mask: edgeMask(height: geometry.size.height)))
                .background {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { onEmptySpaceTap() }
                }
                .onScrollPhaseChange { old, phase in
                    if phase == .tracking { caughtMomentum = old == .decelerating }
                    scrollIsIdle = phase == .idle
                    userIsScrolling = phase == .tracking || phase == .interacting
                    switch phase {
                    case .tracking:
                        resumeTask?.cancel()
                        cancelRipple()
                    case .interacting, .decelerating:
                        resumeTask?.cancel()
                        withAnimation(lineAnimation) { beginBrowsing() }
                    case .idle:
                        if isBrowsing { scheduleResume(using: proxy) }
                    case .animating:
                        break
                    @unknown default:
                        break
                    }
                }
                .onScrollGeometryChange(for: CGFloat?.self) { geometry in
                    // Native animated scrolling and browsing need no per-frame offset state.
                    !isBrowsing && (scrollIsIdle || rippleIsPending) ? geometry.contentOffset.y : nil
                } action: { _, offset in
                    guard let offset else { return }
                    let previousOffset = settledScrollOffset
                    settledScrollOffset = offset
                    guard rippleIsPending, let previousOffset, offset != previousOffset else { return }
                    // The real scroll has already jumped. Each row animates its compensating offset. One transaction
                    // for both, so the lyrics rebuild once here rather than twice.
                    withTransaction(Transaction(animation: nil)) {
                        rippleIsPending = false
                        rippleOffset += offset - previousOffset
                    }
                }
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.contentOffset.y
                } action: { _, offset in
                    translationViewport.scrollOffset = offset
                    guard isVisible, viewportSnapshot?.playbackID == presentedPlaybackID else { return }
                    viewportSnapshot?.scrollOffset = offset
                    viewportSnapshot?.following = following
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    fadesTopOnScroll ? min(1, max(0, geometry.contentOffset.y + geometry.contentInsets.top) / 24) : 0
                } action: { _, progress in
                    topFadeProgress = progress
                }
                .background {
                    // Only line boundaries update the scroll view; word sweeps render in their own overlays.
                    LyricsClockTimeline(source: clockSource, paused: followingIsPaused) { frame, _ in
                        let clock = frame.clock
                        let clockPosition = clock.position(at: LyricsFrameTime.hostTime)
                        let value = presentation?.selectionPosition(at: clockPosition) ?? clockPosition
                        let selection = presentation?.selection(
                            at: value, timelineID: clock.anchor.timelineID, scrub: frame.scrub)
                        Color.clear
                            .onChange(of: selection, initial: true) { old, selection in
                                guard let selection else { return }
                                let resets = old?.timelineID != selection.timelineID
                                let targetID = presentation?.scrollID(at: value)
                                let previousID = presentation?.scrollID(at: selectionPosition)
                                let startsScrub = selection.scrub.isPreviewing && old?.scrub.id != selection.scrub.id
                                let finishesScrub = selection.scrub.lands(after: old?.scrub)
                                let landsScrub = finishesScrub && targetID == previousID
                                let followsScrub = selection.scrub.isPreviewing || finishesScrub
                                let resetsFollowing = resets && !finishesScrub
                                let cancelsScrub = old?.scrub.isPreviewing == true && selection.scrub.phase == .inactive
                                let keepsScrubScroll =
                                    landsScrub
                                    || (old?.scrub.isPreviewing == true
                                        && selection.scrub.isPreviewing && targetID == previousID)
                                if startsScrub {
                                    resumeTask?.cancel()
                                    skimTask?.cancel()
                                    skim = nil
                                    cancelRipple()
                                    let wasBrowsing = isBrowsing
                                    following.followPlayback()
                                    if wasBrowsing { onBrowsingChange(false) }
                                }
                                if cancelsScrub {
                                    cancelRipple()
                                    lastLineChangeTime = nil
                                }
                                // A tap's seek lands on the line the tap already moved to; let its wave finish.
                                let landsTap = resets && tapTarget != nil && tapTarget == targetID
                                if resets {
                                    tapTarget = nil
                                    following.resetAnnouncements()
                                    if !landsTap && !landsScrub { cancelRipple() }
                                    lastLineChangeTime = nil
                                }
                                if old?.currentIndex != selection.currentIndex, !landsTap, !landsScrub {
                                    #if DEBUG
                                    if let index = selection.currentIndex { DebugHitchProbe.mark("line \(index)") }
                                    #endif
                                    let hostTime = PlaybackTimingAnchor.currentHostTime
                                    rippleResponse = LyricsLineTransition.springResponse(
                                        after: lastLineChangeTime.map { hostTime - $0 })
                                    lastLineChangeTime = hostTime
                                }
                                if !landsTap && !keepsScrubScroll { rippleIsPending = false }
                                // Lyrics woken after being hidden (the cover or Up next was showing, or the app was in
                                // the background) jump to the line being sung instead of waving there from the line
                                // they stopped on; that wave ran during the reveal and moved the current line extra.
                                let catchesUp = selectionIsStale
                                if catchesUp { selectionIsStale = false }
                                let ripples =
                                    !catchesUp && !resetsFollowing && !cancelsScrub && !landsScrub && !reduceMotion
                                    && !isBrowsing && scrollIsIdle
                                    && (clock.anchor.rate > 0 || followsScrub)
                                    && (value > selectionPosition || followsScrub) && targetID != previousID
                                    && settledScrollOffset != nil && debugAllowsRipple
                                if ripples {
                                    let current =
                                        selection.interludeID.flatMap { presentation?.interludeRowOrder(for: $0) }
                                        ?? (selection.currentIndex ?? selection.upcomingIndex).flatMap {
                                            presentation?.rowOrder(for: $0)
                                        }
                                    rippleRows = joiningRippleRows(through: current)
                                    rippleCurrentRow = current
                                    rippleIsPending = true
                                }
                                // The scrub already put the line in place; only cancellation glides back.
                                let glides =
                                    !catchesUp && !finishesScrub && !landsTap && !reduceMotion
                                    && (cancelsScrub || (resets && old != nil))
                                let followsWithoutMotion =
                                    reduceMotion && (selection.scrub.isPreviewing || old?.scrub.isPreviewing == true)
                                withAnimation(
                                    catchesUp || followsWithoutMotion
                                        ? nil
                                        : glides ? LyricsLineTransition.jump : (resetsFollowing ? nil : lineAnimation)
                                ) {
                                    selectionPosition = value
                                    if !isBrowsing, !landsScrub,
                                        catchesUp || startsScrub || cancelsScrub || (resets && !landsTap)
                                            || targetID != previousID
                                    {
                                        scroll(
                                            to: value, using: proxy,
                                            animated: !catchesUp && (glides || (!resetsFollowing && !ripples)))
                                    }
                                }
                                announce(selection.currentIndex)
                            }
                    }
                }
                .task(id: lyrics) {
                    resetTranslationTransition()
                    resumeTask?.cancel()
                    following.resetAnnouncements()
                    cancelRipple()
                    lastLineChangeTime = nil
                    tapTarget = nil
                    presentation = LyricsPresentation(lyrics: lyrics)
                    let clockPosition = playbackClock.position(at: LyricsFrameTime.hostTime)
                    selectionPosition = presentation?.selectionPosition(at: clockPosition) ?? clockPosition
                    // Wait for the newly cached rows to enter the scroll view.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    let index = presentation?.currentLineIndex(at: selectionPosition)
                    if isBrowsing {
                        if let restoredScrollOffset {
                            viewportScrollPosition.scrollTo(y: restoredScrollOffset)
                            self.restoredScrollOffset = nil
                        }
                        if scrollIsIdle { scheduleResume(using: proxy) }
                    } else {
                        scroll(to: selectionPosition, using: proxy, animated: false)
                    }
                    announce(index)
                }
                #if DEBUG
                .task(id: lyrics) { await debugLyricJumps(using: proxy) }
                #endif
                .task(id: rowsReveal) {
                    await prepareReveal()
                }
                .onChange(of: followingIsPaused) { _, paused in
                    if paused { selectionIsStale = true }
                }
                .onChange(of: geometry.size, initial: true) { oldSize, size in
                    viewportHeight = size.height
                    guard oldSize != size, !isBrowsing else { return }
                    Task { @MainActor in
                        await Task.yield()
                        guard isVisible, !isBrowsing else { return }
                        scroll(to: selectionPosition, using: proxy, animated: false)
                    }
                }
                .onChange(of: controlsOverlayHeight, initial: true) { _, height in
                    // Only ever grows: controls that hide while the end is on screen would pull it down.
                    if lyrics.timing == .plain { plainCoveredHeight = max(plainCoveredHeight, height) }
                }
                .onChange(of: controlsOverlayHeight) {
                    // A rotation changes the panel too; the system animates that, so don't add a second scroll.
                    let rotated = overlayWasLandscape != isPhoneLandscape
                    overlayWasLandscape = isPhoneLandscape
                    guard startsLyricsAtTop || isPhoneLandscape, !isBrowsing else { return }
                    Task { @MainActor in
                        await Task.yield()
                        guard isVisible, !isBrowsing else { return }
                        withAnimation(rotated ? nil : NowPlayingTransition.panel) {
                            scroll(to: selectionPosition, using: proxy, animated: startsLyricsAtTop && !rotated)
                        }
                    }
                }
                .task(id: rippleIsPending) {
                    guard rippleIsPending else { return }
                    // A clamped scroll may not produce a geometry change; discard that request.
                    do {
                        try await Task.sleep(for: .milliseconds(100))
                    } catch {
                        return
                    }
                    rippleIsPending = false
                }
                .overlayPreferenceValue(LyricsViewportBoundsPreference.self) { bounds in
                    GeometryReader { viewport in
                        let translationAnchorID = presentation?.followID(at: selectionPosition)
                        let translationFrame =
                            currentIndex.flatMap { bounds.rows[$0] }.map { viewport[$0] }
                            ?? translationAnchorID.flatMap { bounds.entries[$0] }.map { viewport[$0] }
                        let showsFollowButton = lyrics.timing != .plain && isBrowsing
                        let showsTranslationButton =
                            (translationsAreAvailable || translationPhase == .translating)
                            && !loadingIsActive && reveal.isShown
                        let isAbove = showsFollowButton && currentLineIsAbove(bounds: bounds, in: viewport)
                        let follow: @MainActor () -> Void = {
                            resumeTask?.cancel()
                            resumeFollowing(using: proxy, explicitly: true)
                        }
                        Group {
                            if let paneButtons {
                                LyricsPaneButtonsPublisher(
                                    slot: paneButtons,
                                    buttons: LyricsPaneButtons(
                                        owner: buttonsOwner, showsFollowButton: showsFollowButton,
                                        currentLineIsAbove: isAbove, showsTranslationButton: showsTranslationButton,
                                        isOn: showsTranslations, phase: translationPhase,
                                        toggleFeedback: translationToggleFeedback,
                                        failureFeedback: translationFailureFeedback),
                                    onFollow: follow, onToggle: toggleTranslations)
                            } else {
                                VStack {
                                    Spacer(minLength: 0)
                                    HStack(alignment: .bottom) {
                                        LyricsFollowTranslationPill(
                                            showsFollowButton: showsFollowButton, currentLineIsAbove: isAbove,
                                            showsTranslationButton: showsTranslationButton,
                                            isOn: showsTranslations, phase: translationPhase,
                                            toggleFeedback: translationToggleFeedback,
                                            failureFeedback: translationFailureFeedback,
                                            foreground: artworkPalette?.primaryText ?? .white,
                                            onFollow: follow, onToggle: toggleTranslations
                                        )
                                        Spacer(minLength: 0)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.bottom, controlsOverlayHeight + 16)
                            }
                        }
                        .animation(LyricsFollowTranslationPill.animation(reduceMotion: reduceMotion), value: isBrowsing)
                        .animation(
                            LyricsFollowTranslationPill.animation(reduceMotion: reduceMotion),
                            value: showsTranslationButton
                        )
                        .onChange(
                            of: LyricsTranslationViewport.Frame(
                                id: translationAnchorID, bounds: translationFrame, lineIndex: currentIndex),
                            initial: true
                        ) { _, frame in
                            restoreTranslationAnchor(frame)
                        }
                    }
                }
                .sensoryFeedback(.selection, trigger: translationToggleFeedback)
                .sensoryFeedback(.error, trigger: translationFailureFeedback)
                .background {
                    LyricsTranslationHost(
                        lyrics: lyrics, songID: player?.currentTrack?.id ?? "lyrics-preview",
                        accountID: player?.accountId,
                        isEnabled: isVisible && isOnStage && reveal.isShown && !loadingIsActive,
                        showsTranslations: showsTranslations, usesFakeTranslator: fakeTranslationsAreRequested,
                        onAvailabilityChange: { translationsAreAvailable = $0 },
                        onTranslationsChange: { updateTranslations($0) },
                        onPhaseChange: { updateTranslationPhase($0) }
                    )
                }
            }
            .onChange(of: voiceOverIsRunning) {
                if voiceOverIsRunning { resumeTask?.cancel() }
            }
            .onChange(of: lyrics) {
                translationFailed = false
                translationWasAskedFor = false
            }
            .onChange(of: reduceMotion) { cancelRipple() }
            .onChange(of: geometry.size) { cancelRipple() }
            .onChange(of: dynamicTypeSize) { cancelRipple() }
            .onChange(of: isBrowsing) {
                if viewportSnapshot?.playbackID == presentedPlaybackID { viewportSnapshot?.following = following }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIAccessibility.switchControlStatusDidChangeNotification)
            ) { _ in
                switchControlIsRunning = UIAccessibility.isSwitchControlRunning
                if switchControlIsRunning { resumeTask?.cancel() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.elementFocusedNotification)) { _ in
                guard accessibilityInteractionIsActive, isVisible, reveal.isShown, lyrics.timing != .plain else {
                    return
                }
                resumeTask?.cancel()
                withAnimation(lineAnimation) { beginBrowsing() }
            }
            .onAppear {
                presentedPlaybackID = player?.playbackID
                if let viewportSnapshot {
                    if viewportSnapshot.playbackID == player?.playbackID {
                        following = viewportSnapshot.following
                        restoredScrollOffset = viewportSnapshot.scrollOffset
                    } else {
                        viewportSnapshot.reset(for: player?.playbackID)
                    }
                }
                isVisible = true
                overlayWasLandscape = isPhoneLandscape
                #if DEBUG
                if LyricsDebug.startsBrowsing {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        withAnimation(lineAnimation) { beginBrowsing() }
                    }
                }
                #endif
                switchControlIsRunning = UIAccessibility.isSwitchControlRunning
                onBrowsingChange(isBrowsing)
            }
            .onDisappear {
                if viewportSnapshot?.playbackID == presentedPlaybackID { viewportSnapshot?.following = following }
                isVisible = false
                resetTranslationTransition()
                resumeTask?.cancel()
                cancelRipple()
                onBrowsingChange(false)
            }
        }
    }

    private func toggleTranslations() {
        translationToggleFeedback += 1
        translationWasAskedFor = !showsTranslations
        translatesLyrics = !showsTranslations
        translationFailed = false
        translationPhase = showsTranslations ? .translating : .idle
        if !showsTranslations { updateTranslations([:]) }
    }

    private var fakeTranslationsAreRequested: Bool {
        #if DEBUG
        usesFakeTranslations || ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFakeTranslations")
        #else
        false
        #endif
    }

    private func updateTranslationPhase(_ phase: LyricsTranslationPhase) {
        guard showsTranslations || phase == .idle else { return }
        translationPhase = phase
        if phase == .failed {
            translationFailed = true
            if translationWasAskedFor { translationFailureFeedback += 1 }
            updateTranslations([:])
        }
    }

    private func updateTranslations(_ translations: [Int: String]) {
        let translations = showsTranslations ? translations : [:]
        guard presentation?.lyrics == lyrics else { return }
        translationViewport.requestedTranslations = translations
        guard translationViewport.transitionTask == nil, presentation?.translations != translations else { return }
        let revision = translationViewport.revision
        translationViewport.transitionTask = Task { @MainActor in
            await transitionTranslations(revision: revision)
        }
    }

    private func transitionTranslations(revision: UUID) async {
        defer {
            if translationViewport.revision == revision {
                translationViewport.transitionTask = nil
                translationViewport.anchor = nil
            }
        }
        while !Task.isCancelled, translationViewport.revision == revision, presentation?.lyrics == lyrics {
            guard presentation?.translations != translationViewport.requestedTranslations else { return }
            // Keep the old heights until every translation has finished fading out.
            await LyricsTranslationViewport.animate(LyricsLineTransition.fade) { translationsAreShown = false }
            guard !Task.isCancelled, translationViewport.revision == revision, presentation?.lyrics == lyrics else {
                return
            }
            let translations = translationViewport.requestedTranslations
            if !isBrowsing, scrollIsIdle,
                let anchorID = translationViewport.currentFrame.id, let frame = translationViewport.currentFrame.bounds
            {
                translationViewport.anchor = LyricsTranslationViewport.Anchor(
                    id: anchorID, frame: frame, lineIndex: translationViewport.currentFrame.lineIndex
                )
            } else {
                translationViewport.anchor = nil
            }
            translationViewport.anchorMovement = nil
            // Hidden text takes its full measured height before any of it can become visible.
            await LyricsTranslationViewport.animate(reduceMotion ? nil : lineAnimation) {
                presentation?.translations = translations
            }
            guard await LyricsReveal.waitForLayout(), !Task.isCancelled, translationViewport.revision == revision else {
                return
            }
            await translationViewport.anchorMovement?.value
            guard !Task.isCancelled, translationViewport.revision == revision, presentation?.lyrics == lyrics else {
                return
            }
            translationViewport.anchor = nil
            guard translations == translationViewport.requestedTranslations else { continue }
            await LyricsTranslationViewport.animate(LyricsLineTransition.fade) {
                translationsAreShown = !translations.isEmpty
            }
        }
    }

    private func resetTranslationTransition() {
        translationViewport.transitionTask?.cancel()
        translationViewport.anchorMovement?.cancel()
        translationViewport.revision = UUID()
        translationViewport.transitionTask = nil
        translationViewport.anchorMovement = nil
        translationViewport.requestedTranslations = [:]
        translationViewport.anchor = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            translationsAreShown = false
            presentation?.translations = [:]
        }
    }

    private func restoreTranslationAnchor(_ frame: LyricsTranslationViewport.Frame) {
        translationViewport.currentFrame = frame
        guard let anchor = translationViewport.anchor else { return }
        translationViewport.anchor = nil
        guard !isBrowsing, scrollIsIdle, anchor.id == frame.id, anchor.lineIndex == frame.lineIndex,
            let bounds = frame.bounds
        else { return }
        let displacement = bounds.minY - anchor.frame.minY
        guard abs(displacement) > 0.5 else { return }
        let offset = translationViewport.scrollOffset + displacement
        translationViewport.anchorMovement = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await LyricsTranslationViewport.animate(reduceMotion ? nil : lineAnimation) {
                viewportScrollPosition.scrollTo(y: offset)
            }
        }
    }

    /// The mic (and Translate) sit above the controls: 16 pt margin, a 44 pt button and 16 pt of air.
    private static let plainButtonsRoom: CGFloat = 76

    /// Lyrics that begin at the top only fade there once scrolled, so the first line reads in full. Unsynced lyrics
    /// began inside the fade, which hid their first line.
    private var fadesTopOnScroll: Bool { startsLyricsAtTop || lyrics.timing == .plain }

    private func edgeMask(height: CGFloat) -> LinearGradient {
        let height = max(1, height)
        // Unsynced lyrics fill the screen at full strength, so the fade reaches past the mic instead of running under it.
        let bottomFadeHeight = max(86, controlsOverlayHeight + (lyrics.timing == .plain ? Self.plainButtonsRoom : 0))
        let fadeScale = min(1, height / (56 + bottomFadeHeight))
        let topFadeEnd = 56 * fadeScale / height
        let bottomFadeStart = max(topFadeEnd, 1 - bottomFadeHeight * fadeScale / height)
        return LinearGradient(
            stops: [
                .init(color: .black.opacity(fadesTopOnScroll ? 1 - Double(topFadeProgress) : 0), location: 0),
                .init(color: .black, location: topFadeEnd),
                .init(color: .black, location: bottomFadeStart),
                // The player's pane fades its own lower edge, wherever that is.
                .init(color: paneStyle == nil ? .clear : .black, location: 1),
            ], startPoint: .top, endPoint: .bottom)
    }

    private func currentLineIsAbove(bounds: LyricsViewportBounds, in viewport: GeometryProxy) -> Bool {
        guard let presentation, let id = presentation.followID(at: selectionPosition) else { return false }
        let frames = bounds.entries.mapValues { viewport[$0] }
        let currentLine = presentation.currentLineIndex(at: selectionPosition).flatMap { bounds.rows[$0] }
        let visibleHeight = max(0, viewport.size.height - controlsOverlayHeight)
        if let frame = currentLine.map({ viewport[$0] }) ?? frames[id] {
            if frame.minY < 0 { return true }
            return frame.maxY <= visibleHeight && frame.midY < visibleHeight * 0.5
        }
        // Lazy rows outside the viewport may have no bounds; their order still locates the current line.
        guard let current = presentation.entries.firstIndex(where: { $0.id == id }),
            let firstVisible = presentation.entries.firstIndex(where: { (frames[$0.id]?.maxY ?? -.infinity) > 0 })
        else { return true }
        return current < firstVisible
    }

    private func lyricGroup(
        _ group: LyricsGroup, columnWidth: CGFloat, currentIndex: Int?, upcomingIndex: Int?,
        using proxy: ScrollViewProxy
    ) -> some View {
        let blurRadius = blur(for: group, currentIndex: currentIndex ?? upcomingIndex)
        return VStack(alignment: group.isTrailing ? .trailing : .leading, spacing: 6 * lyricScale) {
            lyricRow(
                group.lead,
                columnWidth: columnWidth,
                isTrailing: group.isTrailing,
                showSinger: group.showsSinger,
                currentIndex: currentIndex,
                upcomingIndex: upcomingIndex,
                blurRadius: blurRadius,
                using: proxy
            )
            ForEach(group.backgrounds) { row in
                lyricRow(
                    row,
                    columnWidth: columnWidth,
                    isTrailing: group.isTrailing,
                    showSinger: false,
                    currentIndex: currentIndex,
                    upcomingIndex: upcomingIndex,
                    blurRadius: blurRadius,
                    using: proxy
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: group.isTrailing ? .trailing : .leading)
    }

    @ViewBuilder
    private func lyricRow(
        _ row: LyricsRow,
        columnWidth: CGFloat,
        isTrailing: Bool,
        showSinger: Bool,
        currentIndex: Int?,
        upcomingIndex: Int?,
        blurRadius: CGFloat,
        using proxy: ScrollViewProxy
    ) -> some View {
        let isCurrent = row.index == currentIndex
        // Background vocals sweep word by word while they are sung, like the lead line.
        let isSinging =
            isCurrent || isSungAlong(row, currentIndex: currentIndex)
            || backgroundIsLit(row, currentIndex: currentIndex)
        let opacity = opacity(for: row, currentIndex: currentIndex)
        let translation = presentation?.translations[row.index]
        let seek: @MainActor (TimeInterval) -> Void = { time in
            resumeTask?.cancel()
            // The glide starts first; the player's seek (which flushes audio) runs on the next turn, so it can't
            // hold up the animation's first frames.
            resumeFollowing(at: time, using: proxy, explicitly: true)
            Task { @MainActor in onSeek(time) }
        }
        let wordSeek: @MainActor (TimeInterval) -> Void = { time in
            startSkim(to: time, lineStart: row.line.start)
            seek(time)
        }
        let content = LyricsLineContent(
            row: row,
            translation: translation,
            translationIsShown: translationsAreShown,
            columnWidth: columnWidth,
            isTrailing: isTrailing,
            showSinger: showSinger,
            isEmphasized: isSinging || isIntroLine(row.index, currentIndex: currentIndex, upcomingIndex: upcomingIndex),
            isActive: isSinging,
            opacity: opacity,
            blurRadius: blurRadius,
            color: isCurrent || (LyricsStyle.current == .soft && !contrast.isIncreased)
                ? .white : (artworkPalette?.primaryText ?? .white),
            clockSource: clockSource,
            stageIsVisible: isVisible && isOnStage && reveal.isShown && scenePhase == .active,
            isTimed: lyrics.timing != .plain,
            usesWordTiming: lyrics.timing == .word,
            isTabletLayout: isTabletLayout,
            lyricScale: lyricScale,
            reportsFirstRow: loadingIsActive && presentation?.entries.first?.id == .group(row.index),
            loadingProgress: presentation?.entries.first?.id == .group(row.index)
                ? loadingReveal?.firstRowProgress : nil,
            onWordSeek: lyrics.timing == .word ? wordSeek : nil
        )

        Group {
            if lyrics.timing != .plain, let start = row.line.start {
                Button {
                    seek(start)
                } label: {
                    content
                        .frame(maxWidth: .infinity, alignment: isTrailing ? .trailing : .leading)
                        .contentShape(.interaction, LyricsLineHitShape())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.accessibilityLabel(translation: translation))
                .accessibilityHint("Play from here")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .hoverEffect(.highlight, isEnabled: isTabletLayout)
            } else {
                content
                    .gesture(LyricsLineHold(isEnabled: onHoldLine != nil) { hold(row.index) })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.accessibilityLabel(translation: translation))
                    .accessibilityActions {
                        if let onHoldLine { Button("Share as a Picture") { onHoldLine(row.index) } }
                    }
            }
        }
        .modifier(
            revealEffect(
                for: row.index, fadesOnly: lyrics.timing == .plain,
                isFirstRow: presentation?.entries.first?.id == .group(row.index)
            )
        )
        .modifier(rippleEffect(for: row.index))
        .modifier(LyricsArrivalFade(arrivesMidWave: waveIsMoving))
        .anchorPreference(key: LyricsViewportBoundsPreference.self, value: .bounds) {
            LyricsViewportBounds(rows: [row.index: $0])
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            if visible { visibleRowIndices.insert(row.index) } else { visibleRowIndices.remove(row.index) }
            updateRippleVisibility(visible, order: presentation?.rowOrder(for: row.index))
        }
        .onDisappear {
            visibleRowIndices.remove(row.index)
            updateRippleVisibility(false, order: presentation?.rowOrder(for: row.index))
        }
    }

    /// The lyrics stop following the clock while they can't be seen.
    private var followingIsPaused: Bool { !isVisible || !isOnStage || !reveal.isShown || scenePhase != .active }

    private func prepareReveal() async {
        let isFirstReveal = previousReveal == nil
        let wasShown = previousReveal?.isShown ?? (rowsReveal.isShown && !rowsReveal.animatesOnMount)
        previousReveal = rowsReveal
        guard rowsReveal.isShown else {
            entranceOrder = nil
            entranceHasStarted = false
            return
        }
        guard rowsReveal.animates else {
            entranceOrder = [:]
            entranceHasStarted = true
            return
        }
        guard !wasShown else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        if isFirstReveal {
            withTransaction(transaction) {
                entranceOrder = nil
                entranceHasStarted = false
            }
            // A newly arrived lyric view must finish its initial scroll before choosing the visible rows.
            guard await LyricsReveal.waitForLayout(), !Task.isCancelled else { return }
        }
        withTransaction(transaction) {
            let indices = visibleRowIndices.sorted().filter {
                !loadingIsActive || presentation?.entries.first?.id != .group($0)
            }
            entranceOrder = Dictionary(
                uniqueKeysWithValues: indices.enumerated().map {
                    ($0.element, $0.offset)
                })
            entranceHasStarted = false
        }
        // Lay out the hidden rows at their starting offset before revealing them.
        guard await LyricsReveal.waitForLayout(), !Task.isCancelled else { return }
        entranceHasStarted = true
    }

    private func rippleEffect(for index: Int? = nil, isInterlude: Bool = false) -> LyricsRippleEffect {
        let order =
            index.flatMap {
                isInterlude ? presentation?.interludeRowOrder(for: $0) : presentation?.rowOrder(for: $0)
            } ?? (index == nil ? presentation?.creditsRowOrder : nil)
        let participates = !reduceMotion && rippleCurrentRow != nil && order.map { rippleRows.contains($0) } == true
        let delay: TimeInterval
        if let order, let current = rippleCurrentRow, let first = rippleRows.min() {
            delay = LyricsLineTransition.delay(forRow: order, currentRow: current, firstVisibleRow: first)
        } else {
            delay = 0
        }
        return LyricsRippleEffect(offset: rippleOffset, delay: delay, response: rippleResponse, animates: participates)
    }

    /// Every row from the top of the screen down, including those the move brings in from below: AMLL picks
    /// the wave's rows by where they'll be after the move. Left out, an entering row landed in place while the
    /// rows above were still sliding up, and they overlapped.
    private func joiningRippleRows(through current: Int?) -> Set<Int> {
        guard let first = visibleRippleRows.min(), let last = presentation?.creditsRowOrder else {
            return visibleRippleRows
        }
        return Set(first...max(first, last))
    }

    #if DEBUG
    /// `-SongbirdDebugLyricJumps`: taps the lead line three ahead, then three back, every 2.5 s, through the same path
    /// as a real tap, so a device trace can measure jumps without a finger.
    private func debugLyricJumps(using proxy: ScrollViewProxy) async {
        // `-SongbirdDebugLyricJumpsNext`: always the next line, like a tap on a word just below the sung one.
        // `-SongbirdDebugLyricJumpsAlternate`: one line forward, then one back, every 1.2 s while playing, to
        // reproduce jitter.
        let arguments = ProcessInfo.processInfo.arguments
        let nextOnly = arguments.contains("-SongbirdDebugLyricJumpsNext")
        let alternates = arguments.contains("-SongbirdDebugLyricJumpsAlternate")
        guard nextOnly || alternates || arguments.contains("-SongbirdDebugLyricJumps") else { return }
        let leads = lyrics.lines.indices.filter { lyrics.lines[$0].part == .lead && lyrics.lines[$0].start != nil }
        guard leads.count > 6 else { return }
        var forward = true
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(alternates ? 1200 : 2500)) } catch { return }
            // Only while the lyrics are on screen, as a listener's taps would be. `isVisible` is state, read fresh;
            // `reveal` would be the value this task started with, still hidden when the lyrics rise in.
            guard isVisible else { continue }
            let current = presentation?.currentLineIndex(at: selectionPosition) ?? leads[0]
            let position = leads.firstIndex { $0 >= current } ?? 0
            let step = nextOnly ? 1 : alternates ? (forward ? 1 : -1) : (forward ? 3 : -3)
            let target = leads[min(leads.count - 1, max(0, position + step))]
            guard let time = lyrics.lines[target].start else { continue }
            // Paused and playing jumps cost very differently, so the step says which it was.
            let playing = playbackClock.anchor.rate != 0
            DebugHitchProbe.mark((step > 0 ? "line forward" : "line back") + (playing ? "" : " paused"))
            resumeFollowing(at: time, using: proxy, explicitly: true)
            Task { @MainActor in
                // How long the seek holds the main thread; a playing seek stops the audio nodes synchronously.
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

    /// Whether a line-change wave is still moving rows, judged from the last line change.
    private var waveIsMoving: Bool {
        guard rippleCurrentRow != nil, let changed = lastLineChangeTime else { return false }
        return PlaybackTimingAnchor.currentHostTime - changed < 1.1
    }

    private func updateRippleVisibility(_ visible: Bool, order: Int?) {
        guard let order else { return }
        if visible { visibleRippleRows.insert(order) } else { visibleRippleRows.remove(order) }
    }

    /// A word tap ahead sweeps quickly up to the tapped word, word by word, instead of jumping there.
    /// A tap in a later line sweeps from that line's start; taps behind still jump.
    private func startSkim(to time: TimeInterval, lineStart: TimeInterval?) {
        skimTask?.cancel()
        let hostTime = LyricsFrameTime.hostTime
        let drawn = playbackClock.position(at: hostTime)
        skim = reduceMotion ? nil : LyricsSkim(from: max(drawn, lineStart ?? drawn), to: time, at: hostTime)
        guard let duration = skim?.duration else { return }
        skimTask = Task {
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            skim = nil
        }
    }

    private func cancelRipple() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            rippleIsPending = false
            rippleCurrentRow = nil
            rippleRows = []
            rippleOffset = 0
        }
    }

    private func revealEffect(
        for index: Int? = nil, fadesOnly: Bool = false, isFirstRow: Bool = false
    ) -> LyricsRevealEffect {
        if isFirstRow, loadingIsActive {
            return LyricsRevealEffect(isShown: reveal.isShown, opacityAnimation: SongbirdMotion.quickOut)
        }
        guard rowsReveal.isShown else {
            return LyricsRevealEffect(
                isShown: false,
                offset: loadingIsActive && !fadesOnly && !reduceMotion ? rowsReveal.rise : 0,
                opacityAnimation: SongbirdMotion.quickOut
            )
        }
        guard rowsReveal.animates else { return LyricsRevealEffect(isShown: true) }
        if rowsReveal.animatesOnMount, previousReveal == nil {
            return LyricsRevealEffect(isShown: false, offset: fadesOnly || reduceMotion ? 0 : rowsReveal.rise)
        }
        let order = index.flatMap { entranceOrder?[$0] }
        let participates = index == nil || order != nil
        let isShown = entranceOrder != nil && (!participates || entranceHasStarted)
        let lastOrder = max(0, (entranceOrder?.count ?? 0) - 1)
        let staggerOrder = fadesOnly ? lastOrder : (order ?? 0)
        let delay = reduceMotion ? 0 : rowsReveal.delay + Double(staggerOrder) * 0.05
        return LyricsRevealEffect(
            isShown: isShown,
            offset: !isShown && !fadesOnly && !reduceMotion ? rowsReveal.rise : 0,
            opacityAnimation: participates ? .easeOut(duration: reduceMotion ? 0.2 : 0.38).delay(delay) : nil,
            movementAnimation: entranceHasStarted && !fadesOnly && !reduceMotion
                ? .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.5).delay(delay) : nil
        )
    }

    private func blur(for group: LyricsGroup, currentIndex: Int?) -> CGFloat {
        guard contrast.allowsBlur, !isBrowsing, !reduceMotion, !dynamicTypeSize.isAccessibilitySize,
            lyrics.timing != .plain,
            let currentIndex,
            let distance = presentation?.distance(from: group, to: currentIndex)
        else { return 0 }
        #if DEBUG
        guard LyricsDebug.blursLines else { return 0 }
        #endif
        return CGFloat(min(distance, 4)) * 1.25
    }

    private func opacity(for row: LyricsRow, currentIndex: Int?) -> Double {
        let isBackground = row.line.part == .background
        if lyrics.timing == .plain { return isBackground ? contrast.lineOpacity(0.5) : 0.85 }
        let isActive =
            row.index == currentIndex || isSungAlong(row, currentIndex: currentIndex)
            || backgroundIsLit(row, currentIndex: currentIndex)
        if LyricsStyle.current == .soft {
            return contrast.lineOpacity(isActive ? LyricsStyle.softActiveOpacity : LyricsStyle.softInactiveOpacity)
        }
        return contrast.lineOpacity(
            isActive ? (isBackground ? 0.8 : 1) : (isBackground ? 0.3 : LyricsStyle.inactiveOpacity))
    }

    private func hold(_ line: Int) {
        guard !caughtMomentum else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onHoldLine?(line)
    }

    private func isSungAlong(_ row: LyricsRow, currentIndex: Int?) -> Bool {
        currentIndex != nil
            && presentation?.timeline.isSungAlong(lineIndex: row.index, at: selectionPosition) == true
    }

    /// A background vocal lights while it is sung and then stays lit, like its lead line, until another group
    /// becomes current. Dimming when its own end time passed cleared "(I know)" while the lead was still lit.
    private func backgroundIsLit(_ row: LyricsRow, currentIndex: Int?) -> Bool {
        guard row.line.part == .background, let currentIndex, let presentation else { return false }
        if presentation.timeline.isLineActive(lineIndex: row.index, at: selectionPosition) { return true }
        guard let start = row.line.start, start <= selectionPosition else { return false }
        return presentation.groupID(for: row.index) == presentation.groupID(for: currentIndex)
    }

    private func isIntroLine(_ index: Int, currentIndex: Int?, upcomingIndex: Int?) -> Bool {
        lyrics.timing != .plain && currentIndex == nil && presentation?.interlude(at: selectionPosition) == nil
            && index == upcomingIndex && index == presentation?.groups.first?.id
    }

    private var debugAllowsRipple: Bool {
        #if DEBUG
        LyricsDebug.ripples
        #else
        true
        #endif
    }

    private func scroll(to position: TimeInterval, using proxy: ScrollViewProxy, animated: Bool = true) {
        #if DEBUG
        guard LyricsDebug.scrolls else { return }
        #endif
        guard lyrics.timing != .plain,
            let id = presentation?.followID(at: position)
        else { return }
        if animated && !reduceMotion {
            proxy.scrollTo(id, anchor: dynamicTypeSize.isAccessibilitySize ? .top : readingAnchor)
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                proxy.scrollTo(id, anchor: dynamicTypeSize.isAccessibilitySize ? .top : readingAnchor)
            }
        }
    }

    private func scheduleResume(using proxy: ScrollViewProxy) {
        resumeTask?.cancel()
        guard !accessibilityInteractionIsActive else { return }
        resumeTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(4))
            } catch {
                return
            }
            guard isVisible, scrollIsIdle, !userIsScrolling else { return }
            resumeFollowing(using: proxy, explicitly: false)
        }
    }

    private func beginBrowsing() {
        cancelRipple()
        let wasBrowsing = isBrowsing
        following.beginBrowsing()
        if !wasBrowsing { onBrowsingChange(true) }
    }

    private func resumeFollowing(at targetPosition: TimeInterval? = nil, using proxy: ScrollViewProxy, explicitly: Bool)
    {
        cancelRipple()
        let wasBrowsing = isBrowsing
        let clockPosition = targetPosition ?? playbackClock.position(at: LyricsFrameTime.hostTime)
        let position = presentation?.selectionPosition(at: clockPosition) ?? clockPosition
        let index = presentation?.currentLineIndex(at: position)
        let isTap = targetPosition != nil
        let targetID = presentation?.scrollID(at: position)
        if isTap { tapTarget = targetID }
        // A tap glides every line together to its line instead of waving: a wave over several lines left rows
        // behind, pushed down, until they caught up.
        let animation: Animation? =
            isTap
            ? (reduceMotion ? LyricsLineTransition.fade : LyricsLineTransition.jump)
            : (reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.panel)
        withAnimation(animation) {
            if explicitly {
                following.followPlayback()
            } else {
                guard following.resumeAutomatically(accessibilityInteractionIsActive: accessibilityInteractionIsActive)
                else { return }
            }
            if wasBrowsing { onBrowsingChange(false) }
            selectionPosition = position
            scroll(to: position, using: proxy, animated: true)
        }
        if explicitly { announce(index) }
    }

    private func announce(_ index: Int?) {
        guard !announcementsAreSuppressed, let index, let presentation,
            presentation.lyrics.lines.indices.contains(index),
            following.shouldAnnounce(
                index, voiceOverIsRunning: voiceOverIsRunning,
                isVisible: isVisible && isOnStage && reveal.isShown && scenePhase == .active)
        else { return }
        let line = presentation.lyrics.lines[index]
        let original = LyricsRow.singerLabel(for: line.singer).map { "\($0), \(line.text)" } ?? line.text
        let label =
            presentation.translations[index].map { String(localized: "\(original), translation: \($0)") } ?? original
        UIAccessibility.post(notification: .announcement, argument: label)
    }
}

@MainActor
final class LyricsTranslationViewport {
    struct Frame: Equatable {
        let id: LyricsScrollID?
        let bounds: CGRect?
        var lineIndex: Int? = nil
    }

    struct Anchor {
        let id: LyricsScrollID
        let frame: CGRect
        let lineIndex: Int?
    }

    var scrollOffset: CGFloat = 0
    var currentFrame = Frame(id: nil, bounds: nil)
    var anchor: Anchor?
    var requestedTranslations: [Int: String] = [:]
    var revision = UUID()
    var transitionTask: Task<Void, Never>?
    var anchorMovement: Task<Void, Never>?

    static func animate(_ animation: Animation?, changes: () -> Void) async {
        await withCheckedContinuation { continuation in
            withAnimation(animation, completionCriteria: .removed) {
                changes()
            } completion: {
                continuation.resume()
            }
        }
    }
}

enum LyricsTranslationPhase: Equatable {
    case idle, translating, done, failed
}

struct LyricsFollowTranslationPill: View {
    let showsFollowButton: Bool
    let currentLineIsAbove: Bool
    let showsTranslationButton: Bool
    let isOn: Bool
    let phase: LyricsTranslationPhase
    let toggleFeedback: Int
    let failureFeedback: Int
    let foreground: Color
    let onFollow: @MainActor () -> Void
    let onToggle: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glassNamespace

    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? SongbirdMotion.quick : .spring(response: 0.3, dampingFraction: 0.85)
    }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 0) {
                if showsFollowButton {
                    Button(action: onFollow) {
                        // One arrow draws itself out and the other in. Faster than usual: lyrics thrown past the line
                        // being sung can ask for the next change before this one is through.
                        Image(systemName: currentLineIsAbove ? "arrow.up.to.line" : "arrow.down.to.line")
                            .font(.body.weight(.semibold))
                            .contentTransition(
                                reduceMotion ? .identity : .symbolEffect(.replace, options: .speed(1.5))
                            )
                            .animation(reduceMotion ? nil : .default, value: currentLineIsAbove)
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                            .accessibilityHidden(true)
                    }
                    .buttonStyle(.plain)
                    // The union draws one shape over both buttons: a capsule is a circle alone and a vertical pill
                    // together.
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectUnion(id: "lyrics", namespace: glassNamespace)
                    .glassEffectID("follow", in: glassNamespace)
                    .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
                    .accessibilityLabel("Back to current line")
                    .accessibilityHint("Resume scrolling and current-line announcements")
                    .transition(reduceMotion ? .opacity : .identity)
                }
                if showsTranslationButton {
                    LyricsTranslationButton(
                        isOn: isOn, isJoined: showsFollowButton, phase: phase, toggleFeedback: toggleFeedback,
                        failureFeedback: failureFeedback, foreground: foreground, glassNamespace: glassNamespace,
                        onToggle: onToggle
                    )
                    .transition(reduceMotion ? .opacity : .identity)
                }
            }
        }
        .animation(Self.animation(reduceMotion: reduceMotion), value: showsFollowButton)
        .animation(Self.animation(reduceMotion: reduceMotion), value: showsTranslationButton)
    }
}

private struct LyricsTranslationButton: View {
    let isOn: Bool
    /// Back to current line stands on top of it, in one capsule.
    let isJoined: Bool
    let phase: LyricsTranslationPhase
    let toggleFeedback: Int
    let failureFeedback: Int
    let foreground: Color
    let glassNamespace: Namespace.ID
    let onToggle: @MainActor () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsProgress = false

    private var isShowingProgress: Bool { showsProgress && phase == .translating }

    /// On, the button is bright glass with a dark glyph, as the system's own glass toggles show it. Half-strength
    /// white keeps the glass's depth: a faint tint read the same as off, and a near-opaque one (or a white disc
    /// inside the glass) looked flat, not like glass (compared on the simulator).
    private var glyph: Color { isOn ? Color.black.opacity(0.78) : foreground }

    /// Alone, the brightness is the button's own glass. Beside Back to current line the two stay one capsule of
    /// plain glass and the brightness is a bead inside the translate half: bright glass of its own can't share a
    /// shape, and as two fused beads the pair looks odd.
    private var isBrightGlass: Bool { isOn && !isJoined }

    private var glass: Glass {
        isBrightGlass ? .regular.tint(.white.opacity(0.5)).interactive() : .regular.interactive()
    }

    var body: some View {
        Button(action: onToggle) {
            ZStack {
                if isShowingProgress {
                    ProgressView()
                        .controlSize(.small)
                        .tint(glyph)
                } else {
                    Image(systemName: "translate")
                }
            }
            .font(.body.weight(.semibold))
            .symbolEffect(.bounce, options: .nonRepeating, value: toggleFeedback)
            .symbolEffect(.wiggle, options: .nonRepeating, value: failureFeedback)
            .symbolEffectsRemoved(reduceMotion)
            .contentTransition(.symbolEffect(.replace))
            .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isShowingProgress)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .foregroundStyle(glyph)
        .background {
            Circle()
                .fill(.white.opacity(isOn && isJoined ? 0.5 : 0))
                .padding(4)
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isOn)
        .glassEffect(glass, in: .capsule)
        .glassEffectUnion(id: isBrightGlass ? "translate" : "lyrics", namespace: glassNamespace)
        .glassEffectID("translate", in: glassNamespace)
        .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
        .accessibilityLabel(
            phase == .translating ? "Translating lyrics" : isOn ? "Hide translations" : "Show translations"
        )
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .task(id: phase) {
            showsProgress = false
            guard phase == .translating else { return }
            do {
                // Cached translations keep the symbol; only a longer request needs a spinner.
                try await Task.sleep(for: .milliseconds(150))
                try Task.checkCancellation()
                showsProgress = true
            } catch {
                return
            }
        }
    }
}

#Preview("Lyrics · Translation pill") {
    @Previewable @State var isBrowsing = true
    @Previewable @State var isOn = false
    @Previewable @State var toggleFeedback = 0
    LyricsFollowTranslationPill(
        showsFollowButton: isBrowsing, currentLineIsAbove: false,
        showsTranslationButton: true, isOn: isOn, phase: .done,
        toggleFeedback: toggleFeedback, failureFeedback: 0, foreground: LyricsPreview.palette.primaryText,
        onFollow: { isBrowsing = false },
        onToggle: {
            isOn.toggle()
            toggleFeedback += 1
        }
    )
    .foregroundStyle(LyricsPreview.palette.primaryText)
    .frame(width: 120, height: 160, alignment: .bottomLeading)
    .padding(16)
    .background(LyricsPreview.palette.background.gradient)
}

private struct LyricsTranslationFade: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
    }
}

private struct LyricsViewportBounds {
    var entries: [LyricsScrollID: Anchor<CGRect>] = [:]
    var rows: [Int: Anchor<CGRect>] = [:]
}

private struct LyricsViewportBoundsPreference: PreferenceKey {
    static var defaultValue: LyricsViewportBounds { LyricsViewportBounds() }

    static func reduce(value: inout LyricsViewportBounds, nextValue: () -> LyricsViewportBounds) {
        let next = nextValue()
        value.entries.merge(next.entries, uniquingKeysWith: { _, new in new })
        value.rows.merge(next.rows, uniquingKeysWith: { _, new in new })
    }
}

/// A row's entrance: shown or not, a rise, and how its fade and movement are timed.
struct LyricsRevealPlan: Equatable {
    struct Timing: Equatable {
        enum Curve: Equatable {
            /// SwiftUI's `easeOut`.
            case easeOut
            /// The entrance's `timingCurve(0.2, 0.8, 0.2, 1)`.
            case entrance
        }

        let curve: Curve
        let duration: TimeInterval
        var delay: TimeInterval = 0

        static func easeOut(duration: TimeInterval, delay: TimeInterval = 0) -> Timing {
            Timing(curve: .easeOut, duration: duration, delay: delay)
        }

        static func entrance(delay: TimeInterval) -> Timing { Timing(curve: .entrance, duration: 0.5, delay: delay) }

        var animation: Animation {
            let animation: Animation =
                switch curve {
                case .easeOut: .easeOut(duration: duration)
                case .entrance: .timingCurve(0.2, 0.8, 0.2, 1, duration: duration)
                }
            return delay > 0 ? animation.delay(delay) : animation
        }

        /// Progress through the animation after `elapsed` seconds, eased.
        func progress(after elapsed: TimeInterval) -> Double {
            let t = min(1, max(0, (elapsed - delay) / max(duration, 0.0001)))
            switch curve {
            case .easeOut: return Self.bezier(t, x1: 0, y1: 0, x2: 0.58, y2: 1)
            case .entrance: return Self.bezier(t, x1: 0.2, y1: 0.8, x2: 0.2, y2: 1)
            }
        }

        /// The cubic Bézier timing curve through (0, 0), (x1, y1), (x2, y2), (1, 1) at time `x`.
        private static func bezier(_ x: Double, x1: Double, y1: Double, x2: Double, y2: Double) -> Double {
            func sample(_ t: Double, _ a: Double, _ b: Double) -> Double {
                3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t
            }
            var low = 0.0
            var high = 1.0
            var t = x
            for _ in 0..<24 {
                let value = sample(t, x1, x2)
                if abs(value - x) < 1e-5 { break }
                if value < x { low = t } else { high = t }
                t = (low + high) / 2
            }
            return sample(t, y1, y2)
        }
    }

    var isShown: Bool
    var offset: CGFloat = 0
    var opacity: Timing?
    var movement: Timing?

    var effect: LyricsRevealEffect {
        LyricsRevealEffect(
            isShown: isShown, offset: offset, opacityAnimation: opacity?.animation,
            movementAnimation: movement?.animation
        )
    }
}

struct LyricsRevealEffect: ViewModifier {
    let isShown: Bool
    var offset: CGFloat = 0
    var opacityAnimation: Animation?
    var movementAnimation: Animation?

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .animation(opacityAnimation, value: isShown)
            .offset(y: offset)
            .animation(movementAnimation, value: offset)
    }
}

private struct LyricsRippleEffect: ViewModifier {
    let offset: CGFloat
    let delay: TimeInterval
    let response: TimeInterval
    let animates: Bool

    func body(content: Content) -> some View {
        content.animation(
            animates
                ? .spring(
                    response: response,
                    dampingFraction: LyricsLineTransition.dampingFraction
                ).delay(delay) : nil
        ) { row in
            row.modifier(LyricsRippleOffset(scrollOffset: offset, followedOffset: offset))
        }
    }
}

/// The real scroll jumps immediately; only its vertical compensation interpolates.
/// A row first built while a wave is moving starts transparent and fades in once the rows above have passed, so
/// it never sits on top of them; rows built at any other time show at once.
private struct LyricsArrivalFade: ViewModifier {
    @State private var isShown: Bool

    init(arrivesMidWave: Bool) {
        _isShown = State(initialValue: !arrivesMidWave)
    }

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .onAppear {
                guard !isShown else { return }
                withAnimation(.easeOut(duration: 0.3).delay(0.35)) { isShown = true }
            }
    }
}

private struct LyricsRippleOffset: AnimatableModifier, Sendable {
    let scrollOffset: CGFloat
    var followedOffset: CGFloat

    nonisolated var animatableData: CGFloat {
        get { followedOffset }
        set { followedOffset = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(y: scrollOffset - followedOffset)
    }
}

struct LyricsInterludeRow: View {
    /// How long the dots take to settle from the loading dots' look into the intro's.
    static let handoffDuration: TimeInterval = 0.5

    let interlude: LyricInterlude
    let clockSource: LyricsClockSource
    let stageIsVisible: Bool
    let isTabletLayout: Bool
    var loadingHandoff: LyricsLoadingHandoff?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.lyricsFrameDriver) private var frameDriver
    @ScaledMetric(relativeTo: .largeTitle) private var dotSize: CGFloat = 9
    @ScaledMetric(relativeTo: .largeTitle) private var lineHeight: CGFloat = 39
    @State var isVisible = false
    @State private var handoffIsComplete = false

    var body: some View {
        dots
            .frame(maxWidth: .infinity, minHeight: lineHeight * (isTabletLayout ? 50.0 / 39 : 1), alignment: .leading)
            .accessibilityHidden(true)
            .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
            .task(id: loadingHandoff) {
                guard let loadingHandoff else {
                    handoffIsComplete = true
                    return
                }
                let remaining = Self.handoffDuration - Date().timeIntervalSince(loadingHandoff.handedOffAt)
                if remaining > 0 {
                    handoffIsComplete = false
                    do {
                        try await Task.sleep(for: .seconds(remaining))
                    } catch {
                        return
                    }
                }
                handoffIsComplete = true
            }
    }

    private var dots: some View {
        LyricsClockTimeline(
            source: clockSource, paused: !isVisible || !stageIsVisible || frameDriver?.isResting == true,
            pausesWhenStopped: handoffIsComplete,
            // Every break of the song has its row, and each ran at the display's full rate for the whole song.
            movingRange: handoffIsComplete ? (interlude.start - 1)...(max(interlude.start, interlude.end) + 0.1) : nil
        ) { frame, date in
            let _ = DebugBodyCount.tick("LyricsBreakDots")
            let playbackClock = frame.clock
            let position = playbackClock.position(at: LyricsFrameTime.hostTime)
            let contrast = LyricsContrastStyle(isIncreased: colorSchemeContrast == .increased)
            // After the loading dots these start as those looked (bright, at rest size) and ease into the intro's
            // own brightness and breathing; nothing else is drawn in their place meanwhile.
            let handoffProgress =
                loadingHandoff.map { handoff -> Double in
                    let linear = min(1, max(0, date.timeIntervalSince(handoff.handedOffAt) / Self.handoffDuration))
                    return linear * linear * (3 - 2 * linear)
                } ?? 1
            // Outside its gap the row rests as three still dots, dimmed like the other lines, so the space
            // between lines reads as music instead of a hole; inside, they brighten and breathe.
            let activity = interlude.displayOpacity(at: position)
            let resting = contrast.lineOpacity(
                LyricsStyle.current == .soft ? LyricsStyle.softInactiveOpacity : LyricsStyle.inactiveOpacity
            )
            ZStack(alignment: .leading) {
                HStack(spacing: dotSize * 0.9) {
                    ForEach(0..<3) { index in
                        Circle()
                            .fill(.white)
                            .frame(width: dotSize, height: dotSize)
                            .opacity(
                                1 + (contrast.lineOpacity(interlude.dotOpacity(index, at: position)) - 1) * activity)
                    }
                }
                .scaleEffect(
                    1 + (interlude.displayScale(at: position, reduceMotion: reduceMotion) - 1) * activity
                        * handoffProgress,
                    anchor: .leading
                )
                .opacity(0.9 + (resting + (1 - resting) * activity - 0.9) * handoffProgress)
            }
            .transaction { $0.animation = nil }
        }
    }
}

struct LyricsCredits: View {
    let writtenBy: [String]
    let sourceName: String?
    let timing: Lyrics.Timing
    let color: Color

    @ScaledMetric(relativeTo: .footnote) private var fontSize: CGFloat = 13
    @ScaledMetric(relativeTo: .footnote) private var lineHeight: CGFloat = 18

    var writerCredit: String? {
        let names = writtenBy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let lastName = names.last else { return nil }
        let joined =
            names.count == 1
            ? lastName
            : String(
                localized: "\(names.dropLast().joined(separator: ", ")) & \(lastName)",
                comment: "List of songwriters, joining the final name.")
        return String(localized: "Written by \(joined)")
    }

    var sourceCredit: String {
        let timingName: String
        switch timing {
        case .word: timingName = String(localized: "word-timed")
        case .line: timingName = String(localized: "line-timed")
        case .plain: timingName = String(localized: "plain")
        }
        guard let source = sourceName?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else {
            return timingName
        }
        return String(localized: "Lyrics from \(source) · \(timingName)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let writerCredit { creditLine(writerCredit) }
            creditLine(sourceCredit)
        }
        .font(.system(size: fontSize, weight: .medium))
        .foregroundStyle(color.dimmed(0.6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func creditLine(_ credit: String) -> some View {
        let extraLeading = max(0, lineHeight - UIFont.systemFont(ofSize: fontSize, weight: .medium).lineHeight)
        return Text(credit)
            .lineSpacing(extraLeading)
            .padding(.vertical, extraLeading / 2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension LyricsLineTransition {
    static let animation = Animation.smooth(duration: duration)
    static let fade = Animation.easeOut(duration: 0.2)
    /// A tap or seek moves every line together on one soft spring, as Apple Music-style lyrics do; the
    /// staggered wave is for line-by-line playback.
    static let jump = Animation.spring(response: 0.63, dampingFraction: 0.83)
}

/// Extends a short line's tap area into the space below it without changing lyric spacing.
private struct LyricsLineHitShape: Shape {
    func path(in rect: CGRect) -> Path {
        var target = rect
        target.size.height = max(44, target.height)
        return Path(target)
    }
}

extension LyricsSweepTuning {
    /// The UserDefaults key for filling line-timed lyrics as the line plays.
    static let lineTimedKey = "lyricsSweepsLineTimed"
}

struct LyricsLineContent: View {
    /// Unselected parts keep their layout space so separate drawing layers share one row geometry.
    struct Parts: OptionSet, Hashable, Sendable {
        let rawValue: UInt8

        static let singer = Self(rawValue: 1 << 0)
        static let text = Self(rawValue: 1 << 1)
        static let translation = Self(rawValue: 1 << 2)
        static let all: Self = [.singer, .text, .translation]
    }

    let row: LyricsRow
    let translation: String?
    let translationIsShown: Bool
    let columnWidth: CGFloat
    let isTrailing: Bool
    let showSinger: Bool
    let isEmphasized: Bool
    let isActive: Bool
    let opacity: Double
    let blurRadius: CGFloat
    let color: Color
    let clockSource: LyricsClockSource
    let stageIsVisible: Bool
    let isTimed: Bool
    let usesWordTiming: Bool
    let isTabletLayout: Bool
    var parts: Parts = .all
    var lyricScale: CGFloat = 1
    var reportsFirstRow = false
    var loadingProgress: CGFloat?
    /// Off for rows a surface hosts one by one (the lyrics stage): such a row exists only while it is shown, and
    /// noting its own appearance in state drew every row twice whenever a song's lyrics were built
    /// (`-SongbirdDebugLyricRowChanges`).
    var tracksAppearance = true
    var onWordSeek: (@MainActor (TimeInterval) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @AppStorage(LyricsSweepTuning.lineTimedKey) private var sweepsLineTimed = false
    @ScaledMetric(relativeTo: .largeTitle) private var currentSize: CGFloat = 33
    @ScaledMetric(relativeTo: .title) private var lineSize: CGFloat = 30
    @ScaledMetric(relativeTo: .title3) private var backgroundSize: CGFloat = 19
    @ScaledMetric(relativeTo: .caption2) private var singerSize: CGFloat = 10
    @ScaledMetric(relativeTo: .largeTitle) private var currentLineHeight: CGFloat = 39
    @ScaledMetric(relativeTo: .title) private var lineHeight: CGFloat = 36
    @ScaledMetric(relativeTo: .title3) private var backgroundLineHeight: CGFloat = 24
    @ScaledMetric(relativeTo: .largeTitle) private var tabletCurrentSize: CGFloat = 42
    @ScaledMetric(relativeTo: .largeTitle) private var tabletLineSize: CGFloat = 34
    @ScaledMetric(relativeTo: .title2) private var tabletBackgroundSize: CGFloat = 24
    @ScaledMetric(relativeTo: .caption2) private var tabletSingerSize: CGFloat = 11
    @ScaledMetric(relativeTo: .largeTitle) private var tabletCurrentLineHeight: CGFloat = 50
    @ScaledMetric(relativeTo: .largeTitle) private var tabletLineHeight: CGFloat = 42
    @ScaledMetric(relativeTo: .title2) private var tabletBackgroundLineHeight: CGFloat = 30
    @State private var isVisible = false
    @State var wordFrames = LyricsWordFrameStore()

    private var isBackground: Bool { row.line.part == .background }
    private var fontSize: CGFloat {
        if isTabletLayout { return isBackground ? tabletBackgroundSize : tabletCurrentSize }
        return (isBackground ? backgroundSize : currentSize) * lyricScale
    }

    /// Inactive lines keep their size while the song is paused (pausing made them grow and shrink).
    private var textScale: CGFloat {
        if LyricsStyle.current == .soft {
            return !isTimed || isActive ? 1 : LyricsStyle.softInactiveScale
        }
        guard !isBackground, !isEmphasized else { return 1 }
        return restingTextScale
    }

    private var restingTextScale: CGFloat {
        if LyricsStyle.current == .soft { return LyricsStyle.softInactiveScale }
        return isTabletLayout ? tabletLineSize / tabletCurrentSize : lineSize / currentSize
    }

    private var opacityAnimation: Animation? {
        guard !reduceMotion else { return nil }
        guard LyricsStyle.current == .soft else { return .easeInOut(duration: 0.25) }
        return .easeInOut(duration: isActive ? LyricsStyle.softFadeIn : LyricsStyle.softFadeOut)
    }

    private var minimumLineHeight: CGFloat {
        if isTabletLayout {
            return isBackground ? tabletBackgroundLineHeight : (isTimed ? tabletCurrentLineHeight : tabletLineHeight)
        }
        return (isBackground ? backgroundLineHeight : (isTimed ? currentLineHeight : lineHeight)) * lyricScale
    }

    var body: some View {
        #if DEBUG
        let _ = LyricsDebug.printsRowChanges ? Self._printChanges() : ()
        #endif
        let emphasizesSize = LyricsStyle.current == .soft ? isActive : isEmphasized
        // The stack measures the translation below LyricsLineLayout, outside every lyric drawing effect.
        VStack(alignment: isTrailing ? .trailing : .leading, spacing: 4 * lyricScale) {
            Group {
                if reduceMotion && isTimed && !isBackground {
                    // Cross-fade between fixed sizes without moving the glyphs between them.
                    lineContent(animatesWords: emphasizesSize, scale: 1, reportsFirstRow: reportsFirstRow)
                        .opacity(emphasizesSize ? 1 : 0)
                        .overlay {
                            lineContent(animatesWords: !emphasizesSize, scale: restingTextScale)
                                .opacity(emphasizesSize ? 0 : 1)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                } else {
                    // One copy per line with an interpolated blur radius. Cross-fading stacked sharp and
                    // blurred copies doubled every edge for a moment at each line change, which read as the
                    // whole lyrics block jumping a point left and back.
                    lineContent(
                        animatesWords: blurRadius == 0 || row.hasTimedWords, scale: textScale,
                        reportsFirstRow: reportsFirstRow
                    )
                    .modifier(LyricsAnimatedBlur(radius: blurRadius))
                }
            }
            if let translation {
                Text(translation)
                    .font(.system(size: fontSize * 0.55, weight: isBackground ? .semibold : .bold))
                    .foregroundStyle(color)
                    .multilineTextAlignment(isTrailing ? .trailing : .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: isTrailing ? .trailing : .leading)
                    .contentShape(.rect)
                    .opacity(parts.contains(.translation) ? opacity * 0.6 * Double(loadingProgress ?? 1) : 0)
                    .animation(opacityAnimation, value: opacity)
                    .modifier(LyricsTranslationFade(isShown: translationIsShown))
                    .transition(.identity)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: isTrailing ? .trailing : .leading)
        .onAppear { if tracksAppearance { isVisible = true } }
        .onDisappear { if tracksAppearance { isVisible = false } }
    }

    private func lineContent(
        animatesWords: Bool, scale: CGFloat, reportsFirstRow: Bool = false
    ) -> some View {
        VStack(alignment: isTrailing ? .trailing : .leading, spacing: 4 * lyricScale) {
            if showSinger, let singer = row.singerLabel {
                Text(singer.uppercased())
                    .font(.system(size: isTabletLayout ? tabletSingerSize : singerSize * lyricScale, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(color.dimmed(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(parts.contains(.singer) ? Double(loadingProgress ?? 1) : 0)
            }
            LyricsLineLayout(
                columnWidth: columnWidth, maximumScale: max(1, restingTextScale),
                heightScale: isTimed ? 1 : textScale, minimumHeight: minimumLineHeight, isTrailing: isTrailing
            ) {
                lyricText(animatesWords: animatesWords, reportsFirstRow: reportsFirstRow)
                    .font(.system(size: fontSize, weight: isBackground ? .bold : .heavy))
                    // Kerning, not tracking: tracking turns ligatures off, which made Core Text copy the font
                    // for every word of a line each time it was measured (about a fifth of the player's stalls
                    // in a device trace). The two draw the same.
                    .kerning(isBackground ? 0 : -0.3)
                    .lineSpacing(lyricScale)
                    .foregroundStyle(color)
                    .multilineTextAlignment(isTrailing ? .trailing : .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(LyricsTextScaleEffect(scale: scale, isTrailing: isTrailing, reduceMotion: reduceMotion))
            }
            .opacity(parts.contains(.text) ? 1 : 0)
        }
    }

    @ViewBuilder
    private func lyricText(animatesWords: Bool, reportsFirstRow: Bool) -> some View {
        let drawsTimedWords = usesWordTiming && row.hasTimedWords
        // Empty timings still dim timed text; an unswept line must use plain drawing.
        let sweepsText = isTimed && (drawsTimedWords || sweepsLineTimed)
        let contrast = LyricsContrastStyle(isIncreased: colorSchemeContrast == .increased)
        let text = contrast.isIncreased && isActive && !drawsTimedWords ? row.text.underline() : row.text
        // The cached text owns layout; display-frame updates live entirely in its overlay.
        let content =
            text
            .hidden()
            // Give the renderer the wrapping proposal, rather than the hidden text's snug width.
            .frame(maxWidth: .infinity, alignment: isTrailing ? .trailing : .leading)
            #if DEBUG
        .border(LyricsDebug.showsBounds ? Color.green : .clear, width: 1)
            #endif
            .overlay(alignment: isTrailing ? .trailing : .leading) {
                LyricsLineText(
                    text: text,
                    words: row.line.text,
                    wrappingWidth: LyricsLayoutMetrics.wrappingWidth(
                        columnWidth: columnWidth, maximumScale: max(1, restingTextScale)),
                    isTrailing: isTrailing,
                    clockSource: clockSource,
                    isActive: isActive,
                    isTimed: sweepsText,
                    drawsTimedWords: drawsTimedWords,
                    wordFrames: wordFrames,
                    timings: drawsTimedWords ? row.timings : (sweepsText ? [row.lineTiming] : []),
                    wordInterval: drawsTimedWords ? row.wordInterval : nil,
                    animatesWords: animatesWords,
                    isVisible: stageIsVisible && (isVisible || !tracksAppearance),
                    color: color,
                    fontSize: fontSize,
                    fullOpacity: opacity,
                    increasedContrast: contrast.isIncreased,
                    reportsFirstRow: reportsFirstRow,
                    loadingProgress: loadingProgress
                )
            }
            .blendMode(
                LyricsStyle.current == .soft && isTimed && !isActive && !contrast.isIncreased ? .plusLighter : .normal
            )
            .opacity(opacity)
            .animation(opacityAnimation, value: opacity)

        if usesWordTiming, let lineStart = row.line.start, let onWordSeek {
            content
                .contentShape(.rect)
                // Consume the text tap before the surrounding button's line-start action.
                .highPriorityGesture(
                    SpatialTapGesture(coordinateSpace: .local).onEnded { tap in
                        let time = LyricsWordHit.start(
                            at: tap.location, frames: wordFrames.frames, lineStart: lineStart)
                        onWordSeek(time)
                    })
        } else {
            content
        }
    }
}

private struct LyricsTextScaleEffect: ViewModifier {
    let scale: CGFloat
    let isTrailing: Bool
    let reduceMotion: Bool

    @Environment(\.lyricsLayerSweep) private var layerSweep

    private static var springs: Bool {
        #if DEBUG
        !LyricsDebug.skipsLineScaleSpring
        #else
        true
        #endif
    }

    func body(content: Content) -> some View {
        if let layerSweep {
            // The layer renderer springs the row's size on Core Animation.
            content.background {
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .named(LyricsLayerSweepSink.space))
                    let target = LyricsLayerScale(
                        value: scale, anchor: CGPoint(x: isTrailing ? frame.maxX : frame.minX, y: frame.midY),
                        animates: LyricsStyle.current == .soft && !reduceMotion && Self.springs
                    )
                    Color.clear.onChange(of: target, initial: true) { layerSweep.scale = target }
                }
            }
        } else if LyricsStyle.current == .soft {
            content
                .scaleEffect(scale, anchor: isTrailing ? .trailing : .leading)
                .animation(
                    reduceMotion || !Self.springs
                        ? nil
                        : .spring(
                            response: LyricsStyle.softSizeResponse, dampingFraction: LyricsStyle.softSizeDamping
                        ), value: scale)
        } else {
            content.scaleEffect(scale, anchor: isTrailing ? .trailing : .leading)
        }
    }
}

private struct LyricsLineText: View {
    let text: Text
    /// The same words without their looks, for telling one line from another.
    let words: String
    let wrappingWidth: CGFloat
    let isTrailing: Bool
    let clockSource: LyricsClockSource
    let isActive: Bool
    let isTimed: Bool
    let drawsTimedWords: Bool
    let wordFrames: LyricsWordFrameStore
    let timings: [LyricsWordTiming]
    let wordInterval: Range<TimeInterval>?
    let animatesWords: Bool
    let isVisible: Bool
    let color: Color
    let fontSize: CGFloat
    let fullOpacity: Double
    let increasedContrast: Bool
    var reportsFirstRow = false
    var loadingProgress: CGFloat?

    @Environment(\.lyricsFrameDriver) private var frameDriver
    @Environment(\.lyricsLayerSweep) private var layerSweep
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = LyricsMotionState()
    @State private var motionWasPreviewing = false
    @State private var hasBeenActive = false
    @State private var boundsSink = LyricsFirstLineBoundsSink()
    private var firstLineBounds: CGRect { boundsSink.bounds }

    /// Reads the clock only for a line that can follow it, so lines that never sweep aren't rebuilt each time the
    /// player republishes it.
    private var timelineIsPaused: Bool {
        guard !sweepsInLayers, isTimed, animatesWords, isVisible, isActive || (hasBeenActive && wordInterval != nil)
        else { return true }
        let playbackClock = clockSource.clock
        return !followsWordClock(playbackClock)
            || (playbackClock.anchor.rate == 0 && playbackClock.skim == nil && motion.isSettled)
    }

    /// Core Animation draws this line's sweep. Reduce Motion, Increase Contrast and the loading reveal keep
    /// the Canvas, which draws them without per-frame motion.
    private var sweepsInLayers: Bool {
        layerSweep != nil && LyricsStyle.current == .soft && isTimed && animatesWords && !timings.isEmpty
            && !reduceMotion && !increasedContrast && loadingProgress == nil
    }

    private func followsWordClock(_ playbackClock: LyricsClock) -> Bool {
        if isActive { return true }
        guard hasBeenActive, let wordInterval else { return false }
        let position = playbackClock.position(at: LyricsFrameTime.hostTime)
        return wordInterval.contains(position)
    }

    var body: some View {
        let _ = DebugBodyCount.tick("LyricsLineText")
        #if DEBUG
        let _ = LyricsDebug.printsRowChanges ? Self._printChanges() : ()
        #endif
        // The text is laid out once, with a renderer that only sizes it; the sweep layer draws that same layout
        // every frame. Feeding the moving clock to the text's own renderer made SwiftUI lay the text out again on
        // every frame of every line that moved (about 28% of a lyric jump's main-thread time, seen as jitter).
        text
            .textRenderer(LyricsLineSizing(wrappingWidth: wrappingWidth))
            .fixedSize(horizontal: false, vertical: true)
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                if let anchored = layouts.first {
                    GeometryReader { geometry in
                        let origin = geometry[anchored.origin]
                        // Built from small helpers: one long expression here made the compiler give up.
                        LyricsSweepTimeline(driver: frameDriver, paused: timelineIsPaused) { date in
                            sweepContent(at: date, layout: anchored.layout, origin: origin)
                        }
                        wordFrameMeasurement(anchored.layout, origin: origin)
                        if let layerSweep {
                            layerSweepPublisher(
                                layerSweep, layout: anchored.layout, origin: origin,
                                frame: geometry.frame(in: .named(LyricsLayerSweepSink.space))
                            )
                        }
                    }
                }
            }
            .opacity(reduceMotion ? Double(loadingProgress ?? 1) : 1)
            .modifier(
                LyricsFirstRowReporter(isFirstRow: reportsFirstRow, value: .rect(firstLineBounds)) { anchor in
                    firstRowAnchor(anchor)
                }
            )
            .onChange(of: isActive, initial: true) {
                if isActive {
                    hasBeenActive = true
                    motion.reset()
                } else {
                    motion.pause()
                }
                updateMotion()
            }
            .onChange(of: isVisible && animatesWords) {
                motion.pause()
                updateMotion()
            }
            .onChange(of: reduceMotion) {
                motion.reset()
                updateMotion()
            }
            .onChange(of: timings) {
                hasBeenActive = isActive
                motion.reset()
                updateMotion()
            }
    }

    private func sweepContent(at date: Date, layout: Text.Layout, origin: CGPoint) -> some View {
        // Under the Core Animation sweep a line stands still whatever the time is. Asking for the time all the same
        // built every line of the song again each time the player renewed its clock, twice a second.
        let frame = sweepsInLayers ? nil : clockSource.frame
        let playbackClock = frame?.clock
        let follows = playbackClock.map(followsWordClock) ?? false
        let framePosition = renderedPosition(
            playbackClock?.position(at: LyricsFrameTime.hostTime) ?? 0, follows: follows)
        return LyricsSweepLayer(
            renderer: loadingRenderer(
                position: framePosition, followsWordClock: follows,
                previewsPosition: frame?.scrub.isPreviewing ?? false
            ), layout: layout, origin: origin
        )
        // Under the Core Animation sweep this row stands still, so its activation needs no per-frame redraw.
        .animation(
            reduceMotion || sweepsInLayers
                ? nil
                : .easeInOut(
                    duration: LyricsStyle.current == .soft
                        ? (isActive ? LyricsStyle.softFadeIn : LyricsStyle.softFadeOut) : 0.25), value: isActive
        )
        .onChange(of: date, initial: true) { updateMotion() }
        .onChange(of: playbackClock) { updateMotion() }
    }

    /// Well away from its words a line that isn't following the clock draws the same at any position, so there it
    /// gets one that stays put. A new renderer value makes SwiftUI lay the line's text out again (about seven
    /// measurements a line), so every visible line did that on each play, pause, seek, skip and pane switch.
    /// Near its words the real position stays: the sweep and glow still ease for a moment after the last word, and
    /// pinning to the exact end snapped a finished line's tail back when a tap moved to the next line.
    private func renderedPosition(_ position: TimeInterval, follows: Bool) -> TimeInterval {
        guard !follows else { return position }
        guard let wordInterval else { return 0 }
        return min(max(position, wordInterval.lowerBound - Self.settleTime), wordInterval.upperBound + Self.settleTime)
    }

    /// Longer than any easing at a line's edges (the soft fade out is 0.45 s).
    private static let settleTime: TimeInterval = 2

    @ViewBuilder
    private func wordFrameMeasurement(_ layout: Text.Layout, origin: CGPoint) -> some View {
        if drawsTimedWords {
            let measurement = LyricsWordLayoutMeasurement(
                layout: layout, origin: origin, wrappingWidth: wrappingWidth, isTrailing: isTrailing
            )
            Color.clear
                .onChange(of: measurement, initial: true) {
                    loadingRenderer(position: 0, followsWordClock: false).renderer
                        .recordWordFrames(layout: measurement.layout, origin: measurement.origin)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func loadingRenderer(
        position: TimeInterval, followsWordClock: Bool, previewsPosition: Bool = false
    ) -> LyricsLoadingTextRenderer<LyricsWordRenderer> {
        // With Core Animation sweeping, this row stands still under it: every word unsung while the line is current,
        // every word sung as it fades out, so the hand-over never flashes the whole line lit.
        let stillPosition: TimeInterval? = sweepsInLayers ? (isActive || !hasBeenActive ? -1e9 : 1e9) : nil
        let wordRenderer = LyricsWordRenderer(
            wrappingWidth: wrappingWidth,
            position: stillPosition ?? position,
            values: stillPosition != nil
                ? timings.map { _ in .unsung }
                : previewsPosition ? timings.map { $0.target(at: position) } : motion.values,
            timings: timings,
            activation: (LyricsStyle.current == .soft ? isActive : followsWordClock) ? 1 : 0,
            reduceMotion: reduceMotion,
            isTimed: isTimed,
            drawsTimedWords: drawsTimedWords,
            wordFrames: wordFrames,
            isTrailing: isTrailing,
            color: color,
            fontSize: fontSize,
            fullOpacity: fullOpacity,
            increasedContrast: increasedContrast,
            sweepEdge: LyricsSweepTuning.edge,
            sweepSmoothing: LyricsSweepTuning.smoothing
        )
        let progress: CGFloat = reduceMotion ? 1 : (loadingProgress ?? 1)
        return LyricsLoadingTextRenderer(
            renderer: wordRenderer, progress: progress, onFirstLineBounds: reportsFirstRow ? boundsSink.report : nil
        )
    }

    @ViewBuilder
    private func layerSweepPublisher(
        _ sink: LyricsLayerSweepSink, layout: Text.Layout, origin: CGPoint, frame: CGRect
    ) -> some View {
        let key = LyricsLayerSweepPublication(
            layout: layout, origin: origin, frame: frame, isActive: isActive, eligible: sweepsInLayers,
            timings: timings, fontSize: fontSize, wrappingWidth: wrappingWidth, displayScale: displayScale,
            color: color
        )
        Color.clear
            .onChange(of: key, initial: true) {
                // A line that has never been current shows no sweep, so it needs no model yet: building one for
                // every row of a new song resolved each line's whole text again (44 ms of the 711 ms that rows
                // cost in a phone trace). Becoming current changes `key` and runs this again, and
                // from then on the model is kept, so the sweep can fade out.
                guard key.eligible, isActive || sink.model != nil else {
                    if sink.model != nil { sink.model = nil }
                    return
                }
                sink.model = layerSweepModel(layout: layout, origin: origin, frame: frame)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func layerSweepModel(layout: Text.Layout, origin: CGPoint, frame: CGRect) -> LyricsLayerSweepModel {
        let renderer = poseRenderer(sung: false)
        let sweep = renderer.measuredSweep(layout: layout)
        var runs: [LyricsLayerSweepModel.Run] = []
        var advance: CGFloat = 0
        var lineCount = 0
        for (lineIndex, line) in layout.enumerated() {
            lineCount = lineIndex + 1
            let alignment = renderer.alignmentOffset(for: line)
            let lineRect = line.typographicBounds.rect
            for run in line {
                let rect = run.typographicBounds.rect
                let timing = renderer.motionIndex(for: run).flatMap { timings.indices.contains($0) ? timings[$0] : nil }
                runs.append(
                    LyricsLayerSweepModel.Run(
                        rect: rect.offsetBy(dx: alignment, dy: 0), lineSpan: lineRect.minY...lineRect.maxY,
                        advance: advance, timing: timing,
                        segment: LyricsSoftMotion.sourceSegment(at: Double(advance), segments: sweep.segments),
                        lineIndex: lineIndex
                    ))
                advance += rect.width
            }
        }
        let padding = LyricsWordRenderer.drawingRoom
        let canvas = CGRect(
            x: frame.minX - padding.leading, y: frame.minY - padding.top,
            width: frame.width + padding.leading + padding.trailing, height: frame.height + padding.top + padding.bottom
        )
        var hasher = Hasher()
        for value in [
            canvas.minX, canvas.minY, canvas.width, canvas.height, fontSize, wrappingWidth, displayScale, advance,
        ] {
            hasher.combine(value)
        }
        hasher.combine(runs.count)
        // The words themselves: writing out the whole `Text` for this took 4.5 ms of each turn of the phone.
        hasher.combine(words)
        for timing in timings {
            hasher.combine(timing.start)
            hasher.combine(timing.end)
        }
        hasher.combine(color)
        let scale = displayScale
        let separation = fontSize
        let poseHeight = canvas.height + CGFloat(max(0, lineCount - 1)) * separation
        return LyricsLayerSweepModel(
            runs: runs, textOrigin: CGPoint(x: frame.minX + origin.x, y: frame.minY + origin.y), canvasFrame: canvas,
            segments: sweep.segments, width: sweep.width, fontSize: fontSize,
            edge: fontSize * LyricsSweepTuning.edge, smoothing: LyricsSweepTuning.smoothing, timings: timings,
            isActive: isActive, clockSource: clockSource, poseKey: hasher.finalize(), lineSeparation: separation,
            renderPose: {
                [
                    poseUnsung = poseRenderer(sung: false, lineSeparation: separation),
                    poseSung = poseRenderer(sung: true, lineSeparation: separation)
                ] sung in
                let pose = sung ? poseSung : poseUnsung
                let content = Canvas { context, _ in
                    context.translateBy(x: origin.x + padding.leading, y: origin.y + padding.top)
                    pose.draw(layout: layout, in: &context)
                }
                .frame(width: canvas.width, height: poseHeight)
                let imageRenderer = ImageRenderer(content: content)
                imageRenderer.scale = scale
                imageRenderer.isOpaque = false
                return imageRenderer.cgImage
            }
        )
    }

    /// The line with every word unsung or sung, standing still: the stills Core Animation slices and moves.
    private func poseRenderer(sung: Bool, lineSeparation: CGFloat = 0) -> LyricsWordRenderer {
        var renderer = LyricsWordRenderer(
            wrappingWidth: wrappingWidth,
            position: sung ? 1e9 : -1e9,
            values: timings.map { _ in .unsung },
            timings: timings,
            activation: 1,
            reduceMotion: false,
            isTimed: isTimed,
            drawsTimedWords: drawsTimedWords,
            wordFrames: wordFrames,
            isTrailing: isTrailing,
            color: color,
            fontSize: fontSize,
            fullOpacity: fullOpacity,
            increasedContrast: false,
            sweepEdge: LyricsSweepTuning.edge,
            sweepSmoothing: LyricsSweepTuning.smoothing,
            isPose: true
        )
        renderer.lineSeparation = lineSeparation
        return renderer
    }

    private func firstRowAnchor(_ anchor: Anchor<CGRect>) -> LyricsFirstRowAnchor? {
        reportsFirstRow && !firstLineBounds.isEmpty ? LyricsFirstRowAnchor(bounds: anchor) : nil
    }

    private func updateMotion() {
        let frame = clockSource.frame
        let playbackClock = frame.clock
        // Core Animation draws the sweep from its own times; nothing reads the springs beside it.
        guard !sweepsInLayers, followsWordClock(playbackClock), isTimed, animatesWords, isVisible, !reduceMotion
        else { return }
        let hostTime = PlaybackTimingAnchor.currentHostTime
        let position = playbackClock.position(at: LyricsFrameTime.hostTime)
        let targets = timings.map { $0.target(at: position) }
        withTransaction(Transaction(animation: nil)) {
            if frame.scrub.isPreviewing || motionWasPreviewing {
                // Frozen preview targets have no spring history, including when scrubbing backward. Keep the
                // returning clock at rest too: a cancelled forward scrub must release the later words' lifts.
                motionWasPreviewing = frame.scrub.isPreviewing
                motion.reset()
                motion.advance(toward: targets, at: hostTime - 10)
            }
            motion.advance(toward: targets, at: hostTime)
        }
    }
}

/// Sizes a lyric line exactly as `LyricsWordRenderer` would and draws nothing: `LyricsSweepLayer` draws the line from
/// the same layout, so the line's text is laid out once rather than on every frame its sweep moves.
private struct LyricsLineSizing: TextRenderer {
    let wrappingWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize {
        LyricsWordRenderer.lineSize(proposal: proposal, text: text, wrappingWidth: wrappingWidth)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {}
}

/// Draws a lyric line's words, sweep, lift and glow from its laid-out text on a canvas that redraws each frame without
/// laying the text out again. Its activation and loading progress animate here, on the layer, not on the text.
private struct LyricsSweepLayer: View, @preconcurrency Animatable {
    var renderer: LyricsLoadingTextRenderer<LyricsWordRenderer>
    let layout: Text.Layout
    let origin: CGPoint

    var animatableData: LyricsLoadingTextRenderer<LyricsWordRenderer>.AnimatableData {
        get { renderer.animatableData }
        set { renderer.animatableData = newValue }
    }

    var body: some View {
        let padding = LyricsWordRenderer.drawingRoom
        Canvas(rendersAsynchronously: LyricsStageDebug.drawsLinesAsynchronously) { context, _ in
            context.translateBy(x: origin.x + padding.leading, y: origin.y + padding.top)
            renderer.draw(layout: layout, in: &context)
        }
        // Expand only the drawing surface; the text's proposal and its hit geometry stay unchanged.
        .padding(.top, -padding.top)
        .padding(.leading, -padding.leading)
        .padding(.bottom, -padding.bottom)
        .padding(.trailing, -padding.trailing)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Reserves the full text height so emphasis cannot move neighboring rows.
private struct LyricsLineLayout: Layout {
    let columnWidth: CGFloat
    let maximumScale: CGFloat
    let heightScale: CGFloat
    let minimumHeight: CGFloat
    let isTrailing: Bool

    struct Cache {
        var width: CGFloat?
        var size: CGSize?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = LyricsLayoutMetrics.lineWidth(proposedWidth: proposal.width, columnWidth: columnWidth)
        let wrappingWidth = LyricsLayoutMetrics.wrappingWidth(columnWidth: width, maximumScale: maximumScale)
        let size = unscaledSize(width: wrappingWidth, subviews: subviews, cache: &cache)
        return CGSize(
            width: width,
            height: max(minimumHeight, size.height * heightScale)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let width = LyricsLayoutMetrics.lineWidth(proposedWidth: bounds.width, columnWidth: columnWidth)
        subviews.first?.place(
            at: CGPoint(x: isTrailing ? bounds.minX + width : bounds.minX, y: bounds.midY),
            anchor: isTrailing ? .trailing : .leading,
            proposal: ProposedViewSize(
                width: LyricsLayoutMetrics.wrappingWidth(columnWidth: width, maximumScale: maximumScale), height: nil)
        )
    }

    private func unscaledSize(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> CGSize {
        if cache.width == width, let size = cache.size { return size }
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
        cache.width = width
        cache.size = size
        return size
    }
}

struct LyricsWordTiming: TextAttribute, Equatable {
    let start: TimeInterval
    let end: TimeInterval
    var motionIndex: Int = 0
    var letterIndex: Int?
    var letterCount: Int = 0

    func target(at position: TimeInterval) -> LyricsMotionValues {
        let progress = LyricsMotion.wordProgress(start: start, end: end, at: position)
        if let letterIndex {
            return LyricsMotionTargets.letter(wordProgress: progress, index: letterIndex, count: letterCount)
        }
        return LyricsMotionTargets.word(progress: progress)
    }
}

/// Keeps tap geometry out of the display-frame update cycle.
@MainActor
final class LyricsWordFrameStore {
    private(set) var frames: [LyricsWordHit.Frame] = []

    func update(_ newFrames: [LyricsWordHit.Frame]) {
        if frames != newFrames { frames = newFrames }
    }
}

private struct LyricsLayerSweepPublication: Equatable {
    let layout: Text.Layout
    let origin: CGPoint
    let frame: CGRect
    let isActive: Bool
    let eligible: Bool
    let timings: [LyricsWordTiming]
    let fontSize: CGFloat
    let wrappingWidth: CGFloat
    let displayScale: CGFloat
    let color: Color
}

private struct LyricsWordLayoutMeasurement: Equatable {
    let layout: Text.Layout
    let origin: CGPoint
    let wrappingWidth: CGFloat
    let isTrailing: Bool
}

/// Cached glyphs keep their layout; playback time changes only masks and visual transforms.
private struct LyricsEdgeMask: ViewModifier {
    let mask: LinearGradient

    @ViewBuilder func body(content: Content) -> some View {
        #if DEBUG
        if LyricsDebug.masksEdges { masked(content) } else { content }
        #else
        masked(content)
        #endif
    }

    private func masked(_ content: Content) -> some View {
        let sideRoom = max(LyricsDrawingRoom.leading, LyricsDrawingRoom.trailing)
        // Preserve the vertical viewport fade without trimming shadows at an unpadded tablet column's sides.
        return
            content
            .padding(.horizontal, sideRoom)
            .mask { mask }
            .padding(.horizontal, -sideRoom)
    }
}

/// A blur whose radius interpolates frame by frame (SwiftUI's own blur radius doesn't animate).
private struct LyricsAnimatedBlur: AnimatableModifier, Sendable {
    var radius: CGFloat

    nonisolated var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func body(content: Content) -> some View {
        content.blur(radius: max(0, radius))
    }
}

private struct LyricsWordRenderer: TextRenderer {
    let wrappingWidth: CGFloat
    let position: TimeInterval
    let values: [LyricsMotionValues]
    let timings: [LyricsWordTiming]
    var activation: Double
    let reduceMotion: Bool
    let isTimed: Bool
    let drawsTimedWords: Bool
    let wordFrames: LyricsWordFrameStore
    let isTrailing: Bool
    let color: Color
    let fontSize: CGFloat
    let fullOpacity: Double
    let increasedContrast: Bool
    let sweepEdge: Double
    let sweepSmoothing: TimeInterval
    /// A still for the Core Animation sweep: no lift and no glow, which the layers add per frame.
    var isPose = false
    /// Extra space between wrapped lines in a pose image, so each line's slice can reach past its line box for letter
    /// tails and lift without picking up its neighbors' letters (a y's tail was cut, a g left a seam).
    var lineSeparation: CGFloat = 0

    /// White to clear along a smoothstep, so the feather has no visible start or end.
    private static let feather = Gradient(
        stops: (0...6).map { step in
            let x = Double(step) / 6
            return Gradient.Stop(color: .white.opacity(1 - x * x * (3 - 2 * x)), location: x)
        })

    var animatableData: Double {
        get { activation }
        set { activation = newValue }
    }

    /// Canvas overflow includes the held-letter shadow's full blur on every side.
    static let drawingRoom = EdgeInsets(
        top: LyricsDrawingRoom.top, leading: LyricsDrawingRoom.leading,
        bottom: LyricsDrawingRoom.bottom, trailing: LyricsDrawingRoom.trailing
    )

    // Horizontal text-renderer padding changes wrapping; only the Canvas gets the side room.
    var displayPadding: EdgeInsets {
        EdgeInsets(top: Self.drawingRoom.top, leading: 0, bottom: Self.drawingRoom.bottom, trailing: 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize {
        Self.lineSize(proposal: proposal, text: text, wrappingWidth: wrappingWidth)
    }

    static func lineSize(proposal: ProposedViewSize, text: TextProxy, wrappingWidth: CGFloat) -> CGSize {
        let width = LyricsLayoutMetrics.lineWidth(proposedWidth: proposal.width, columnWidth: wrappingWidth)
        let size = text.sizeThatFits(ProposedViewSize(width: width, height: nil))
        // Fill the wrapping width: the text aligns its lines across this width, so a snug frame pinned to
        // the trailing edge would push right-aligned (duet) lines past the screen by the difference.
        return CGSize(width: width, height: size.height)
    }

    @MainActor
    func recordWordFrames(layout: Text.Layout, origin: CGPoint) {
        var frames: [Int: LyricsWordHit.Frame] = [:]
        for line in layout {
            let offset = alignmentOffset(for: line)
            for run in line {
                guard let timing = run[LyricsWordTiming.self] else { continue }
                // Held letters have separate motion indices but belong to the same word.
                let index = timing.motionIndex - (timing.letterIndex ?? 0)
                let rect = run.typographicBounds.rect.offsetBy(dx: origin.x + offset, dy: origin.y)
                let bounds = frames[index].map { $0.rect.union(rect) } ?? rect
                frames[index] = LyricsWordHit.Frame(start: timing.start, rect: bounds)
            }
        }
        wordFrames.update(frames.sorted { $0.key < $1.key }.map(\.value))
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        #if DEBUG
        if LyricsDebug.showsBounds {
            // Red: each line where it is drawn. Blue: the intended wrapping width from the renderer's origin.
            for line in layout {
                var lineContext = context
                lineContext.translateBy(x: alignmentOffset(for: line), y: 0)
                lineContext.stroke(Path(line.typographicBounds.rect), with: .color(.red), lineWidth: 1)
            }
            context.stroke(
                Path(CGRect(x: 0, y: -3, width: wrappingWidth, height: 3)), with: .color(.blue), lineWidth: 3)
        }
        #endif
        if LyricsStyle.current == .soft {
            drawSoft(layout: layout, in: &context)
            return
        }
        let contrast = LyricsContrastStyle(isIncreased: increasedContrast)
        let unsungOpacity = increasedContrast ? contrast.unsungWordOpacity(fullOpacity: fullOpacity) : 0.5
        var widths: [Int: CGFloat] = [:]
        var bounds: [Int: CGRect] = [:]
        if isTimed, activation > 0 {
            for line in layout {
                for run in line {
                    guard let index = motionIndex(for: run) else { continue }
                    let rect = run.typographicBounds.rect
                    widths[index, default: 0] += rect.width
                    bounds[index] = bounds[index].map { $0.union(rect) } ?? rect
                }
            }
        }
        var offsets: [Int: CGFloat] = [:]
        for (lineIndex, line) in layout.enumerated() {
            var context = context
            context.translateBy(x: alignmentOffset(for: line), y: CGFloat(lineIndex) * lineSeparation)
            for run in line {
                guard isTimed, activation > 0 else {
                    context.draw(run, options: .disablesSubpixelQuantization)
                    continue
                }
                guard let index = motionIndex(for: run), timings.indices.contains(index) else {
                    var dimmed = context
                    dimmed.opacity *= 1 + (unsungOpacity - 1) * activation
                    dimmed.draw(run, options: .disablesSubpixelQuantization)
                    continue
                }
                let timing = timings[index]
                let value = values.indices.contains(index) ? values[index] : .unsung
                // The sweep is drawn straight from the playback clock: a spring here trails the song
                // (~80 ms behind, more at each word's start). Springs only soften the lift and glow.
                let progress =
                    reduceMotion
                    ? LyricsMotion.wordProgress(start: timing.start, end: timing.end, at: position, reduceMotion: true)
                    : timing.target(at: position).progress
                let offset = offsets[index, default: 0]
                offsets[index] = offset + run.typographicBounds.rect.width
                var transformed = context
                let rect = bounds[index] ?? run.typographicBounds.rect
                let height = reduceMotion ? 0 : value.height * fontSize * activation
                // Words never change size (any scale moves their edges sideways and reads as jitter);
                // they only lift and glow.
                transformed.translateBy(x: 0, y: height)
                let glow = reduceMotion || increasedContrast ? 0 : value.glow * activation
                if glow > 0 {
                    let isLetter = timing.letterIndex != nil
                    var glowing = transformed
                    // Composite the sweep first, then cast its shadow separately into the full Canvas.
                    glowing.addFilter(
                        .shadow(
                            color: .white.opacity((isLetter ? 1 : 0.35) * glow), radius: 4 + (isLetter ? 6 : 2) * glow,
                            options: [.shadowOnly, .disablesGroup]
                        ))
                    glowing.drawLayer { source in
                        draw(
                            run, progress: progress, width: widths[index] ?? rect.width, offset: offset,
                            unsungOpacity: unsungOpacity, in: &source)
                    }
                }
                draw(
                    run, progress: progress, width: widths[index] ?? rect.width, offset: offset,
                    unsungOpacity: unsungOpacity, in: &transformed)
            }
        }
    }

    private func drawSoft(layout: Text.Layout, in context: inout GraphicsContext) {
        guard isTimed, activation > 0 else {
            for (lineIndex, line) in layout.enumerated() {
                var aligned = context
                aligned.translateBy(x: alignmentOffset(for: line), y: CGFloat(lineIndex) * lineSeparation)
                for run in line { aligned.draw(run, options: .disablesSubpixelQuantization) }
            }
            return
        }
        let contrast = LyricsContrastStyle(isIncreased: increasedContrast)
        let unsungOpacity =
            increasedContrast ? contrast.unsungWordOpacity(fullOpacity: fullOpacity) : LyricsStyle.softUnsungOpacity
        let sweep = measuredSweep(layout: layout)
        let edge = fontSize * sweepEdge
        // Each run's place, lift and glow, worked out once and drawn twice: a dim pass and a lit pass.
        struct Placed {
            let run: Text.Layout.Run
            let rect: CGRect
            /// The run's own wrapped line, top to bottom, so its mask never reaches into the line above or below.
            let lineSpan: ClosedRange<CGFloat>
            let offset: CGSize
            let advance: CGFloat
            let timing: LyricsWordTiming?
            let glow: Double
            /// Where the lit part ends, in the run's own coordinates.
            let lit: CGFloat
            let feather: CGFloat
        }
        var placed: [Placed] = []
        var advance: CGFloat = 0
        // One edge for the whole line, as the layer renderer moves it.
        let lineMask =
            sweep.segments.isEmpty
            ? nil
            : LyricsSoftMotion.lineMask(
                at: position, segments: sweep.segments, lineWidth: sweep.width, edgeWidth: Double(edge),
                smoothing: sweepSmoothing
            )
        for (lineIndex, line) in layout.enumerated() {
            let alignment = alignmentOffset(for: line)
            let lineRect = line.typographicBounds.rect
            // Poses spread wrapped lines apart; everywhere else this is zero.
            let separation = CGFloat(lineIndex) * lineSeparation
            for run in line {
                let rect = run.typographicBounds.rect
                let timing = motionIndex(for: run).flatMap { timings.indices.contains($0) ? timings[$0] : nil }
                var lift: CGFloat = 0
                var glow = 0.0
                if let timing, !reduceMotion, !isPose {
                    let isLetter = timing.letterIndex != nil
                    let value = values.indices.contains(timing.motionIndex) ? values[timing.motionIndex] : .unsung
                    let height =
                        isLetter
                        ? value.height : LyricsSoftMotion.wordHeight(start: timing.start, end: timing.end, at: position)
                    lift = height * fontSize * activation
                    if isLetter, !increasedContrast { glow = value.glow }
                }
                let mask = lineMask
                placed.append(
                    Placed(
                        run: run, rect: rect, lineSpan: lineRect.minY...lineRect.maxY,
                        offset: CGSize(width: alignment, height: lift + separation),
                        advance: advance, timing: timing, glow: glow,
                        lit: rect.minX + CGFloat(mask?.lowerBound ?? -Double(edge)) - advance,
                        feather: CGFloat(mask.map { $0.upperBound - $0.lowerBound } ?? Double(edge))
                    ))
                advance += rect.width
            }
        }
        // Two offscreen layers per line instead of two per word each frame: the per-word layers and masks were
        // most of the lyrics' render passes and font work on device.
        // Glyph drawing is most of the sweep's main-thread time, every frame. A sung run is covered by its lit copy
        // and an unsung one has none, so each run is drawn twice only while the sweep's edge crosses it.
        func isFullyLit(_ item: Placed) -> Bool { !reduceMotion && item.lit >= item.rect.maxX }
        func isUnlit(_ item: Placed) -> Bool { !reduceMotion && item.lit + item.feather <= item.rect.minX }
        context.drawLayer { layer in
            layer.opacity *= 1 + (unsungOpacity - 1) * activation
            for item in placed where !isFullyLit(item) {
                var moved = layer
                moved.translateBy(x: item.offset.width, y: item.offset.height)
                moved.draw(item.run, options: .disablesSubpixelQuantization)
            }
        }
        // Shadows stay on the full Canvas; the lit layer's wrapped-line mask applies only to glyph fill.
        for item in placed where item.glow > 0 {
            var glowing = context
            glowing.translateBy(x: item.offset.width, y: item.offset.height)
            glowing.addFilter(
                .shadow(
                    color: .white.opacity(item.glow * activation), radius: 4 + 6 * item.glow,
                    options: [.shadowOnly, .disablesGroup]
                ))
            glowing.draw(item.run, options: .disablesSubpixelQuantization)
        }
        context.drawLayer { layer in
            if !reduceMotion {
                // Each source word owns its feather and timestamps, including during overlapping words.
                layer.clipToLayer { mask in
                    for item in placed where !isUnlit(item) {
                        let lit = item.lit
                        // A little headroom for accents and the rising words, but only within this wrapped line. A
                        // pose's lines are spread apart, so its mask also keeps the tails of g, y and p, which it
                        // would cut.
                        let below = isPose && lineSeparation > 0 ? fontSize * 0.45 : 0
                        let span = CGRect(
                            x: item.rect.minX, y: item.lineSpan.lowerBound - fontSize * 0.15,
                            width: item.rect.width,
                            height: item.lineSpan.upperBound - item.lineSpan.lowerBound + fontSize * 0.15 + below
                        ).offsetBy(dx: item.offset.width, dy: item.offset.height)
                        mask.fill(
                            Path(span),
                            with: .linearGradient(
                                Self.feather,
                                startPoint: CGPoint(x: lit + item.offset.width, y: span.midY),
                                endPoint: CGPoint(x: lit + item.feather + item.offset.width, y: span.midY)
                            ))
                    }
                }
            }
            for item in placed where !isUnlit(item) {
                if reduceMotion {
                    guard let timing = item.timing, position >= timing.start else { continue }
                }
                var moved = layer
                moved.translateBy(x: item.offset.width, y: item.offset.height)
                moved.draw(item.run, options: .disablesSubpixelQuantization)
                if increasedContrast && drawsTimedWords {
                    moved.opacity *= activation
                    let rect = item.rect
                    moved.fill(
                        Path(CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: 1.5)), with: .color(color))
                }
            }
        }
    }

    func measuredSweep(layout: Text.Layout) -> (segments: [LyricsSweepSegment], width: Double) {
        var segments: [LyricsSweepSegment] = []
        var advance: Double = 0
        for line in layout {
            for run in line {
                let width = Double(run.typographicBounds.rect.width)
                defer { advance += width }
                guard let index = motionIndex(for: run), timings.indices.contains(index) else { continue }
                let timing = timings[index]
                guard timing.start.isFinite, timing.end.isFinite, timing.end >= timing.start else { continue }
                if let last = segments.last, last.start == timing.start, last.end == timing.end {
                    segments[segments.count - 1] = LyricsSweepSegment(
                        start: last.start, end: last.end, lowerBound: last.lowerBound, upperBound: advance + width,
                        isHeld: last.isHeld
                    )
                } else {
                    segments.append(
                        LyricsSweepSegment(
                            start: timing.start, end: timing.end, lowerBound: advance, upperBound: advance + width,
                            isHeld: timing.letterIndex != nil
                        ))
                }
            }
        }
        return (segments, advance)
    }

    /// SwiftUI lays the text out across a width slightly wider than this renderer's frame, which pushes
    /// right-aligned lines past the trailing edge (onto the screen edge in duets). Measured with
    /// `-SongbirdDebugLyricBounds`. Align each trailing line to the renderer's own width instead.
    func alignmentOffset(for line: Text.Layout.Line) -> CGFloat {
        guard isTrailing else { return 0 }
        return wrappingWidth - line.typographicBounds.rect.maxX
    }

    func motionIndex(for run: Text.Layout.Run) -> Int? {
        drawsTimedWords ? run[LyricsWordTiming.self]?.motionIndex : 0
    }

    private func draw(
        _ run: Text.Layout.Run, progress: Double, width: CGFloat, offset: CGFloat,
        unsungOpacity: Double, in context: inout GraphicsContext
    ) {
        let rect = run.typographicBounds.rect
        if progress < 1 {
            var dimmed = context
            dimmed.opacity *= 1 + (unsungOpacity - 1) * activation
            dimmed.draw(run, options: .disablesSubpixelQuantization)
        }
        guard progress > 0 else { return }
        var filled = context
        if progress < 1 {
            let feather = width * 0.2
            let sweep = rect.minX - offset + width * LyricsMotionTargets.sweepLeadingEdge(progress: progress)
            let padding = max(feather, 32)
            filled.clipToLayer { mask in
                mask.fill(
                    Path(rect.insetBy(dx: -padding, dy: -padding)),
                    with: .linearGradient(
                        Gradient(colors: [.white, .clear]),
                        startPoint: CGPoint(x: sweep, y: rect.midY),
                        endPoint: CGPoint(x: sweep + feather, y: rect.midY)
                    ))
            }
        }
        filled.draw(run, options: .disablesSubpixelQuantization)
        if increasedContrast && drawsTimedWords {
            filled.opacity *= activation
            filled.fill(Path(CGRect(x: rect.minX, y: rect.maxY, width: rect.width, height: 1.5)), with: .color(color))
        }
    }
}

struct LyricsRow: Identifiable {
    let index: Int
    let line: LyricLine
    let text: Text
    let hasTimedWords: Bool
    let timings: [LyricsWordTiming]
    let lineTiming: LyricsWordTiming
    let wordInterval: Range<TimeInterval>?
    let singerLabel: String?
    let accessibilityLabel: String

    var id: Int { index }

    func accessibilityLabel(translation: String?) -> String {
        translation.map { String(localized: "\(accessibilityLabel), translation: \($0)") } ?? accessibilityLabel
    }

    init(index: Int, line: LyricLine, end: TimeInterval?) {
        self.index = index
        self.line = line
        lineTiming = LyricsWordTiming(start: line.start ?? 0, end: end ?? line.start ?? 0)
        let singerLabel = Self.singerLabel(for: line.singer)
        self.singerLabel = singerLabel
        accessibilityLabel = singerLabel.map { "\($0), \(line.text)" } ?? line.text
        // Verbatim: a literal is a key that every resolve of the line looks up in the bundle.
        var text = Text(verbatim: "")
        var cursor = line.text.startIndex
        var hasTimedWords = false
        var timings: [LyricsWordTiming] = []
        for (word, sung) in zip(LyricsSoftMotion.presentationWords(in: line, end: end), line.words)
        where !word.text.isEmpty {
            guard let range = line.text.range(of: word.text, range: cursor..<line.text.endIndex) else { continue }
            if cursor < range.lowerBound {
                text = text + Text(String(line.text[cursor..<range.lowerBound]))
            }
            // A held note is one the source times as long; a sweep that runs on to the next onset isn't one.
            let letterCount = LyricsMotionTargets.heldLetterCount(for: sung)
            if letterCount > 0 {
                let firstIndex = timings.count
                for letterIndex in 0..<letterCount {
                    timings.append(
                        LyricsWordTiming(
                            start: word.start, end: word.end, motionIndex: timings.count,
                            letterIndex: letterIndex, letterCount: letterCount
                        ))
                }
                var letterIndex = 0
                for character in line.text[range] {
                    let index = character.isLetter ? letterIndex : max(0, letterIndex - 1)
                    text =
                        text
                        + Text(String(character))
                        .customAttribute(timings[firstIndex + index])
                    if character.isLetter { letterIndex += 1 }
                }
            } else {
                let timing = LyricsWordTiming(start: word.start, end: word.end, motionIndex: timings.count)
                timings.append(timing)
                text =
                    text
                    + Text(String(line.text[range]))
                    .customAttribute(timing)
            }
            cursor = range.upperBound
            hasTimedWords = true
        }
        if cursor < line.text.endIndex {
            text = text + Text(String(line.text[cursor...]))
        }
        self.text = text
        self.hasTimedWords = hasTimedWords && !line.readsRightToLeft
        self.timings = timings
        if let start = timings.lazy.map(\.start).min(), let end = timings.lazy.map(\.end).max(),
            start.isFinite, end.isFinite, end > start
        {
            wordInterval = start..<end
        } else {
            wordInterval = nil
        }
    }

    static func singerLabel(for singer: String?) -> String? { LyricsVoiceSides.name(of: singer) }
}

struct LyricsGroup: Identifiable {
    let lead: LyricsRow
    var backgrounds: [LyricsRow] = []
    let isTrailing: Bool
    let showsSinger: Bool

    var id: Int { lead.index }
}

enum LyricsScrollID: Hashable {
    case group(Int)
    case interlude(Int)
}

enum LyricsFlowEntry: Identifiable {
    case group(LyricsGroup)
    case interlude(LyricInterlude)

    var id: LyricsScrollID {
        switch self {
        case .group(let group): .group(group.id)
        case .interlude(let interlude): .interlude(interlude.id)
        }
    }
}

struct LyricsLineSelection: Equatable {
    let currentIndex: Int?
    let upcomingIndex: Int?
    let interludeID: Int?
    let activeBackgrounds: [Int]
    /// The other voice's line in a duet.
    var sungAlong: [Int] = []
    let timelineID: UUID
    var scrub = NowPlayingScrubState.Selection()
}

struct LyricsPresentation {
    let lyrics: Lyrics
    var translations: [Int: String] = [:]
    let timeline: LyricsTimeline
    let groups: [LyricsGroup]
    let entries: [LyricsFlowEntry]
    private let interludes: [LyricInterlude]
    private let groupIDs: [Int: Int]
    private let groupIndices: [Int: Int]
    private let rowOrders: [Int: Int]
    private let interludeRowOrders: [Int: Int]
    let creditsRowOrder: Int
    private let lineTransition: LyricsLineTransition

    init(lyrics: Lyrics) {
        self.lyrics = lyrics
        let interludes = LyricInterlude.gaps(in: lyrics)
        self.interludes = interludes
        var timedLyrics = lyrics
        for index in timedLyrics.lines.indices {
            let line = timedLyrics.lines[index]
            guard let start = line.start else { continue }
            if let gap = interludes.first(where: { $0.start >= start && $0.start < (line.end ?? .infinity) }) {
                // Inferred ends must not reactivate an old vocal part after an interlude.
                timedLyrics.lines[index].end = gap.start
            }
        }
        lineTransition = LyricsLineTransition(lyrics: timedLyrics)
        timeline = LyricsTimeline(lyrics: timedLyrics)
        let interludesByLine = Dictionary(uniqueKeysWithValues: interludes.map { ($0.followingLineIndex, $0) })
        var groups: [LyricsGroup] = []
        var groupIDs: [Int: Int] = [:]
        var sides = LyricsVoiceSides()
        let hasSeveralSingers = LyricsVoiceSides.areSeveral(in: lyrics)
        var previousSinger: String?

        for (index, line) in lyrics.lines.enumerated() {
            guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let timedLine = timedLyrics.lines[index]
            let nextLines = timedLyrics.lines.filter { ($0.start ?? -.infinity) > (line.start ?? .infinity) }
            let end =
                timedLine.end ?? nextLines.filter { $0.part == line.part }.compactMap(\.start).min()
                ?? (line.part == .background ? nextLines.compactMap(\.start).min() : nil)
            let row = LyricsRow(index: index, line: line, end: end)
            if line.part == .background, interludesByLine[index] == nil, let lastIndex = groups.indices.last {
                groups[lastIndex].backgrounds.append(row)
                groupIDs[index] = groups[lastIndex].id
            } else {
                let isTrailing = sides.isTrailing(for: line.singer)
                let singer = LyricsVoiceSides.voice(line.singer)
                let showsSinger = hasSeveralSingers && singer != nil && singer != previousSinger
                groups.append(LyricsGroup(lead: row, isTrailing: isTrailing, showsSinger: showsSinger))
                groupIDs[index] = index
                previousSinger = singer ?? previousSinger
            }
        }
        self.groups = groups
        entries = groups.flatMap { group -> [LyricsFlowEntry] in
            if let interlude = interludesByLine[group.lead.index] {
                return [.interlude(interlude), .group(group)]
            }
            return [.group(group)]
        }
        self.groupIDs = groupIDs
        groupIndices = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($0.element.id, $0.offset) })
        var rowOrders: [Int: Int] = [:]
        var interludeRowOrders: [Int: Int] = [:]
        var order = 0
        for entry in entries {
            switch entry {
            case .group(let group):
                for row in [group.lead] + group.backgrounds {
                    rowOrders[row.index] = order
                    order += 1
                }
            case .interlude(let interlude):
                interludeRowOrders[interlude.followingLineIndex] = order
                order += 1
            }
        }
        self.rowOrders = rowOrders
        self.interludeRowOrders = interludeRowOrders
        creditsRowOrder = order
    }

    func groupID(for index: Int) -> Int? { groupIDs[index] }

    func rowOrder(for index: Int) -> Int? { rowOrders[index] }

    func interludeRowOrder(for index: Int) -> Int? { interludeRowOrders[index] }

    func selectionPosition(at position: TimeInterval) -> TimeInterval {
        lineTransition.selectionPosition(at: position)
    }

    func interlude(at position: TimeInterval) -> LyricInterlude? {
        interludes.first { $0.contains(position) }
    }

    func currentLineIndex(at position: TimeInterval) -> Int? {
        guard lyrics.timing != .plain, interlude(at: position) == nil else { return nil }
        if let current = timeline.currentLineIndex(at: position) { return current }
        // A short silent gap keeps its outgoing lead until the next handoff.
        guard firstUpcomingLead(at: position) != nil else { return nil }
        return timeline.lastLeadIndex(at: position)
            ?? groups.last { ($0.lead.line.start ?? .infinity) <= position }?.lead.index
    }

    func scrollID(at position: TimeInterval) -> LyricsScrollID? {
        if let interlude = interlude(at: position) { return .interlude(interlude.id) }
        guard let index = currentLineIndex(at: position) ?? firstUpcomingLead(at: position),
            let groupID = groupID(for: index)
        else { return nil }
        return .group(groupID)
    }

    /// Where following goes: the playing line, or with none (before the first line or after the last) the top
    /// or the end of the lyrics, so the follow button always moves somewhere.
    func followID(at position: TimeInterval) -> LyricsScrollID? {
        if let id = scrollID(at: position) { return id }
        guard let first = groups.first, let last = groups.last else { return nil }
        let start = lyrics.lines.lazy.compactMap(\.start).first ?? 0
        return .group(position < start ? first.id : last.id)
    }

    func distance(from group: LyricsGroup, to index: Int) -> Int? {
        guard let groupID = groupIDs[index],
            let currentGroupIndex = groupIndices[groupID],
            let groupIndex = groupIndices[group.id]
        else { return nil }
        return abs(currentGroupIndex - groupIndex)
    }

    func firstUpcomingLead(at position: TimeInterval) -> Int? {
        groups.first { group in
            guard let start = group.lead.line.start else { return false }
            return start > position
        }?.lead.index
    }

    func selection(
        at position: TimeInterval, timelineID: UUID, scrub: NowPlayingScrubState.Selection = .init()
    ) -> LyricsLineSelection {
        LyricsLineSelection(
            currentIndex: currentLineIndex(at: position),
            upcomingIndex: firstUpcomingLead(at: position),
            interludeID: interlude(at: position)?.id,
            activeBackgrounds: groups.flatMap(\.backgrounds).compactMap { row in
                timeline.isLineActive(lineIndex: row.index, at: position) ? row.index : nil
            },
            sungAlong: timeline.linesSungAlong(at: position),
            timelineID: timelineID, scrub: scrub
        )
    }
}

private enum LyricsPreview {
    static let writtenBy = ["Juno Vale", "Ada North", "Robin Lake"]

    static let palette = ArtworkPalette(
        background: Color(red: 0.35, green: 0.09, blue: 0.19),
        primaryText: .white,
        secondaryText: .white.opacity(0.7),
        isDark: true
    )

    static let duet = Lyrics(
        timing: .word,
        lines: [
            LyricLine(id: 0, start: 88, end: 94, text: "Drove all night with the windows down", singer: "V1"),
            LyricLine(
                id: 1, start: 94, end: 101, text: "Two moons over Ohio", singer: "V1",
                words: [
                    LyricWord(start: 94, end: 95, text: "Two"),
                    LyricWord(start: 95, end: 96, text: "moons"),
                    LyricWord(start: 96, end: 97.2, text: "over"),
                    LyricWord(start: 97.2, end: 101, text: "Ohio"),
                ]),
            LyricLine(
                id: 2, start: 94, end: 101, text: "(one for you, one for me)", part: .background,
                words: [
                    LyricWord(start: 94, end: 95, text: "(one"),
                    LyricWord(start: 95, end: 95.5, text: "for"),
                    LyricWord(start: 95.5, end: 96, text: "you,"),
                    LyricWord(start: 96, end: 97, text: "one"),
                    LyricWord(start: 97, end: 98, text: "for"),
                    LyricWord(start: 98, end: 101, text: "me)"),
                ]),
            LyricLine(id: 3, start: 101, end: 106, text: "I never learned the names of stars", singer: "Voice 2"),
            LyricLine(id: 4, start: 106, end: 111, text: "but I learned yours", singer: "Voice 2"),
        ], sourceName: "Library")
}

#Preview("Lyrics · duet") {
    @Previewable @State var position: TimeInterval = 96.7
    LyricsView(
        lyrics: LyricsPreview.duet, position: position, onSeek: { position = $0 }, writtenBy: LyricsPreview.writtenBy
    )
    .environment(\.lyricsArtworkPalette, LyricsPreview.palette)
    .padding(.top, 30)
    .background(LyricsPreview.palette.background.gradient)
}

#Preview("Lyrics · accessible") {
    @Previewable @State var position: TimeInterval = 96.7
    LyricsView(
        lyrics: LyricsPreview.duet, position: position, onSeek: { position = $0 }, writtenBy: LyricsPreview.writtenBy
    )
    .environment(\.lyricsArtworkPalette, LyricsPreview.palette)
    .environment(\.dynamicTypeSize, .accessibility5)
    .padding(.top, 30)
    .background(LyricsPreview.palette.background.gradient)
}

#Preview("Lyrics · iPad") {
    @Previewable @State var position: TimeInterval = 96.7
    LyricsView(
        lyrics: LyricsPreview.duet, position: position, onSeek: { position = $0 }, writtenBy: LyricsPreview.writtenBy
    )
    .environment(\.lyricsArtworkPalette, LyricsPreview.palette)
    .environment(\.usesTabletLayout, true)
    .frame(width: 554, height: 574)
    .padding(.top, 30)
    .background(LyricsPreview.palette.background.gradient)
}

#Preview("Lyrics · plain") {
    LyricsView(
        lyrics: Lyrics(timing: .plain, lines: LyricsPreview.duet.lines, sourceName: LyricsPreview.duet.sourceName),
        position: 0,
        onSeek: { _ in },
        writtenBy: LyricsPreview.writtenBy
    )
    .environment(\.lyricsArtworkPalette, LyricsPreview.palette)
    .padding(.top, 30)
    .background(LyricsPreview.palette.background.gradient)
}

/// Attaches the first-row anchor to the first row alone. On every row (returning nil) it made SwiftUI resolve and
/// combine each line's geometry on every layout, scrolling included.
private struct LyricsFirstRowReporter: ViewModifier {
    let isFirstRow: Bool
    let value: Anchor<CGRect>.Source
    let transform: (Anchor<CGRect>) -> LyricsFirstRowAnchor?

    func body(content: Content) -> some View {
        if isFirstRow {
            content.anchorPreference(key: LyricsFirstRowPreference.self, value: value, transform: transform)
        } else {
            content
        }
    }
}

/// Holds the first rendered line's bounds, reported from the text renderer.
@MainActor
@Observable
private final class LyricsFirstLineBoundsSink {
    private(set) var bounds = CGRect.zero
    /// Made once, so the renderer holding it compares equal from one redraw to the next instead of looking new.
    /// The main-actor sink is safe to capture in the renderer's sendable callback; the view itself isn't.
    @ObservationIgnored private(set) lazy var report: @MainActor @Sendable (CGRect) -> Void = { [weak self] newBounds in
        self?.update(newBounds)
    }

    func update(_ newBounds: CGRect) {
        if bounds != newBounds { bounds = newBounds }
    }
}

#if DEBUG
/// Launch with `-SongbirdDebugLyricBounds` to outline lyric layout boxes.
enum LyricsDebug {
    static let showsBounds = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugLyricBounds")
    /// `-SongbirdDebugNoLyricBlur` / `-SongbirdDebugNoLyricMask`: A/B switches for profiling lyric jumps on the phone.
    static let blursLines = !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugNoLyricBlur")
    static let masksEdges = !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugNoLyricMask")
    /// `-SongbirdDebugLyricBlurPop`: the line becoming current is sharp in one frame, as it once was.
    static let sharpensAtOnce = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugLyricBlurPop")
    /// `-SongbirdDebugNoLyricRipple`: line changes scroll without the row-by-row wave.
    static let ripples = !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugNoLyricRipple")
    /// `-SongbirdDebugNoLineScaleSpring`: lines change size without the spring, to measure what it costs per frame.
    static let skipsLineScaleSpring = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugNoLineScaleSpring")
    /// `-SongbirdDebugNoLyricScroll`: the lyrics never scroll, so a line change costs only its restyling.
    static let scrolls = !ProcessInfo.processInfo.arguments.contains("-SongbirdDebugNoLyricScroll")
    /// `-SongbirdDebugLyricChanges`: prints which state rebuilt the lyrics view, for finding extra rebuilds per line.
    static let printsChanges = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugLyricChanges")
    /// `-SongbirdDebugLyricSelect`: prints each tap on a line (`LYRTAP`) and each decision the stage takes when the
    /// playing line or the timeline changes (`LYRSEL`: where it follows to and how), to see what a seek does to a tap.
    static let tracesSelection = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugLyricSelect")
    /// `-SongbirdDebugLyricRowChanges`: prints what rebuilt each lyric row, its content and its text.
    static let printsRowChanges = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugLyricRowChanges")
    static let fixturePlays = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugFixturePlays")
    /// `-SongbirdDebugLyricsBrowse`: leaves following 2 s after the lyrics appear, so screenshots show Back to current line.
    static let startsBrowsing = ProcessInfo.processInfo.arguments.contains("-SongbirdDebugLyricsBrowse")
    static let fixtureStart = PlaybackTimingAnchor.currentHostTime
}
#endif

/// Display frames from the layered lyrics surface's 120 Hz link. SwiftUI's own animation timeline ran the word sweep
/// at about 60 Hz on an iPhone 17 Pro; only a line that is sweeping reads it, so only that line redraws each frame.
@MainActor
@Observable
final class LyricsFrameDriver {
    /// One time per frame. `Date()` read while drawing made every redraw look like a new frame.
    private(set) var date = Date()
    /// The lyrics are out of sight: the cover or Up next is up, or the app is in the background. The rows' content
    /// stays as it was then, since replacing it on each switch redrew all their text.
    private(set) var isResting = false

    func advance() { date = Date() }

    func rest(_ rests: Bool) {
        if isResting != rests { isResting = rests }
    }
}

private struct LyricsFrameDriverKey: EnvironmentKey {
    static let defaultValue: LyricsFrameDriver? = nil
}

private struct LyricsLayerSweepKey: EnvironmentKey {
    static let defaultValue: LyricsLayerSweepSink? = nil
}

extension EnvironmentValues {
    var lyricsFrameDriver: LyricsFrameDriver? {
        get { self[LyricsFrameDriverKey.self] }
        set { self[LyricsFrameDriverKey.self] = newValue }
    }

    /// Set by the layer renderer: a timed line hands its word sweep to Core Animation.
    var lyricsLayerSweep: LyricsLayerSweepSink? {
        get { self[LyricsLayerSweepKey.self] }
        set { self[LyricsLayerSweepKey.self] = newValue }
    }
}

/// `TimelineView(.animation)` unless the layered surface supplies its frames.
private struct LyricsSweepTimeline<Content: View>: View {
    let driver: LyricsFrameDriver?
    let paused: Bool
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        if let driver, !paused {
            content(driver.date)
        } else {
            TimelineView(.animation(paused: paused)) { frame in content(frame.date) }
        }
    }
}
