import SongbirdModels
import Foundation
import ServerKit

typealias PlaybackReporting = MusicPlaybackReporting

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
