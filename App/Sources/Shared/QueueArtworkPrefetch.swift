import DesignSystem
import Player
import SwiftUI

/// Saves the next few songs' covers to disk as soon as the queue changes. The next song's audio is already
/// fetched ahead, so in a dead zone it plays; this makes its cover show with it in the mini player, on the
/// lock screen and in CarPlay instead of a placeholder.
struct QueueArtworkPrefetch: ViewModifier {
    @Environment(PlayerController.self) private var player

    func body(content: Content) -> some View {
        content.onChange(of: coverURLs, initial: true) { _, urls in
            ArtworkPipeline.shared.prefetch(urls)
        }
    }

    /// The covers of the next three songs, each once.
    private var coverURLs: [URL] {
        let queue = player.queue
        // A long queue holds thousands of songs; only the first three are read, without copying the rest.
        let upcoming = [queue.playingNext, queue.continuePlaying, queue.autoplay].lazy.joined().prefix(3)
        var urls: [URL] = []
        for entry in upcoming {
            if let url = entry.track.artworkURL, !urls.contains(url) { urls.append(url) }
        }
        return urls
    }
}
