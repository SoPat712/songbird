import Foundation
import SongbirdModels

/// One line in the phone's log for each thing the engine does that can be heard as a glitch: playing audio that
/// stopped for want of audio, queued audio thrown away and queued again, a prepared next song replaced. They are
/// rare, so the log of the minutes around a report says which of them happened and why
/// (one report was of stuttering audio at the end of a song already on the phone).
enum EngineDiagnostics {
    private static let logger = AppLog("engine")

    static func record(_ event: String, songID: String?, position: TimeInterval, _ detail: String) {
        SourceChanges.note(event, songID: songID)
        logger.notice(
            "song=\(songID ?? "none") event=\(event) position=\(AppLog.fixed(position, 2)) \(detail)"
        )
    }
}
