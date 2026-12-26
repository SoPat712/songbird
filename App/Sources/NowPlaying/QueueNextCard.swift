import Ambience
import DesignSystem
import PlaybackEngine
import Player
import SongbirdModels
import SwiftUI
import UIKit

/// The next song on the Up next page, in the color of its own cover so it can't be taken for one more row (as a
/// plain row it was easy to miss). The color is a wash over the page that fades down the card, not a solid block,
/// which was harsh and stood out. Its contents fade when a different occurrence becomes next.
///
/// The card is a window onto the coming song's own backdrop: it shows the part of that song's field that lies
/// behind it, so its color is the color the page will have, and when the song starts the field grows out of the
/// card. Before this it was the cover's one main color at half strength over the playing song's field, which
/// matched neither.
///
/// When its song starts, the card becomes the card of the song after, and that song's colors come in over the
/// old ones while the page's field spreads out of the card: at the same time, in one fade.
struct QueueNextCard: View {
    let entry: QueueEntry
    /// The song after this one, whose colors are made ready while this card shows, so the change needs no wait.
    var following: PlayableTrack? = nil
    let color: Color
    /// With Repeat One the playing song starts again by itself, and this one comes only with Skip.
    var waitsForSkip = false
    let onJump: @MainActor () -> Void
    var moveActions = QueueRowMoveActions()
    var showsSongMenu = false
    var sampleRemaining: TimeInterval? = nil
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption2) private var labelSize: CGFloat = 10.5
    @State private var remaining: Int?
    /// The windows the card shows, the newest on top: a cover and its colors as the player's page will take
    /// them. Empty without a cover and until one is ready, when the card is a faint white. There is more than one
    /// only while a new song's window fades in over the one before (`showWindow`).
    @State private var windows: [Window] = []

    private struct Window: Equatable {
        let cover: URL?
        let colors: ArtworkPalette
    }

    private var coverColors: ArtworkPalette? { windows.last?.colors }
    /// How long a new song's colors take to come in over the old: the time the page's field takes to turn.
    private static let turn: TimeInterval = 1.2
    /// Where the card last was on screen.
    @State private var cardFrame: CGRect?

    var body: some View {
        let song = LibraryTrack(track: entry.track)
        Group {
            if showsSongMenu {
                card(song).songContextMenu(song, swipes: [])
            } else {
                card(song).modifier(SongRowFactsAccessibility(song: song, showsDetailsAction: true))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onJump() }
        .accessibilityAction(named: "Skip to it") { onJump() }
        .modifier(moveActions)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .task {
            // Timing is sampled here, outside observation, so playback never redraws the card per audio update.
            repeat {
                let duration = player?.duration ?? sampleRemaining
                let anchor = player?.timingAnchor
                let position =
                    anchor.map { max(0, $0.position(at: PlaybackTimingAnchor.currentHostTime) - $0.outputLatency) } ?? 0
                let seconds = duration.flatMap {
                    $0.isFinite && $0 > 0 ? Int(min(Double(Int.max / 2), ceil(max(0, $0 - position)))) : nil
                }
                if remaining != seconds { remaining = seconds }
                guard player != nil else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            } while !Task.isCancelled
        }
    }

    /// The cover the player will show for the song, which is the one its field is made from. The queue's own
    /// address for it can be another (the picture's newest version has its own), and a field made from that one
    /// wouldn't be the one the page turns into.
    private var playingCover: URL? {
        player.map { $0.coverWhenPlaying(entry.track) } ?? entry.track.artworkURL
    }

    /// Turns the card's window to another cover, only once that cover's field is whole. When the card already
    /// shows one, that one has just become the page: it stays where it is, whole, and the new song's window fades
    /// in over it while the page's field spreads out of the card, so nothing of the page shows through on the
    /// way and the two changes are one. The one underneath goes once it is covered.
    ///
    /// History: at first the card went to a faint white, then plain colors, then the field, in the middle of the
    /// spread, which stuttered; then it waited 1.4 s and crossfaded, which showed the
    /// page through both halves of the fade, so it flickered, and came late.
    private func showWindow(onto cover: URL?) async {
        guard windows.last?.cover != cover || windows.isEmpty else { return }
        let pageIsWaiting = windows.isEmpty && !AmbientPlace.shared.fieldHasItsColors
        // As the player's page takes them (`nowPlaying`), or the window would be shaded for other words than the
        // page's and come out paler than the field the page turns into.
        let colors: ArtworkPalette?
        if let known = ArtworkPalette.cached(for: cover) {
            colors = known.nowPlaying
        } else {
            colors = await ArtworkPalette.load(from: cover)?.nowPlaying
        }
        guard !Task.isCancelled else { return }
        guard let colors, await AmbientWindow.prepare(artworkURL: cover), !Task.isCancelled else {
            if colors == nil, !Task.isCancelled { withAnimation(.easeInOut(duration: 0.3)) { windows = [] } }
            return
        }
        if pageIsWaiting {
            // On the first opening the page is one plain color for a moment. The card's colors come in with the page's
            // own: earlier, they stood on it like a mistake.
            for _ in 0..<60 where !AmbientPlace.shared.fieldHasItsColors {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
        let window = Window(cover: cover, colors: colors)
        let fade = reduceMotion ? 0.2 : (windows.isEmpty && !pageIsWaiting ? 0.6 : Self.turn)
        withAnimation(.easeInOut(duration: fade)) {
            // Skips faster than a fade leave at most the one being covered and the one covering it underneath.
            if windows.count > 2 { windows.removeFirst(windows.count - 2) }
            windows.removeAll { $0.cover == cover }
            windows.append(window)
        }
        do { try await Task.sleep(for: .seconds(fade + 0.1)) } catch { return }
        // Covered now: the ones underneath go without a change anyone can see.
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            if let place = windows.lastIndex(of: window), place > 0 { windows.removeFirst(place) }
        }
    }

    /// The window from the card's first frame, when the page behind it has its colors and this cover's are ready.
    private func showReadyWindow() {
        let cover = playingCover
        guard windows.isEmpty, AmbientPlace.shared.fieldHasItsColors, AmbientWindow.isPrepared(artworkURL: cover),
            let colors = ArtworkPalette.cached(for: cover)?.nowPlaying
        else { return }
        windows = [Window(cover: cover, colors: colors)]
    }

    /// Reads the colors and makes the field of the song after this one ahead of time, so its window can begin to
    /// come in the moment this card's song starts.
    private func prepareFollowing(_ cover: URL?) async {
        guard let cover else { return }
        if ArtworkPalette.cached(for: cover) == nil { _ = await ArtworkPalette.load(from: cover) }
        guard !Task.isCancelled else { return }
        _ = await AmbientWindow.prepare(artworkURL: cover)
    }

    private var followingCover: URL? {
        following.flatMap { track in player.map { $0.coverWhenPlaying(track) } ?? track.artworkURL }
    }

    private func card(_ song: LibraryTrack) -> some View {
        // The words sit on the coming song's field, so they take the color that reads on it; until its colors
        // are read the card is a faint white over the page and its words the page's own color.
        let ink = coverColors?.primaryText ?? color
        return Button(action: onJump) {
            HStack(spacing: 12) {
                ArtworkImage(
                    url: entry.track.artworkURL, item: entry.track.coverItem, cornerRadius: SongbirdRadius.coverRow
                )
                .frame(width: 64, height: 64)
                .shadow(color: .black.opacity(0.35), radius: 7, y: 6)
                VStack(alignment: .leading, spacing: 0) {
                    Text(countdownLabel)
                        .font(.system(size: labelSize, weight: .heavy))
                        .tracking(0.8)
                        // Purple only for a song without a cover: one with a cover began in purple and turned white.
                        .foregroundStyle(
                            playingCover == nil ? AnyShapeStyle(SongbirdColor.accent) : AnyShapeStyle(ink.opacity(0.9))
                        )
                        .lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(MediaTitleFormatting.song(entry.track.title))
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        SongTitleExplicitMark(itemId: entry.track.id, isExplicit: song.isExplicit)
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 1)
                    Text(MediaTitleFormatting.artist(entry.track.artist))
                        .font(.caption)
                        .foregroundStyle(ink.opacity(coverColors == nil ? 0.65 : 0.75))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "forward.end.fill")
                    .font(.subheadline.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: 36, height: 36)
                    .glassEffect(.regular.tint(ink.opacity(0.18)).interactive(), in: .circle)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(ink)
            .id(entry.id)
            .transition(.opacity)
            .animation(.easeInOut(duration: reduceMotion ? 0.2 : 0.25), value: entry.id)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .background {
                ZStack {
                    if windows.isEmpty {
                        RoundedRectangle(cornerRadius: SongbirdRadius.card).fill(.white.opacity(0.12))
                            .transition(.opacity)
                    }
                    // Each keeps its own view while it is on the card: one made anew draws nothing for a frame.
                    ForEach(windows, id: \.cover) { window in
                        GeometryReader { proxy in
                            AmbientWindow(
                                artworkURL: window.cover, palette: window.colors, frame: proxy.frame(in: .global))
                        }
                        .clipShape(.rect(cornerRadius: SongbirdRadius.card))
                        .transition(.opacity)
                    }
                    // Before a song of the same album the card's field is the page's own, and nothing else would set
                    // the card apart.
                    RoundedRectangle(cornerRadius: SongbirdRadius.card).fill(.white.opacity(windows.isEmpty ? 0 : 0.08))
                    RoundedRectangle(cornerRadius: SongbirdRadius.card)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                }
            }
            .contentShape(.rect(cornerRadius: SongbirdRadius.card))
            // Where the card is, for the field behind the page: the coming song's field grows out of it.
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: { frame in
                cardFrame = frame
                AmbientPlace.shared.card = AmbientPlace.Card(id: entry.id, artworkURL: playingCover, frame: frame)
            }
            .onChange(of: entry.id) {
                // The same card now stands for another song, where it was.
                guard let cardFrame else { return }
                AmbientPlace.shared.card = AmbientPlace.Card(id: entry.id, artworkURL: playingCover, frame: cardFrame)
            }
            .onDisappear {
                // Only its own word: the card for the song after may already have said where it is.
                if AmbientPlace.shared.card?.id == entry.id { AmbientPlace.shared.card = nil }
            }
            .onAppear { showReadyWindow() }
            .task(id: playingCover) { await showWindow(onto: playingCover) }
            .task(id: followingCover) { await prepareFollowing(followingCover) }
        }
        .buttonStyle(.plain)
        // In the margin beside the card, as beside the rows under it: inside the card it read as part of the cover,
        // and the room kept for it indented every card without one.
        .modifier(LovedSongMark(song: song))
        .foregroundStyle(color)
    }

    private var countdownLabel: String {
        if waitsForSkip { return String(localized: "WHEN YOU SKIP") }
        guard let remaining else { return String(localized: "NEXT") }
        let time = Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
        return String(localized: "NEXT · IN \(time)")
    }

    private var accessibilityLabel: String {
        let title = MediaTitleFormatting.song(entry.track.title)
        let artist = MediaTitleFormatting.artist(entry.track.artist)
        if waitsForSkip { return String(localized: "When you skip: \(title), \(artist)") }
        guard let remaining else { return String(localized: "Next: \(title), \(artist)") }
        let duration = Duration.seconds(remaining).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
        return String(localized: "Next: \(title), \(artist), in \(duration)")
    }

    static func height(compatibleWith traits: UITraitCollection) -> CGFloat {
        let labelSize = UIFontMetrics(forTextStyle: .caption2).scaledValue(for: 10.5, compatibleWith: traits)
        let label = UIFont.systemFont(ofSize: labelSize, weight: .heavy).lineHeight
        let title = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
        let artist = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).lineHeight
        return max(64, ceil(label + title + artist + 3)) + 24 + 14
    }
}

#Preview("Next card") {
    QueueNextCard(
        entry: QueueEntry(
            track: PlayableTrack(id: "paper-boats", title: "Paper Boats", artist: "Juno Reyes", duration: 222),
            origin: .user
        ),
        color: .white, onJump: {}, sampleRemaining: 136
    )
    .padding(.horizontal, 20)
    .background(ArtworkPalette.nowPlayingFallback.background)
    .preferredColorScheme(.dark)
}
