import DesignSystem
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI

/// The small player of a wide window: a bar over the lower edge of the page with the playing song in its middle, the
/// controls before it and the ways into the player after it. It takes the width it is given, and leaves out the buttons
/// that `playerBarPieces` has no room for.
struct PlayerBar: View {
    let song: MiniPlayerSong
    let status: PlaybackStatus
    let isShuffled: Bool
    let repeatMode: RepeatMode
    var showsLyricsButton = true
    /// Where the line stands on a page without a player behind it.
    var fixedPosition: Double?
    var onTogglePlayPause: @MainActor () -> Void = {}
    var onShuffle: @MainActor (Bool) -> Void = { _ in }
    var onRepeat: @MainActor (RepeatMode) -> Void = { _ in }
    var onOpenPage: @MainActor (NowPlayingMode?) -> Void = { _ in }
    @Environment(\.playerBarPieces) private var pieces
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = DebugBodyCount.tick("PlayerBar")
        HStack(spacing: 0) {
            shuffle.modifier(PlayerBarSlot(isShown: pieces.modes))
            TransportSkipButton(
                direction: .previous, size: 22, width: PlayerBarPieces.button, height: PlayerBarPieces.button,
                action: song.onPrevious
            )
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .hoverEffect(.highlight)
            MiniPlayerPlayButton(isPlaying: song.isPlaying, status: status, size: 31, action: onTogglePlayPause)
            TransportSkipButton(
                direction: .next, size: 22, width: PlayerBarPieces.button, height: PlayerBarPieces.button,
                action: song.onNext
            )
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .hoverEffect(.highlight)
            .disabled(!song.canGoNext)
            .opacity(song.canGoNext ? 1 : 0.4)
            repeats.modifier(PlayerBarSlot(isShown: pieces.modes))
            song
                .padding(.leading, PlayerBarPieces.gap)
                .padding(.trailing, PlayerBarPieces.titleEnd)
                // VoiceOver names the song before the buttons that change it.
                .accessibilitySortPriority(1)
            PlayerBarStar(track: song.track).modifier(PlayerBarSlot(isShown: pieces.star))
            PlayerBarMenu(track: song.track).modifier(PlayerBarSlot(isShown: pieces.menu))
            pageButton("Lyrics", symbol: "quote.bubble", mode: .lyrics)
                .modifier(PlayerBarSlot(isShown: pieces.pages && showsLyricsButton))
            pageButton("Up Next", symbol: "list.bullet", mode: .queue)
                .modifier(PlayerBarSlot(isShown: pieces.pages))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        // The system's gray was hard to read on the glass, which has a hint of the cover's colors and shows the page.
        .environment(\.miniPlayerQuietColor, colorScheme == .light ? .black.opacity(0.74) : .white.opacity(0.75))
        .padding(.horizontal, PlayerBarPieces.end)
        .frame(maxWidth: .infinity)
        .frame(height: PlayerBarPieces.height)
        .background { MiniPlayerOpenButton(action: song.onOpen) }
        .modifier(PlayerBarSurface(artworkURL: song.track.artworkURL, fixedPosition: fixedPosition))
        .accessibilityElement(children: .contain)
    }

    private var shuffle: some View {
        PlayerBarModeButton(
            symbol: "shuffle", name: String(localized: "Shuffle"),
            value: isShuffled ? String(localized: "On") : String(localized: "Off"), isOn: isShuffled
        ) { onShuffle(!isShuffled) }
    }

    private var repeats: some View {
        PlayerBarModeButton(
            symbol: repeatMode == .one ? "repeat.1" : "repeat", name: String(localized: "Repeat"),
            value: repeatMode.spokenValue, isOn: repeatMode != .off
        ) { onRepeat(repeatMode.afterTap) }
    }

    /// Goes straight to the player's lyrics or Up Next.
    private func pageButton(_ title: LocalizedStringKey, symbol: String, mode: NowPlayingMode) -> some View {
        Button {
            onOpenPage(mode)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: PlayerBarPieces.button, height: PlayerBarPieces.button)
                .contentShape(.rect)
        }
        .accessibilityLabel(title)
        .hoverEffect(.highlight)
    }
}

/// The room of a button that the bar shows only when it is wide enough. The button stays in the row with no width and
/// grows out of its place as the bar does: put in and taken out, it faded at its last place while the others moved, and
/// lay over them or stood outside the bar.
private struct PlayerBarSlot: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(isShown ? 1 : 0.01)
            .opacity(isShown ? 1 : 0)
            .frame(width: isShown ? PlayerBarPieces.button : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
    }
}

extension RepeatMode {
    /// Off, all, one, as Up Next cycles it.
    fileprivate var afterTap: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }

    fileprivate var spokenValue: String {
        switch self {
        case .off: String(localized: "Off")
        case .all: String(localized: "Repeat All")
        case .one: String(localized: "Repeat One")
        }
    }
}

/// Shuffle or Repeat: on the accent's disc while it is on, as in Up Next, and faint while it is off.
private struct PlayerBarModeButton: View {
    let symbol: String
    let name: String
    let value: String
    let isOn: Bool
    let action: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presses = 0

    var body: some View {
        Button {
            withAnimation(reduceMotion ? SongbirdMotion.quickOut : SongbirdMotion.quick) {
                presses += 1
                action()
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .foregroundStyle(
                    isOn ? AnyShapeStyle(SongbirdColor.onAccent) : AnyShapeStyle(Color.primary.dimmed(0.55))
                )
                .frame(width: 30, height: 30)
                .background { Circle().fill(SongbirdColor.accent).opacity(isOn ? 1 : 0) }
                .frame(width: PlayerBarPieces.button, height: PlayerBarPieces.button)
                .contentShape(.rect)
                .accessibilityHidden(true)
        }
        .hoverEffect(.highlight)
        .sensoryFeedback(.selection, trigger: presses)
        .accessibilityLabel(name)
        .accessibilityValue(value)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The playing song's star. It answers like the car's: a save on its way first, then the shared song facts, then what
/// the server was asked for the Lock Screen's star (`RemoteLoveSync`). Until one of them knows, it waits faintly rather
/// than guess.
private struct PlayerBarStar: View {
    let track: PlayableTrack
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @State private var saving: Saving?
    @State private var presses = 0
    @State private var showsError = false

    private struct Saving: Equatable {
        let id = UUID()
        let songID: String
        let isFavorite: Bool
    }

    private enum Answer { case unknown, no, yes }

    private var answer: Answer {
        if let saving, saving.songID == track.id { return saving.isFavorite ? .yes : .no }
        let known =
            factsStore?.isFavorite(for: track.id)
            ?? SongFavoriteMemory.shared.songs(of: accounts?.currentAccountId)[track.id]
        return known.map { $0 ? .yes : .no } ?? .unknown
    }

    var body: some View {
        let answer = answer
        let isFavorite = answer == .yes
        let facts = factsStore?.facts(for: track.id)
        let keep = facts?.isExternal == true ? facts?.keep : nil
        let isKept = isFavorite && (keep?.state == .kept || keep?.state == .inProgress)
        Button(action: toggle) {
            SongSaveGlyph(
                isSaved: isFavorite, keep: keep, size: 19, weight: .medium, controlSize: PlayerBarPieces.button,
                badgeBackground: .primary, badgeForeground: Color(.systemBackground)
            )
            .contentShape(.rect)
        }
        .disabled(answer == .unknown)
        .hoverEffect(.highlight)
        .sensoryFeedback(.selection, trigger: presses)
        .accessibilityLabel(
            isKept
                ? SongSaveGlyph.label(isSaved: true, keep: keep)
                : isFavorite ? String(localized: "Unfavorite") : String(localized: "Favorite")
        )
        // A copy kept on the server names itself in the label, which then doesn't say what a tap does.
        .accessibilityHint(isKept ? String(localized: "Removes it from your favorites") : "")
        .alert("Couldn't save favorite", isPresented: $showsError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your change wasn't saved. Try again.")
        }
    }

    private func toggle() {
        guard saving == nil, let accounts, let accountID = accounts.currentAccountId else { return }
        let change: Saving
        switch answer {
        case .unknown: return
        case .no: change = Saving(songID: track.id, isFavorite: true)
        case .yes: change = Saving(songID: track.id, isFavorite: false)
        }
        saving = change
        presses += 1
        let track = track
        let source = LibrarySourceID(accountID: accountID, musicConnection: accounts.currentMusicConnection)
        Task { @MainActor in
            do {
                try await SongFavorites.setFavorite(
                    change.isFavorite, for: track, source: source, accounts: accounts, factsStore: factsStore)
            } catch {
                if !(error is CancellationError) { showsError = true }
            }
            if saving == change { saving = nil }
        }
    }
}

/// The playing song's menu, the same one its row in a list has. It opens pages on the tab behind the bar, so it needs
/// that tab's router; without one there is nothing it could open them on.
private struct PlayerBarMenu: View {
    let track: PlayableTrack
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(BrowseRouter.self) private var router: BrowseRouter?

    var body: some View {
        let label =
            Image(systemName: "ellipsis")
            .font(.system(size: 19, weight: .semibold))
            .frame(width: PlayerBarPieces.button, height: PlayerBarPieces.button)
            .contentShape(.rect)
        if accounts != nil, router != nil {
            label
                .songMenu(LibraryTrack(track: track), loadsFavorite: true)
                .accessibilityLabel("More actions for \(MediaTitleFormatting.song(track.title))")
                .hoverEffect(.highlight)
        } else {
            label.accessibilityHidden(true)
        }
    }
}

/// What the bar is drawn on: the system's glass, which gives under a finger, with the colors of the playing cover on it
/// and a shadow of its own. On plain glass it had nothing to set it apart: white on a white page, black on a black one.
/// The colors lie on the glass and not under it, so both move together. With Reduce Transparency it is a plain card.
private struct PlayerBarSurface: ViewModifier {
    let artworkURL: URL?
    let fixedPosition: Double?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var palette: ArtworkPalette?

    private var isDark: Bool { colorScheme == .dark }

    func body(content: Content) -> some View {
        let colors = (ArtworkPalette.cached(for: artworkURL) ?? palette)?.nowPlaying ?? .nowPlayingFallback
        Group {
            if reduceTransparency {
                bar(content, colors: colors)
                    .overlay {
                        Capsule().strokeBorder(isDark ? .white.opacity(0.18) : .black.opacity(0.14), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
            } else {
                bar(content, colors: colors)
                    .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .background { shadow }
        .task(id: artworkURL) { palette = await ArtworkPalette.load(from: artworkURL) }
    }

    private func bar(_ content: Content, colors: ArtworkPalette) -> some View {
        content.background {
            // As wide as the bar can get, and cut off by it.
            Color.clear
                .overlay(alignment: .trailing) {
                    PlayerBarWash(
                        look: .init(
                            artworkURL: artworkURL, colors: colors, isDark: isDark,
                            reduceTransparency: reduceTransparency)
                    )
                    .frame(width: PlayerBarPieces.widest)
                }
                .overlay(alignment: .bottom) {
                    Group {
                        if let fixedPosition {
                            PlayerBarLine(fraction: fixedPosition)
                        } else {
                            PlayerBarPosition()
                        }
                    }
                    .frame(height: 2.5)
                }
                .clipShape(.capsule)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// Under a plain shape of its own: the bar's own shadow would be worked out again as the page scrolls. The shape
    /// itself is cut out, or the glass would show it instead of the page.
    private var shadow: some View {
        Capsule().fill(.black)
            .shadow(color: .black.opacity(isDark ? 0.28 : 0.2), radius: 14, y: 5)
            .overlay { Capsule().fill(.black).blendMode(.destinationOut) }
            .compositingGroup()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The bar's colors, in a view of its own that never changes its size, so they are drawn once for a cover and only moved
/// after that. In the bar's own drawing they were drawn anew for the part to be seen and came a frame late: a bar that
/// grew beside a closing sidebar had a bare end.
private struct PlayerBarWash: UIViewControllerRepresentable {
    struct Look: Equatable {
        let artworkURL: URL?
        let colors: ArtworkPalette
        let isDark: Bool
        let reduceTransparency: Bool
    }

    let look: Look

    func makeUIViewController(context: Context) -> UIHostingController<Field> {
        let host = UIHostingController(rootView: Field(look: look))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.safeAreaRegions = []
        return host
    }

    func updateUIViewController(_ host: UIHostingController<Field>, context: Context) {
        if host.rootView.look != look { host.rootView = Field(look: look) }
    }

    /// The colors are strong on a dark page. On a light one they are a hint, since the full colors were the darkest
    /// thing there.
    struct Field: View {
        let look: Look

        var body: some View {
            let card = SongTintedCard(artworkURL: look.artworkURL, palette: look.colors)
            Group {
                if look.reduceTransparency {
                    ZStack {
                        Rectangle().fill(Color(.systemBackground))
                        card.saturation(look.isDark ? 1 : 1.6).opacity(look.isDark ? 1 : 0.18)
                    }
                } else if look.isDark {
                    card.opacity(0.65)
                } else {
                    card.saturation(1.6).opacity(0.22)
                }
            }
            .environment(\.colorScheme, look.isDark ? .dark : .light)
            .animation(SongbirdMotion.quick, value: look.artworkURL)
        }
    }
}

/// Moves the line at the bar's lower edge with the song. The player says its position ten times a second; this asks for
/// it when the line would have moved about a point, and is the only view that is drawn again for it.
private struct PlayerBarPosition: View {
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.miniPlayerIsCovered) private var isCovered
    @Environment(\.scenePhase) private var scenePhase
    @State private var fraction: Double = 0

    /// What starts the asking over: another song, a seek, Play and Pause, and the bar coming back in sight.
    private struct Run: Equatable {
        let playback: UUID
        let seeks: Int
        let duration: TimeInterval
        let isSeen: Bool
        /// Paused, the position changes only when it is set, so it can be followed as it is.
        let pausedAt: TimeInterval?
    }

    var body: some View {
        if let player, let duration = player.duration, duration.isFinite, duration > 0 {
            let isSeen = scenePhase == .active && !isCovered
            let run = Run(
                playback: player.playbackID, seeks: player.seekRevision, duration: duration, isSeen: isSeen,
                pausedAt: player.isPlaying || !isSeen ? nil : player.position)
            PlayerBarLine(fraction: fraction)
                .task(id: run) {
                    guard run.isSeen else { return }
                    let step = min(2, max(0.5, duration / PlayerBarPieces.widest))
                    while !Task.isCancelled {
                        let now = min(1, max(0, player.position / duration))
                        if now != fraction { fraction = now }
                        guard run.pausedAt == nil else { return }
                        do { try await Task.sleep(for: .seconds(step)) } catch { return }
                    }
                }
        }
    }
}

/// The part of the song that has played, along the bar's lower edge and cut off by its round ends.
private struct PlayerBarLine: View {
    let fraction: Double
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        ZStack {
            ink.opacity(0.14)
            Played(fraction: fraction)
                .fill(ink.opacity(colorScheme == .dark ? 0.7 : 0.5))
                .flipsForRightToLeftLayoutDirection(true)
        }
    }

    private struct Played: Shape {
        /// How much of the strip the round ends hide at each side.
        private static let hidden: CGFloat = 20
        let fraction: Double

        func path(in rect: CGRect) -> Path {
            let width = Self.hidden + max(0, rect.width - 2 * Self.hidden) * fraction
            return Path(CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height))
        }
    }
}
