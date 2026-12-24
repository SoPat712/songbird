import SwiftUI
import Synchronization

/// Swift puts a generic type together the first time it is used, and a screen in SwiftUI is one type of several hundred
/// parts. The player's came together inside its first opening after a launch, on the main thread; asked for by name
/// they come together on another thread before anyone opens it. Nothing is made or drawn here.
enum NowPlayingTypeSetUp {
    private static let started = Mutex(false)

    @concurrent static func run() async {
        // `-SongbirdDebugSkip typeSetUp` leaves it to the first opening, for comparing.
        guard !NowPlayingDebugSkip.skips("typeSetUp"), !started.withLock({ $0 }) else { return }
        started.withLock { $0 = true }
        let kinds = [
            body(of: NowPlayingView.self), body(of: NowPlayingStageCover.self), body(of: NowPlayingStageName.self),
            body(of: NowPlayingStageControls.self), body(of: NowPlayingStageSmallButtons.self),
            body(of: NowPlayingStageFollowButton.self), body(of: NowPlayingControls.self),
            body(of: NowPlayingScrubber.self), body(of: NowPlayingSongArtwork.self),
            body(of: NowPlayingArtworkView.self), body(of: NowPlayingArtistMenu.self),
            body(of: NowPlayingMetadata.self),
            body(of: NowPlayingLyricsContent.self), body(of: LyricsView.self), body(of: LyricsLineContent.self),
            body(of: LyricsInterludeRow.self), body(of: LyricsLayerStageSurface.self), body(of: LyricsStage.self),
            body(of: LyricsUpNextCard.self), body(of: LyricsLoadingIndicator.self), body(of: LinerNotesContent.self),
            body(of: QueueContent.self), body(of: QueueSongRow.self), body(of: QueueButtons.self),
            body(of: KaraokeMicrophoneButton.self), body(of: SongProviderIcon.self),
        ]
        // Read, or the compiler may leave the types out.
        started.withLock { $0 = !kinds.isEmpty }
    }

    private static func body<Kind: View>(of kind: Kind.Type) -> ObjectIdentifier { ObjectIdentifier(Kind.Body.self) }
}
