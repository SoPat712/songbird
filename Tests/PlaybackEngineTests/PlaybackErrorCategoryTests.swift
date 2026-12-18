import AudioToolbox
import Foundation
import Testing

@testable import PlaybackEngine

struct PlaybackErrorCategoryTests {
    @Test func sessionAndOutputErrorsAreRecoverable() {
        let errors: [any Error] = [
            NSError(domain: "AVAudioSessionErrorDomain", code: 0x2169_6E74),
            NSError(domain: NSOSStatusErrorDomain, code: 0x2170_7269),
            NSError(domain: NSOSStatusErrorDomain, code: 0x7369_7269),
            NSError(domain: NSOSStatusErrorDomain, code: 0x2170_6C61),
            NSError(domain: NSOSStatusErrorDomain, code: 0x696E_6163),
            NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_Uninitialized)),
            NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_CannotDoInCurrentContext)),
            NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_RenderTimeout)),
            NSError(domain: "AVAudioEngineErrorDomain", code: 1),
            NSError(domain: "AVFoundationErrorDomain", code: -11803),
            NSError(domain: "AVFoundationErrorDomain", code: -11819),
            AudioEngineFailure.render,
            AudioEngineFailure.sourceNotReady,
            AudioSystemError(NSError(domain: NSOSStatusErrorDomain, code: -50)),
            AudioSystemError(AudioEngineFailure.invalidFormat),
        ]
        for error in errors { #expect(playbackErrorCategory(for: error) == .audioSystem) }
    }

    @Test func streamFileAndDecoderErrorsRemainSongFailures() {
        let errors: [any Error] = [
            StreamDecoder.Failure.read(kAudioUnitErr_Uninitialized),
            StreamDecoder.Failure.open(-50),
            ProgressiveDecoder.Failure.decode("Invalid audio"),
            ProgressiveDecoder.Failure.httpStatus(404),
            StreamCache.Failure.httpStatus(503),
            URLError(.networkConnectionLost),
            CocoaError(.fileReadNoSuchFile),
            NSError(domain: "AVFoundationErrorDomain", code: -11821),
            NSError(domain: NSOSStatusErrorDomain, code: -50),
            AudioEngineFailure.invalidFormat,
            AudioEngineFailure.conversion("Invalid audio"),
            AudioEngineFailure.emptyAudio,
        ]
        for error in errors { #expect(playbackErrorCategory(for: error) == .song) }
    }

    @Test func anUnderlyingSessionErrorKeepsItsCategory() {
        let underlying = NSError(domain: NSOSStatusErrorDomain, code: 0x2169_6E74)
        let wrapper = NSError(domain: "Playback", code: 1, userInfo: [NSUnderlyingErrorKey: underlying])
        #expect(playbackErrorCategory(for: wrapper) == .audioSystem)
    }
}
