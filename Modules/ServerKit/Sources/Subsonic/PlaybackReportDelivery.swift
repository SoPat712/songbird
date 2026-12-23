import Foundation
import SubsonicAPI

/// One playback report, as a queue keeps it.
public enum PlaybackReportEvent: Equatable, Sendable {
    /// The song began; the server shows it as playing now.
    case started(positionSeconds: TimeInterval, isPaused: Bool)
    /// Where the song is.
    case progress(positionSeconds: TimeInterval, isPaused: Bool)
    /// The song ended or was left; it counts as a play once enough of it was heard.
    case stopped(positionSeconds: TimeInterval)
    /// A play heard without the server: for how long, and when it began.
    case heardEarlier(positionSeconds: TimeInterval, startedAt: Date)
}

/// What became of a playback report.
public enum PlaybackReportDelivery: Equatable, Sendable {
    /// The server has it, or it had nothing to tell the server.
    case sent
    /// The server answered that it won't take it, as for a song it no longer has. Sending it again changes nothing.
    case refused
    /// It didn't reach the server, or the server refuses the account's sign-in. Keep it and send it again.
    case notSent
    /// The connection dropped or timed out after the report went out, so the server may have it. Subsonic has no way
    /// to ask, and sending it again could count the play twice.
    case uncertain

    init(failure: any Error) {
        if ServerError.refusesSignIn(failure) {
            self = .notSent
            return
        }
        switch failure {
        case SwiftSonicError.network(let error)
        where [.timedOut, .networkConnectionLost, .cancelled].contains(error.code):
            self = .uncertain
        case SwiftSonicError.network:
            self = .notSent
        case SwiftSonicError.httpError(504, _, _), is CancellationError:
            self = .uncertain
        default:
            self = KeptLibraryWrites.isUnreachable(failure) ? .notSent : .refused
        }
    }
}
