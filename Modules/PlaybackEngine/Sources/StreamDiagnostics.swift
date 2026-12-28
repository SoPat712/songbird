import Foundation
import OSLog
import SongbirdModels

extension StreamDiagnostics {
    private static let offsetLogger = AppLog("stream")

    static func recordRoute(songID: String, route: String, reason: String) {
        offsetLogger.notice(
            "song=\(songID) route=\(route) event=route reason=\(reason)"
        )
    }

    static func recordOffsetFallback(songID: String, position: TimeInterval, reason: String) {
        offsetLogger.notice(
            "song=\(songID) route=transcode event=seek-discard position=\(position) reason=\(reason)"
        )
    }

    static func recordStoredSeek(songID: String, position: TimeInterval) {
        offsetLogger.notice("song=\(songID) route=transcode event=seek-stored position=\(position)")
    }
}
