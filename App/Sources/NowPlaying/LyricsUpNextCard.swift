import Ambience
import DesignSystem
import PlaybackEngine
import Player
import SongbirdModels
import SwiftUI

/// A small card over the lyrics, under the song's title, that says what plays next. It slides in from the right
/// 15 seconds before the end and leaves with the switch, as the new song's colors spread out of it (they do from the
/// queue's next-song card too). A tap opens the queue; a swipe to the right sends it away for this song, and two
/// swipes in a row keep it away for the rest of the session.
/// Skip takes the song out of the queue and the card flips to the one after. Held, it can be turned off for good,
/// which is the same switch as in Settings.
///
/// It reads the queue and the clock itself, so its timing never redraws the player's page.
struct LyricsUpNextCard: View {
    /// Lyrics are on screen, the queue isn't, and the song doesn't repeat.
    let isActive: Bool
    /// How far down the lyrics the line being sung sits.
    var sungLineTop: CGFloat = .infinity
    let onOpenQueue: @MainActor () -> Void
    /// Whether the card is on screen, for the field behind the page to grow out of it.
    var onShowingChange: @MainActor (Bool) -> Void = { _ in }
    /// The room the lyrics leave at their top for the card where they are short: the line being sung stays below it.
    /// They glide up once the card leaves.
    var onLyricsTopInsetChange: @MainActor (CGFloat) -> Void = { _ in }

    nonisolated static let settingKey = "nowPlaying.upNextOverLyrics"

    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(Self.settingKey) private var isOn = true
    @ScaledMetric(relativeTo: .caption2) private var labelSize: CGFloat = 10.5
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var artistSize: CGFloat = 12.5
    @ScaledMetric(relativeTo: .body) private var coverSide: CGFloat = 40

    /// Whether the song is in its last seconds, and a little before that, when the coming song's colors are made ready
    /// so that the card slides in with them.
    @State private var end = SongEndWatch()
    /// The song `end` is about.
    @State private var watchedSongID: String?
    /// The song the card was up for has just ended: the coming song's colors still need to know where it was.
    @State private var hasJustSwitched = false
    /// The song the listener swiped the card away for; it stays away until that song's turn comes.
    @State private var dismissedEntryID: UUID?
    @State private var dragOffset: CGFloat = 0
    @State private var colors: ArtworkPalette?
    @State private var previousFrameNow: (@MainActor () -> CGRect?)?
    /// The entry the card last told the field about.
    @State private var claimedID: UUID?
    @State private var frame: CGRect?
    @State private var cardHeight: CGFloat = 0
    /// Swipes in a row without a card that stayed; two keep the card away until the app is next opened.
    @MainActor private static var swipesInARow = 0
    @MainActor private static var isOffForSession = false

    private static let topPadding: CGFloat = 8

    /// The song that plays next: Playing Next, then the rest of what's playing, then Autoplay.
    private var next: QueueEntry? {
        let queue = player.queue
        return (queue.playingNext + queue.continuePlaying + (queue.isAutoplayOn ? queue.autoplay : [])).first
    }

    private var isShowing: Bool {
        // The card leaves in the very update that brings the next song. One update later it had already turned to the
        // song after that one, and showed it while it slid away.
        guard isOn, isActive, !Self.isOffForSession, watchedSongID == player.currentTrack?.id, let next else {
            return false
        }
        return end.isNear && dismissedEntryID != next.id
    }

    /// Not behind the cover or with the phone locked, where nobody sees the card.
    private var watchesTheEnd: Bool { isOn && isActive && scenePhase == .active }

    /// Only where the lyrics are short: down a whole page of them the line being sung sits below the card, which covers
    /// lines already sung.
    private var lyricsTopInset: CGFloat {
        guard isShowing, cardHeight > 0 else { return 0 }
        let room = cardHeight + Self.topPadding + 6
        return sungLineTop < room ? room : 0
    }

    var body: some View {
        let showing = isShowing
        ZStack(alignment: .topTrailing) {
            if showing, let next {
                card(next)
                    .offset(x: dragOffset)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.25) : NowPlayingTransition.panel, value: showing)
        .onChange(of: showing, initial: true) { _, now in
            onShowingChange(now)
            // Left with its song: the coming song's colors still need its place (`songChanged`).
            if !now, !hasJustSwitched, watchedSongID == player.currentTrack?.id { releasePlace() }
        }
        .onChange(of: lyricsTopInset, initial: true) { _, inset in onLyricsTopInsetChange(inset) }
        .onChange(of: player.currentTrack?.id) { songChanged() }
        .task(id: hasJustSwitched) {
            guard hasJustSwitched else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            hasJustSwitched = false
            if !isShowing { releasePlace() }
        }
        .task(id: watchesTheEnd) {
            guard watchesTheEnd else { return }
            // Sampled here, outside observation, so playback never redraws the card or the page per audio update.
            repeat {
                if watchedSongID == nil { watchedSongID = player.currentTrack?.id }
                // Another song that the card hasn't heard of yet: `songChanged` begins with it.
                if watchedSongID == player.currentTrack?.id {
                    let anchor = player.timingAnchor
                    let position = max(
                        0, anchor.position(at: PlaybackTimingAnchor.currentHostTime) - anchor.outputLatency)
                    var now = end
                    now.update(position: position, duration: player.duration)
                    if end != now { end = now }
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            } while !Task.isCancelled
        }
        .task(id: end.isAlmostNear ? next.map { player.coverWhenPlaying($0.track) } : nil) {
            guard end.isAlmostNear, let next else { return }
            let cover = player.coverWhenPlaying(next.track)
            if ArtworkPalette.cached(for: cover) == nil { _ = await ArtworkPalette.load(from: cover) }
            guard !Task.isCancelled else { return }
            _ = await AmbientWindow.prepare(artworkURL: cover)
        }
        .onDisappear { releasePlace() }
    }

    private func card(_ entry: QueueEntry) -> some View {
        let ink = colors?.primaryText ?? .white
        let title = MediaTitleFormatting.song(entry.track.title)
        let artist = MediaTitleFormatting.artist(entry.track.artist)
        return HStack(spacing: 10) {
            // The largest text sizes need the cover's room for the song's name.
            if !dynamicTypeSize.isAccessibilitySize {
                UpNextCardCover(track: entry.track, entryID: entry.id)
                    .frame(width: coverSide, height: coverSide)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Up next")
                    .textCase(.uppercase)
                    .font(.system(size: labelSize, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(ink.dimmed(0.62))
                Group {
                    Text(title)
                        .font(.system(size: titleSize, weight: .semibold))
                    Text(artist)
                        .font(.system(size: artistSize))
                        .foregroundStyle(ink.dimmed(0.66))
                }
                .lineLimit(1)
            }
            .id(entry.id)
            .transition(reduceMotion ? .opacity : .push(from: .trailing))
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                skip(entry)
            } label: {
                Text("Skip")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 30)
                    .background(.white.opacity(0.18), in: .capsule)
                    // A full-size touch area around the small pill.
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(ink)
        .padding(.leading, 9)
        .padding(.trailing, 8)
        .frame(width: dynamicTypeSize.isAccessibilitySize ? 340 : 262, alignment: .leading)
        .frame(minHeight: 58)
        .clipped()
        // The coming song's colors, as on Up Next's card. The glass alone, tinted with the cover's main color, was one
        // more gray on a gray page. It stays for a song without a cover.
        .background {
            NextSongBackdrop(cover: player.coverWhenPlaying(entry.track), cornerRadius: 20, colors: $colors)
        }
        .glassEffect(.regular.tint(.black.opacity(0.45)), in: .rect(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .contentShape(.rect(cornerRadius: 20))
        .onTapGesture { onOpenQueue() }
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 20))
        .contextMenu {
            Button("Open Up Next", systemImage: "list.bullet") { onOpenQueue() }
            Button("Turn Off This Card", systemImage: "eye.slash") { turnOff() }
        }
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in dragOffset = max(0, value.translation.width) }
                .onEnded { value in
                    if value.translation.width > 60 || value.predictedEndTranslation.width > 140 {
                        swipeAway(entry)
                    } else {
                        withAnimation(NowPlayingTransition.panel) { dragOffset = 0 }
                    }
                }
        )
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.1), value: entry.id)
        // Its own height, not the one it has on screen: while the page shrinks to be arranged that one changes at
        // every step, and the lyrics were rebuilt each time to make room for it.
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            cardHeight = $0
        }
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: { frame in
            self.frame = frame
            claimPlace(for: entry, frame: frame)
        }
        .onChange(of: entry.id) {
            if let frame { claimPlace(for: entry, frame: frame) }
        }
        .padding(.top, Self.topPadding)
        .padding(.trailing, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Up next, \(title) by \(artist)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpenQueue() }
        .accessibilityAction(named: "Remove from Queue") { skip(entry) }
        .accessibilityAction(named: "Open Queue") { onOpenQueue() }
        .accessibilityAction(named: "Turn Off This Card") { turnOff() }
    }

    private func turnOff() {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : NowPlayingTransition.panel) { isOn = false }
    }

    /// Takes the song out of the queue (one from Autoplay also tells Autoplay, as removing it in the queue does);
    /// the card flips to the song after, or leaves when there's none.
    private func skip(_ entry: QueueEntry) {
        player.remove(entry.id)
    }

    private func swipeAway(_ entry: QueueEntry) {
        Self.swipesInARow += 1
        if Self.swipesInARow >= 2 { Self.isOffForSession = true }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : NowPlayingTransition.panel) {
            dismissedEntryID = entry.id
        }
        dragOffset = 0
    }

    private func songChanged() {
        if end.isNear, dismissedEntryID == nil { Self.swipesInARow = 0 }
        dismissedEntryID = nil
        hasJustSwitched = end.isNear
        end.songChanged()
        watchedSongID = player.currentTrack?.id
    }

    /// Tells the field behind the page where the card is, so the coming song's colors grow out of it.
    private func claimPlace(for entry: QueueEntry, frame: CGRect) {
        let place = AmbientPlace.shared
        // The queue's list says where its own card is; that answer comes back when this card leaves.
        if claimedID == nil { previousFrameNow = place.cardFrameNow ?? { nil } }
        claimedID = entry.id
        place.card = AmbientPlace.Card(id: entry.id, artworkURL: player.coverWhenPlaying(entry.track), frame: frame)
        place.cardFrameNow = { [frame] in frame }
    }

    /// Gives the place back to the queue's card.
    private func releasePlace() {
        guard let claimedID else { return }
        AmbientPlace.shared.cardFrameNow = previousFrameNow
        previousFrameNow = nil
        if AmbientPlace.shared.card?.id == claimedID { AmbientPlace.shared.card = nil }
        self.claimedID = nil
    }
}

/// The card's cover turning over to the next song's as Now Playing's own cover does when the song changes: one
/// half turn with the new cover on its back, the same spring and depth. It was two quarter turns of its own, quicker
/// and flatter than the cover it stands for.
private struct UpNextCardCover: View {
    let track: PlayableTrack
    let entryID: UUID
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var front: PlayableTrack?
    @State private var back: PlayableTrack?
    @State private var showsFront = true
    @State private var angle: Double = 0
    @State private var turnID: UUID?
    /// What the last half turn added to the angle, to undo it.
    @State private var lastTurn = 0.0
    @State private var probe = CoverTurnProbe()

    private struct Subject: Equatable {
        let entryID: UUID
        let track: PlayableTrack
    }

    var body: some View {
        ZStack {
            face(front ?? track).modifier(
                SongArtworkFace(angle: angle, front: true, crossfade: reduceMotion, probe: probe))
            face(back ?? track).modifier(SongArtworkFace(angle: angle, front: false, crossfade: reduceMotion))
        }
        .onChange(of: Subject(entryID: entryID, track: track), initial: true) { old, new in
            guard front != nil else {
                front = track
                back = track
                return
            }
            let isComingRoundInView = probe.shows(restAngle: showsFront ? 0 : 180)
            // Back to the song whose cover is still in view undoes the turn.
            if old.entryID != new.entryID, turnID != nil, !isComingRoundInView,
                (showsFront ? back : front)?.id == new.track.id
            {
                showsFront.toggle()
                turn(by: -lastTurn)
                return
            }
            // The same song with newer details, or a second skip while the face coming round is out of view: only
            // that face changes. Swapping the face in view made the picture jump; once it shows, a skip turns again.
            guard old.entryID != new.entryID, turnID == nil || isComingRoundInView else {
                if showsFront { front = track } else { back = track }
                return
            }
            showsFront.toggle()
            if showsFront { front = track } else { back = track }
            // Turn the way the big cover turns: after a skip back the song this card showed is still waiting in
            // the queue; after a skip forward it is playing.
            let queue = player.queue
            let isPrevious = (queue.playingNext + queue.continuePlaying + queue.autoplay).contains {
                $0.id == old.entryID
            }
            turn(by: isPrevious ? SongArtworkFace.back : SongArtworkFace.forward)
        }
    }

    private func turn(by change: Double) {
        let id = UUID()
        turnID = id
        lastTurn = change
        withAnimation(
            reduceMotion ? SongbirdMotion.quick : .spring(SongArtworkFace.turn), completionCriteria: .removed
        ) {
            angle += change
        } completion: {
            if turnID == id { turnID = nil }
        }
    }

    private func face(_ track: PlayableTrack) -> some View {
        ArtworkImage(url: track.artworkURL, item: track.coverItem, cornerRadius: 8)
    }
}
