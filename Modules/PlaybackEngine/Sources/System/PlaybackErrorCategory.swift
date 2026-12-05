import AudioToolbox
import Foundation

/// Separates failures of the audio system from failures of a song's source or decoder.
public enum PlaybackErrorCategory: Sendable, Equatable {
    /// The session, output device or engine needs to be prepared again, retaining the song.
    case audioSystem
    /// The source, file or decoder failed; the song's existing failure policy applies.
    case song
}

/// Marks an error originating in session activation or engine construction, startup or rendering.
public struct AudioSystemError: LocalizedError, Sendable {
    /// The original system error, retained for diagnostics.
    public let underlying: any Error

    /// Records the operation's origin even when its error code also occurs in file decoders.
    public init(_ underlying: any Error) { self.underlying = underlying }

    /// The system's description of the failed operation.
    public var errorDescription: String? { underlying.localizedDescription }
}

/// Classifies without inspecting playback state or relying on localized error descriptions.
public func playbackErrorCategory(for error: any Error) -> PlaybackErrorCategory {
    classifyPlaybackError(error, depth: 0)
}

private func classifyPlaybackError(_ error: any Error, depth: Int) -> PlaybackErrorCategory {
    if error is AudioSystemError { return .audioSystem }
    // Core Audio uses OSStatus for both devices and files; typed decoder failures keep their origin.
    if error is StreamDecoder.Failure || error is ProgressiveDecoder.Failure || error is StreamCache.Failure {
        return .song
    }
    if let failure = error as? AudioEngineFailure {
        switch failure {
        case .allocation, .render, .sourceNotReady, .offlineOnly: return .audioSystem
        case .invalidFormat, .conversion, .emptyAudio: return .song
        }
    }
    let error = error as NSError
    switch error.domain {
    case "AVAudioSessionErrorDomain", "AVAudioEngineErrorDomain":
        return .audioSystem
    case NSOSStatusErrorDomain:
        switch error.code {
        case Int(kAudioUnitErr_NoConnection), Int(kAudioUnitErr_FailedInitialization),
             Int(kAudioUnitErr_Uninitialized), Int(kAudioUnitErr_CannotDoInCurrentContext),
             Int(kAudioUnitErr_RenderTimeout), Int(kAudioComponentErr_InstanceInvalidated),
             0x6D737276, 0x21616374, 0x21636174, 0x21696E74, 0x656E743F, 0x73697269,
             0x21706C61, 0x21726563, 0x21707269, 0x21726573, 0x77686174, 0x21736573, 0x696E6163:
            // Session four-character codes are used because AVAudioSession is unavailable on macOS.
            return .audioSystem
        default: break
        }
    case "AVFoundationErrorDomain":
        switch error.code {
        case -11803, -11804, -11806, -11808, -11814, -11815, -11817, -11818, -11819:
            return .audioSystem
        default: break
        }
    default: break
    }
    if depth < 8, let underlying = error.userInfo[NSUnderlyingErrorKey] as? any Error {
        return classifyPlaybackError(underlying, depth: depth + 1)
    }
    return .song
}
