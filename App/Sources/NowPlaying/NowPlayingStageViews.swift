import DesignSystem
import LyricsKit
import Player
import ServerKit
import SongbirdModels
import SwiftUI

extension EnvironmentValues {
    /// The player has an iPad's wide window. Everything else about its pieces is as on a phone.
    @Entry var playerIsWide = false
}

/// The playing position and the five buttons: one row over the other, all on one line where the page is wide, or at
/// their places in the bar of an iPad on its side.
struct NowPlayingStageControls: View, Equatable {
    let playbackID: UUID?
    /// A fixed position for fixtures; nil follows the player, read only by the scrubber.
    var position: TimeInterval? = nil
    let duration: TimeInterval?
    let quality: AudioQuality?
    let isPlaying: Bool
    let canGoNext: Bool
    let showsLyrics: Bool
    let showsQueue: Bool
    let supportsLyrics: Bool
    /// The playing song has lyrics, or they are still being looked up.
    var hasLyrics = true
    let track: PlayableTrack?
    let color: Color
    let look: NowPlayingStageLook
    /// Sideways the service's mark stands before the quality, between the times; upright it is in the row of small
    /// buttons. And sideways the lit Up next button changes the size of the list, rather than putting it away.
    var liesSideways = true
    let onSeek: @MainActor (TimeInterval) -> Void
    let onPrevious: @MainActor () -> Void
    let onTogglePlayPause: @MainActor () -> Void
    let onNext: @MainActor () -> Void
    let onLyrics: @MainActor () -> Void
    let onQueue: @MainActor () -> Void
    var onWrongLyrics: (@MainActor () -> Void)? = nil
    var onAdjustTiming: (@MainActor () -> Void)? = nil
    var lrclib: NowPlayingLrclibSwitch? = nil
    /// The height of the two rows, which the page makes room for.
    var onHeightChange: @MainActor (CGFloat) -> Void = { _ in }
    private static let uprightDrop: CGFloat = 8

    /// On what it shows: its actions reach the player and Now Playing's own state, which stay the same.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.playbackID == rhs.playbackID && lhs.position == rhs.position && lhs.duration == rhs.duration
            && lhs.quality == rhs.quality && lhs.isPlaying == rhs.isPlaying && lhs.canGoNext == rhs.canGoNext
            && lhs.showsLyrics == rhs.showsLyrics && lhs.showsQueue == rhs.showsQueue
            && lhs.supportsLyrics == rhs.supportsLyrics && lhs.hasLyrics == rhs.hasLyrics && lhs.track == rhs.track
            && lhs.liesSideways == rhs.liesSideways && lhs.color == rhs.color
            && (lhs.onWrongLyrics == nil) == (rhs.onWrongLyrics == nil)
            && (lhs.onAdjustTiming == nil) == (rhs.onAdjustTiming == nil) && lhs.lrclib?.isOn == rhs.lrclib?.isOn
    }

    @Environment(PlayerController.self) private var player: PlayerController?
    @State private var sourcePill = SongPlaybackPillState()

    /// Play was asked for and the song's audio hasn't arrived yet.
    private var isWaitingForAudio: Bool {
        guard isPlaying else { return false }
        switch player?.status {
        case .loading?, .buffering?: return true
        default: return false
        }
    }

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingStageControls")
        Group {
            if let plan = look.barPlan {
                bar(plan)
            } else if look.controlsAreOneLine {
                HStack(spacing: 6) {
                    transport(isOneLine: true)
                    scrubber(isInline: true)
                        .padding(.horizontal, 12)
                    lyricsButton
                    queueButton
                }
                .frame(maxHeight: .infinity)
            } else {
                // Upright the service's mark is at the foot of the bar, and the row between the times is only as high
                // as they are. The position moves down into the room that left, away from the bar's handle.
                VStack(spacing: liesSideways ? 2 : 2 - Self.uprightDrop) {
                    scrubber(isInline: false)
                        .padding(.top, liesSideways ? 0 : Self.uprightDrop)
                    HStack(spacing: 0) {
                        lyricsButton
                        Spacer(minLength: 0)
                        transport(isOneLine: false)
                        Spacer(minLength: 0)
                        queueButton
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    onHeightChange($0)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .coordinateSpace(.named(NowPlayingStageLook.controlsSpace))
        .foregroundStyle(color)
    }

    private func bar(_ plan: NowPlayingStageBarPlan) -> some View {
        ZStack {
            scrubber(isInline: true, labelIsApart: true)
                .frame(width: plan.line.width, height: plan.line.height, alignment: .top)
                .position(x: plan.line.midX, y: plan.line.midY)
            NowPlayingStageBarLabel(
                track: track, quality: quality, color: color, pill: sourcePill
            )
            .frame(width: plan.label.width, height: plan.label.height)
            .position(x: plan.label.midX, y: plan.label.midY)
            HStack(spacing: 0) { transport(isOneLine: false) }
                .frame(width: 2 * plan.spacing + 44)
                .position(plan.play)
            if let lyrics = plan.lyrics { lyricsButton.position(lyrics) }
            queueButton.position(plan.queue)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scrubber(isInline: Bool, labelIsApart: Bool = false) -> some View {
        NowPlayingScrubber(
            position: position, duration: duration, quality: quality, color: color, onSeek: onSeek, track: track,
            namesRemoteDevice: true, sourcePill: sourcePill, isInline: isInline, labelIsApart: labelIsApart,
            namesSource: liesSideways
        )
        .id(playbackID)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(NowPlayingStageLook.controlsSpace))
        } action: {
            look.scrubberFrame = $0
        }
    }

    @ViewBuilder
    private func transport(isOneLine: Bool) -> some View {
        TransportSkipButton(direction: .previous, size: isOneLine ? 24 : 28, width: 56, height: 56, action: onPrevious)
            .modifier(SmallCoverSymbol(isActive: !isOneLine))
            .frame(width: 44)
            .hoverEffect(.highlight)
            .keyboardShortcut(.leftArrow, modifiers: .command)
        if !isOneLine { Spacer(minLength: 0) }
        Button(action: onTogglePlayPause) {
            PlayPauseGlyph(isPlaying: isPlaying, size: isOneLine ? 32 : 38)
                .waitingRing(isWaitingForAudio)
                .frame(width: 64, height: 56)
                .contentShape(.rect)
                .accessibilityHidden(true)
        }
        .buttonStyle(TransportButtonStyle(pressedScale: 0.9))
        .accessibilityLabel(isPlaying ? String(localized: "Pause") : String(localized: "Play"))
        .modifier(SmallCoverSymbol(isActive: !isOneLine))
        .frame(width: 44)
        .hoverEffect(.highlight)
        .keyboardShortcut(.space, modifiers: [])
        if !isOneLine { Spacer(minLength: 0) }
        TransportSkipButton(direction: .next, size: isOneLine ? 24 : 28, width: 56, height: 56, action: onNext)
            .modifier(SmallCoverSymbol(isActive: !isOneLine))
            .frame(width: 44)
            .hoverEffect(.highlight)
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(!canGoNext)
            .opacity(canGoNext ? 1 : 0.4)
    }

    @ViewBuilder private var lyricsButton: some View {
        if supportsLyrics {
            // A song without lyrics has none to make larger.
            let label =
                !showsLyrics
                ? String(localized: "Show Lyrics")
                : hasLyrics ? String(localized: "Lyrics on, change their size") : String(localized: "Lyrics")
            modeButton(systemImage: "quote.bubble", selected: showsLyrics, label: label, action: onLyrics)
                .modifier(
                    NowPlayingLyricsButtonActions(
                        onWrongLyrics: onWrongLyrics, onAdjustTiming: onAdjustTiming, lrclib: lrclib)
                )
                .disabled(!hasLyrics)
                .background {
                    // The shortcut is on a button of its own: one with a shortcut that was disabled from the start, on
                    // a page already in sight, often missed that it was and stayed bright.
                    if hasLyrics {
                        Button(label, action: onLyrics)
                            .keyboardShortcut("l", modifiers: .command)
                            .hidden()
                            .accessibilityHidden(true)
                    }
                }
        } else {
            // The lyrics button's empty slot, so Play stays in the middle opposite the queue button.
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
        }
    }

    private var queueButton: some View {
        modeButton(
            systemImage: "list.bullet", selected: showsQueue,
            label: !showsQueue
                ? String(localized: "Show Up Next")
                : liesSideways && (hasLyrics || !supportsLyrics)
                    ? String(localized: "Up Next, showing. Change its size") : String(localized: "Hide Up Next"),
            action: onQueue)
    }

    private func modeButton(
        systemImage: String, selected: Bool, label: String, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 21, weight: .semibold))
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
        .buttonStyle(NowPlayingGlyphButtonStyle(isSelected: selected, touchOutset: 6))
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Previous, Play and Next get smaller with a row that has no room to spread them, as under the smallest cover, where
/// they touched the buttons beside them. It is drawn from the row's width alone, so dragging the line builds nothing.
private struct SmallCoverSymbol: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        let space = NowPlayingStageLook.controlsSpace
        content.visualEffect { [isActive] symbol, geometry in
            let width = isActive ? geometry.bounds(of: .named(space))?.width : nil
            return symbol.scaleEffect(width.map { min(1, max(0.76, $0 / 290)) } ?? 1)
        }
    }
}

/// AirPlay, karaoke, translate and the sleep timer. Each keeps its place whatever the song, so a tap never finds
/// another one there. Upright, the mark of the service that the song comes from stands under Play.
struct NowPlayingStageSmallButtons: View, Equatable {
    let shown: [NowPlayingSmallButton]
    let track: PlayableTrack?
    let palette: ArtworkPalette
    let sleepTimer: SleepTimer?
    /// The translations belong to the lyrics, so they can be turned on only where those show.
    let showsLyrics: Bool
    /// The sheet Play On opens is another height on a phone on its side.
    let liesSideways: Bool
    /// An iPad's stand under the large buttons, or side by side in the strip over full lyrics.
    var isTablet = false
    let slot: LyricsPaneButtonsSlot
    /// The file's quality, which the mark says to VoiceOver.
    var quality: AudioQuality? = nil
    let onSleepTimer: @MainActor () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.shown == rhs.shown && lhs.track == rhs.track && lhs.palette == rhs.palette
            && lhs.sleepTimer == rhs.sleepTimer && lhs.showsLyrics == rhs.showsLyrics
            && lhs.liesSideways == rhs.liesSideways && lhs.isTablet == rhs.isTablet && lhs.quality == rhs.quality
    }

    @State private var sourcePill = SongPlaybackPillState()
    @Environment(\.lyricsKaraokeControls) private var karaokeControls: KaraokeControlsState?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?

    private var color: Color { palette.primaryText }
    private static let beforeMark: [NowPlayingSmallButton] = [.playOn, .karaoke]

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingStageSmallButtons")
        Group {
            if isTablet {
                NowPlayingSmallButtonRow(centers: NowPlayingSmallButtonColumns.tabletCenters) {
                    ForEach(shown, id: \.self) { view(of: $0) }
                }
            } else if liesSideways {
                HStack(spacing: 0) {
                    ForEach(shown, id: \.self) { button in
                        view(of: button)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            } else {
                NowPlayingSmallButtonRow(centers: NowPlayingSmallButtonColumns.centers) {
                    ForEach(shown.filter(Self.beforeMark.contains), id: \.self) { view(of: $0) }
                    // Its place is kept while a song's service isn't known yet.
                    if factsStore?.isEnabled == true {
                        ZStack {
                            if let track {
                                SongPlaybackMark(track: track, quality: quality, color: color, pill: sourcePill)
                            }
                        }
                        .frame(width: 44, height: 44)
                    }
                    ForEach(shown.filter { !Self.beforeMark.contains($0) }, id: \.self) { view(of: $0) }
                }
            }
        }
        .font(.body)
        .foregroundStyle(color)
    }

    @ViewBuilder
    private func view(of button: NowPlayingSmallButton) -> some View {
        switch button {
        case .playOn: PlayOnButton(color: color, track: track, palette: palette, showsDeviceName: false)
        case .karaoke:
            if let karaokeControls { KaraokeMicrophoneButton(controls: karaokeControls, foreground: color) }
        case .translate: NowPlayingTranslateButton(slot: slot, isAvailable: showsLyrics, color: color)
        case .sleepTimer: NowPlayingSleepTimerButton(timer: sleepTimer, color: color, action: onSleepTimer)
        }
    }
}

/// A row of small buttons, each in the middle of its place.
private struct NowPlayingSmallButtonRow: Layout {
    /// The places' middles, for the number of buttons and the row's width.
    let centers: @Sendable (_ count: Int, _ width: CGFloat) -> [CGFloat]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let button = NowPlayingSmallButtonColumns.button
        return CGSize(width: proposal.width ?? CGFloat(subviews.count) * button, height: proposal.height ?? button)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let centers = centers(subviews.count, bounds.width)
        let step = centers.count > 1 ? centers[1] - centers[0] : bounds.width
        for (view, center) in zip(subviews, centers) {
            // The sleep timer's countdown is wider than a button: at the row's end it reaches inwards.
            let room = ProposedViewSize(width: min(step, 88), height: bounds.height)
            let half = min(view.sizeThatFits(room).width, bounds.width) / 2
            view.place(
                at: CGPoint(x: bounds.minX + min(max(center, half), bounds.width - half), y: bounds.midY),
                anchor: .center, proposal: room)
        }
    }
}

/// The mark of the service that the playing song comes from. A tap lists the others it can play from.
private struct SongPlaybackMark: View {
    let track: PlayableTrack
    let quality: AudioQuality?
    let color: Color
    /// Kept by the row, so the mark can change from one song to the next.
    let pill: SongPlaybackPillState
    @State private var isPressed = false
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player: PlayerController?

    var body: some View {
        let sound = NowPlayingSound(track: track, quality: quality, factsStore: factsStore, player: player)
        if sound.showsSource || pill.shown != nil {
            SongPlaybackSourceLine(
                track: track, isPressed: $isPressed, quality: sound.played, color: color, state: pill,
                part: .mark
            )
            .onTapGesture { isPressed = true }
        }
    }
}

/// Where the playing song's sound comes from, or its quality. A tap lists the places it can play from.
private struct NowPlayingStageSoundLabel: View {
    let track: PlayableTrack?
    let quality: AudioQuality?
    let color: Color
    /// Kept by the row, so the label can change from one song to the next.
    let pill: SongPlaybackPillState
    @State private var isPressed = false
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player: PlayerController?

    var body: some View {
        let sound = NowPlayingSound(track: track, quality: quality, factsStore: factsStore, player: player)
        Group {
            if sound.showsSource || pill.shown != nil, let track {
                SongPlaybackSourceLine(
                    track: track, isPressed: $isPressed, quality: sound.played, color: color, state: pill
                )
                .onTapGesture { isPressed = true }
            } else if let text = sound.text {
                // The playing position says it to VoiceOver.
                Text(text)
                    .fontWeight(.semibold)
                    .foregroundStyle(color.opacity(0.85))
                    .accessibilityHidden(true)
            }
        }
        .font(.caption2)
        .monospacedDigit()
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .minimumScaleFactor(0.8)
    }
}

/// What an iPad's bar says under Play: a wait, an error or the device playing, or else what the song sounds like.
private struct NowPlayingStageBarLabel: View {
    let track: PlayableTrack?
    let quality: AudioQuality?
    let color: Color
    let pill: SongPlaybackPillState
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player: PlayerController?

    var body: some View {
        let sound = NowPlayingSound(track: track, quality: quality, factsStore: factsStore, player: player)
        if let notice = sound.notice(namesRemoteDevice: true) {
            Text(notice)
                .font(.caption2)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            NowPlayingStageSoundLabel(track: track, quality: quality, color: color, pill: pill)
        }
    }
}

/// Turns the translations of the lyrics on and off. Dimmed for lyrics that are in the listener's language already.
private struct NowPlayingTranslateButton: View {
    let slot: LyricsPaneButtonsSlot
    let isAvailable: Bool
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsProgress = false

    var body: some View {
        let buttons = slot.buttons
        let canTranslate = isAvailable && buttons?.showsTranslationButton == true
        let isOn = canTranslate && buttons?.isOn == true
        let isTranslating = canTranslate && buttons?.phase == .translating
        Button {
            slot.onToggle()
        } label: {
            ZStack {
                if showsProgress && isTranslating {
                    ProgressView().controlSize(.small).tint(color)
                } else {
                    Image(systemName: "translate")
                }
            }
            .symbolEffect(.bounce, options: .nonRepeating, value: buttons?.toggleFeedback ?? 0)
            .symbolEffect(.wiggle, options: .nonRepeating, value: buttons?.failureFeedback ?? 0)
            .symbolEffectsRemoved(reduceMotion)
            .frame(width: 44, height: 44)
            .background(color.opacity(isOn ? 0.18 : 0), in: .circle)
            .contentShape(.rect)
            .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .opacity(canTranslate ? 1 : 0.35)
        .disabled(!canTranslate)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: isOn)
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: canTranslate)
        .accessibilityLabel(
            isTranslating
                ? String(localized: "Translating lyrics")
                : isOn ? String(localized: "Hide translations") : String(localized: "Show translations")
        )
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .task(id: isTranslating) {
            showsProgress = false
            // Translations that were kept come at once; only a longer wait needs a spinner.
            guard isTranslating, (try? await Task.sleep(for: .milliseconds(150))) != nil, !Task.isCancelled else {
                return
            }
            showsProgress = true
        }
    }
}

private struct NowPlayingSleepTimerButton: View {
    let timer: SleepTimer?
    let color: Color
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            if let timer {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            Image(systemName: "moon.fill")
                            Text(label(timer, at: timeline.date))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        Image(systemName: "moon.fill")
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spoken(timer, at: timeline.date))
                }
            } else {
                Image(systemName: "moon")
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(color)
        .accessibilityLabel(timer.map { spoken($0, at: .now) } ?? String(localized: "Sleep timer"))
    }

    private func label(_ timer: SleepTimer, at date: Date) -> String {
        switch timer.end {
        // Rounded up, as the sleep timer's own sheet counts.
        case .date: NowPlayingTime.string((timer.remaining(at: date) ?? 0).rounded(.up))
        case .endOfTrack: String(localized: "End of song")
        case .endOfAlbum: String(localized: "End of album")
        }
    }

    private func spoken(_ timer: SleepTimer, at date: Date) -> String {
        switch timer.end {
        case .date: String(localized: "Sleep timer, \(label(timer, at: date)) remaining")
        case .endOfTrack: String(localized: "Sleep timer, music stops at the end of this song")
        case .endOfAlbum: String(localized: "Sleep timer, music stops at the end of this album")
        }
    }
}

/// One side of the cover as it turns over.
private struct NowPlayingStageCoverFace: ViewModifier {
    let look: NowPlayingStageLook
    let front: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // A shallow turn: a deeper one swings the near edge over the name below.
        content.modifier(
            SongArtworkFace(
                angle: look.turn, front: front, crossfade: reduceMotion, probe: front ? look.turnProbe : nil,
                perspective: 0.28))
    }
}

/// Back to the current line, over the lower edge of the lyrics and clear of its fade.
struct NowPlayingStageFollowButton: View {
    static let side: CGFloat = 60

    let slot: LyricsPaneButtonsSlot
    let color: Color

    var body: some View {
        LyricsFollowTranslationPill(
            showsFollowButton: slot.buttons?.showsFollowButton ?? false,
            currentLineIsAbove: slot.buttons?.currentLineIsAbove ?? false,
            showsTranslationButton: false, isOn: false, phase: .idle, toggleFeedback: 0, failureFeedback: 0,
            foreground: color, onFollow: { slot.onFollow() }, onToggle: {}
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// The cover, with the song's liner notes on its back.
struct NowPlayingStageCover: View, Equatable {
    let track: PlayableTrack
    let detail: SongDetail?
    let lyrics: Lyrics?
    let isLoading: Bool
    let palette: ArtworkPalette
    let showsNotes: Bool
    let isSmall: Bool
    /// The side it is drawn at (`NowPlayingStageGeometry.coverSide`).
    let side: CGFloat
    let look: NowPlayingStageLook
    let onTap: @MainActor () -> Void
    let onTurn: @MainActor () -> Void
    /// Fills the page with the lyrics or Up next, where that is the next size: a pull has no other equivalent.
    var onFullScreen: (@MainActor () -> Void)? = nil
    /// The notes on an iPad's larger cover: at the phone's text size they filled a third of it.
    private var isLarge: Bool { side > 400 }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.track == rhs.track && lhs.detail == rhs.detail && lhs.lyrics == rhs.lyrics
            && lhs.isLoading == rhs.isLoading && lhs.palette == rhs.palette && lhs.showsNotes == rhs.showsNotes
            && lhs.isSmall == rhs.isSmall && lhs.side == rhs.side
            && (lhs.onFullScreen == nil) == (rhs.onFullScreen == nil)
    }

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingStageCover")
        ZStack {
            NowPlayingSongArtwork(
                track: track, side: side, cornerRadius: look.coverRadius, isEnabled: !showsNotes,
                followsSwipe: !showsNotes, fade: look.shade
            )
            .modifier(NowPlayingStageCoverFace(look: look, front: true))
            .modifier(
                // By touch a drag turns the cover over; by voice an activation does.
                NowPlayingCoverVoice(
                    track: track, isSmall: isSmall, showsNotes: showsNotes,
                    onActivate: { isSmall ? onTap() : onTurn() }
                )
            )
            // On the cover alone: on both sides together it made an element of its own, without a name.
            .modifier(NowPlayingFullScreenAction(action: onFullScreen))
            ZStack {
                // The card is always there: made in the middle of a turn, it would have no angle to come from.
                Color.clear
                if look.notesAreWanted || showsNotes {
                    LinerNotesContent(
                        track: track, detail: detail, lyrics: lyrics, isLoading: isLoading, color: palette.primaryText,
                        background: palette.background, onTurnBack: onTurn, isLarge: isLarge
                    )
                    .transformEnvironment(\.dynamicTypeSize) { if isLarge { $0 = $0.larger(by: 3) } }
                    .transition(.identity)
                }
            }
            .frame(width: side, height: side)
            // On the words alone: around the card as well it brought the card's picture back as an empty element.
            .accessibilityHidden(!showsNotes || isSmall)
            .background {
                if look.notesAreWanted || showsNotes {
                    SongTintedCard(artworkURL: track.artworkURL, palette: palette).transition(.identity)
                } else {
                    palette.background
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: look.coverRadius, style: .continuous)
                    .strokeBorder(palette.primaryText.opacity(0.12), lineWidth: 1)
            }
            .clipShape(.rect(cornerRadius: look.coverRadius, style: .continuous))
            .modifier(NowPlayingStageCoverFace(look: look, front: false))
            .allowsHitTesting(showsNotes)
        }
        .frame(width: side, height: side)
        .shadow(color: .black.opacity(0.35), radius: 24, y: 16)
        .contentShape(.rect(cornerRadius: look.coverRadius))
        .onTapGesture { onTap() }
        .sensoryFeedback(.impact(weight: .light), trigger: showsNotes)
    }
}

extension DynamicTypeSize {
    /// Some steps up, but not into the accessibility sizes, which have layouts of their own.
    fileprivate func larger(by steps: Int) -> Self {
        let sizes = Self.allCases.filter { !$0.isAccessibilitySize }
        guard let index = sizes.firstIndex(of: self) else { return self }
        return sizes[min(sizes.count - 1, index + steps)]
    }
}

private struct NowPlayingFullScreenAction: ViewModifier {
    let action: (@MainActor () -> Void)?

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if let action { Button("Full Screen") { action() } }
        }
    }
}

/// The song's name and artist. Laid out at its large size and scaled with the page.
struct NowPlayingStageName: View, Equatable {
    let track: PlayableTrack
    let entryID: UUID?
    let presentation: QueuePresentation
    let detail: SongDetail?
    let color: Color
    let artistMenu: NowPlayingArtistMenu
    /// Up next is open: its list moves the name along with its rows.
    var isWithQueue = false
    var onFullScreen: (@MainActor () -> Void)? = nil
    /// How wide the playing song's lines would like to be, for a page whose buttons follow the name's end.
    var onWidthChange: (@MainActor (CGFloat) -> Void)? = nil
    let onHeightChange: @MainActor (CGFloat) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.track == rhs.track && lhs.entryID == rhs.entryID && lhs.detail == rhs.detail && lhs.color == rhs.color
            && lhs.artistMenu.key == rhs.artistMenu.key && lhs.isWithQueue == rhs.isWithQueue
            && (lhs.onFullScreen == nil) == (rhs.onFullScreen == nil)
            && (lhs.onWidthChange == nil) == (rhs.onWidthChange == nil)
    }

    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(NowPlayingSongSwipe.self) private var swipe: NowPlayingSongSwipe?
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 24
    @ScaledMetric(relativeTo: .title3) private var artistSize: CGFloat = 18

    var body: some View {
        ZStack(alignment: .leading) {
            NowPlayingSwipeTitles { neighbour in
                if neighbour == nil, let onWidthChange {
                    NowPlayingWantedWidth(onChange: onWidthChange) { titles(nil) }
                } else {
                    titles(neighbour)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .id(entryID)
            .transition(
                QueueSongTransition(presentation: presentation, isHeader: true, isSideways: !isWithQueue))
        }
        // A swipe has already brought its song's name to its place, and Up next moves it with its rows.
        .transaction(value: entryID) { change in
            guard !isWithQueue, !change.disablesAnimations else { return }
            change.animation = swipe?.arrivedTrackID == track.id ? nil : SongArtworkFace.nameSlide
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            onHeightChange($0)
        }
        .foregroundStyle(color)
        .contentShape(.rect)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The header's own song, or the neighbour a swipe is bringing in.
    private func titles(_ neighbour: PlayableTrack?) -> some View {
        let shown = neighbour ?? track
        let isExplicit =
            factsStore?.facts(for: shown.id)?.explicit
            ?? (detail?.song.track.id == shown.id ? detail?.song.isExplicit : nil) ?? false
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                // A name a little too long is set smaller, and a longer one glides to its end and back. The line keeps
                // its full height for it, so the page below stands still from song to song.
                ZStack(alignment: .leadingFirstTextBaseline) {
                    Text(verbatim: "A").hidden()
                    GlidingLine(
                        text: MediaTitleFormatting.song(shown.title), smallest: 0.8, moves: neighbour == nil
                    )
                    .tracking(-0.2)
                    .accessibilityAddTraits(.isHeader)
                    .modifier(NowPlayingFullScreenAction(action: onFullScreen))
                }
                .font(.system(size: titleSize, weight: .bold))
                .lineLimit(1)
                if isExplicit { ExplicitBadge().fixedSize() }
            }
            Group {
                if neighbour == nil {
                    artistMenu
                } else {
                    NowPlayingArtistMenu(
                        artist: MediaTitleFormatting.artist(shown.artist), limitsLines: true, glides: false)
                }
            }
            .font(.system(size: artistSize))
            .lineLimit(1)
            .foregroundStyle(color.dimmed(0.7))
        }
    }
}

/// Reports how wide its content would like to be, whatever room it has.
private struct NowPlayingWantedWidth<Content: View>: View {
    let onChange: @MainActor (CGFloat) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Measure {
            content
            Color.clear
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    onChange($0)
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    /// The content as if it were alone, and a clear line over it as wide as it asks for.
    private struct Measure: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            subviews.first?.sizeThatFits(proposal) ?? .zero
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            guard let content = subviews.first, let line = subviews.last else { return }
            content.place(at: bounds.origin, proposal: proposal)
            let width = content.sizeThatFits(.unspecified).width
            line.place(at: bounds.origin, proposal: ProposedViewSize(width: width, height: 0))
        }
    }
}

/// The star and the menu right after a name go out of the way of the next song's under a swipe. They belong to the song
/// that is leaving, and come back at the end of the new name.
private struct NowPlayingStageLeavesUnderSwipe: ViewModifier {
    let isOn: Bool
    @Environment(NowPlayingSongSwipe.self) private var swipe: NowPlayingSongSwipe?
    @State private var isAway = false

    func body(content: Content) -> some View {
        content
            .opacity(isAway ? 0 : 1)
            .onChange(of: isOn && swipe?.neighbour != nil) { _, leaves in
                withAnimation(leaves ? .easeOut(duration: 0.12) : .easeOut(duration: 0.2).delay(0.12)) {
                    isAway = leaves
                }
            }
    }
}

/// The star and the ••• menu beside the name.
struct NowPlayingStageButtons<MenuItems: View>: View {
    let title: String
    let isFavorite: Bool
    let favoriteLabel: String
    let favoriteIsUpdating: Bool
    let keep: ItemFacts.Keep?
    let palette: ArtworkPalette
    /// They stand right after the name, wherever it ends.
    var followsName = false
    let onFavorite: @MainActor () -> Void
    @ViewBuilder let menuItems: @MainActor () -> MenuItems

    var body: some View {
        HStack(spacing: 4) {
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
                    .font(.system(size: 22, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .menuStyle(.button)
            .buttonStyle(NowPlayingGlyphButtonStyle())
            .accessibilityLabel("More actions for \(MediaTitleFormatting.song(title))")
            // On the player's dark page the menu is dark as well, in light mode too.
            .environment(\.colorScheme, .dark)
        }
        .foregroundStyle(palette.primaryText)
        .modifier(NowPlayingStageLeavesUnderSwipe(isOn: followsName))
    }
}

/// The upright player at accessibility text sizes. The page scrolls, since the song's name alone can fill half of it, but
/// the controls stay at the bottom: at the page's end, Pause was a scroll away.
struct NowPlayingLargeTextPage<Content: View, Controls: View>: View {
    /// A phone on its side has no height for controls that stay; there they end the page.
    let controlsStay: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let controls: Controls
    @State private var visibleHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                content
                if !controlsStay { controls }
            }
            // The room above the controls at least, so that lyrics and Up Next take what the name leaves.
            .frame(minHeight: visibleHeight, alignment: .top)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if controlsStay { controls }
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            // Not the container's size, which leaves the insets out already.
            max(0, geometry.visibleRect.height - geometry.contentInsets.top - geometry.contentInsets.bottom)
        } action: { _, height in
            visibleHeight = height
        }
    }
}
