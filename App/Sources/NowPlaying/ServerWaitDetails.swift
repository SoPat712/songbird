import Foundation
import Observation
import PlaybackEngine
import Player
import ServerKit

/// While a song is held because the server answered its stream with errors, asks the server which music services it
/// tried and how each answered, and puts that in a few words on the player ("Deezer and YouTube Music are busy").
/// Only servers that announce `playbackAttempts` are asked.
@MainActor
final class ServerWaitDetails {
    private let player: PlayerController
    private let accounts: AccountManager
    private var task: Task<Void, Never>?
    private var watchedSong: String?

    init(player: PlayerController, accounts: AccountManager) {
        self.player = player
        self.accounts = accounts
        watch()
    }

    private func watch() {
        let (waiting, song) = withObservationTracking {
            (player.isWaitingForServer, player.currentTrack?.id)
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
        let wanted = waiting ? song : nil
        guard wanted != watchedSong else { return }
        watchedSong = wanted
        task?.cancel()
        guard let song = wanted, let connection = accounts.currentConnection,
            accounts.currentCapabilities?.supports(.playbackAttempts) == true
        else { return }
        let service = AllstarrService(connection: connection, capabilities: accounts.currentCapabilities)
        task = Task { [weak self] in
            // The held song is tried again every few seconds; each failed try is a new playback with its own
            // attempts, so the line follows the latest.
            while !Task.isCancelled {
                if let request = AllstarrPlaybackRequests.latest(for: song),
                    let attempts = try? await service.playbackAttempts(requestId: request),
                    let summary = ServerWaitSummary.text(attempts)
                {
                    guard !Task.isCancelled, let self, self.watchedSong == song else { return }
                    if self.player.serverWaitDetail != summary { self.player.serverWaitDetail = summary }
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

/// A failed playback's attempts, in a few words for the waiting line.
enum ServerWaitSummary {
    static func text(_ attempts: AllstarrPlaybackAttempts) -> String? {
        guard attempts.failed else { return nil }
        var names: [String] = []
        for attempt in attempts.attempts where !names.contains(attempt.providerName) {
            names.append(attempt.providerName)
        }
        guard !names.isEmpty else { return nil }
        let outcomes = attempts.attempts.map(\.outcome)
        if outcomes.allSatisfy({ $0 == .notFound }) {
            let list = names.formatted(.list(type: .or))
            return String(localized: "Not found on \(list)")
        }
        let list = names.formatted(.list(type: .and))
        let isOne = names.count == 1
        // "Busy" only where a service said so: a file that can't be played or a service that is down isn't.
        if outcomes.allSatisfy({ $0 == .rateLimited || $0 == .paused }) {
            return isOne ? String(localized: "\(list) is busy") : String(localized: "\(list) are busy")
        }
        if outcomes.allSatisfy({ $0 == .unplayable }) {
            return isOne
                ? String(localized: "\(list)'s file won't play")
                : String(localized: "The files from \(list) won't play")
        }
        if outcomes.allSatisfy({ $0 != .notFound && $0 != .unplayable }) {
            return isOne
                ? String(localized: "\(list) isn't available")
                : String(localized: "\(list) aren't available")
        }
        return String(localized: "Tried \(list)")
    }
}
