import AudioToolbox
import Foundation
import PlaybackEngine
import ServerKit

/// Whether a song stopped because the connection dropped, which waiting fixes, or because of the song
/// itself, which skipping does.
enum PlaybackFailureCause: Equatable {
    case connection
    case song

    init(_ error: any Error) {
        self.init(error, depth: 0)
    }

    /// Whether a song's stream found the rest of its file didn't match the first seconds fetched ahead of it.
    static func isHeadMismatch(_ error: any Error) -> Bool {
        ((error as? PlayerStreamFailure)?.underlying ?? error) as? StreamCache.Failure == .headMismatch
    }

    /// Whether the iPhone had no room for the song's audio as it arrived.
    static func isStorageFull(_ error: any Error) -> Bool {
        let error = (error as? PlayerStreamFailure)?.underlying ?? error
        return error as? StreamCache.Failure == .storageFull || error as? ProgressiveDecoder.Failure == .storageFull
    }

    /// Whether a stream failed the way a slow line makes it fail: no bytes in time, or a stall, with no answer from
    /// the server that says otherwise. Such a song is worth asking for again at a smaller quality.
    static func isSlowLine(_ error: any Error) -> Bool {
        let error = (error as? PlayerStreamFailure)?.underlying ?? error
        switch error {
        case let failure as StreamCache.Failure:
            // "refused": the server closed every request at once. It answered, so the line isn't slow; the song is
            // what it can't open (an extension's service failing showed "weak connection" and dropped the quality).
            if case .network(let reason) = failure {
                return reason != "decode" && reason != "refused" && reason != "server" && failure != .headMismatch
                    && failure != .storageFull
            }
            return false
        case let failure as ProgressiveDecoder.Failure:
            switch failure {
            case .network, .timedOut: return true
            default: return false
            }
        case let error as URLError:
            return error.code == .timedOut || error.code == .networkConnectionLost
        default:
            return false
        }
    }

    /// Whether the server said no source can play the song (allstarr's `X-Allstarr-Playback: unplayable`).
    static func isUnplayable(_ error: any Error) -> Bool {
        let error = (error as? PlayerStreamFailure)?.underlying ?? error
        switch error {
        case StreamCache.Failure.unplayable: return true
        case ProgressiveDecoder.Failure.unplayable: return true
        default: return false
        }
    }

    /// Whether the server turned the account down (401): every song will fail the same way, so skipping only empties
    /// the queue, and the listener has to sign in again. A 403 can be one song's (a proxy, a region), so it isn't.
    static func isSignInRefused(_ error: any Error) -> Bool {
        let error = (error as? PlayerStreamFailure)?.underlying ?? error
        switch error {
        case StreamCache.Failure.httpStatus(401): return true
        case ProgressiveDecoder.Failure.httpStatus(401): return true
        case let failure as AllstarrServiceError:
            if case .server(401, _, _) = failure { return true }
            return false
        default: return false
        }
    }

    /// Whether the server answered the song's requests, with an error or by closing them at once: it is reachable,
    /// so a song held for it waits on the server (its source failing), not on the connection.
    static func isServerAnswer(_ error: any Error) -> Bool {
        let error = (error as? PlayerStreamFailure)?.underlying ?? error
        switch error {
        case let failure as StreamCache.Failure:
            switch failure {
            case .network(let reason): return reason == "server" || reason == "refused"
            case .httpStatus: return true
            default: return false
            }
        case let failure as ProgressiveDecoder.Failure:
            if case .httpStatus = failure { return true }
            return false
        case let failure as AllstarrServiceError:
            if case .server = failure { return true }
            return false
        default:
            return false
        }
    }

    private init(_ error: any Error, depth: Int) {
        guard depth < 8 else {
            self = .song
            return
        }
        let error = (error as? PlayerStreamFailure)?.underlying ?? error
        switch error {
        case DownloadPlaybackError.noConnection:
            self = .connection
        case let failure as StreamCache.Failure:
            switch failure {
            case .network(let reason): self = reason == "decode" || failure == .storageFull ? .song : .connection
            case .httpStatus(let status): self = Self.isTemporary(status) ? .connection : .song
            case .noLength, .cancelled, .unplayable: self = .song
            }
        case let failure as ProgressiveDecoder.Failure:
            switch failure {
            case .network, .timedOut: self = .connection
            case .httpStatus(let status): self = Self.isTemporary(status) ? .connection : .song
            default: self = .song
            }
        case let error as URLError:
            self = Self.connectionErrors.contains(error.code) ? .connection : .song
        case let failure as AllstarrServiceError:
            switch failure {
            case .server(let status, _, _): self = Self.isTemporary(status) ? .connection : .song
            case .unavailable: self = .connection
            default: self = .song
            }
        default:
            if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? any Error {
                self = Self(underlying, depth: depth + 1)
            } else {
                self = .song
            }
        }
    }

    /// A failed server request can work again after the server recovers.
    private static func isTemporary(_ status: Int) -> Bool {
        [408, 429, 500, 502, 503, 504].contains(status)
    }

    /// A decoder failure that a fresh stream can fix, excluding unsupported formats.
    static func isDecodeFailure(_ error: any Error) -> Bool {
        let error = (error as? PlayerStreamFailure)?.underlying ?? error
        switch error {
        case StreamCache.Failure.network("decode"):
            return true
        case let failure as StreamDecoder.Failure:
            switch failure {
            case .open(let status), .property(let status), .read(let status), .seek(let status):
                return !unsupportedFormats.contains(status)
            }
        case let failure as ProgressiveDecoder.Failure:
            switch failure {
            case .decode: return true
            case .open(let status), .property(let status), .parse(let status):
                return !unsupportedFormats.contains(status)
            default: return false
            }
        default:
            return false
        }
    }

    private static let unsupportedFormats: Set<OSStatus> = [
        kAudioFileUnsupportedFileTypeError, kAudioFileUnsupportedDataFormatError,
        kAudioFormatUnsupportedDataFormatError,
    ]

    private static let connectionErrors: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
        .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .callIsActive, .resourceUnavailable,
    ]
}
