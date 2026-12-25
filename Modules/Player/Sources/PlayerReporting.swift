import Foundation
import ServerKit
import SongbirdModels

typealias PlaybackReporting = MusicPlaybackReporting

#if DEBUG
/// Muted test runs (`-SongbirdDebugSilent`) leave nothing in the listener's history and statistics, where their short
/// plays of the same few songs looked like listening. `-SongbirdDebugReportPlays` reports them all the same, to check
/// the reporting itself.
struct UnreportedPlays: PlaybackReporting {
    static let isOn: Bool = {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-SongbirdDebugSilent") && !arguments.contains("-SongbirdDebugReportPlays")
    }()

    func started(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, isPaused: Bool,
        method: MusicPlaybackMethod
    ) async {}

    func progress(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, isPaused: Bool,
        method: MusicPlaybackMethod
    ) async {}

    func stopped(track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval) async {}
}
#endif

enum PlayerReportEvent: Sendable {
    case started(position: TimeInterval, paused: Bool)
    case progress(position: TimeInterval, paused: Bool)
    case stopped(position: TimeInterval)
}

@MainActor
final class PlayerReportSession {
    let resolution: PlayerStreamSession
    let reporter: any PlaybackReporting
    var pending: [PlayerReportEvent] = []
    var position: TimeInterval

    init(resolution: PlayerStreamSession, reporter: any PlaybackReporting, position: TimeInterval) {
        self.resolution = resolution
        self.reporter = reporter
        self.position = position
    }
}
