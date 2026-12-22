import Player
import UIKit

/// Asks iOS for more time while a song that should be playing waits for its audio.
///
/// With no sound coming out, an app in the background is suspended within seconds, and the tries to reach the server
/// stop with it: the music stayed silent, long after the connection was back, until someone pressed play. iOS grants
/// about half a minute, enough for a tunnel or a server that restarts.
@MainActor
final class BackgroundSongWait {
    private let waiting = ObservedValue<Bool>()
    private var task = UIBackgroundTaskIdentifier.invalid

    init(player: PlayerController) {
        waiting.start { [weak player] in
            // Another device plays by itself, whatever this one is waiting for.
            guard let player, player.remoteDeviceName == nil else { return false }
            return player.isPlaying && player.status != .playing
        } changed: { [weak self] _, isWaiting in
            if isWaiting { self?.begin() } else { self?.end() }
        }
    }

    private func begin() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "Waiting for a song") { [weak self] in
            // iOS calls this on the main thread, and ends an app that keeps its task past it.
            MainActor.assumeIsolated { self?.end() }
        }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
