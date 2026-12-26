import DesignSystem
import PlaybackEngine
import Player
import SongbirdModels
import SwiftUI
import UIKit

/// Builds the player's parts once, out of sight, before the first opening after a launch.
///
/// What SwiftUI, the text system and Swift's type system set up for a view they keep, but only once it has been built:
/// `NowPlayingTypeSetUp` prepares the types it can name, and still the first opening took twice as long as later ones.
/// The parts are built one at a time, with pauses, while nothing scrolls, so that no single one is felt. Interrupted by
/// the app leaving the screen, it goes on with the next part when the app is back.
struct NowPlayingRehearsal<Page: View>: View {
    @ViewBuilder let page: @MainActor () -> Page
    @Environment(\.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @Environment(PlayerController.self) private var player

    var body: some View {
        let isActive = scenePhase == .active
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: isActive, priority: .utility) {
                guard isActive, !NowPlayingRehearsalRun.isDone, let track = player.currentTrack else { return }
                // Launch comes first.
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                await NowPlayingTypeSetUp.run()
                await NowPlayingRehearsalRun.run(
                    track: track, queue: player.queue, environment: environment, page: { AnyView(page()) })
            }
    }
}

@MainActor
private enum NowPlayingRehearsalRun {
    /// The part to build next, kept through an interruption.
    private static var next = 0
    static private(set) var isDone = false

    static func run(
        track: PlayableTrack, queue: PlayQueue, environment: EnvironmentValues, page: @escaping () -> AnyView
    ) async {
        // `-SongbirdDebugSkip rehearsal` leaves it all to the first opening, for comparing.
        guard !isDone, !NowPlayingDebugSkip.skips("rehearsal") else { return }
        let parts = NowPlayingRehearsalParts(track: track, queue: queue)
        let builds: [(name: String, size: CGSize, view: () -> AnyView)] = [
            ("cover", CGSize(width: 340, height: 340), parts.cover),
            ("name", CGSize(width: 340, height: 60), parts.name),
            ("controls", CGSize(width: 370, height: 110), parts.controls),
            ("small buttons", CGSize(width: 370, height: 44), parts.smallButtons),
            ("lyrics", CGSize(width: 370, height: 600), parts.lyrics),
            ("queue buttons", CGSize(width: 370, height: 44), parts.upNextButtons),
            // Room for a row or two: a full page of them held the app for a seventh of a second.
            ("queue", CGSize(width: 370, height: 130), parts.upNext),
            ("page", CGSize(width: 402, height: 874), page),
        ]
        while next < builds.count {
            await quietTurn()
            guard !Task.isCancelled, next < builds.count, let window = Self.window else { return }
            // Opened meanwhile, the player builds them itself.
            guard !NowPlayingPresence.shared.coversPages else {
                isDone = true
                return
            }
            let build = builds[next]
            next += 1
            let start = ContinuousClock.now
            // Lyrics that appear load the Karaoke model, which these never show.
            let view = build.view().environment(\.lyricsKaraokeControls, nil).environment(\.self, environment)
            let host = UIHostingController(rootView: AnyView(view))
            host.view.frame = CGRect(origin: .zero, size: build.size)
            // SwiftUI builds nothing for a view without a window, and next to nothing for one in a hidden window. Under
            // the app's own pages it does, and the view is gone again before the next frame is drawn.
            window.insertSubview(host.view, at: 0)
            host.view.layoutIfNeeded()
            host.view.removeFromSuperview()
            #if DEBUG
            DebugProbeLine.write("REHEARSAL \(build.name) \(start.duration(to: .now))")
            #endif
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        isDone = true
    }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow
    }

    /// The next turn in which nothing is scrolled.
    private static func quietTurn() async {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default]) { continuation.resume() }
        }
    }
}

/// The player's parts with the playing song, each on its own.
@MainActor
private struct NowPlayingRehearsalParts {
    let track: PlayableTrack
    let queue: PlayQueue
    private let palette = ArtworkPalette.nowPlayingFallback
    private let look = NowPlayingStageLook()
    private let slot = LyricsPaneButtonsSlot()

    init(track: PlayableTrack, queue: PlayQueue) {
        self.track = track
        self.queue = queue
    }

    func cover() -> AnyView {
        dressed(
            NowPlayingStageCover(
                track: track, detail: nil, lyrics: nil, isLoading: false, palette: palette, showsNotes: false,
                isSmall: false, side: 340, look: look, onTap: {}, onTurn: {}))
    }

    func name() -> AnyView {
        dressed(
            NowPlayingStageName(
                track: track, entryID: nil, presentation: QueuePresentation(), detail: nil,
                color: palette.primaryText,
                artistMenu: NowPlayingArtistMenu(artist: track.artist, limitsLines: true), onHeightChange: { _ in }))
    }

    func controls() -> AnyView {
        dressed(
            NowPlayingStageControls(
                playbackID: nil, position: 0, duration: track.duration, quality: nil, isPlaying: false,
                canGoNext: true, showsLyrics: false, showsQueue: false, supportsLyrics: true, hasLyrics: true,
                track: track, color: palette.primaryText, look: look, showsTimes: true, showsQuality: false,
                onSeek: { _ in }, onPrevious: {}, onTogglePlayPause: {}, onNext: {}, onLyrics: {}, onQueue: {},
                onHeightChange: { _ in }))
    }

    func smallButtons() -> AnyView {
        dressed(
            NowPlayingStageSmallButtons(
                shown: [.playOn, .translate, .sleepTimer], track: track, palette: palette, sleepTimer: nil,
                showsLyrics: true, liesSideways: false, isTablet: false, slot: slot, quality: nil,
                onSleepTimer: {}))
    }

    func lyrics() -> AnyView {
        dressed(
            NowPlayingLyricsContent(
                lyrics: nil, position: 0, isLoading: true, color: palette.primaryText, onSeek: { _ in },
                onEmptySpaceTap: {}, controlsOverlayHeight: 0))
    }

    func upNextButtons() -> AnyView {
        dressed(
            QueueButtons(
                queue: queue, color: palette.primaryText, onShuffle: { _ in }, onRepeat: { _ in }, onAutoplay: { _ in })
        )
    }

    func upNext() -> AnyView {
        dressed(
            QueueContent(
                queue: queue, color: palette.primaryText, background: palette.background, onJump: { _ in },
                onRemove: { _ in }, onMove: { _, _, _ in }, onClear: {}, onShuffle: { _ in }, onRepeat: { _ in },
                onAutoplay: { _ in }))
    }

    /// With what the player's page hands down to its parts.
    private func dressed(_ part: some View) -> AnyView {
        AnyView(
            part
                .foregroundStyle(palette.primaryText)
                .environment(BrowseRouter())
                .environment(NowPlayingSongSwipe())
                .environment(\.lyricsArtworkPalette, palette)
                .environment(\.nowPlayingStillness, NowPlayingStillness())
                .environment(\.nowPlayingScrubPreview, NowPlayingScrubPreview()))
    }
}
