import PlaybackEngine
import Player
import SongbirdModels
import SwiftUI
import UIKit

/// A sideways drag on the playing song's title or cover: the title moves and shows the
/// next, and the cover works like a photo book. Both follow the one drag: the title slides with the finger
/// while the neighbouring song's comes in beside it, and the cover slides off the neighbour's cover lying under it.
/// Let go near the middle and everything settles back with the song still playing; let go further out, or flick, and
/// the neighbour becomes the playing song.
@MainActor
@Observable
final class NowPlayingSongSwipe {
    struct Neighbour: Equatable {
        /// 1 for the next song (the drag goes left), -1 for the previous one.
        let step: Int
        let track: PlayableTrack
    }

    /// The finger's travel that brings a neighbour's title all the way in: about the width of a title.
    static let titleTravel: CGFloat = 280
    /// The same for the small cover, which a finger leaves for the screen's edge after a few points.
    static let coverTravel: CGFloat = 110

    /// How far the drag has gone toward the neighbour, from -1 (the next song is in) to 1 (the previous one is).
    private(set) var progress: CGFloat = 0
    /// The song the drag is bringing in; nil at rest, and on a side with no song.
    private(set) var neighbour: Neighbour?
    /// The song a finished swipe has just made current: its cover and title are already in place, so they skip the
    /// turn and the slide that other song changes get.
    private(set) var arrivedTrackID: String?
    /// Called as a swipe's song arrives, just before the player changes to it.
    @ObservationIgnored var willArrive: @MainActor () -> Void = {}
    /// Decided once per drag: one that starts downward stays the swipe that closes the player.
    @ObservationIgnored private var isSideways: Bool?
    /// What a swipe that was let go far enough is bringing in.
    @ObservationIgnored private var arriving: Neighbour?
    /// The entry it is leaving. A song can also end by itself in the last moment.
    @ObservationIgnored private var leaving: UUID?
    @ObservationIgnored private var motion = 0
    /// The spring that `progress` is on after a drag, to know where it shows.
    @ObservationIgnored private var flight: Flight?
    /// What to add to the finger's way: where the title was when it was caught, less the way the touch took to
    /// count as a drag.
    @ObservationIgnored private var start: CGFloat = 0

    private struct Flight {
        let from: CGFloat
        let to: CGFloat
        let spring: Spring
        let began = ContinuousClock.now

        var shown: CGFloat {
            let time = began.duration(to: .now) / .seconds(1)
            return from + spring.value(target: to - from, time: time)
        }
    }

    /// The song a listener's skip in that direction goes to.
    static func neighbour(step: Int, in queue: PlayQueue) -> PlayableTrack? {
        if step < 0 { return queue.previousEntry?.track }
        if let next = queue.playingNext.first ?? queue.continuePlaying.first ?? queue.autoplay.first {
            return next.track
        }
        return queue.repeatMode == .all ? queue.peekNext() : nil
    }

    /// `wasTaken`: who reports the drag has already found that it goes sideways, maybe before it has gone anywhere.
    func drag(translation: CGSize, travel: CGFloat, player: PlayerController, wasTaken: Bool = false) {
        guard travel > 0 else { return }
        if isSideways == nil {
            isSideways = wasTaken || abs(translation.width) > 1.5 * abs(translation.height)
            trace(
                "touch moved \(Int(translation.width)), \(Int(translation.height)): \(isSideways == true ? "sideways" : "not a song swipe")"
            )
            if isSideways == true { start = caughtProgress(player) * travel - translation.width }
        }
        guard isSideways == true else { return }
        let way = translation.width + start
        let step = way < 0 ? 1 : -1
        // Not gone either way yet, it asks for neither song.
        let shown =
            way == 0 ? neighbour : Self.neighbour(step: step, in: player.queue).map { Neighbour(step: step, track: $0) }
        motion += 1
        flight = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if neighbour != shown { neighbour = shown }
            // Kept for a song that arrived a moment ago: the cover and the title haven't heard of it yet.
            if arrivedTrackID != player.currentTrack?.id { arrivedTrackID = nil }
            progress = NowPlayingTitleSwipe.progress(translation: way, travel: travel, hasNeighbour: shown != nil)
        }
    }

    /// A touch takes a moving title over where it shows. One that is still arriving has arrived: its song plays, and
    /// what was left of its way is the new drag's start.
    private func caughtProgress(_ player: PlayerController) -> CGFloat {
        let shown = flight?.shown ?? progress
        guard let arriving else { return shown }
        arrive(arriving, player: player)
        return shown + CGFloat(arriving.step)
    }

    func release(
        translation: CGSize, predicted: CGSize, travel: CGFloat, player: PlayerController, reduceMotion: Bool
    ) {
        let wasSideways = isSideways == true
        isSideways = nil
        if reduceMotion {
            // Nothing follows the finger; the swipe changes the song as it ends, as it did before.
            guard let step = NowPlayingTitleSwipe.step(translation: translation, predicted: predicted),
                Self.neighbour(step: step, in: player.queue) != nil
            else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if step > 0 { player.next() } else { player.skipToPrevious() }
            return
        }
        guard wasSideways else { return }
        guard let neighbour, travel > 0,
            NowPlayingTitleSwipe.commits(
                progress: progress, predicted: (predicted.width + start) / travel
            )
        else {
            trace("let go at \(progress), back to the song")
            settleBack()
            return
        }
        trace("let go at \(progress), on to \(neighbour.track.title)")
        arriving = neighbour
        leaving = player.queue.current?.id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        fly(to: CGFloat(-neighbour.step), Spring(duration: 0.3, bounce: 0)) {
            self.arrive(neighbour, player: player)
        }
    }

    /// A drag that the player's page reports.
    func follow(_ drag: NowPlayingSongDrag, player: PlayerController, reduceMotion: Bool) {
        switch drag.phase {
        case .moved:
            guard !reduceMotion else { return }
            self.drag(translation: drag.translation, travel: drag.travel, player: player, wasTaken: true)
        case .ended:
            release(
                translation: drag.translation, predicted: drag.predicted, travel: drag.travel, player: player,
                reduceMotion: reduceMotion)
        case .cancelled:
            touchEnded()
        }
    }

    /// The touch is over. After a release this finds nothing to do; a drag the system took away has had none.
    func touchEnded() {
        guard isSideways != nil else { return }
        isSideways = nil
        if arriving == nil { settleBack() }
    }

    /// The player changed songs: a drag toward a neighbour that is no longer the neighbour is dropped.
    func songChanged(to id: String?) {
        guard arrivedTrackID == nil || arrivedTrackID != id else { return }
        arrivedTrackID = nil
        // What is left of the drag asks for nothing: its next move would have brought in the song after the next.
        if isSideways == true { isSideways = false }
        guard arriving == nil, progress != 0 || neighbour != nil else { return }
        trace("the song changed under the drag")
        reset()
    }

    private func settleBack() {
        guard progress != 0 else {
            neighbour = nil
            return
        }
        fly(to: 0, Spring(duration: 0.35, bounce: 0.2)) { self.neighbour = nil }
    }

    /// Lets the title go to a rest. `completion` runs only if nothing took it over on the way.
    private func fly(to end: CGFloat, _ spring: Spring, completion: @escaping @MainActor () -> Void) {
        motion += 1
        let id = motion
        flight = Flight(from: progress, to: end, spring: spring)
        withAnimation(.spring(spring), completionCriteria: .logicallyComplete) {
            progress = end
        } completion: {
            guard self.motion == id else { return }
            self.flight = nil
            completion()
        }
    }

    private func arrive(_ neighbour: Neighbour, player: PlayerController) {
        let hasEnded = player.queue.current?.id != leaving
        motion += 1
        flight = nil
        arriving = nil
        leaving = nil
        guard !hasEnded else {
            trace("the song ended by itself")
            reset()
            return
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            arrivedTrackID = neighbour.track.id
            willArrive()
            if neighbour.step > 0 { player.next() } else { player.skipToPrevious() }
            progress = 0
            self.neighbour = nil
        }
        trace("arrived at \(player.currentTrack?.title ?? "nothing")")
    }

    private func reset() {
        motion += 1
        flight = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            progress = 0
            neighbour = nil
        }
    }

    /// `-SongbirdDebugSongSwipe` and `-SongbirdDebugSongSwipeTrace`: say on stderr what each swipe did.
    private func trace(_ message: @autoclosure () -> String) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-SongbirdDebugSongSwipe") }) else {
            return
        }
        FileHandle.standardError.write(Data("SWIPE \(message())\n".utf8))
        #endif
    }

    #if DEBUG
    /// `-SongbirdDebugSongSwipe`: drags as a finger would, to record the motion on the simulator: a short drag that
    /// is let go near the middle, then a swipe to the next song, then one back to the previous.
    func debugPlay(player: PlayerController) async {
        guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSongSwipe") else { return }
        func drag(to end: CGFloat, flick: CGFloat) async throws {
            let steps = 30
            for step in 1...steps {
                let eased = 1 - pow(1 - Double(step) / Double(steps), 2)
                self.drag(
                    translation: CGSize(width: end * eased, height: 0), travel: Self.titleTravel, player: player
                )
                try await Task.sleep(for: .milliseconds(16))
            }
            release(
                translation: CGSize(width: end, height: 0), predicted: CGSize(width: end + flick, height: 0),
                travel: Self.titleTravel, player: player, reduceMotion: false
            )
        }
        do {
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(2500))
                trace("drag 1")
                try await drag(to: -90, flick: 0)
                try await Task.sleep(for: .milliseconds(2000))
                try await drag(to: -170, flick: -60)
                try await Task.sleep(for: .milliseconds(2500))
                try await drag(to: 170, flick: 60)
                try await Task.sleep(for: .milliseconds(2500))
                // Caught on its way back, then two songs on without a rest in between.
                try await drag(to: -110, flick: 0)
                try await Task.sleep(for: .milliseconds(80))
                try await drag(to: -170, flick: -60)
                try await Task.sleep(for: .milliseconds(100))
                try await drag(to: -170, flick: -60)
            }
        } catch {
            trace("driver stopped")
        }
    }
    #endif
}

/// Where a drag for another song is.
struct NowPlayingSongDrag {
    enum Phase {
        case moved, ended, cancelled
    }

    let phase: Phase
    let translation: CGSize
    /// Where it would coast to.
    let predicted: CGSize
    /// The way that brings the neighbour all the way in.
    let travel: CGFloat
}

/// Puts the song swipe on a title or a cover.
struct NowPlayingSongSwipeGesture: ViewModifier {
    /// How far the finger travels, on screen, to bring the neighbour all the way in.
    let travel: CGFloat
    var isEnabled = true
    @Environment(NowPlayingSongSwipe.self) private var swipe: NowPlayingSongSwipe?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isTouching = false

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 16, coordinateSpace: .global)
                    .updating($isTouching) { _, state, _ in state = true }
                    .onChanged { value in
                        guard let swipe, let player, !reduceMotion else { return }
                        swipe.drag(translation: value.translation, travel: travel, player: player)
                    }
                    .onEnded { value in
                        guard let swipe, let player else { return }
                        swipe.release(
                            translation: value.translation, predicted: value.predictedEndTranslation,
                            travel: travel, player: player, reduceMotion: reduceMotion
                        )
                    },
                // Masked out instead, it still took a quick drag away from the page's own pull.
                isEnabled: isEnabled && swipe != nil
            )
            .onChange(of: isTouching) { _, isTouching in
                if !isTouching { swipe?.touchEnded() }
            }
    }
}

/// A song's title and artist that follow the swipe, with the neighbouring song's coming in beside them.
struct NowPlayingSwipeTitles<Block: View>: View {
    /// Draws the lines for the header's own song (nil) or for the neighbour.
    @ViewBuilder let block: (PlayableTrack?) -> Block
    @Environment(NowPlayingSongSwipe.self) private var swipe: NowPlayingSongSwipe?
    @State private var width: CGFloat = 0

    var body: some View {
        let progress = swipe?.progress ?? 0
        let neighbour = swipe?.neighbour
        // The neighbour starts a little clear of the row's end, like the next page of a pager.
        let travel = width + 20
        block(nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: progress * travel)
            .overlay(alignment: .topLeading) {
                if let neighbour {
                    block(neighbour.track)
                        .frame(width: width, alignment: .leading)
                        .offset(x: (progress + CGFloat(neighbour.step)) * travel)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.identity)
                }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
            // The lines leave and arrive under the row's own edges, not across the cover and the buttons.
            .mask { NowPlayingSwipeTitleEdges(isSwiping: progress != 0 || neighbour != nil) }
    }
}

/// Soft ends for a title row while it is swiped; at rest it hides nothing, however far a line or a menu reaches.
private struct NowPlayingSwipeTitleEdges: View {
    let isSwiping: Bool

    var body: some View {
        Rectangle()
            .fill(
                isSwiping
                    ? AnyShapeStyle(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                .init(color: .black, location: 0.95), .init(color: .clear, location: 1),
                            ],
                            startPoint: .leading, endPoint: .trailing
                        )) : AnyShapeStyle(Color.black)
            )
            .padding(.horizontal, isSwiping ? 0 : -600)
            .padding(.vertical, -60)
    }
}

/// How the playing song's cover leaves under a swipe, and how the neighbour's cover comes up under it.
enum NowPlayingSwipeCover {
    /// The top cover's travel as a share of its side: off the screen at the end of a big cover's swipe.
    static let travel: CGFloat = 1.12
    /// The lean of a photograph being slid off a pile.
    static func angle(_ progress: CGFloat) -> Angle { .degrees(Double(progress) * 6) }
    /// A small cover has nowhere to go but over its title, so the top one fades over the last of its way.
    static func topOpacity(_ progress: CGFloat) -> Double { Double(1 - max(0, (abs(progress) - 0.55) / 0.45)) }
    static func underScale(_ progress: CGFloat) -> CGFloat { 0.9 + 0.1 * min(1, abs(progress)) }
    static func underShade(_ progress: CGFloat) -> Double { 0.35 * Double(1 - min(1, abs(progress))) }
}
