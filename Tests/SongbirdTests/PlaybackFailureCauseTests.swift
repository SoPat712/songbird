import AudioToolbox
import Foundation
import PlaybackEngine
import ServerKit
import Testing

@testable import Player

struct PlaybackFailureCauseTests {
    /// A slow line fails a stream by time, never by an answer: only those failures ask for the song again smaller.
    @Test func onlyTimeoutsAndStallsLookLikeASlowLine() {
        #expect(PlaybackFailureCause.isSlowLine(StreamCache.Failure.network("stall")))
        #expect(PlaybackFailureCause.isSlowLine(ProgressiveDecoder.Failure.network("The audio stream stalled")))
        #expect(PlaybackFailureCause.isSlowLine(ProgressiveDecoder.Failure.timedOut))
        #expect(PlaybackFailureCause.isSlowLine(URLError(.timedOut)))
        #expect(PlaybackFailureCause.isSlowLine(PlayerStreamFailure(sessionId: "s", underlying: URLError(.timedOut))))

        #expect(!PlaybackFailureCause.isSlowLine(StreamCache.Failure.network("decode")))
        // The server closed every request at once: it answered, so the song can't be had, not a slow line.
        #expect(!PlaybackFailureCause.isSlowLine(StreamCache.Failure.network("refused")))
        #expect(!PlaybackFailureCause.isSlowLine(StreamCache.Failure.httpStatus(500)))
        #expect(!PlaybackFailureCause.isSlowLine(ProgressiveDecoder.Failure.httpStatus(503)))
        #expect(!PlaybackFailureCause.isSlowLine(URLError(.notConnectedToInternet)))
        #expect(!PlaybackFailureCause.isSlowLine(AllstarrServiceError.unavailable))
    }

    /// A song whose server answered with errors waits on the server, not the connection, and the label says so.
    /// It is still held and tried again, since the source can come back.
    @Test func aServerAnswerIsNotAWaitForTheConnection() {
        #expect(PlaybackFailureCause.isServerAnswer(StreamCache.Failure.network("server")))
        #expect(PlaybackFailureCause.isServerAnswer(StreamCache.Failure.network("refused")))
        #expect(PlaybackFailureCause.isServerAnswer(ProgressiveDecoder.Failure.httpStatus(503)))
        #expect(
            PlaybackFailureCause.isServerAnswer(
                PlayerStreamFailure(sessionId: "s", underlying: StreamCache.Failure.httpStatus(502))
            ))
        #expect(!PlaybackFailureCause.isServerAnswer(StreamCache.Failure.network("stall")))
        #expect(!PlaybackFailureCause.isServerAnswer(ProgressiveDecoder.Failure.timedOut))
        #expect(!PlaybackFailureCause.isServerAnswer(URLError(.notConnectedToInternet)))
        #expect(PlaybackFailureCause(StreamCache.Failure.network("server")) == .connection)
        #expect(!PlaybackFailureCause.isSlowLine(StreamCache.Failure.network("server")))
    }

    /// The rest of a song that doesn't match the first seconds fetched ahead says nothing about the line: the song
    /// loads again without them instead of every song being asked smaller.
    @Test func aHeadThatDoesNotMatchTheRestIsNotASlowLine() {
        #expect(!PlaybackFailureCause.isSlowLine(StreamCache.Failure.headMismatch))
        #expect(PlaybackFailureCause.isHeadMismatch(StreamCache.Failure.headMismatch))
        #expect(
            PlaybackFailureCause.isHeadMismatch(
                PlayerStreamFailure(sessionId: "s", underlying: StreamCache.Failure.headMismatch)))
        #expect(!PlaybackFailureCause.isHeadMismatch(StreamCache.Failure.network("stall")))
    }

    @Test func theWeakLineQualityIsSmallAndNotOfferedInSettings() {
        #expect(StreamingQuality.smallest.bitrate == 64_000)
        #expect(StreamingQuality.allCases == [.original, .high, .normal, .low])
    }

    @Test func aSlowLineIsAskedFor128AndAWeakOneFor64() {
        let chosen = StreamingQualitySettings(onWiFi: .original, onCellular: .high)
        #expect(PlayerStreamResolver.settings(chosen, saver: nil, line: nil) == chosen)
        let slow = PlayerStreamResolver.settings(chosen, saver: nil, line: .slow)
        #expect(slow.onWiFi == .low)
        #expect(slow.onCellular == .low)
        #expect(!slow.preferOriginalOnWiFi)
        let weak = PlayerStreamResolver.settings(chosen, saver: nil, line: .weak)
        #expect(weak.onWiFi == .smallest)
        #expect(weak.onCellular == .smallest)
        #expect(WeakLine.slow < WeakLine.weak)
    }

    @Test func aSlowLineNeverRaisesWhatTheListenerOrLowDataModeChose() {
        let chosen = StreamingQualitySettings(onWiFi: .normal, onCellular: .low)
        let saving = PlayerStreamResolver.settings(chosen, saver: .low, line: nil)
        #expect(saving.onWiFi == .low)
        #expect(saving.onCellular == .low)
        // Already at 128: a slow line changes nothing, so the player goes on to the weak line's 64.
        #expect(PlayerStreamResolver.settings(chosen, saver: .low, line: .slow) == saving)
        #expect(PlayerStreamResolver.settings(chosen, saver: .low, line: .weak).onCellular == .smallest)
    }

    @Test(arguments: [408, 429, 500, 502, 503, 504])
    func temporaryServerStatusesHoldTheSong(status: Int) {
        #expect(PlaybackFailureCause(StreamCache.Failure.httpStatus(status)) == .connection)
        #expect(PlaybackFailureCause(ProgressiveDecoder.Failure.httpStatus(status)) == .connection)
        let resolverError = PlayerStreamFailure(
            sessionId: "session", underlying: AllstarrServiceError.server(statusCode: status, code: nil, message: nil)
        )
        #expect(PlaybackFailureCause(resolverError) == .connection)
    }

    @Test(arguments: [401, 403, 404, 410, 415])
    func definiteSongStatusesSkip(status: Int) {
        #expect(PlaybackFailureCause(StreamCache.Failure.httpStatus(status)) == .song)
        #expect(PlaybackFailureCause(ProgressiveDecoder.Failure.httpStatus(status)) == .song)
        #expect(PlaybackFailureCause(AllstarrServiceError.server(statusCode: status, code: nil, message: nil)) == .song)
    }

    @Test func resolvingAndEarlyNetworkEndingsUseTheConnectionPolicy() {
        #expect(PlaybackFailureCause(AllstarrServiceError.unavailable) == .connection)
        #expect(PlaybackFailureCause(AllstarrServiceError.notFound) == .song)
        #expect(PlaybackFailureCause(ProgressiveDecoder.Failure.network("The audio stream ended early")) == .connection)
        let wrapped = NSError(
            domain: "StreamResolution", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(.timedOut)])
        #expect(PlaybackFailureCause(PlayerStreamFailure(sessionId: "session", underlying: wrapped)) == .connection)
        #expect(PlaybackFailureCause(StreamCache.Failure.noLength) == .song)
        #expect(PlaybackFailureCause(StreamCache.Failure.cancelled) == .song)
    }

    @Test func onlyDecodingFailuresQualifyForAFreshStream() {
        #expect(PlaybackFailureCause.isDecodeFailure(StreamCache.Failure.network("decode")))
        #expect(PlaybackFailureCause.isDecodeFailure(StreamDecoder.Failure.read(-1)))
        #expect(PlaybackFailureCause.isDecodeFailure(ProgressiveDecoder.Failure.decode("Corrupt audio")))
        #expect(!PlaybackFailureCause.isDecodeFailure(StreamDecoder.Failure.open(kAudioFileUnsupportedFileTypeError)))
        #expect(
            !PlaybackFailureCause.isDecodeFailure(
                ProgressiveDecoder.Failure.property(kAudioFormatUnsupportedDataFormatError)))
        #expect(!PlaybackFailureCause.isDecodeFailure(StreamCache.Failure.httpStatus(404)))
        #expect(!PlaybackFailureCause.isDecodeFailure(StreamCache.Failure.noLength))
        #expect(!PlaybackFailureCause.isDecodeFailure(URLError(.timedOut)))
    }

    @Test func aLostConnectionWaitsAndASongProblemSkips() {
        #expect(PlaybackFailureCause(URLError(.notConnectedToInternet)) == .connection)
        #expect(PlaybackFailureCause(URLError(.networkConnectionLost)) == .connection)
        #expect(PlaybackFailureCause(DownloadPlaybackError.noConnection) == .connection)
        #expect(PlaybackFailureCause(StreamCache.Failure.network("stall")) == .connection)
        #expect(PlaybackFailureCause(StreamCache.Failure.httpStatus(503)) == .connection)
        #expect(PlaybackFailureCause(ProgressiveDecoder.Failure.timedOut) == .connection)
        #expect(
            PlaybackFailureCause(PlayerStreamFailure(sessionId: "s", underlying: URLError(.timedOut))) == .connection)

        #expect(PlaybackFailureCause(DownloadPlaybackError.unavailableOffline) == .song)
        #expect(PlaybackFailureCause(StreamCache.Failure.httpStatus(404)) == .song)
        // allstarr's lasting 503 ("no source can play this") skips at once; a bare 503 still waits.
        #expect(PlaybackFailureCause(StreamCache.Failure.unplayable) == .song)
        #expect(PlaybackFailureCause(ProgressiveDecoder.Failure.unplayable) == .song)
        #expect(PlaybackFailureCause(StreamCache.Failure.network("decode")) == .song)
        #expect(PlaybackFailureCause(StreamDecoder.Failure.read(-1)) == .song)
        #expect(PlaybackFailureCause(URLError(.badServerResponse)) == .song)
    }
}
