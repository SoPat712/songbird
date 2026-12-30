#if DEBUG
import SongbirdModels

/// How long pages waited for their contents, for the playback log to keep (`PlaybackLog`).
enum PageLog {
    private static let logger = AppLog("page")

    static func note(_ page: String, id: String, _ event: String, since start: ContinuousClock.Instant? = nil) {
        let waited = start.map { " after " + $0.duration(to: .now).formatted(.units(allowed: [.milliseconds])) } ?? ""
        logger.notice("\(page) \(id) \(event + waited)")
    }
}
#endif
