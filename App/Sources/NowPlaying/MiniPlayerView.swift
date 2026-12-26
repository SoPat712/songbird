import Ambience
import DesignSystem
import LyricsKit
import PlaybackEngine
import Player
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// Playback controls in the tab bar's native accessory.
extension EnvironmentValues {
    /// Now Playing covers the mini player, so its lyrics hold still instead of animating unseen.
    @Entry var miniPlayerIsCovered = false
    /// The color of the artist's name and the other quiet words; nil is the system's gray.
    @Entry fileprivate var miniPlayerQuietColor: Color?
}

extension View {
    /// A word's color in the mini player. The system's gray has to be named here: a second style given to the whole
    /// player never reached the words.
    fileprivate func miniPlayerWords(isProminent: Bool, quiet: Color?) -> some View {
        foregroundStyle(
            isProminent ? AnyShapeStyle(.primary) : quiet.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
    }
}

struct MiniPlayerView: View {
    var transitionNamespace: Namespace.ID? = nil
    /// Opens the player, on its lyrics or Up Next when one of their buttons asked for it.
    var onOpen: @MainActor (NowPlayingMode?) -> Void = { _ in }
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts: AccountManager?
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(NowPlayingLyricsLoader.self) private var lyricsLoader: NowPlayingLyricsLoader?
    @Environment(SubsonicLyricsLoader.self) private var subsonicLyricsLoader: SubsonicLyricsLoader?
    @AppStorage(MiniPlayerRows.topKey) private var topRow: MiniPlayerRow = MiniPlayerRows.initial.top
    @AppStorage(MiniPlayerRows.bottomKey) private var bottomRow: MiniPlayerRow = MiniPlayerRows.initial.bottom
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @State private var timelineCache = MiniPlayerLyricsTimelineCache()

    var body: some View {
        if let track = player.currentTrack {
            let rows =
                accounts?.musicFeatures.showsLyrics == false
                ? MiniPlayerRows.standard
                : MiniPlayerRows(top: topRow, bottom: bottomRow).resolved
            let currentLyrics =
                accounts?.currentServerKind == .subsonic ? subsonicLyricsLoader?.lyrics : lyricsLoader?.lyrics
            let lyrics = rows.needsLyrics ? currentLyrics : nil
            MiniPlayerContent(
                track: track,
                isPlaying: player.isPlaying,
                status: player.status,
                isWaitingForConnection: player.isWaitingForConnection,
                isWaitingForServer: player.isWaitingForServer,
                serverWaitDetail: player.serverWaitDetail,
                canGoNext: player.queue.peekNext() != nil || player.queue.repeatMode == .all,
                isInline: placement == .inline && !usesTabletLayout,
                onTogglePlayPause: player.togglePlayPause,
                onNext: player.next,
                rows: rows,
                lyricsTimeline: lyrics.map { timelineCache.timeline(for: $0) },
                transitionNamespace: transitionNamespace,
                // Like Now Playing, prefer the live serving route over catalog facts for streamed songs.
                sourceProvider: factsStore?.source(
                    for: factsStore?.facts(for: track.id), playback: factsStore?.playback(for: track.id),
                    itemId: track.id
                ).provider,
                onPrevious: player.previous,
                showsLyricsButton: accounts?.musicFeatures.showsLyrics != false,
                onOpenPage: onOpen,
                onOpen: { onOpen(nil) }
            )
            .modifier(
                PlayerColorsAhead(
                    item: track.coverItem,
                    covers: [
                        track.artworkURL, player.queue.peekNext().flatMap { player.coverWhenPlaying($0) },
                    ]))
        }
    }
}

/// Makes the player's cover and its colors, and the next song's colors, ready while the player is closed. It opened on
/// an empty tile over one plain color and took a second to turn to the cover's, with the next song's card ahead of it.
private struct PlayerColorsAhead: ViewModifier {
    /// What the playing song's cover belongs to: the player shows that item's newest cover, which can have another
    /// address than the one the song came with.
    let item: String?
    /// The playing song's cover, then the next one's.
    let covers: [URL?]

    private struct Wanted: Hashable {
        let cover: URL?
        /// Moves when the server signs the app in, a moment after launch, and when covers change there.
        let revision: UInt64
    }

    func body(content: Content) -> some View {
        let wanted = covers.map {
            Wanted(cover: $0, revision: ArtworkPipeline.shared.decodedImageRevision(for: $0))
        }
        content.task(id: wanted, priority: .utility) {
            // The open player makes its own.
            guard !NowPlayingPresence.shared.coversPages else { return }
            for cover in covers.compactMap(\.self) {
                if ArtworkPalette.cached(for: cover) == nil { _ = await ArtworkPalette.load(from: cover) }
                guard !Task.isCancelled else { return }
                _ = await AmbientWindow.prepare(artworkURL: cover)
                guard !Task.isCancelled else { return }
            }
            if let playing = ArtworkPipeline.shared.currentCover(covers.first ?? nil, item: item) {
                ArtworkPipeline.shared.warm(playing, pixelSize: NowPlayingCoverSize.lastPixels)
            }
        }
    }
}

/// How large the player's big cover was drawn the last time, so that it can be read ahead at that size.
@MainActor
enum NowPlayingCoverSize {
    private static let key = "nowPlaying.coverPixels"

    static var lastPixels: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: key)
            return stored > 0 ? stored : 1_200
        }
        set {
            if newValue != UserDefaults.standard.integer(forKey: key) {
                UserDefaults.standard.set(newValue, forKey: key)
            }
        }
    }
}

/// Holds the small player in a wide window's lower right corner, on a card with its cover's colors. On plain glass it
/// had nothing to set it apart: white on a white page, black on a black one. The colors fill the card on a dark page;
/// on a light one they are a hint in light glass, since the full card was the darkest thing there.
struct MiniPlayerCorner: ViewModifier {
    @Environment(PlayerController.self) private var player
    @Environment(\.colorScheme) private var colorScheme
    @State private var palette: ArtworkPalette?
    /// The window's own room at its lower edge: none on an iPad with a Home button.
    @State private var bottomInset: CGFloat = 20

    func body(content: Content) -> some View {
        let artworkURL = player.currentTrack?.artworkURL
        let colors = (ArtworkPalette.cached(for: artworkURL) ?? palette)?.nowPlaying ?? .nowPlayingFallback
        content
            .background {
                card(artworkURL: artworkURL, colors: colors)
                    .animation(SongbirdMotion.quick, value: artworkURL)
                    .clipShape(.capsule)
                    .overlay {
                        Capsule().strokeBorder(isDark ? .white.opacity(0.18) : .black.opacity(0.14), lineWidth: 0.5)
                    }
                    // Under a plain shape of its own: the picture's shadow would be worked out again as the page
                    // scrolls. The shape itself is cut out, or the glass would show it instead of the page.
                    .background {
                        Capsule().fill(.black)
                            .shadow(color: .black.opacity(isDark ? 0.28 : 0.2), radius: 14, y: 5)
                            .overlay { Capsule().fill(.black).blendMode(.destinationOut) }
                            .compositingGroup()
                    }
                    .accessibilityHidden(true)
            }
            .task(id: artworkURL) { palette = await ArtworkPalette.load(from: artworkURL) }
            .padding(.trailing, 24)
            .padding(.bottom, max(4, 16 - bottomInset))
            .background {
                WindowBottomInset { bottomInset = $0 }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private var isDark: Bool { colorScheme == .dark }

    @ViewBuilder private func card(artworkURL: URL?, colors: ArtworkPalette) -> some View {
        if isDark {
            SongTintedCard(artworkURL: artworkURL, palette: colors)
        } else {
            ZStack {
                Rectangle().fill(.thickMaterial)
                SongTintedCard(artworkURL: artworkURL, palette: colors)
                    .saturation(1.6)
                    .overlay { Color.white.opacity(0.82) }
                    .opacity(0.92)
            }
        }
    }
}

/// Reports the window's lower safe area. What the page passes on is changed by the bar itself.
private struct WindowBottomInset: UIViewRepresentable {
    let onChange: @MainActor (CGFloat) -> Void

    func makeUIView(context: Context) -> InsetView { InsetView() }
    func updateUIView(_ view: InsetView, context: Context) { view.onChange = onChange }

    final class InsetView: UIView {
        var onChange: @MainActor (CGFloat) -> Void = { _ in }
        private var reported: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            guard let inset = window?.safeAreaInsets.bottom, inset != reported else { return }
            reported = inset
            // After the update that put it here.
            Task { onChange(inset) }
        }
    }
}

private struct MiniPlayerContent: View {
    let track: PlayableTrack
    let isPlaying: Bool
    let status: PlaybackStatus
    let isWaitingForConnection: Bool
    let isWaitingForServer: Bool
    let serverWaitDetail: String?
    let canGoNext: Bool
    let isInline: Bool
    let onTogglePlayPause: @MainActor () -> Void
    let onNext: @MainActor () -> Void
    let rows: MiniPlayerRows
    let lyricsTimeline: MiniPlayerLyricsTimeline?
    let lyricsClock: LyricsClock
    let transitionNamespace: Namespace.ID?
    let sourceProvider: AllstarrProvider?
    let onPrevious: @MainActor () -> Void
    let showsLyricsButton: Bool
    let onOpenPage: @MainActor (NowPlayingMode?) -> Void
    let onOpen: @MainActor () -> Void

    @Environment(\.usesTabletLayout) private var usesTabletLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var playPauseFeedback = false
    @State private var swipeOffset: CGFloat = 0
    @State private var skipFeedback = false

    /// The system's gray was hard to read on a wide window's light card, which has a hint of the cover's colors.
    private var quietColor: Color? { usesTabletLayout && colorScheme == .light ? .black.opacity(0.65) : nil }

    private var waitingLabel: String {
        isWaitingForServer
            ? serverWaitDetail ?? String(localized: "Waiting for the server")
            : String(localized: "Waiting for connection")
    }

    init(
        track: PlayableTrack,
        isPlaying: Bool,
        status: PlaybackStatus,
        isWaitingForConnection: Bool = false,
        isWaitingForServer: Bool = false,
        serverWaitDetail: String? = nil,
        canGoNext: Bool,
        isInline: Bool,
        onTogglePlayPause: @escaping @MainActor () -> Void,
        onNext: @escaping @MainActor () -> Void,
        rows: MiniPlayerRows = .standard,
        lyricsTimeline: MiniPlayerLyricsTimeline? = nil,
        lyricsClock: LyricsClock = LyricsClock(),
        transitionNamespace: Namespace.ID? = nil,
        sourceProvider: AllstarrProvider? = nil,
        onPrevious: @escaping @MainActor () -> Void = {},
        showsLyricsButton: Bool = true,
        onOpenPage: @escaping @MainActor (NowPlayingMode?) -> Void = { _ in },
        onOpen: @escaping @MainActor () -> Void = {}
    ) {
        self.track = track
        self.isPlaying = isPlaying
        self.status = status
        self.isWaitingForConnection = isWaitingForConnection
        self.isWaitingForServer = isWaitingForServer
        self.serverWaitDetail = serverWaitDetail
        self.canGoNext = canGoNext
        self.isInline = isInline
        self.onTogglePlayPause = onTogglePlayPause
        self.onNext = onNext
        self.rows = rows
        self.lyricsTimeline = lyricsTimeline
        self.lyricsClock = lyricsClock
        self.transitionNamespace = transitionNamespace
        self.sourceProvider = sourceProvider
        self.onPrevious = onPrevious
        self.showsLyricsButton = showsLyricsButton
        self.onOpenPage = onOpenPage
        self.onOpen = onOpen
    }

    var body: some View {
        let _ = DebugBodyCount.tick("MiniPlayerContent")
        HStack(spacing: usesTabletLayout ? 12 : 10) {
            Button(action: onOpen) {
                HStack(spacing: usesTabletLayout ? 12 : 10) {
                    artwork
                    Group {
                        if isWaitingForConnection {
                            // The song holds its place until the connection, or the server's source, returns.
                            VStack(alignment: .leading, spacing: 0) {
                                Text(MediaTitleFormatting.song(track.title))
                                    .font(.subheadline.weight(.semibold))
                                Text(waitingLabel)
                                    .font(.subheadline)
                                    .miniPlayerWords(isProminent: false, quiet: quietColor)
                            }
                            .transition(.opacity)
                        } else if rows.needsLyrics, let lyricsTimeline, lyricsTimeline.timing != .plain {
                            MiniPlayerLyricsLabel(
                                track: track, rows: rows, timeline: lyricsTimeline,
                                clock: lyricsClock, isPlaying: isPlaying
                            )
                            .transition(.opacity)
                        } else {
                            MiniPlayerTrackLabel(track: track, rows: rows)
                                .transition(.opacity)
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    // The bar keeps its height at every text size, as the tab bar under it does: text larger than
                    // two lines of it have room for showed only the middle of a title.
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(SongbirdMotion.quick, value: rows)
                    .animation(SongbirdMotion.quick, value: isWaitingForConnection)
                    .animation(SongbirdMotion.quick, value: lyricsTimeline?.timing)
                }
                .offset(x: swipeOffset)
                .opacity(1 - min(1, abs(swipeOffset) / Self.swipeDistance))
                // The source's badge hangs over the cover's lower edge, inside what is clipped.
                .frame(maxWidth: .infinity, minHeight: usesTabletLayout ? 60 : 44, alignment: .leading)
                .clipped()
                .contentShape(.rect)
            }
            .highPriorityGesture(swipeGesture)
            .accessibilityLabel(
                "\(MediaTitleFormatting.song(track.title)), \(MediaTitleFormatting.artist(track.artist))"
            )
            .accessibilityHint("Shows Now Playing")
            .accessibilityValue(
                isWaitingForConnection
                    ? waitingLabel
                    : sourceProvider.map { String(localized: "Plays from \($0.name)") } ?? ""
            )
            .accessibilityAction(named: Text("Next")) { if canGoNext { onNext() } }
            .accessibilityAction(named: Text("Previous")) { onPrevious() }
            .hoverEffect(.highlight)

            HStack(spacing: 4) {
                playPauseButton
                if usesTabletLayout {
                    TransportSkipButton(direction: .next, size: 22, width: 44, height: 44, action: onNext)
                        .hoverEffect(.highlight)
                        .disabled(!canGoNext)
                        .opacity(canGoNext ? 1 : 0.4)
                    if showsLyricsButton { pageButton("Lyrics", symbol: "quote.bubble", mode: .lyrics) }
                    pageButton("Up Next", symbol: "list.bullet", mode: .queue)
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .environment(\.miniPlayerQuietColor, quietColor)
        .padding(.leading, 14)
        .padding(.trailing, usesTabletLayout ? 10 : 8)
        .padding(.vertical, isInline ? 0 : (usesTabletLayout ? 2 : 1.5))
        .frame(minHeight: isInline ? 44 : (usesTabletLayout ? 64 : 47))
        .frame(maxWidth: usesTabletLayout ? 460 : .infinity)
        .background {
            Button(action: onOpen) {
                Color.clear.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show Now Playing")
            .accessibilityHidden(true)
        }
        .background {
            HStack {
                Button("Previous", action: onPrevious)
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                Button("Next", action: onNext)
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                    .disabled(!canGoNext)
            }
            .hidden()
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .sensoryFeedback(.impact(weight: .light), trigger: playPauseFeedback)
        .sensoryFeedback(.selection, trigger: skipFeedback)
    }

    /// How far the song slides, fading out, when a swipe changes it.
    private static let swipeDistance: CGFloat = 120

    /// Swipe the song left for the next one and right for the previous one, as in Apple Music.
    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let x = value.translation.width
                guard abs(x) > abs(value.translation.height) else { return }
                // With nothing next, the song only gives a little before springing back.
                swipeOffset = x < 0 && !canGoNext ? x * 0.25 : x
            }
            .onEnded { value in
                let x = value.translation.width
                let predicted = value.predictedEndTranslation.width
                let isHorizontal = abs(x) > abs(value.translation.height)
                if isHorizontal, canGoNext, x < -50 || predicted < -120 {
                    skip(toward: -1, action: onNext)
                } else if isHorizontal, x > 50 || predicted > 120 {
                    skip(toward: 1, action: onPrevious)
                } else {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.3)) { swipeOffset = 0 }
                }
            }
    }

    /// Slides the song out toward the swipe, changes it, and brings the new one in from the other side.
    private func skip(toward direction: CGFloat, action: @escaping @MainActor () -> Void) {
        skipFeedback.toggle()
        guard !reduceMotion else {
            swipeOffset = 0
            action()
            return
        }
        withAnimation(.easeIn(duration: 0.12)) {
            swipeOffset = direction * Self.swipeDistance
        } completion: {
            action()
            var jump = Transaction()
            jump.disablesAnimations = true
            withTransaction(jump) { swipeOffset = -direction * Self.swipeDistance }
            Task { @MainActor in
                withAnimation(.spring(duration: 0.35, bounce: 0.12)) { swipeOffset = 0 }
            }
        }
    }

    /// A wide window's bar has the room to go straight to the player's lyrics or Up Next.
    private func pageButton(_ title: LocalizedStringKey, symbol: String, mode: NowPlayingMode) -> some View {
        Button {
            onOpenPage(mode)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(title)
        .hoverEffect(.highlight)
    }

    private var playPauseButton: some View {
        Button {
            onTogglePlayPause()
            playPauseFeedback.toggle()
        } label: {
            PlayPauseGlyph(isPlaying: isPlaying, size: 26)
                .waitingRing(isWaitingForAudio)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(TransportButtonStyle(pressedScale: 0.9))
        .accessibilityLabel(isPlaying ? String(localized: "Pause") : String(localized: "Play"))
        .keyboardShortcut(.space, modifiers: [])
        .hoverEffect(.highlight)
    }

    private var artwork: some View {
        Group {
            if let transitionNamespace {
                ArtworkImage(url: track.artworkURL, item: track.coverItem, cornerRadius: artworkCornerRadius)
                    .frame(width: artworkSide, height: artworkSide)
                    .matchedTransitionSource(id: NowPlayingTransition.coverID, in: transitionNamespace)
            } else {
                ArtworkImage(url: track.artworkURL, item: track.coverItem, cornerRadius: artworkCornerRadius)
                    .frame(width: artworkSide, height: artworkSide)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let sourceProvider, sourceProvider.glyphURL != nil || sourceProvider.iconURL != nil {
                SongProviderIcon(provider: sourceProvider, size: sourceBadgeSize)
                    .frame(width: sourceBadgeSize, height: sourceBadgeSize)
                    .padding(1.5)
                    // The same rounded square as the badge, one ring wider, rather than a circle around it.
                    .background(
                        .regularMaterial,
                        in: RoundedRectangle(cornerRadius: sourceBadgeSize * 0.225 + 1.5, style: .continuous)
                    )
                    .offset(x: sourceBadgeSize / 2 + 1.5 - 2, y: sourceBadgeSize / 2 + 1.5 - 2)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityHidden(true)
    }

    private var artworkSide: CGFloat { isInline ? 26 : usesTabletLayout ? 46 : 30 }
    private var artworkCornerRadius: CGFloat { artworkSide / 5 }
    private var sourceBadgeSize: CGFloat { isInline ? 11 : 13 }

    private var isWaitingForAudio: Bool {
        switch status {
        case .loading, .buffering: true
        default: false
        }
    }
}

/// The chosen rows when neither is a lyric; with a lyric row and no line to sing, the title over the artist.
private struct MiniPlayerTrackLabel: View {
    let track: PlayableTrack
    var rows = MiniPlayerRows.standard
    @Environment(\.miniPlayerQuietColor) private var quietColor

    var body: some View {
        let shown = rows.needsLyrics ? MiniPlayerRows.standard : rows
        VStack(alignment: .leading, spacing: 0) {
            row(shown.top, isTop: true)
            row(shown.bottom, isTop: false)
        }
    }

    private func row(_ row: MiniPlayerRow, isTop: Bool) -> some View {
        Text(track.miniPlayerText(for: row))
            .font(.subheadline.weight(isTop ? .semibold : .regular))
            .miniPlayerWords(isProminent: row == .title || row == .titleAndArtist, quiet: quietColor)
    }
}

extension PlayableTrack {
    /// A row's text when it isn't singing a line. The next lyric row, after the last line, names the song and
    /// artist together, as the second row always has.
    fileprivate func miniPlayerText(for row: MiniPlayerRow) -> String {
        let songName = MediaTitleFormatting.song(self.title)
        let artistName = MediaTitleFormatting.artist(self.artist)
        switch row {
        case .title, .currentLyric:
            return songName
        case .artist:
            return artistName
        case .titleAndArtist, .nextLyric:
            return "\(songName) · \(artistName)"
        case .album:
            // A song without an album names its artist instead.
            guard let album = self.album, album != "<Unknown>",
                !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return artistName }
            return album
        }
    }
}

private struct MiniPlayerLyricsLabel: View {
    let track: PlayableTrack
    let rows: MiniPlayerRows
    let timeline: MiniPlayerLyricsTimeline
    let clock: LyricsClock
    let isPlaying: Bool
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.miniPlayerIsCovered) private var isCovered
    /// Where the lyrics stood when Now Playing covered the mini player.
    @State private var coveredPosition: TimeInterval?

    var body: some View {
        Group {
            // Under Now Playing nobody sees it: it holds still instead of laying out every new line (a device trace
            // showed that text layout every few seconds while Now Playing was open).
            if isCovered, let coveredPosition {
                lyricsRows(at: coveredPosition)
            } else {
                live
            }
        }
        .onChange(of: isCovered, initial: true) { _, covered in
            coveredPosition = covered ? (player?.lyricsClock ?? clock).position(at: LyricsFrameTime.hostTime) : nil
        }
    }

    @ViewBuilder
    private var live: some View {
        let clock = player?.lyricsClock ?? self.clock
        if isPlaying, clock.anchor.rate > 0, scenePhase == .active, !isCovered {
            TimelineView(.explicit(boundaryDates(for: clock))) { _ in
                let position = clock.position(at: LyricsFrameTime.hostTime)
                let current = timeline.lines(at: position)?.current
                // Every frame while words sweep, while a line long enough to scroll is sung, or while the dots fill.
                let animates =
                    current == nil
                    ? timeline.gap(at: position) != nil
                    : timeline.timing == .word
                        ? current?.words.isEmpty == false
                        : (current?.text.count ?? 0) > MiniPlayerLyricsRows.scrollingLineLength
                FrameTimeline(paused: !animates) { _ in
                    lyricsRows(at: clock.position(at: LyricsFrameTime.hostTime))
                }
            }
        } else {
            lyricsRows(at: clock.position(at: LyricsFrameTime.hostTime))
        }
    }

    private func lyricsRows(at position: TimeInterval) -> some View {
        let lines = timeline.lines(at: position)
        return MiniPlayerLyricsRows(
            track: track, rows: rows, lines: lines,
            gap: lines == nil ? timeline.gap(at: position) : nil,
            isWordTimed: timeline.timing == .word, position: position,
            sweepEnd: lines.flatMap { timeline.sweepEnd(of: $0.current) }
        )
    }

    private func boundaryDates(for clock: LyricsClock) -> [Date] {
        let hostTime = LyricsFrameTime.hostTime
        let date = Date.now
        let position = clock.position(at: hostTime)
        return [date]
            + timeline.boundaries.filter { $0 > position }.map { boundary in
                var lower = hostTime
                var upper =
                    max(hostTime, clock.anchor.hostTime)
                    + (boundary - position + clock.anchor.outputLatency + 1) / clock.anchor.rate
                // The clock includes drift correction and seek sweeps; invert it rather than assuming a raw position.
                for _ in 0..<24 {
                    let middle = (lower + upper) / 2
                    if clock.position(at: middle) < boundary { lower = middle } else { upper = middle }
                }
                return date.addingTimeInterval(upper - hostTime)
            }
    }
}

private struct MiniPlayerLyricsRows: View {
    let track: PlayableTrack
    let rows: MiniPlayerRows
    let lines: (current: LyricLine, next: LyricLine?)?
    /// An intro or interlude, shown as dots in the current-line row with the line to come.
    var gap: MiniPlayerLyricsGap? = nil
    let isWordTimed: Bool
    let position: TimeInterval
    /// When the current line's sweep must be done, if the next line takes over before its last word ends.
    var sweepEnd: TimeInterval? = nil
    @Environment(\.miniPlayerQuietColor) private var quietColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The sung line's type size, which sets the feather's width as in the lyrics view.
    @ScaledMetric(relativeTo: .subheadline) private var sweepFontSize: CGFloat = 15
    @State private var lineWidth: CGFloat = 0
    @State private var rowWidth: CGFloat = 0

    /// Lines shorter than this always fit, so their label doesn't redraw every frame.
    static let scrollingLineLength = 22
    /// Slightly wider than the 14-point trailing fade.
    static let trailingRoom: CGFloat = 18

    /// A row's identity: with the current line over the next, a lyric line keeps its identity as it moves from
    /// the second row into the first, so it slides up as one piece. Otherwise, and with Reduce Motion, the row is
    /// part of the identity, so a line changes in its own row.
    private struct RowID: Hashable {
        let line: LyricLine?
        let row: Int?
    }

    private struct Row: Identifiable {
        let id: RowID
        /// The lyric line this row sings; without one it shows `text`.
        let line: LyricLine?
        let text: String
        /// The line being sung, which sweeps and scrolls.
        let isCurrent: Bool
        let isProminent: Bool
        /// The top row is the bold one, whatever it shows.
        let isTop: Bool
        /// The current-line row in an intro or interlude, which shows the dots.
        var showsDots = false
    }

    /// The line being sung (nil in a gap, where the dots stand in) and the line after it.
    private var moment: (current: LyricLine?, next: LyricLine?)? {
        if let lines { return (lines.current, lines.next) }
        if let gap { return (nil, gap.next) }
        return nil
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if let moment {
                // One clipped column, so a line moving between rows never shows a seam.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shownRows(for: moment)) { row in
                        rowText(row)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(lineTransition)
                    }
                }
                .clipped()
                .animation(.easeInOut(duration: reduceMotion ? 0.25 : 0.35), value: moment.current)
                .accessibilityHidden(true)
                .transition(.opacity)
            } else {
                MiniPlayerTrackLabel(track: track)
                    .transition(.opacity)
            }
        }
        .animation(SongbirdMotion.quick, value: moment == nil)
    }

    private func shownRows(for moment: (current: LyricLine?, next: LyricLine?)) -> [Row] {
        let shown = rows.resolved
        return [
            row(shown, at: .top, index: 0, moment: moment),
            row(shown, at: .bottom, index: 1, moment: moment),
        ]
    }

    private func row(
        _ shown: MiniPlayerRows, at position: MiniPlayerRows.Position, index: Int,
        moment: (current: LyricLine?, next: LyricLine?)
    ) -> Row {
        let kind = shown[position]
        let line: LyricLine? =
            switch kind {
            case .currentLyric: moment.current
            case .nextLyric: moment.next
            default: nil
            }
        let keepsRow = !shown.stacksLyrics || reduceMotion || line == nil
        return Row(
            id: RowID(line: line, row: keepsRow ? index : nil),
            line: line,
            text: track.miniPlayerText(for: kind),
            isCurrent: kind == .currentLyric,
            // The song's name is never greyed: "Title · Artist" over a lyric is how you know what's playing.
            isProminent: kind == .currentLyric || kind == .title || kind == .titleAndArtist,
            isTop: position == .top,
            showsDots: kind == .currentLyric && moment.current == nil
        )
    }

    @ViewBuilder
    private func rowText(_ row: Row) -> some View {
        if row.showsDots {
            MiniPlayerInterludeDots(progress: gap?.progress(at: position) ?? 0, position: position)
        } else {
            lineText(row)
        }
    }

    @ViewBuilder
    private func lineText(_ row: Row) -> some View {
        // The top row is semibold and the bottom regular, so two white rows don't compete; a line moving up
        // between rows thickens as it goes (this replaced an always-bold title).
        let label = labelText(row)
            .font(.subheadline.weight(row.isTop ? .semibold : .regular))
            .miniPlayerWords(isProminent: row.isProminent, quiet: quietColor)
            .contentTransition(.interpolate)
        if row.isCurrent, let line = row.line, !dynamicTypeSize.isAccessibilitySize {
            // A line too long for the row scrolls forward as it's sung, keeping the words being sung
            // and the next few in view, like the lyrics view keeps the current line in its upper third.
            // A touch of room past the line's end, so its last word comes clear of the trailing fade sooner (the
            // last word stayed faded too long).
            let overflow = lineWidth > rowWidth ? lineWidth - rowWidth + Self.trailingRoom : 0
            let scrolled = scroll(for: line, overflow: overflow)
            label
                .fixedSize(horizontal: true, vertical: false)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    lineWidth = $0
                }
                .offset(x: -scrolled)
                // A zero minimum keeps the line's full width from widening the row past the bar.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    rowWidth = $0
                }
                .mask { edgeFade(leading: scrolled > 0.5, trailing: overflow - scrolled > 0.5) }
                .clipped()
        } else {
            label
        }
    }

    /// Word-timed lines follow the sweep with it 40% across the row; line-timed ones pan evenly through the
    /// middle 70% of the line, holding still at its start and end.
    private func scroll(for line: LyricLine, overflow: CGFloat) -> CGFloat {
        guard overflow > 0, lineWidth > 0, let start = line.start else { return 0 }
        if isWordTimed, !line.words.isEmpty {
            // A steady glide across the time the words are sung, easing in and out, so the eye can follow it.
            // Following the sweep itself raced through quick words fast enough to blur.
            let first = line.words.first?.start ?? start
            let last = min(line.words.last?.end ?? first, sweepEnd ?? .infinity)
            let glide = overflow * Self.eased((position - first) / max(0.5, last - first))
            // The glide only leans ahead or holds back to keep the word being sung in view, judged from the sweep
            // averaged over the last second so a burst of quick words doesn't jolt it.
            let spans = wordSpans(of: line)
            let total = max(1, line.text.count)
            let samples = 12
            var sung: CGFloat = 0
            for sample in 0..<samples {
                sung += sungFraction(spans, total: total, at: position - Double(sample) / Double(samples - 1))
            }
            let sweep = sung / CGFloat(samples) * lineWidth
            let kept = min(sweep - rowWidth * 0.15, max(sweep - rowWidth * 0.8, glide))
            return min(overflow, max(0, kept))
        }
        let end = line.end.flatMap { $0 > start ? $0 : nil } ?? start + 4
        let progress = (position - start) / (end - start)
        return overflow * Self.eased((progress - 0.15) / 0.7)
    }

    /// Eases in and out of a pan, so a line starts and stops moving gently.
    private static func eased(_ progress: Double) -> CGFloat {
        let value = min(1, max(0, progress))
        return CGFloat(value * value * (3 - 2 * value))
    }

    /// Each word's place in the line, found once per frame rather than for every sample.
    private func wordSpans(of line: LyricLine) -> [(word: LyricWord, offset: Int, length: Int)] {
        var spans: [(word: LyricWord, offset: Int, length: Int)] = []
        var searchStart = line.text.startIndex
        for word in line.words {
            guard !word.text.isEmpty,
                let range = line.text.range(of: word.text, range: searchStart..<line.text.endIndex)
            else { continue }
            spans.append((word, line.text.distance(from: line.text.startIndex, to: range.lowerBound), word.text.count))
            searchStart = range.upperBound
        }
        return spans
    }

    private func sungFraction(
        _ spans: [(word: LyricWord, offset: Int, length: Int)], total: Int, at position: TimeInterval
    ) -> CGFloat {
        var sung = 0.0
        for span in spans {
            let progress = progress(of: span.word, at: position)
            guard progress > 0 else { break }
            sung = Double(span.offset) + Double(span.length) * progress
        }
        return CGFloat(sung / Double(total))
    }

    private func edgeFade(leading: Bool, trailing: Bool) -> some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: leading ? 14 : 0)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: trailing ? 14 : 0)
        }
    }

    private var lineTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .offset(y: 12).combined(with: .opacity),
            removal: .offset(y: -12).combined(with: .opacity)
        )
    }

    /// The sung line sweeps in with a soft edge, as in the lyrics view; other rows are plain text.
    @ViewBuilder
    private func labelText(_ row: Row) -> some View {
        if row.isCurrent, isWordTimed, let line = row.line, !line.words.isEmpty, !line.readsRightToLeft {
            sweepText(line)
                .textRenderer(
                    MiniPlayerSweepRenderer(
                        position: position, fontSize: sweepFontSize, edgeScale: LyricsSweepTuning.edge,
                        smoothing: LyricsSweepTuning.smoothing, reduceMotion: reduceMotion
                    ))
        } else {
            Text(row.line?.text ?? row.text)
        }
    }

    /// The line with each word tagged with when its sweep runs.
    private func sweepText(_ line: LyricLine) -> Text {
        var text = Text(verbatim: "")
        var cursor = line.text.startIndex
        for word in LyricsSoftMotion.presentationWords(in: line) {
            guard !word.text.isEmpty,
                let range = line.text.range(of: word.text, range: cursor..<line.text.endIndex)
            else { continue }
            if cursor < range.lowerBound { text = text + Text(verbatim: String(line.text[cursor..<range.lowerBound])) }
            let timing = sweepTiming(of: word)
            text =
                text
                + Text(verbatim: String(line.text[range]))
                .customAttribute(MiniPlayerWordSweep(start: timing.start, end: timing.end))
            cursor = range.upperBound
        }
        if cursor < line.text.endIndex { text = text + Text(verbatim: String(line.text[cursor...])) }
        return text
    }

    /// When a word's sweep runs; a word still being sung when the next line takes over hurries to finish just
    /// before then, since the row leaves with the line as it stands.
    private func sweepTiming(of word: LyricWord) -> (start: TimeInterval, end: TimeInterval) {
        guard let sweepEnd, sweepEnd - 0.04 < word.end else {
            return (word.start, word.start + max(0.12, word.end - word.start))
        }
        let finish = sweepEnd - 0.04
        return (min(word.start, finish - 0.08), finish)
    }

    /// How far a word's sweep has gone. A word still being sung when the next line takes over hurries to
    /// finish just before then, since the row leaves with the line as it stands.
    private func progress(of word: LyricWord, at position: TimeInterval) -> Double {
        let timing = sweepTiming(of: word)
        return min(1, max(0, (position - timing.start) / (timing.end - timing.start)))
    }
}

/// When one word's sweep runs in the mini player.
private struct MiniPlayerWordSweep: TextAttribute, Equatable {
    let start: TimeInterval
    let end: TimeInterval
}

/// Lights the sung part of the line the way the lyrics view's soft style does, with the same math: one soft edge
/// that follows the words' timing across the line.
private struct MiniPlayerSweepRenderer: TextRenderer {
    let position: TimeInterval
    let fontSize: CGFloat
    /// The lyrics view's feather width (relative to the font size) and smoothing window, read on the main actor.
    let edgeScale: Double
    let smoothing: TimeInterval
    let reduceMotion: Bool

    /// White to clear along a smoothstep, so the feather has no visible start or end.
    private static let feather = Gradient(
        stops: (0...6).map { step in
            let x = Double(step) / 6
            return Gradient.Stop(color: .white.opacity(1 - x * x * (3 - 2 * x)), location: x)
        })

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // Measured once per frame: each word's span along the line and when it's sung.
        var segments: [LyricsSweepSegment] = []
        var width: Double = 0
        for line in layout {
            for run in line {
                let runWidth = Double(run.typographicBounds.rect.width)
                if let sweep = run[MiniPlayerWordSweep.self], sweep.end >= sweep.start {
                    segments.append(
                        LyricsSweepSegment(
                            start: sweep.start, end: sweep.end, lowerBound: width, upperBound: width + runWidth
                        ))
                }
                width += runWidth
            }
        }
        let edge = fontSize * edgeScale
        // One edge for the whole line, as the lyrics view moves it.
        let mask =
            segments.isEmpty
            ? nil
            : LyricsSoftMotion.lineMask(
                at: position, segments: segments, lineWidth: width, edgeWidth: Double(edge), smoothing: smoothing
            )
        var advance: CGFloat = 0
        for line in layout {
            for run in line {
                let rect = run.typographicBounds.rect
                let runAdvance = advance
                let lit = rect.minX + CGFloat(mask?.lowerBound ?? -Double(edge)) - runAdvance
                let sourceFeather = CGFloat(mask.map { $0.upperBound - $0.lowerBound } ?? Double(edge))
                advance += rect.width
                context.drawLayer { layer in
                    var dimmed = layer
                    dimmed.opacity *= LyricsStyle.softUnsungOpacity
                    dimmed.draw(run, options: .disablesSubpixelQuantization)
                    var filled = layer
                    if reduceMotion {
                        // Whole words light as the edge reaches them, without a moving feather.
                        guard let timing = run[MiniPlayerWordSweep.self], position >= timing.start else { return }
                    } else {
                        guard lit + sourceFeather > rect.minX else { return }
                        filled.clipToLayer { mask in
                            mask.fill(
                                Path(rect.insetBy(dx: -edge, dy: -rect.height)),
                                with: .linearGradient(
                                    Self.feather,
                                    startPoint: CGPoint(x: lit, y: rect.midY),
                                    endPoint: CGPoint(x: lit + sourceFeather, y: rect.midY)
                                ))
                        }
                    }
                    filled.draw(run, options: .disablesSubpixelQuantization)
                }
            }
        }
    }
}

/// The interlude's three dots in the mini player: they light one by one across the gap and breathe, like
/// Now Playing's, sized to the line they stand in for.
private struct MiniPlayerInterludeDots: View {
    let progress: Double
    let position: TimeInterval
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 5.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A hidden line keeps the row exactly as tall as a sung line.
        Text(verbatim: " ")
            .font(.subheadline.weight(.semibold))
            .hidden()
            .overlay(alignment: .leading) {
                HStack(spacing: size) {
                    ForEach(0..<3, id: \.self) { index in
                        let lit = min(1, max(0, progress * 3 - Double(index)))
                        Circle()
                            .fill(.primary.opacity(0.32 + 0.68 * lit))
                            .frame(width: size, height: size)
                    }
                }
                .scaleEffect(reduceMotion ? 1 : 1 + 0.08 * sin(position * .pi * 2 / 2.4), anchor: .leading)
            }
            .accessibilityHidden(true)
    }
}

#Preview("Expanded") {
    MiniPlayerContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        isPlaying: true,
        status: .playing,
        canGoNext: true,
        isInline: false,
        onTogglePlayPause: {},
        onNext: {}
    )
    .glassEffect(in: .capsule)
    .padding(.horizontal, 12)
}

#Preview("Inline") {
    MiniPlayerContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        isPlaying: false,
        status: .paused,
        canGoNext: false,
        isInline: true,
        onTogglePlayPause: {},
        onNext: {}
    )
    .frame(width: 240)
    .glassEffect(in: .capsule)
    .preferredColorScheme(.dark)
}

#Preview("iPad") {
    MiniPlayerContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        isPlaying: true, status: .playing, canGoNext: true, isInline: false,
        onTogglePlayPause: {}, onNext: {}
    )
    .environment(\.usesTabletLayout, true)
    .glassEffect(in: .capsule)
    .frame(width: 420)
    .padding(24)
}

#Preview("Inline · Accessibility") {
    MiniPlayerContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        isPlaying: true, status: .playing, canGoNext: true, isInline: true,
        onTogglePlayPause: {}, onNext: {}
    )
    .frame(width: 240)
    .glassEffect(in: .capsule)
    .dynamicTypeSize(.accessibility5)
}

#Preview("Lyrics · Current line") {
    let lyrics = Lyrics(
        timing: .word,
        lines: [
            LyricLine(
                id: 1, start: 0, end: 12, text: "Meet me by the river",
                words: [
                    LyricWord(start: 0, end: 2, text: "Meet"),
                    LyricWord(start: 2, end: 4, text: "me"),
                    LyricWord(start: 4, end: 6, text: "by"),
                    LyricWord(start: 6, end: 8, text: "the"),
                    LyricWord(start: 8, end: 12, text: "river"),
                ]),
            LyricLine(id: 2, start: 12, end: 18, text: "Watch the evening turn to gold"),
        ])
    MiniPlayerContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        isPlaying: false, status: .paused, canGoNext: true, isInline: false,
        onTogglePlayPause: {}, onNext: {}, rows: MiniPlayerRows(top: .currentLyric, bottom: .titleAndArtist),
        lyricsTimeline: MiniPlayerLyricsTimeline(lyrics: lyrics),
        lyricsClock: LyricsClock(anchor: PlaybackTimingAnchor(position: 5), perceptualLead: 0)
    )
    .glassEffect(in: .capsule)
    .padding(.horizontal, 12)
}

#Preview("Lyrics · Current line below the title") {
    let lyrics = Lyrics(
        timing: .line,
        lines: [
            LyricLine(id: 1, start: 0, end: 5, text: "Meet me by the river"),
            LyricLine(id: 2, start: 5, end: 10, text: "Watch the evening turn to gold"),
        ])
    MiniPlayerContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        isPlaying: false, status: .paused, canGoNext: true, isInline: false,
        onTogglePlayPause: {}, onNext: {}, rows: MiniPlayerRows(top: .title, bottom: .currentLyric),
        lyricsTimeline: MiniPlayerLyricsTimeline(lyrics: lyrics),
        lyricsClock: LyricsClock(anchor: PlaybackTimingAnchor(position: 2), perceptualLead: 0)
    )
    .glassEffect(in: .capsule)
    .padding(.horizontal, 12)
}

#Preview("Rows · Artist over album") {
    MiniPlayerContent(
        track: PlayableTrack(
            id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren", album: "Lakeshore"
        ),
        isPlaying: true, status: .playing, canGoNext: true, isInline: false,
        onTogglePlayPause: {}, onNext: {}, rows: MiniPlayerRows(top: .artist, bottom: .album)
    )
    .glassEffect(in: .capsule)
    .padding(.horizontal, 12)
}

#Preview("Lyrics · Current and next") {
    let lyrics = Lyrics(
        timing: .line,
        lines: [
            LyricLine(id: 1, start: 0, end: 5, text: "Meet me by the river"),
            LyricLine(id: 2, start: 5, end: 10, text: "Watch the evening turn to gold"),
            LyricLine(id: 3, start: 10, end: 15, text: "We can take the long way home"),
        ])
    MiniPlayerContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        isPlaying: true, status: .playing, canGoNext: true, isInline: false,
        onTogglePlayPause: {}, onNext: {}, rows: MiniPlayerRows(top: .currentLyric, bottom: .nextLyric),
        lyricsTimeline: MiniPlayerLyricsTimeline(lyrics: lyrics),
        lyricsClock: LyricsClock(
            anchor: PlaybackTimingAnchor(
                hostTime: PlaybackTimingAnchor.currentHostTime, rate: 1
            ), perceptualLead: 0)
    )
    .glassEffect(in: .capsule)
    .padding(.horizontal, 12)
}

#Preview("Lyrics · Inline accessibility") {
    MiniPlayerContent(
        track: PlayableTrack(id: "preview", title: "Two Moons Over Ohio", artist: "Juno Reyes & Ada Mirren"),
        isPlaying: false, status: .paused, canGoNext: true, isInline: true,
        onTogglePlayPause: {}, onNext: {}, rows: MiniPlayerRows(top: .currentLyric, bottom: .nextLyric),
        lyricsTimeline: MiniPlayerLyricsTimeline(
            lyrics: Lyrics(
                timing: .line,
                lines: [
                    LyricLine(id: 1, start: 0, end: 5, text: "Meet me by the river"),
                    LyricLine(id: 2, start: 5, end: 10, text: "Watch the evening turn to gold"),
                ])),
        lyricsClock: LyricsClock(anchor: PlaybackTimingAnchor(position: 2), perceptualLead: 0)
    )
    .frame(width: 240)
    .glassEffect(in: .capsule)
    .dynamicTypeSize(.accessibility5)
}
