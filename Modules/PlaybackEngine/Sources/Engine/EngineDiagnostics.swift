import Foundation
import OSLog

/// One line in the phone's log for each thing the engine does that can be heard as a glitch: playing audio that
/// stopped for want of audio, queued audio thrown away and queued again, a prepared next song replaced. They are
/// rare, so the log of the minutes around a report says which of them happened and why
/// (one report was of stuttering audio at the end of a song already on the phone).
enum EngineDiagnostics {
    private static let logger = Logger(subsystem: "me.joshpatra.songbird", category: "engine")

    static func record(_ event: String, songID: String?, position: TimeInterval, _ detail: String) {
        logger.notice(
            "song=\(songID ?? "none", privacy: .public) event=\(event, privacy: .public) position=\(position, format: .fixed(precision: 2)) \(detail, privacy: .public)"
        )
    }
}
