#if DEBUG
import OSLog

/// How long pages waited for their contents, for the playback log to keep (`PlaybackLog`).
enum PageLog {
    private static let logger = Logger(subsystem: "me.joshpatra.songbird", category: "page")

    static func note(_ page: String, id: String, _ event: String, since start: ContinuousClock.Instant? = nil) {
        let waited = start.map { " after " + $0.duration(to: .now).formatted(.units(allowed: [.milliseconds])) } ?? ""
        logger.notice("\(page, privacy: .public) \(id, privacy: .public) \(event + waited, privacy: .public)")
    }
}
#endif
