import Foundation
import MediaPlayer
import SongbirdModels
import Testing

@testable import PlaybackEngine

struct NowPlayingInfoTests {
    /// A restart from the car left its progress bar where it was: the system is told again once its clock is a
    /// second off the song's.
    @Test func theSystemIsToldAgainOnceItsClockIsASecondOff() {
        #expect(!NowPlayingCenter.drifts(elapsed: 120, rate: 1, since: 2, position: 122.4))
        #expect(NowPlayingCenter.drifts(elapsed: 120, rate: 1, since: 2, position: 0.3))
        #expect(!NowPlayingCenter.drifts(elapsed: 40, rate: 0, since: 30, position: 40))
        #expect(NowPlayingCenter.drifts(elapsed: 40, rate: 0, since: 30, position: 70))
    }

    private let track = PlayableTrack(
        id: "track-1", title: "Song", artist: "Artist", album: "Album", duration: 240
    )

    @Test func playingTrackIncludesMetadataAndTiming() {
        let info = NowPlayingCenter.makeInfo(
            track: track, status: .playing, position: 42, duration: 240,
            queueIndex: 2, queueCount: 8
        )

        #expect(info[MPMediaItemPropertyTitle] as? String == "Song")
        #expect(info[MPMediaItemPropertyArtist] as? String == "Artist")
        #expect(info[MPMediaItemPropertyAlbumTitle] as? String == "Album")
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 240)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 42)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
        #expect(info[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1)
        #expect(info[MPNowPlayingInfoPropertyMediaType] as? UInt == MPNowPlayingInfoMediaType.audio.rawValue)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int == 2)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int == 8)
    }

    @Test(arguments: [PlaybackStatus.paused, .buffering, .loading, .idle, .failed("Unavailable")])
    func inactivePlaybackHasZeroRate(_ status: PlaybackStatus) {
        let info = NowPlayingCenter.makeInfo(
            track: track, status: status, position: 42, duration: 240,
            queueIndex: nil, queueCount: nil
        )

        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
        #expect(info[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1)
        #expect(info[MPMediaItemPropertyTitle] as? String == "Song")
        #expect(info[MPMediaItemPropertyArtist] as? String == "Artist")
        #expect(info[MPMediaItemPropertyPlaybackDuration] as? Double == 240)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 42)
    }

    @Test func unknownDurationAndQueueFieldsAreOmitted() {
        let info = NowPlayingCenter.makeInfo(
            track: track, status: .playing, position: 42, duration: nil,
            queueIndex: nil, queueCount: nil
        )

        #expect(info[MPMediaItemPropertyPlaybackDuration] == nil)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueIndex] == nil)
        #expect(info[MPNowPlayingInfoPropertyPlaybackQueueCount] == nil)
    }

    @Test func queueFieldsAreIndependentlyOptional() {
        let indexOnly = NowPlayingCenter.makeInfo(
            track: track, status: .paused, position: 0, duration: nil,
            queueIndex: 0, queueCount: nil
        )
        let countOnly = NowPlayingCenter.makeInfo(
            track: track, status: .paused, position: 0, duration: nil,
            queueIndex: nil, queueCount: 8
        )

        #expect(indexOnly[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int == 0)
        #expect(indexOnly[MPNowPlayingInfoPropertyPlaybackQueueCount] == nil)
        #expect(countOnly[MPNowPlayingInfoPropertyPlaybackQueueIndex] == nil)
        #expect(countOnly[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int == 8)
    }

    @Test func missingTrackHasNoMetadata() {
        let info = NowPlayingCenter.makeInfo(
            track: nil, status: .idle, position: 0, duration: nil,
            queueIndex: nil, queueCount: nil
        )

        #expect(info.isEmpty)
    }

    @Test @MainActor func missingRemoteActionsReportFailure() {
        let binder = RemoteCommandBinder(handlers: RemoteCommandHandlers())
        defer { binder.unbind() }

        for command in [RemotePlaybackCommand.play, .pause, .toggle, .next, .previous, .seek(to: 42)] {
            #expect(binder.handle(command) == .commandFailed)
        }
    }

    @Test(.patientLimit) @MainActor func supportedRemoteSeekIsForwarded() async {
        let (positions, continuation) = AsyncStream<TimeInterval>.makeStream()
        let binder = RemoteCommandBinder(
            handlers: RemoteCommandHandlers(seek: { position in
                #expect(Thread.isMainThread)
                continuation.yield(position)
            }))
        defer {
            binder.unbind()
            continuation.finish()
        }

        #expect(binder.handle(.play) == .commandFailed)
        #expect(binder.handle(.seek(to: 42)) == .success)
        var iterator = positions.makeAsyncIterator()
        let received = await iterator.next()
        #expect(received == 42)
    }

    @Test(.patientLimit) @MainActor func transportHandlersWorkBeforeLoadingAnyAudio() async {
        let (commands, continuation) = AsyncStream<String>.makeStream()
        let binder = RemoteCommandBinder(
            handlers: RemoteCommandHandlers(
                play: { _ = continuation.yield("play") },
                pause: { _ = continuation.yield("pause") },
                toggle: { _ = continuation.yield("toggle") },
                next: { _ = continuation.yield("next") },
                previous: { _ = continuation.yield("previous") },
                seek: { _ = continuation.yield("seek:\($0)") }
            ))
        defer {
            binder.unbind()
            continuation.finish()
        }
        let expected = ["play", "pause", "toggle", "next", "previous", "seek:42.0"]
        var iterator = commands.makeAsyncIterator()
        for (index, command) in [RemotePlaybackCommand.play, .pause, .toggle, .next, .previous, .seek(to: 42)]
            .enumerated()
        {
            #expect(binder.handle(command) == .success)
            let received = await iterator.next()
            #expect(received == expected[index])
        }
    }
}
