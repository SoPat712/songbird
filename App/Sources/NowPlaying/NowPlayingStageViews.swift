import DesignSystem
import LyricsKit
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The playing position and the five buttons, on the cover and at the bottom of full-screen lyrics.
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
    let track: PlayableTrack?
    let color: Color
    /// Set on the cover, whose sideways drags turn it over: a drag on the bar has to stay a scrub.
    var look: NowPlayingStageLook? = nil
    /// The cover and the bar both have these buttons; only the ones on screen answer the keyboard.
    var takesKeys = true
    let onSeek: @MainActor (TimeInterval) -> Void
    let onPrevious: @MainActor () -> Void
    let onTogglePlayPause: @MainActor () -> Void
    let onNext: @MainActor () -> Void
    let onToggleLyrics: @MainActor () -> Void
    let onToggleQueue: @MainActor () -> Void
    var onWrongLyrics: (@MainActor () -> Void)? = nil
    var onAdjustTiming: (@MainActor () -> Void)? = nil

    /// On what it shows: its actions reach the player and Now Playing's own state, which stay the same.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.playbackID == rhs.playbackID && lhs.position == rhs.position && lhs.duration == rhs.duration
            && lhs.quality == rhs.quality && lhs.isPlaying == rhs.isPlaying && lhs.canGoNext == rhs.canGoNext
            && lhs.showsLyrics == rhs.showsLyrics && lhs.showsQueue == rhs.showsQueue
            && lhs.supportsLyrics == rhs.supportsLyrics && lhs.track == rhs.track && lhs.color == rhs.color
            && lhs.takesKeys == rhs.takesKeys
            && (lhs.onWrongLyrics == nil) == (rhs.onWrongLyrics == nil)
            && (lhs.onAdjustTiming == nil) == (rhs.onAdjustTiming == nil)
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
        VStack(spacing: 2) {
            NowPlayingScrubber(
                position: position, duration: duration, quality: quality, color: color, onSeek: onSeek, track: track,
                namesRemoteDevice: true, sourcePill: sourcePill
            )
            .id(playbackID)
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(NowPlayingStageLook.coverSpace))
            } action: {
                look?.scrubberFrame = $0
            }
            buttons
        }
        .foregroundStyle(color)
    }

    private func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = .command) -> KeyboardShortcut? {
        takesKeys ? KeyboardShortcut(key, modifiers: modifiers) : nil
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            if supportsLyrics {
                modeButton(
                    systemImage: "quote.bubble", size: 21, selected: showsLyrics,
                    label: showsLyrics
                        ? String(localized: "Lyrics on, show artwork") : String(localized: "Show Lyrics"),
                    action: onToggleLyrics
                )
                .modifier(NowPlayingLyricsButtonActions(onWrongLyrics: onWrongLyrics, onAdjustTiming: onAdjustTiming))
                .keyboardShortcut(key("l"))
            } else {
                // The lyrics button's empty slot, so Play stays in the middle opposite the queue button.
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            TransportSkipButton(direction: .previous, size: 28, width: 56, height: 56, action: onPrevious)
                .frame(width: 44)
                .keyboardShortcut(key(.leftArrow))
            Spacer(minLength: 0)
            Button(action: onTogglePlayPause) {
                PlayPauseGlyph(isPlaying: isPlaying, size: 38)
                    .waitingRing(isWaitingForAudio)
                    .frame(width: 64, height: 56)
                    .contentShape(.rect)
                    .accessibilityHidden(true)
            }
            .buttonStyle(TransportButtonStyle(pressedScale: 0.9))
            .accessibilityLabel(isPlaying ? String(localized: "Pause") : String(localized: "Play"))
            .frame(width: 44)
            .keyboardShortcut(key(.space, []))
            Spacer(minLength: 0)
            TransportSkipButton(direction: .next, size: 28, width: 56, height: 56, action: onNext)
                .frame(width: 44)
                .keyboardShortcut(key(.rightArrow))
                .disabled(!canGoNext)
                .opacity(canGoNext ? 1 : 0.4)
            Spacer(minLength: 0)
            modeButton(
                systemImage: "text.line.last.and.arrowtriangle.forward", size: 19, selected: showsQueue,
                label: showsQueue ? String(localized: "Queue, showing. Close queue") : String(localized: "Show queue"),
                action: onToggleQueue)
        }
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
        // The cover's buttons shrink with it: on a small phone 44 points are drawn as 36.
        .buttonStyle(NowPlayingGlyphButtonStyle(isSelected: selected, touchOutset: 8))
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The controls where they sit on the cover: white over the picture's darkened lower part, whatever its colors.
struct NowPlayingStageCoverControls: View {
    let controls: NowPlayingStageControls
    let look: NowPlayingStageLook
    let onTap: @MainActor () -> Void

    var body: some View {
        controls
            .equatable()
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .coordinateSpace(.named(NowPlayingStageLook.coverSpace))
            .contentShape(.rect)
            .onTapGesture { onTap() }
            .environment(\.colorScheme, .dark)
            .modifier(NowPlayingStageCoverFace(look: look, front: true))
    }
}

/// One side of the cover as it turns over. The picture and the buttons on it are hosted apart, so both turn alike.
private struct NowPlayingStageCoverFace: ViewModifier {
    let look: NowPlayingStageLook
    let front: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // A shallow turn: a deeper one swings the near edge over the name below.
        content.modifier(
            SongArtworkFace(angle: look.turn, front: front, crossfade: reduceMotion, perspective: 0.28))
    }
}

/// Back to the current line and Translate, over the lower edge of the lyrics and clear of its fade.
struct NowPlayingStagePaneButtons: View {
    static let width: CGFloat = 60
    /// Both buttons, one on the other.
    static let height: CGFloat = 100

    let slot: LyricsPaneButtonsSlot
    let look: NowPlayingStageLook
    let color: Color

    var body: some View {
        LyricsFollowTranslationPill(
            showsFollowButton: slot.buttons?.showsFollowButton ?? false,
            currentLineSymbol: slot.buttons?.currentLineSymbol ?? "arrow.down.to.line",
            showsTranslationButton: slot.buttons?.showsTranslationButton ?? false, isOn: slot.buttons?.isOn ?? false,
            phase: slot.buttons?.phase ?? .idle, toggleFeedback: slot.buttons?.toggleFeedback ?? 0,
            failureFeedback: slot.buttons?.failureFeedback ?? 0, foreground: color, onFollow: { slot.onFollow() },
            onToggle: { slot.onToggle() }
        )
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            look.paneButtonsHeight = $0
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// The controls at the bottom of the full size, with the page's own color behind them.
struct NowPlayingStageBar: View {
    let controls: NowPlayingStageControls
    let background: Color
    let onHeightChange: @MainActor (CGFloat) -> Void

    var body: some View {
        controls
            .equatable()
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                onHeightChange($0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .background {
                LinearGradient(
                    stops: [
                        .init(color: background.opacity(0), location: 0),
                        .init(color: background.opacity(0.75), location: 0.3),
                        .init(color: background.opacity(0.85), location: 1),
                    ], startPoint: .top, endPoint: .bottom
                )
                // Past the row's own edges, to the sides and the bottom of the screen.
                .padding(.horizontal, -400)
                .padding(.top, -56)
                .padding(.bottom, -60)
                .allowsHitTesting(false)
            }
    }
}

/// The cover, with the song's liner notes on its back.
struct NowPlayingStageCover: View {
    let track: PlayableTrack
    let detail: SongDetail?
    let lyrics: Lyrics?
    let isLoading: Bool
    let palette: ArtworkPalette
    let showsNotes: Bool
    let isSmall: Bool
    let look: NowPlayingStageLook
    let onTap: @MainActor () -> Void
    let onTurn: @MainActor () -> Void
    /// Fills the page with the lyrics or Up next, where that is the next size: a pull has no other equivalent.
    var onFullScreen: (@MainActor () -> Void)? = nil

    var body: some View {
        let _ = DebugBodyCount.tick("NowPlayingStageCover")
        let side = NowPlayingStageGeometry.coverSide
        ZStack {
            NowPlayingSongArtwork(
                track: track, side: side, cornerRadius: look.coverRadius, isEnabled: !showsNotes,
                followsSwipe: !showsNotes,
                scrim: NowPlayingCoverScrim(color: palette.background.mix(with: .black, by: 0.72), opacity: look.scrim)
            )
            .modifier(NowPlayingStageCoverFace(look: look, front: true))
            .accessibilityHidden(showsNotes)
            LinerNotesContent(
                track: track, detail: detail, lyrics: lyrics, isLoading: isLoading, color: palette.primaryText,
                background: palette.background, includesFlipHint: true
            )
            .frame(width: side, height: side)
            .background(
                palette.background.shadow(.inner(color: .black.opacity(0.2), radius: 30)),
                in: .rect(cornerRadius: look.coverRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: look.coverRadius, style: .continuous)
                    .strokeBorder(palette.primaryText.opacity(0.12), lineWidth: 1)
            }
            .clipShape(.rect(cornerRadius: look.coverRadius, style: .continuous))
            .modifier(NowPlayingStageCoverFace(look: look, front: false))
            .allowsHitTesting(showsNotes)
            .accessibilityHidden(!showsNotes)
        }
        .frame(width: side, height: side)
        .shadow(color: .black.opacity(0.35), radius: 24, y: 16)
        .contentShape(.rect(cornerRadius: look.coverRadius))
        .onTapGesture { onTap() }
        .accessibilityElement(children: showsNotes ? .contain : .ignore)
        .accessibilityLabel(
            isSmall
                ? String(localized: "Show cover")
                : showsNotes
                    ? String(localized: "Liner notes")
                    : String(localized: "\(MediaTitleFormatting.album(track.album ?? track.title)) artwork")
        )
        .accessibilityHint(
            isSmall || showsNotes ? String(localized: "Shows the cover") : String(localized: "Shows liner notes")
        )
        .accessibilityAddTraits(.isButton)
        // By touch the buttons on the cover come and go with a tap; by voice the notes behind it are what matters.
        .accessibilityAction { isSmall ? onTap() : onTurn() }
        .modifier(NowPlayingFullScreenAction(action: onFullScreen))
        .sensoryFeedback(.impact(weight: .light), trigger: showsNotes)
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
struct NowPlayingStageName: View {
    let track: PlayableTrack
    let entryID: UUID?
    let presentation: QueuePresentation
    let detail: SongDetail?
    let color: Color
    let artistMenu: NowPlayingArtistMenu
    var onFullScreen: (@MainActor () -> Void)? = nil
    let onHeightChange: @MainActor (CGFloat) -> Void
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 24
    @ScaledMetric(relativeTo: .title3) private var artistSize: CGFloat = 18

    var body: some View {
        ZStack(alignment: .leading) {
            NowPlayingSwipeTitles { neighbour in titles(neighbour) }
                .fixedSize(horizontal: false, vertical: true)
                .id(entryID)
                .transition(QueueSongTransition(presentation: presentation, isHeader: true))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            onHeightChange($0)
        }
        .foregroundStyle(color)
        .contentShape(.rect)
        .modifier(NowPlayingSongSwipeGesture(travel: NowPlayingSongSwipe.titleTravel))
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
                // A name a little too long is set smaller rather than cut by its last letters. The line keeps its
                // full height for it, so the page below stands still from song to song.
                ZStack(alignment: .leadingFirstTextBaseline) {
                    Text(verbatim: "A").hidden()
                    Text(MediaTitleFormatting.song(shown.title))
                        .tracking(-0.2)
                        .minimumScaleFactor(0.8)
                }
                .font(.system(size: titleSize, weight: .bold))
                .lineLimit(1)
                if isExplicit { ExplicitBadge().fixedSize() }
            }
            .accessibilityAddTraits(.isHeader)
            .modifier(NowPlayingFullScreenAction(action: onFullScreen))
            Group {
                if neighbour == nil {
                    artistMenu
                } else {
                    NowPlayingArtistMenu(artist: MediaTitleFormatting.artist(shown.artist), limitsLines: true)
                }
            }
            .font(.system(size: artistSize))
            .lineLimit(1)
            .foregroundStyle(color.opacity(0.7))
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
        }
        .foregroundStyle(palette.primaryText)
    }
}
