import Foundation
import OSLog

extension StreamDiagnostics {
    private static let offsetLogger = Logger(subsystem: "me.joshpatra.songbird", category: "stream")

    static func recordRoute(songID: String, route: String, reason: String) {
        offsetLogger.notice(
            "song=\(songID, privacy: .public) route=\(route, privacy: .public) event=route reason=\(reason, privacy: .public)"
        )
    }

    static func recordOffsetFallback(songID: String, position: TimeInterval, reason: String) {
        offsetLogger.notice(
            "song=\(songID, privacy: .public) route=transcode event=seek-discard position=\(position) reason=\(reason, privacy: .public)"
        )
    }

    static func recordStoredSeek(songID: String, position: TimeInterval) {
        offsetLogger.notice("song=\(songID, privacy: .public) route=transcode event=seek-stored position=\(position)")
    }
}
