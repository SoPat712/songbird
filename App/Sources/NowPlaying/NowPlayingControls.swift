import Foundation
import Observation

/// A scrub's display position, retained until its seek reaches the playback clock.
struct NowPlayingScrubState: Equatable, Sendable {
    struct Selection: Equatable, Sendable {
        enum Phase: Equatable, Sendable { case inactive, scrubbing, seeking, landed }

        var id: UUID?
        var phase: Phase = .inactive

        var isPreviewing: Bool { phase == .scrubbing || phase == .seeking }

        func lands(after previous: Self?) -> Bool {
            phase == .landed && previous?.isPreviewing == true && id == previous?.id
        }
    }

    private(set) var id: UUID?
    private(set) var position: TimeInterval?
    private(set) var isScrubbing = false
    private(set) var timelineID: UUID?
    private var entryID: UUID?

    mutating func drag(to position: TimeInterval, timelineID: UUID?, entryID: UUID? = nil) {
        guard position.isFinite else { return }
        if !isScrubbing {
            id = UUID()
            self.timelineID = timelineID
            self.entryID = entryID
        }
        self.position = max(0, position)
        isScrubbing = true
    }

    mutating func finish(seeking position: TimeInterval?) {
        self.position = position.flatMap { $0.isFinite ? max(0, $0) : nil }
        isScrubbing = false
    }

    func selection(playingPosition: TimeInterval, timelineID: UUID, entryID: UUID? = nil) -> Selection {
        guard let position, self.entryID == nil || self.entryID == entryID else { return Selection() }
        let sameTimeline = self.timelineID == nil || self.timelineID == timelineID
        if isScrubbing { return Selection(id: id, phase: .scrubbing) }
        return Selection(id: id, phase: sameTimeline && playingPosition != position ? .seeking : .landed)
    }
}

/// Only the scrubber publishes; lyrics read this inside their clock and drawing views.
@MainActor
@Observable
final class NowPlayingScrubPreview {
    private(set) var state = NowPlayingScrubState()

    func publish(_ state: NowPlayingScrubState) {
        if self.state != state { self.state = state }
    }
}

/// Canvas overflow stays separate from text measurement and tap geometry.
enum LyricsDrawingRoom {
    static let top: CGFloat = 36
    static let leading: CGFloat = 32
    static let bottom: CGFloat = 32
    static let trailing: CGFloat = 32
}

#if os(iOS)
import SongbirdModels
import AVKit
import Casting
import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SwiftUI
import UIKit

/// The glass scrubber, transport and output controls shared by both modes and the queue. The phone panel is the same
/// height in every view: its cover-only "Up next" line moved the buttons on each switch and is gone.
/// Only the Cast volume row may still grow it.
struct NowPlayingControls: View, Equatable {
    let playbackID: UUID?
    /// A fixed position for previews; nil follows the player, read only by the scrubber.
    var position: TimeInterval? = nil
    let duration: TimeInterval?
    let quality: AudioQuality?
    let isPlaying: Bool
    /// Play was asked for and the song's audio hasn't arrived yet.
    private var isWaitingForAudio: Bool {
        guard isPlaying else { return false }
        switch player?.status {
        case .loading?, .buffering?: return true
        default: return false
        }
    }
    let canGoNext: Bool
    let showsLyrics: Bool
    let showsQueue: Bool
    let nextTrack: PlayableTrack?
    let context: QueueContext?
    let sleepTimer: SleepTimer?
    let palette: ArtworkPalette?
    let onSeek: @MainActor (TimeInterval) -> Void
    let onPrevious: @MainActor () -> Void
    let onTogglePlayPause: @MainActor () -> Void
    let onNext: @MainActor () -> Void
    let onToggleLyrics: @MainActor () -> Void
    let onToggleQueue: @MainActor () -> Void
    let onSleepTimer: @MainActor () -> Void
    var onHideControls: @MainActor () -> Void = {}
    var onPanelSwipe: (@MainActor () -> Void)? = nil
    var track: PlayableTrack? = nil
    var onWrongLyrics: (@MainActor () -> Void)? = nil
    var onAdjustTiming: (@MainActor () -> Void)? = nil
    /// What the actions read from Now Playing besides its state (phone landscape), so a skipped redraw never keeps
    /// actions made for another layout.
    var actionsKey: Int = 0
    var supportsLyrics = true

    /// Equatable on what it shows, like Up next's rows: its actions reach the player and Now Playing's own state,
    /// which stay the same, so Now Playing redrawing for something else doesn't rebuild the whole panel.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.actionsKey == rhs.actionsKey && lhs.playbackID == rhs.playbackID && lhs.position == rhs.position
            && lhs.duration == rhs.duration
            && lhs.quality == rhs.quality && lhs.isPlaying == rhs.isPlaying && lhs.canGoNext == rhs.canGoNext
            && lhs.showsLyrics == rhs.showsLyrics && lhs.showsQueue == rhs.showsQueue
            && lhs.supportsLyrics == rhs.supportsLyrics
            && lhs.nextTrack == rhs.nextTrack && lhs.context == rhs.context && lhs.sleepTimer == rhs.sleepTimer
            && lhs.palette == rhs.palette && lhs.track == rhs.track
            && (lhs.onPanelSwipe == nil) == (rhs.onPanelSwipe == nil)
            && (lhs.onWrongLyrics == nil) == (rhs.onWrongLyrics == nil)
            && (lhs.onAdjustTiming == nil) == (rhs.onAdjustTiming == nil)
    }

    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(CastController.self) private var cast: CastController?
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.reportsControlHold) private var reportsControlHold
    @Environment(\.lyricsKaraokeControls) private var karaokeControls
    @State private var showsDrivingMode = false
    @State private var scrubberFrame = NowPlayingFrameStore()
    @State private var sourcePill = SongPlaybackPillState()

    private var foreground: Color { palette?.primaryText ?? .white }
    private var isPhoneLandscape: Bool { verticalSizeClass == .compact && !isPadDevice }
    private var usesCompactPanel: Bool {
        isPhoneLandscape && (showsLyrics || showsQueue)
    }
    private var panelPolicy: NowPlayingPanelPolicy {
        NowPlayingPanelPolicy(showsLyrics: showsLyrics, showsQueue: showsQueue)
    }
    private var outputButtonKinds: [NowPlayingPanelPolicy.Button] { panelPolicy.buttons }
    private var panelAnimation: Animation {
        reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.resize
    }

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingControls")
        GlassEffectContainer {
            VStack(spacing: usesCompactPanel ? 2 : 4) {
                // An iPad's panel still holds the mixer; a phone's has its own card above the panel (below).
                if isPadDevice, let karaokeControls, karaokeControls.isOffered, karaokeControls.showsSliders {
                    KaraokeSliderStack(controls: karaokeControls, foreground: foreground)
                        .transition(.opacity)
                }
                NowPlayingScrubber(
                    position: position, duration: duration, quality: quality, color: foreground, onSeek: onSeek,
                    track: track,
                    onPanelSwipe: hidePanel(after:), sourcePill: sourcePill
                )
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    scrubberFrame.frame = $0
                }
                .id(playbackID)
                if isPadDevice {
                    transport
                    footer
                } else {
                    phoneLowerControls
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, usesCompactPanel ? 10 : 14)
            .padding(.bottom, usesCompactPanel ? 6 : 10)
            // A swipe down that starts just above the panel hides it too: one that started barely above
            // it didn't close the player.
            .contentShape(NowPlayingPanelSwipeShape(reachAbove: isPadDevice ? 0 : 44))
            .gesture(
                DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { value in
                    // The scrubber decides its own touches: a scrub never hides the panel, and its swipes
                    // arrive through hidePanel(after:).
                    let scrubberTouchArea = scrubberFrame.frame.insetBy(dx: 0, dy: -NowPlayingScrubberTouch.touchSlop)
                    guard !scrubberTouchArea.contains(value.startLocation) else { return }
                    hidePanel(after: value.translation)
                }
            )
            .foregroundStyle(foreground)
            .glassEffect(.regular.tint(foreground.opacity(0.06)), in: .rect(cornerRadius: SongbirdRadius.panel))
        }
        .modifier(KaraokePanelControls(foreground: foreground))
        .animation(panelAnimation, value: karaokeControls?.showsSliders)
        .animation(NowPlayingTransition.fade, value: karaokeControls?.showsFailure)
        .animation(isPadDevice ? nil : panelAnimation, value: player?.remoteDeviceName != nil)
        // No grabber on the panel: one was tried and felt unnatural. A swipe down still hides it.
        .overlay(alignment: .top) {
            if !isPadDevice, let karaokeControls, karaokeControls.isOffered {
                // A line along the panel's top edge that the card stands on, 8 pt above it. An alignment guide on
                // the card was ignored here and the card sat over the scrubber and buttons.
                Color.clear
                    .frame(height: 0)
                    .overlay(alignment: .bottom) {
                        KaraokeMixerCard(controls: karaokeControls, foreground: foreground)
                            .padding(.bottom, 8)
                    }
            }
        }
    }

    private var phoneLowerControls: some View {
        VStack(spacing: 0) {
            transport
            // The row always shows: the whole panel already tucks away in lyrics, so it needs no fold of its own.
            outputButtons
            if !usesCompactPanel {
                if let deviceName = player?.remoteDeviceName {
                    speakerRow(deviceName)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
    }

    private func hidePanel(after translation: CGSize) {
        if !isPadDevice, panelPolicy.hidesControls(after: translation) {
            (onPanelSwipe ?? onHideControls)()
        }
    }

    private var outputButtons: some View {
        HStack(spacing: 0) {
            ForEach(outputButtonKinds, id: \.self) { button in
                outputButton(button)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
                if button == .playOn, let karaokeControls, karaokeControls.isOffered {
                    KaraokeMicrophoneButton(controls: karaokeControls, foreground: foreground)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
    }

    @ViewBuilder
    private func outputButton(_ button: NowPlayingPanelPolicy.Button) -> some View {
        switch button {
        case .playOn:
            PlayOnButton(color: foreground, track: track, palette: palette, showsDeviceName: false)
        case .sleepTimer:
            sleepTimerButton
        case .drivingMode:
            Button {
                showsDrivingMode = true
            } label: {
                Image(systemName: "car")
                    .font(.body)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                    .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Driving Mode")
            .fullScreenCover(isPresented: $showsDrivingMode) {
                DrivingModeView()
            }
        }
    }

    private var sleepTimerButton: some View {
        Button(action: onSleepTimer) {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let layout =
                    dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 4))
                layout {
                    Image(systemName: sleepTimer == nil ? "moon" : "moon.fill")
                        .font(.body)
                        .accessibilityHidden(true)
                    if let sleepTimer {
                        Text(timerLabel(sleepTimer, at: timeline.date))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(foreground.opacity(0.14), in: .capsule)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(timerAccessibilityLabel(at: timeline.date))
            }
        }
        .buttonStyle(.plain)
    }

    private func speakerRow(_ deviceName: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill")
                .accessibilityHidden(true)
            Text(deviceName)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 100, alignment: .leading)
            Slider(
                value: Binding(
                    get: { cast?.volume ?? 0 },
                    set: { cast?.setVolume($0) }
                ), in: 0...1, onEditingChanged: { reportsControlHold($0) }
            )
            .tint(foreground)
            .frame(minWidth: 44, minHeight: 44)
            .disabled(cast?.volume == nil)
            .accessibilityLabel(String(localized: "Volume on \(deviceName)"))
            // A slider removed mid-drag (the session ended) never reports its release.
            .onDisappear { reportsControlHold(false) }
            Image(systemName: "speaker.wave.3.fill")
                .accessibilityHidden(true)
        }
        .font(.caption)
        .foregroundStyle(foreground.dimmed(0.75))
        .frame(minHeight: 44)
    }

    private var transport: some View {
        HStack(spacing: 0) {
            // Every slot is laid out 44 pt wide so the five buttons sit evenly apart; the transport buttons'
            // wider touch areas still reach past their slots.
            if supportsLyrics {
                modeButton(
                    systemImage: "quote.bubble", size: 21, selected: showsLyrics && !showsQueue,
                    label: showsLyrics && !showsQueue
                        ? String(localized: "Lyrics on, show artwork") : String(localized: "Show Lyrics"),
                    action: onToggleLyrics
                )
                .modifier(NowPlayingLyricsButtonActions(onWrongLyrics: onWrongLyrics, onAdjustTiming: onAdjustTiming))
                .keyboardShortcut("l", modifiers: .command)
                Spacer(minLength: 0)
            } else {
                // The lyrics button's empty slot, so Play stays in the middle opposite the queue button.
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            TransportSkipButton(
                direction: .previous, size: usesCompactPanel ? 26 : 30, width: isPhoneLandscape ? 44 : 52,
                height: usesCompactPanel ? 44 : 60, action: onPrevious
            )
            .frame(width: 44)
            .keyboardShortcut(.leftArrow, modifiers: .command)
            Spacer(minLength: 0)
            transportButton(
                isPlaying ? String(localized: "Pause") : String(localized: "Play"), size: usesCompactPanel ? 32 : 38,
                width: isPhoneLandscape ? 52 : 60, action: onTogglePlayPause
            )
            .frame(width: 44)
            .keyboardShortcut(.space, modifiers: [])
            Spacer(minLength: 0)
            TransportSkipButton(
                direction: .next, size: usesCompactPanel ? 26 : 30, width: isPhoneLandscape ? 44 : 52,
                height: usesCompactPanel ? 44 : 60, action: onNext
            )
            .frame(width: 44)
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(!canGoNext)
            .opacity(canGoNext ? 1 : 0.4)
            Spacer(minLength: 0)
            modeButton(
                systemImage: "text.line.last.and.arrowtriangle.forward", size: 19, selected: showsQueue,
                label: showsQueue ? String(localized: "Queue, showing. Close queue") : String(localized: "Show queue"),
                action: onToggleQueue)
        }
    }

    private var footer: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 4))
            : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            PlayOnButton(color: foreground, track: track, palette: palette)
                .frame(minWidth: 44, minHeight: 44)
            if let karaokeControls, karaokeControls.isOffered {
                KaraokeMicrophoneButton(controls: karaokeControls, foreground: foreground)
            }
            if !showsQueue, let nextTrack {
                Text(upNext(nextTrack))
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(foreground.dimmed(0.6))
                    .frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Spacer(minLength: 0)
            }
            Button(action: onSleepTimer) {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    HStack(spacing: 4) {
                        Image(systemName: sleepTimer == nil ? "moon" : "moon.fill")
                            .accessibilityHidden(true)
                        if let timer = sleepTimer {
                            Text(timerLabel(timer, at: timeline.date))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                        }
                    }
                    .font(.body)
                    .padding(.horizontal, sleepTimer == nil ? 0 : 6)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                    .accessibilityLabel(timerAccessibilityLabel(at: timeline.date))
                }
            }
            .buttonStyle(.plain)
            Button {
                showsDrivingMode = true
            } label: {
                Image(systemName: "car")
                    .font(.body)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
                    .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Driving Mode")
            .fullScreenCover(isPresented: $showsDrivingMode) {
                DrivingModeView()
            }
        }
    }

    private func transportButton(
        _ label: String, size: CGFloat, width: CGFloat, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            PlayPauseGlyph(isPlaying: isPlaying, size: size)
                .waitingRing(isWaitingForAudio)
                .frame(width: width, height: usesCompactPanel ? 44 : 60)
                .contentShape(.rect)
                .accessibilityHidden(true)
        }
        .buttonStyle(TransportButtonStyle(pressedScale: 0.9))
        .accessibilityLabel(label)
    }

    /// Sizes differ per symbol so the tall bubble and the wide queue glyph carry the same weight.
    private func modeButton(
        systemImage: String, size: CGFloat, selected: Bool, label: String, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
        .buttonStyle(NowPlayingGlyphButtonStyle(isSelected: selected))
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func upNext(_ track: PlayableTrack) -> String {
        if let context {
            return String(
                localized: "Up next: \(MediaTitleFormatting.song(track.title)) · from \(context.displayTitle)")
        }
        return String(localized: "Up next: \(MediaTitleFormatting.song(track.title))")
    }

    private func timerLabel(_ timer: SleepTimer, at date: Date) -> String {
        switch timer.end {
        case .date:
            // Rounded up, as the sleep timer's own sheet counts.
            NowPlayingTime.string((timer.remaining(at: date) ?? 0).rounded(.up))
        case .endOfTrack:
            String(localized: "End of song")
        case .endOfAlbum:
            String(localized: "End of album")
        }
    }

    private func timerAccessibilityLabel(at date: Date) -> String {
        guard let sleepTimer else { return String(localized: "Sleep timer") }
        switch sleepTimer.end {
        case .date: return String(localized: "Sleep timer, \(timerLabel(sleepTimer, at: date)) remaining")
        case .endOfTrack: return String(localized: "Sleep timer, music stops at the end of this song")
        case .endOfAlbum: return String(localized: "Sleep timer, music stops at the end of this album")
        }
    }
}

struct NowPlayingTabletTransport: View {
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.lyricsKaraokeControls) private var karaokeControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let playbackID: UUID?
    let track: PlayableTrack
    /// A fixed position for previews; nil follows the player, read only by the scrubber.
    var position: TimeInterval? = nil
    let duration: TimeInterval?
    let quality: AudioQuality?
    let isPlaying: Bool
    /// Play was asked for and the song's audio hasn't arrived yet.
    private var isWaitingForAudio: Bool {
        guard isPlaying else { return false }
        switch player?.status {
        case .loading?, .buffering?: return true
        default: return false
        }
    }
    let canGoNext: Bool
    let color: Color
    let onSeek: @MainActor (TimeInterval) -> Void
    let onPrevious: @MainActor () -> Void
    let onTogglePlayPause: @MainActor () -> Void
    let onNext: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 2) {
            if let karaokeControls, karaokeControls.isOffered, karaokeControls.showsSliders {
                KaraokeSliderStack(controls: karaokeControls, foreground: color)
                    .transition(.opacity)
            }
            NowPlayingScrubber(
                position: position, duration: duration, quality: quality, color: color, onSeek: onSeek, track: track,
                isTabletLayout: true
            )
            .id(playbackID)
            HStack(spacing: 40) {
                TransportSkipButton(direction: .previous, size: 40, height: 54, action: onPrevious)
                    .hoverEffect(.highlight)
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                transportButton(
                    isPlaying ? String(localized: "Pause") : String(localized: "Play"), size: 54,
                    action: onTogglePlayPause
                )
                .keyboardShortcut(.space, modifiers: [])
                TransportSkipButton(direction: .next, size: 40, height: 54, action: onNext)
                    .hoverEffect(.highlight)
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                    .disabled(!canGoNext)
                    .opacity(canGoNext ? 1 : 0.4)
            }
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(color)
        .modifier(KaraokePanelControls(foreground: color, showsNote: false))
        .animation(
            reduceMotion ? NowPlayingTransition.fade : NowPlayingTransition.resize, value: karaokeControls?.showsSliders
        )
    }

    private func transportButton(_ label: String, size: CGFloat, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            PlayPauseGlyph(isPlaying: isPlaying, size: size)
                .waitingRing(isWaitingForAudio)
                .frame(minWidth: 44, minHeight: 54)
                .contentShape(.rect)
                .accessibilityHidden(true)
        }
        .buttonStyle(TransportButtonStyle(pressedScale: 0.9))
        .accessibilityLabel(label)
        .hoverEffect(.highlight)
    }
}

struct NowPlayingTabletModes: View {
    let showsLyrics: Bool
    let color: Color
    let background: Color
    let onLyrics: @MainActor () -> Void
    let onQueue: @MainActor () -> Void
    var palette: ArtworkPalette? = nil
    var sleepTimer: SleepTimer? = nil
    var onWrongLyrics: (@MainActor () -> Void)? = nil
    var onAdjustTiming: (@MainActor () -> Void)? = nil
    var supportsLyrics = true
    @Environment(\.lyricsKaraokeControls) private var karaokeControls
    @State private var showsSleepTimer = false
    @State private var showsDrivingMode = false
    @ScaledMetric(relativeTo: .body) private var timerIconSize: CGFloat = 18

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if supportsLyrics {
                    modeButton(
                        String(localized: "Lyrics"), symbol: "quote.bubble", selected: showsLyrics, action: onLyrics
                    )
                    .modifier(
                        NowPlayingLyricsButtonActions(onWrongLyrics: onWrongLyrics, onAdjustTiming: onAdjustTiming)
                    )
                    .keyboardShortcut("l", modifiers: .command)
                }
                modeButton(
                    String(localized: "Queue"), symbol: "text.line.last.and.arrowtriangle.forward",
                    selected: !showsLyrics, action: onQueue)
                Rectangle()
                    .fill(color.opacity(0.25))
                    .frame(width: 1, height: 24)
                    .padding(.horizontal, 2)
                    .accessibilityHidden(true)
                PlayOnButton(color: color, palette: palette)
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .glassEffect(.regular.tint(color.opacity(0.16)).interactive(), in: .circle)
                if let karaokeControls, karaokeControls.isOffered {
                    KaraokeMicrophoneButton(controls: karaokeControls, foreground: color)
                        .glassEffect(.regular.tint(color.opacity(0.16)).interactive(), in: .circle)
                }
                sleepTimerButton
                Button {
                    showsDrivingMode = true
                } label: {
                    Image(systemName: "car")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(color)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                        .accessibilityHidden(true)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(color.opacity(0.16)).interactive(), in: .circle)
                .accessibilityLabel("Driving Mode")
                .hoverEffect(.highlight)
            }
        }
        .fullScreenCover(isPresented: $showsDrivingMode) {
            DrivingModeView()
        }
        .modifier(KaraokePanelNote(foreground: color, isAbove: false, microphoneFraction: 0.5))
    }

    private var sleepTimerButton: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            Button {
                showsSleepTimer = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: sleepTimer == nil ? "moon" : "moon.fill")
                        .font(
                            sleepTimer == nil
                                ? .title3.weight(.semibold) : .system(size: timerIconSize, weight: .semibold)
                        )
                        .accessibilityHidden(true)
                    if let sleepTimer {
                        Text(timerLabel(sleepTimer, at: timeline.date))
                            .font(.subheadline.bold())
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(showsSleepTimer ? background : color)
                .padding(.leading, sleepTimer == nil ? 0 : 12)
                .padding(.trailing, sleepTimer == nil ? 0 : 14)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.capsule)
                .background(showsSleepTimer ? color : .clear, in: .capsule)
                .glassEffect(
                    showsSleepTimer ? .identity : .regular.tint(color.opacity(0.16)).interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(timerAccessibilityLabel(at: timeline.date))
            .hoverEffect(.highlight)
            .popover(isPresented: $showsSleepTimer, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                SleepTimerView(palette: palette, isPopover: true)
                    .preferredColorScheme(.dark)
            }
        }
    }

    private func timerLabel(_ timer: SleepTimer, at date: Date) -> String {
        switch timer.end {
        case .date: NowPlayingTime.string((timer.remaining(at: date) ?? 0).rounded(.up))
        case .endOfTrack: String(localized: "End of song")
        case .endOfAlbum: String(localized: "End of album")
        }
    }

    private func timerAccessibilityLabel(at date: Date) -> String {
        guard let sleepTimer else { return String(localized: "Sleep timer") }
        switch sleepTimer.end {
        case .date:
            let minutes = max(1, Int(((sleepTimer.remaining(at: date) ?? 0) / 60).rounded(.down)))
            return String(
                AttributedString(localized: "Sleep timer, music stops in ^[\(minutes) minute](inflect: true)")
                    .characters)
        case .endOfTrack: return String(localized: "Sleep timer, music stops at the end of this song")
        case .endOfAlbum: return String(localized: "Sleep timer, music stops at the end of this album")
        }
    }

    private func modeButton(
        _ label: String, symbol: String, selected: Bool, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
        .buttonStyle(NowPlayingGlyphButtonStyle(isSelected: selected))
        .accessibilityLabel(
            selected
                ? String(localized: "\(label), showing", comment: "Playback panel currently visible.")
                : String(localized: "Show \(label.lowercased())", comment: "Open a playback panel.")
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
        .hoverEffect(.highlight)
    }
}

/// Touch and hold the lyrics button for its menu: Adjust timing and, with allstarr, Wrong lyrics?.
struct NowPlayingLyricsButtonActions: ViewModifier {
    let onWrongLyrics: (@MainActor () -> Void)?
    let onAdjustTiming: (@MainActor () -> Void)?

    func body(content: Content) -> some View {
        if onWrongLyrics == nil && onAdjustTiming == nil {
            content
        } else {
            content
                .contextMenu {
                    if let onAdjustTiming {
                        Button(
                            String(localized: "Adjust Timing"), systemImage: "slider.vertical.3", action: onAdjustTiming
                        )
                    }
                    if let onWrongLyrics {
                        Button(
                            AllstarrFixDestination.wrongLyrics.title, systemImage: "text.badge.xmark",
                            action: onWrongLyrics)
                    }
                }
                .accessibilityActions {
                    if let onAdjustTiming {
                        Button(String(localized: "Adjust Timing"), action: onAdjustTiming)
                    }
                    if let onWrongLyrics {
                        Button(AllstarrFixDestination.wrongLyrics.title, action: onWrongLyrics)
                    }
                }
        }
    }
}

/// The scrubber's track and fill, drawn from one animated swell value.
///
/// The fill's width depends on the playback fraction, which changes on every drag event without
/// animation. Built from plain frames, each of those updates re-laid the fill at the swell's final
/// size while the track was still easing, so the white fill outran its backing. As an Animatable view,
/// every frame reads the same in-flight swell for both.
private struct NowPlayingScrubberBar: View, Animatable, Sendable {
    /// How far each end reaches out when the bar swells; the time labels move out with it.
    static let reach: CGFloat = 9
    var swell: CGFloat
    let fraction: CGFloat
    /// The stretches already on this iPhone, as fractions of the song; a seek there starts at once.
    var loaded: [ClosedRange<CGFloat>] = []
    let color: Color
    /// The song's length while it plays; nil keeps the bar at `fraction`.
    var runs: TimeInterval?

    nonisolated var animatableData: CGFloat {
        get { swell }
        set { swell = newValue }
    }

    var body: some View {
        GeometryReader { geometry in
            let trackWidth = geometry.size.width + 2 * Self.reach * swell
            NowPlayingScrubberBarLayers(
                fraction: fraction, loaded: Self.joined(loaded), color: color, swell: swell, runs: runs
            )
            .allowsHitTesting(false)
            .frame(width: trackWidth, height: 6 + 10 * swell)
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.6), .white.opacity(0.08), .clear], startPoint: .top,
                            endPoint: .bottom),
                        lineWidth: 0.75
                    )
                    .opacity(Double(swell))
            }
            .offset(x: -Self.reach * swell, y: -5 * swell)
        }
    }

    /// Loaded stretches in order, with a start within 2% of the song's start or an end within 2% of its end
    /// snapped there, and gaps under 1% joined, so the bar never shows hairline breaks.
    static func joined(_ ranges: [ClosedRange<CGFloat>]) -> [ClosedRange<CGFloat>] {
        var joined: [ClosedRange<CGFloat>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let lower = range.lowerBound < 0.02 ? 0 : range.lowerBound
            let upper = range.upperBound > 0.98 ? 1 : range.upperBound
            guard upper > lower else { continue }
            if let last = joined.last, lower - last.upperBound < 0.01 {
                joined[joined.count - 1] = last.lowerBound...max(last.upperBound, upper)
            } else {
                joined.append(lower...upper)
            }
        }
        return joined
    }
}

/// The bar itself, as plain layers: the track, what's on this iPhone and the played part, all clipped to the
/// track's rounded ends (one clip for all three; stacked capsules left seams and gaps between them).
///
/// It was one SwiftUI `Canvas`. The playing position changes ten times a second, and every change drew the canvas
/// again on the main thread, which then waits for the GPU to take the drawing: a millisecond when nothing else
/// moves, and up to 70 ms each while Up next opens and closes. Pressing the Up next button again and again spent
/// 82% of the main thread's waiting on this bar (`-SongbirdDebugLayerDraws`). A layer that
/// only changes its width is never drawn again at all.
struct NowPlayingScrubberBarLayers: UIViewRepresentable {
    let fraction: CGFloat
    /// Already joined, in order.
    var loaded: [ClosedRange<CGFloat>] = []
    let color: Color
    var swell: CGFloat = 0
    /// The song's length while it plays; nil keeps the bar at `fraction`.
    var runs: TimeInterval?
    /// The part not played yet; nil is a faint `color`.
    var trackColor: Color?

    func makeUIView(context: Context) -> BarView { BarView() }

    func updateUIView(_ view: BarView, context: Context) {
        view.show(
            fraction: fraction, loaded: loaded, color: UIColor(color), swell: swell, runs: runs,
            trackColor: trackColor.map { UIColor($0) })
    }

    final class BarView: UIView {
        private let track = CALayer()
        private let played = CALayer()
        private var loadedLayers: [CALayer] = []
        private var fraction: CGFloat = 0
        private var loaded: [ClosedRange<CGFloat>] = []
        private var runs: TimeInterval?
        private var run: NowPlayingBarRun?
        private var runSize = CGSize.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            track.masksToBounds = true
            layer.addSublayer(track)
            track.addSublayer(played)
            // Its width alone changes, from the leading end.
            played.anchorPoint = CGPoint(x: 0, y: 0.5)
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowRadius = 5
            layer.shadowOffset = CGSize(width: 0, height: 3)
            layer.shadowOpacity = 0
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func show(
            fraction: CGFloat, loaded: [ClosedRange<CGFloat>], color: UIColor, swell: CGFloat, runs: TimeInterval?,
            trackColor: UIColor?
        ) {
            self.fraction = fraction
            self.loaded = loaded
            self.runs = runs
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let alpha = color.cgColor.alpha
            // What isn't on this iPhone yet is fainter, so the loaded part stands out while a song downloads.
            track.backgroundColor =
                (trackColor ?? color.withAlphaComponent(alpha * ((loaded.isEmpty ? 0.25 : 0.14) + 0.09 * swell)))
                .cgColor
            played.backgroundColor = color.cgColor
            while loadedLayers.count < loaded.count {
                let stretch = CALayer()
                track.insertSublayer(stretch, below: played)
                loadedLayers.append(stretch)
            }
            while loadedLayers.count > loaded.count { loadedLayers.removeLast().removeFromSuperlayer() }
            for stretch in loadedLayers { stretch.backgroundColor = color.withAlphaComponent(alpha * 0.24).cgColor }
            layer.shadowOpacity = Float(0.16 * swell)
            place()
            CATransaction.commit()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            place()
            CATransaction.commit()
        }

        private func place() {
            let size = bounds.size
            guard size.width > 0, size.height > 0 else { return }
            let radius = size.height / 2
            track.frame = bounds
            track.cornerRadius = radius
            for (stretch, range) in zip(loadedLayers, loaded) {
                let x = size.width * range.lowerBound
                stretch.frame = CGRect(x: x, y: 0, width: size.width * range.upperBound - x, height: size.height)
            }
            played.frame = CGRect(x: 0, y: 0, width: playedWidth(fraction), height: size.height)
            played.cornerRadius = radius
            followSong()
            layer.shadowPath =
                layer.shadowOpacity > 0 ? UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath : nil
        }

        /// Never narrower than the bar is tall, so the start is a round dot rather than a sliver.
        private func playedWidth(_ fraction: CGFloat) -> CGFloat {
            max(bounds.height, bounds.width * min(1, max(0, fraction)))
        }

        /// Lets the bar run by itself while a short song plays (`NowPlayingBarRun`).
        private func followSong() {
            let key = "playing"
            guard let runs, fraction < 1,
                NowPlayingBarRun.isNeeded(total: runs, width: bounds.width, scale: traitCollection.displayScale)
            else {
                if run != nil { played.removeAnimation(forKey: key) }
                run = nil
                return
            }
            let now = CACurrentMediaTime()
            let agrees = run?.agrees(with: fraction, total: runs, at: now) == true
            // Leaving the screen takes the animation away.
            if agrees, runSize == bounds.size, played.animation(forKey: key) != nil { return }
            // A bar that swells under the finger goes on from where it is.
            let start = agrees ? run?.fraction(at: now) ?? fraction : fraction
            let next = NowPlayingBarRun(total: runs, start: start, startedAt: now)
            let animation = CABasicAnimation(keyPath: "bounds.size.width")
            animation.fromValue = playedWidth(start)
            animation.toValue = playedWidth(1)
            animation.duration = next.duration
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            played.add(animation, forKey: key)
            run = next
            runSize = bounds.size
        }
    }
}

private struct NowPlayingTimeStyle: ViewModifier {
    let isTabletLayout: Bool
    let color: Color

    func body(content: Content) -> some View {
        content
            .font(isTabletLayout ? .caption : .caption2)
            .monospacedDigit()
            .foregroundStyle(color.dimmed(0.68))
    }
}

/// What the player says about the playing song's sound: where it comes from, or its quality.
@MainActor
struct NowPlayingSound {
    let track: PlayableTrack?
    /// The file's own, as the library knows it.
    let quality: AudioQuality?
    let factsStore: ItemFactsStore?
    let player: PlayerController?

    /// Also true for a streamed song with a known service and no serving route yet, which the source line names
    /// as a stand-in (`SongPlaybackSourceLine`), so its place isn't left empty.
    var showsSource: Bool {
        guard let track, let factsStore else { return false }
        let source = factsStore.source(
            for: factsStore.facts(for: track.id), playback: factsStore.playback(for: track.id), itemId: track.id
        )
        return source.showsPlaybackSource || (source.isExternal && source.provider != nil)
    }

    /// What plays, which a converted song has another quality for than its file.
    var played: AudioQuality? {
        guard let player, track == nil || player.currentTrack?.id == track?.id else { return quality }
        return player.streamFormat?.quality(original: quality)
    }

    var text: String? { text(spoken: false) }

    /// The label as VoiceOver says it: "FLAC, 16-bit, 44.1 kilohertz" rather than "16 slash 44.1".
    var spokenText: String? { text(spoken: true) }

    private func text(spoken: Bool) -> String? {
        // An allstarr song's container says little about its sound (a lossy source can arrive as FLAC), so until
        // allstarr's own details arrive the label stays empty instead of guessing.
        guard track?.id.hasPrefix("ext-") != true else { return nil }
        guard let quality = played, let codec = quality.codec else { return nil }
        if player?.streamFormat?.isTranscoded == true, let bitrate = quality.bitrate {
            let kilobits = (bitrate / 1_000).formatted(.number.grouping(.never))
            return spoken
                ? String(localized: "\(codec.uppercased()), \(kilobits) kilobits per second")
                : String(localized: "\(codec.uppercased()) \(kilobits) kbps")
        }
        if let bits = quality.bitDepth, let rate = quality.sampleRate {
            let rate = (Double(rate) / 1_000).formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
            let depth = bits.formatted(.number.grouping(.never))
            return spoken
                ? String(localized: "\(codec.uppercased()), \(depth)-bit, \(rate) kilohertz")
                : String(
                    localized: "\(codec.uppercased()) \(depth)/\(rate)",
                    comment: "Audio codec, bit depth and sample rate in kilohertz.")
        }
        return codec.uppercased()
    }
}

struct NowPlayingScrubber: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverIsOn
    /// Nil follows the player. Only the scrubber reads the playing position, which changes ten times a second.
    let position: TimeInterval?
    let duration: TimeInterval?
    let quality: AudioQuality?
    let color: Color
    let onSeek: @MainActor (TimeInterval) -> Void
    var track: PlayableTrack? = nil
    var isTabletLayout = false
    /// Names the device playing between the times, where no button of the page says it.
    var namesRemoteDevice = false
    /// A downward swipe that began on the scrubber, handed to the panel with its translation.
    var onPanelSwipe: (@MainActor (CGSize) -> Void)? = nil
    /// The source pill's state, kept by the panel across this scrubber's per-song rebuilds.
    var sourcePill: SongPlaybackPillState? = nil
    /// The times at the bar's two ends instead of under it, for a row with the width but not the height.
    var isInline = false
    /// Hidden times still show while the position is being dragged.
    var showsTimes = true
    /// Without it the place between the times is for a wait, an error or the device playing.
    var showsQuality = true
    @GestureState private var isTouching = false
    @State private var touch: NowPlayingScrubberTouch?
    @State private var needsNewTouch = true
    @State private var holdProgress: CGFloat = 0
    @State private var dragStartPosition: TimeInterval?
    @State private var draggedPosition: TimeInterval?
    @State private var scrubPublisher = NowPlayingScrubPublisher()
    @State private var showsSourceDetails = false
    @State private var sourceBounds = CGRect.zero
    @State private var width: CGFloat = 1
    @Namespace private var touchSpace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.isPadDevice) private var isPadDevice
    @Environment(\.reportsControlHold) private var reportsControlHold
    @Environment(\.nowPlayingScrubPreview) private var scrubPreview

    private var total: TimeInterval { duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0 }
    /// How much of the playing song is on this iPhone, shown as a lighter fill (updates at most twice a second).
    private var loadedFractions: [ClosedRange<CGFloat>] {
        guard let player, total > 0, track == nil || player.currentTrack?.id == track?.id else { return [] }
        if player.isFullyLoaded { return [0...1] }
        return player.loadedRanges.map { range in
            CGFloat(min(1, max(0, range.lowerBound / total)))...CGFloat(min(1, max(0, range.upperBound / total)))
        }
    }
    /// The song moves on and nothing else holds the bar.
    private var runsWithSong: Bool {
        guard draggedPosition == nil, position == nil, let player, player.timingAnchor.rate > 0 else { return false }
        return track == nil || player.currentTrack?.id == track?.id
    }
    private var elapsed: TimeInterval {
        let value = draggedPosition ?? position ?? player?.position ?? 0
        guard value.isFinite else { return 0 }
        return total > 0 ? min(max(0, value), total) : max(0, value)
    }
    // Springs start from rest, so the swell builds gradually under the finger. Ease-out curves move
    // fastest at the instant of touch and read as a snap.
    private var pressAnimation: Animation {
        reduceMotion ? SongbirdMotion.quick : .smooth(duration: 0.6)
    }
    private var releaseAnimation: Animation {
        reduceMotion ? SongbirdMotion.quick : .smooth(duration: 0.45)
    }

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingScrubber")
        Group {
            if isInline {
                HStack(spacing: 12) {
                    if showsTimes { elapsedLabel }
                    bar
                        .overlay(alignment: .top) {
                            Group {
                                if !showsTimes, draggedPosition != nil {
                                    HStack {
                                        elapsedLabel
                                        remainingLabel
                                    }
                                } else {
                                    timeMiddle(isStacked: true)
                                }
                            }
                            .lineLimit(1)
                            .fixedSize(horizontal: false, vertical: true)
                            .offset(y: 13 + 5 * holdProgress)
                        }
                    if showsTimes { remainingLabel }
                }
                .modifier(NowPlayingTimeStyle(isTabletLayout: isTabletLayout, color: color))
                .frame(minHeight: 44)
            } else {
                VStack(spacing: isTabletLayout ? 6 : 5) {
                    // With nothing to say most of the time, the row keeps no height: what comes up lies over the
                    // room above the buttons, which stay where they are.
                    if showsTimes || showsQuality {
                        bar
                        timeLabels
                            // The bar's bottom grows by 5 pt; the entire row follows the same curve.
                            .offset(y: 5 * holdProgress)
                    } else {
                        bar.overlay(alignment: .top) { timeLabels.offset(y: 11 + 5 * holdProgress) }
                    }
                }
                .padding(.bottom, 5)
                .frame(minHeight: 44, alignment: .top)
            }
        }
        // One gesture owns both scrubbing and clean source-label taps.
        .padding(.top, NowPlayingScrubberTouch.touchSlop)
        .contentShape(.rect)
        .coordinateSpace(name: touchSpace)
        .gesture(seekGesture)
        .padding(.top, -NowPlayingScrubberTouch.touchSlop)
        .onChange(of: isTouching) {
            reportsControlHold(isTouching)
            if !isTouching { endTouch() }
        }
        .onDisappear {
            reportsControlHold(false)
            endTouch()
        }
        #if DEBUG
        .task { await debugScrubPress() }
        #endif
    }

    private var bar: some View {
        NowPlayingScrubberBar(
            swell: holdProgress, fraction: CGFloat(total > 0 ? elapsed / total : 0), loaded: loadedFractions,
            color: color, runs: runsWithSong ? total : nil
        )
        .frame(height: 6)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = max(1, $0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        // The spoken position is formatted only for VoiceOver; it was rebuilt ten times a second for no one.
        .accessibilityValue(voiceOverIsOn ? accessibilityPosition : "")
        .accessibilityAdjustableAction { direction in
            guard total > 0 else { return }
            switch direction {
            case .increment: onSeek(min(total, elapsed + 10))
            case .decrement: onSeek(max(0, elapsed - 10))
            @unknown default: break
            }
        }
    }

    #if DEBUG
    /// `-SongbirdDebugScrubPress`: after 1.5 s, swell as a press does and move the drag position every
    /// frame without animation, as a fast finger does (two minutes in a second), then release. For recording
    /// the swell and the time labels on a simulator.
    private func debugScrubPress() async {
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugScrubPress"), total > 0 else { return }
        do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
        let start = elapsed
        withAnimation(pressAnimation) { holdProgress = 1 }
        for frame in 1...60 {
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            draggedPosition = min(total, start + Double(frame) * 2)
        }
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        endTouch()
    }
    #endif

    private var seekGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(touchSpace))
            .updating($isTouching) { _, isTouching, _ in
                isTouching = true
            }
            .onChanged { value in
                if needsNewTouch {
                    touch = nil
                    dragStartPosition = nil
                    draggedPosition = nil
                    needsNewTouch = false
                }
                var currentTouch = touch ?? NowPlayingScrubberTouch(startLocation: value.startLocation)
                currentTouch.update(translation: value.translation)
                touch = currentTouch
                guard currentTouch.isScrubbing else {
                    if currentTouch.isPanelSwipe {
                        draggedPosition = nil
                        scrubPublisher.finish(seeking: nil)
                        if holdProgress != 0 { withAnimation(releaseAnimation) { holdProgress = 0 } }
                    }
                    return
                }
                if holdProgress == 0 {
                    withAnimation(pressAnimation) { holdProgress = 1 }
                }
                if dragStartPosition == nil {
                    dragStartPosition = elapsed
                }
                guard total > 0 else { return }
                let position = target(for: value.translation.width)
                draggedPosition = position
                let followsPlayer = self.position == nil
                scrubPublisher.drag(
                    to: position, timelineID: followsPlayer ? player?.lyricsClock.anchor.timelineID : nil,
                    entryID: followsPlayer ? player?.queue.current?.id : nil, preview: scrubPreview
                )
            }
            .onEnded { value in
                var completedTouch = touch ?? NowPlayingScrubberTouch(startLocation: value.startLocation)
                completedTouch.update(translation: value.translation)
                let opensDetails = completedTouch.opensDetails(in: sourceBounds, endLocation: value.location)
                let start = dragStartPosition
                let target = target(for: value.translation.width)
                let seeks =
                    total > 0 && completedTouch.isScrubbing && start != nil
                    && abs(value.translation.width) >= 1 && target != start
                endTouch(seeking: seeks ? target : nil)
                if opensDetails { showsSourceDetails = true }
                if completedTouch.isPanelSwipe {
                    onPanelSwipe?(value.translation)
                    return
                }
                // A touch without a drag only swells the track; it never seeks.
                guard seeks else { return }
                onSeek(target)
            }
    }

    private func endTouch(seeking position: TimeInterval? = nil) {
        // Retain classification through the gesture-state reset, which can precede onEnded.
        if !needsNewTouch || position != nil { scrubPublisher.finish(seeking: position) }
        needsNewTouch = true
        draggedPosition = nil
        if holdProgress != 0 {
            withAnimation(releaseAnimation) { holdProgress = 0 }
        }
    }

    private var timeLabels: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // The two times share a line, at the bar's two ends, with the source or quality under them: as three
                // rows they ran into the playback buttons at the largest sizes.
                VStack(spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        elapsedLabel
                        Spacer(minLength: 0)
                        remainingLabel
                    }
                    timeMiddle(isStacked: true)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if timesAreShown { elapsedLabel }
                    timeMiddle(isStacked: false)
                    if timesAreShown { remainingLabel }
                }
            }
        }
        .modifier(NowPlayingTimeStyle(isTabletLayout: isTabletLayout, color: color))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timesAreShown: Bool { showsTimes || draggedPosition != nil }

    private var elapsedLabel: some View {
        timeLabel(NowPlayingTime.string(elapsed), alignment: .leading)
    }

    private var remainingLabel: some View {
        timeLabel(total > 0 ? "-\(NowPlayingTime.string(total - elapsed))" : "–:––", alignment: .trailing)
    }

    /// What sits between the times: a wait or an error, the device playing, the song's source or its quality.
    @ViewBuilder
    private func timeMiddle(isStacked: Bool) -> some View {
        if player?.isWaitingForConnection == true {
            Text(
                player?.isWaitingForServer == true
                    ? player?.serverWaitDetail ?? String(localized: "Waiting for the server")
                    : String(localized: "Waiting for connection")
            )
            .foregroundStyle(color)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
        } else if let error = player?.lastError {
            Text(error)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        } else if isPadDevice || namesRemoteDevice, let deviceName = player?.remoteDeviceName {
            Text("Playing on \(deviceName)")
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
            // A pill still dimmed from the previous song keeps its place until this song's label is known.
        } else if !showsQuality {
            Spacer(minLength: 0)
        } else if sound.showsSource || sourcePill?.shown != nil, let track {
            SongPlaybackSourceLine(
                track: track, showsDetails: $showsSourceDetails, quality: sound.played, color: color,
                state: sourcePill
            )
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named(touchSpace)).insetBy(dx: 0, dy: -15)
            } action: {
                sourceBounds = $0
            }
            .onDisappear { sourceBounds = .zero }
        } else if let quality = sound.text {
            Text(quality)
                .fontWeight(.semibold)
                .foregroundStyle(color.opacity(0.85))
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .accessibilityHidden(true)
        } else if !isStacked {
            Spacer(minLength: 0)
        }
    }

    private func timeLabel(_ value: String, alignment: HorizontalAlignment) -> some View {
        TimeLabelLayout(alignment: alignment) {
            // Every second shows the moment it is reached while scrubbing. An animated change cross-fades
            // the digits, and a drag replaced them before they faded in, leaving only "1:" on screen.
            // Held, the labels move out with the swollen bar's ends, turn bold and fully bright, like Apple Music's;
            // a bold copy fades in over the regular one, since a font's weight doesn't animate.
            let isLeading = alignment == .leading
            ZStack(alignment: isLeading ? .topLeading : .topTrailing) {
                Text(value)
                    .fontWeight(.semibold)
                    .opacity(1 - Double(holdProgress))
                Text(value)
                    .fontWeight(.bold)
                    .opacity(Double(holdProgress))
            }
            .contentTransition(.identity)
            .animation(nil, value: value)
            .foregroundStyle(color.opacity(0.68 + 0.32 * Double(holdProgress)))
            .scaleEffect(1 + 0.06 * holdProgress, anchor: isLeading ? .topLeading : .topTrailing)
            .offset(x: (isLeading ? -1 : 1) * NowPlayingScrubberBar.reach * holdProgress)
            .accessibilityHidden(true)
        }
    }

    private struct TimeLabelLayout: Layout {
        let alignment: HorizontalAlignment

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let label = subviews.first else { return .zero }
            let size = label.sizeThatFits(.unspecified)
            // Reserve the held size so scaled digits cannot collide with the center label.
            return CGSize(width: size.width * 1.06, height: size.height * 1.06)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            guard let label = subviews.first else { return }
            let isLeading = alignment == .leading
            label.place(
                at: CGPoint(x: isLeading ? bounds.minX : bounds.maxX, y: bounds.minY),
                anchor: isLeading ? .topLeading : .topTrailing,
                proposal: .unspecified
            )
        }

        func explicitAlignment(
            of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
            cache: inout ()
        ) -> CGFloat? {
            guard guide == .firstTextBaseline, let label = subviews.first else { return nil }
            return label.dimensions(in: .unspecified)[guide]
        }
    }

    /// What is known of the song's sound.
    private var sound: NowPlayingSound {
        NowPlayingSound(track: track, quality: quality, factsStore: factsStore, player: player)
    }

    private var accessibilityPosition: String {
        let time =
            total > 0
            ? String(localized: "\(NowPlayingTime.string(elapsed)) of \(NowPlayingTime.string(total))")
            : String(localized: "\(NowPlayingTime.string(elapsed)), duration unknown")
        return sound.spokenText.map { "\(time), \($0)" } ?? time
    }

    private func target(for translation: CGFloat) -> TimeInterval {
        let start = dragStartPosition ?? elapsed
        return min(max(start + Double(translation / width) * total, 0), total)
    }
}

enum NowPlayingTime {
    static func string(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "0:00" }
        let value = Int(min(max(0, seconds.rounded(.down)), Double(Int.max / 2)))
        if value >= 3_600 {
            return Duration.seconds(value).formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 1)))
        }
        return Duration.seconds(value).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
    }
}

#Preview("Now Playing · Scrubber") {
    @Previewable @State var position: TimeInterval = 96
    NowPlayingScrubber(
        position: position, duration: 252,
        quality: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000),
        color: .white, onSeek: { position = $0 }
    )
    .padding(32)
    .background(Color(red: 0.35, green: 0.09, blue: 0.19))
}

#Preview("Now Playing · iPad sleep timer", traits: .fixedLayout(width: 700, height: 100)) {
    let palette = ArtworkPalette(
        background: Color(red: 0.35, green: 0.09, blue: 0.19),
        primaryText: .white, secondaryText: .white.opacity(0.7), isDark: true
    )
    NowPlayingTabletModes(
        showsLyrics: true, color: palette.primaryText, background: palette.background,
        onLyrics: {}, onQueue: {},
        palette: palette,
        sleepTimer: SleepTimer(end: .date(.now.addingTimeInterval(1_421)), minutes: 30)
    )
    .padding(.top, 26)
    .padding(.trailing, 28)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    .background(palette.background)
}

#Preview("Now Playing · Phone panel") {
    @Previewable @State var karaokeControls = KaraokeControlsState(modelAvailable: true)
    @Previewable @State var showsLyrics = true
    @Previewable @State var showsQueue = false
    @Previewable @State var controlsAreHidden = false
    let track = PlayableTrack(id: "two-moons", title: "Two Moons Over Ohio", artist: "Juno Reyes")
    let next = PlayableTrack(id: "paper-moons", title: "Paper Moons", artist: "Juno Reyes")
    VStack {
        Spacer()
        if controlsAreHidden {
            NowPlayingControlsHint(color: .white) { controlsAreHidden = false }
        } else {
            NowPlayingControls(
                playbackID: nil, position: 96, duration: 252,
                quality: AudioQuality(codec: "flac", isLossless: true, bitDepth: 24, sampleRate: 96_000),
                isPlaying: true, canGoNext: true, showsLyrics: showsLyrics, showsQueue: showsQueue,
                nextTrack: next, context: QueueContext(kind: .playlist, title: "Heavy Rotation"),
                sleepTimer: SleepTimer(end: .date(.now.addingTimeInterval(1_421)), minutes: 30),
                palette: nil, onSeek: { _ in }, onPrevious: {}, onTogglePlayPause: {}, onNext: {},
                onToggleLyrics: {
                    showsLyrics.toggle()
                    showsQueue = false
                },
                onToggleQueue: { showsQueue.toggle() }, onSleepTimer: {},
                onHideControls: { controlsAreHidden = true }, track: track
            )
        }
    }
    .padding(16)
    .environment(\.lyricsKaraokeControls, karaokeControls)
    .background(Color(red: 0.35, green: 0.09, blue: 0.19))
    .preferredColorScheme(.dark)
}

/// The scrubber's global frame, read only when a drag ends. Kept out of view state: it changes on every frame of a
/// panel slide, and each change redrew the whole panel.
@MainActor
private final class NowPlayingFrameStore {
    var frame = CGRect.null
}

extension EnvironmentValues {
    /// The Now Playing screen's scrub preview; passing the reference never observes its changing position.
    var nowPlayingScrubPreview: NowPlayingScrubPreview? {
        get { self[NowPlayingScrubPreviewKey.self] }
        set { self[NowPlayingScrubPreviewKey.self] = newValue }
    }

    /// Called when a press on a panel control (the scrubber or a volume slider) begins or ends, so the
    /// lyrics view's auto-hide waits for the finger to lift.
    var reportsControlHold: @MainActor (Bool) -> Void {
        get { self[ControlHoldKey.self] }
        set { self[ControlHoldKey.self] = newValue }
    }
}

private struct ControlHoldKey: EnvironmentKey {
    static let defaultValue: @MainActor (Bool) -> Void = { _ in }
}

private struct NowPlayingScrubPreviewKey: EnvironmentKey {
    static let defaultValue: NowPlayingScrubPreview? = nil
}

/// Gesture events can arrive more often than display frames; only the newest state is published on each tick.
/// The link retains this publisher through the final frame, even if rotation removes the scrubber first.
@MainActor
private final class NowPlayingScrubPublisher: NSObject {
    private var pending = NowPlayingScrubState()
    private weak var preview: NowPlayingScrubPreview?
    private var displayLink: CADisplayLink?

    func drag(to position: TimeInterval, timelineID: UUID?, entryID: UUID?, preview: NowPlayingScrubPreview?) {
        self.preview = preview
        pending.drag(to: position, timelineID: timelineID, entryID: entryID)
        requestFrame()
    }

    func finish(seeking position: TimeInterval?) {
        pending.finish(seeking: position)
        requestFrame()
    }

    private func requestFrame() {
        guard preview != nil, displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(publishFrame(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func publishFrame(_ link: CADisplayLink) {
        preview?.publish(pending)
        if !pending.isScrubbing || preview == nil {
            link.invalidate()
            displayLink = nil
        }
    }
}

/// The panel's touch area, reaching a little above its top edge for swipes that start just above it.
private struct NowPlayingPanelSwipeShape: Shape {
    let reachAbove: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - reachAbove, width: rect.width, height: rect.height + reachAbove))
    }
}
#endif

/// Where the lyrics and Up next buttons lead. The lyrics trade places with the cover and nothing else: their button
/// never goes back to Up next. Up next opens over whichever of the two is showing, and its button closes it back to
/// that one, as a sheet would. Until then both buttons went back through
/// one stack of pages.
struct NowPlayingPageTrail<Page: Equatable & Sendable>: Equatable, Sendable {
    /// The page the overlay was opened over; nil when that was the cover, or the overlay isn't open.
    private(set) var under: Page?
    /// The overlay, when the page on screen was opened from it, so that turning that page off returns there. Not when
    /// the overlay had been opened over the same page: the two then led back to each other and never to the cover.
    private(set) var back: Page?

    /// Records a move between pages, nil being the cover. `overlay` is the page that opens over the others, `closes`
    /// says that the page left was turned off, so nothing is under the one it returns to.
    mutating func move(from source: Page?, to destination: Page?, overlay: Page, closes: Bool = false) {
        guard destination == overlay else {
            back = source == overlay && destination != nil && under != destination ? overlay : nil
            under = nil
            return
        }
        back = nil
        if closes { under = nil } else if source != overlay { under = source }
    }
}

/// A sideways swipe on the song's title: left for the next song, right for the previous one.
/// Mostly-vertical drags stay with the swipe down that closes the player.
enum NowPlayingTitleSwipe {
    /// 1 for next, -1 for previous, nil when the drag isn't a deliberate sideways swipe.
    static func step(translation: CGSize, predicted: CGSize) -> Int? {
        let travel = abs(translation.width)
        guard travel > 1.5 * abs(translation.height),
            travel >= 50 || (travel >= 24 && abs(predicted.width) >= 140)
        else { return nil }
        return translation.width < 0 ? 1 : -1
    }

    /// How far a sideways drag has gone toward the neighbouring song, from -1 (the next one is in) to 1 (the
    /// previous one is). With no song on that side the title and cover give a little and no more.
    static func progress(translation: CGFloat, travel: CGFloat, hasNeighbour: Bool) -> CGFloat {
        guard travel > 0, translation.isFinite else { return 0 }
        let share = max(-1, min(1, translation / travel))
        return hasNeighbour ? share : share * 0.15
    }

    /// Whether letting go changes the song: beyond a safe area around the middle, or flicked toward the neighbour
    /// (`predicted` is where the drag would coast to, as a share of the way). Inside it everything settles back and
    /// the song plays on.
    static func commits(progress: CGFloat, predicted: CGFloat) -> Bool {
        abs(progress) >= 0.4
            || (abs(progress) >= 0.08 && abs(predicted) >= 0.5 && (predicted < 0) == (progress < 0))
    }
}

struct NowPlayingPanelPolicy: Sendable {
    enum Button: Hashable, Sendable {
        case playOn, sleepTimer, drivingMode
    }

    let showsLyrics: Bool
    let showsQueue: Bool

    var buttons: [Button] {
        [.playOn, .sleepTimer, .drivingMode]
    }

    func hidesControls(after translation: CGSize) -> Bool {
        // Mostly downward is enough; a thumb's swipe curves sideways.
        showsLyrics && !showsQueue && translation.height >= 30
            && translation.height > 0.6 * abs(translation.width)
    }
}
