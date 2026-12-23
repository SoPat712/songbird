import Foundation
import ServerKit
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerPlaybackRetryTests {
    private let songs = [
        PlayableTrack(id: "first", title: "First", artist: "Artist", duration: 180, container: "flac"),
        PlayableTrack(id: "next", title: "Next", artist: "Artist", duration: 180, container: "flac"),
        PlayableTrack(id: "later", title: "Later", artist: "Artist", duration: 180, container: "flac"),
    ]

    @Test func aGatewayFailureRetriesTheSamePositionUntilTheStreamRecovers() async throws {
        let clock = PlayerTestRetryClock()
        let streams = PlayerRetrySources()
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: streams.factory(for: songs),
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        let position = fixture.audio.position
        let entry = try #require(fixture.controller.queue.current?.id)
        streams.failure = StreamCache.Failure.httpStatus(502)
        fixture.audio.onError?(songs[0], StreamCache.Failure.httpStatus(502))

        let delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(20)]
        for (index, delay) in delays.enumerated() {
            try await playerEventually { clock.pendingDelays == [delay] }
            #expect(fixture.controller.queue.current?.id == entry)
            #expect(fixture.controller.position == position)
            #expect(fixture.controller.status == .buffering)
            #expect(fixture.controller.isPlaying)
            #expect(fixture.controller.lastError == nil)
            #expect(fixture.controller.playbackFailure == nil)
            if index == delays.count - 1 { streams.failure = nil }
            clock.advance(by: delay)
            try await playerEventually {
                try? await fixture.audio.prepareForRendering()
                return streams.starts.count == index + 2
            }
        }

        _ = try fixture.audio.render(frames: 4_410)
        try await playerEventually { !fixture.controller.isWaitingForConnection }
        #expect(fixture.controller.queue.current?.id == entry)
        #expect(fixture.audio.position >= position)
        #expect(streams.starts.dropFirst().allSatisfy { $0 == position })
        #expect(fixture.controller.playbackFailure == nil)
    }

    @Test func gatewayFailuresSkipOnlyAfterTwoMinutesOnline() async throws {
        let clock = PlayerTestRetryClock()
        let streams = PlayerRetrySources(failure: StreamCache.Failure.httpStatus(502))
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: streams.factory(for: songs),
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        let entry = try #require(fixture.controller.queue.current?.id)
        let delays: [Duration] = [1, 2, 4, 8, 15, 20, 20, 20, 20].map { .seconds($0) }
        for (index, delay) in delays.enumerated() {
            try await playerEventually { clock.pendingDelays == [delay] }
            #expect(fixture.controller.queue.current?.id == entry)
            #expect(fixture.controller.playbackFailure == nil)
            clock.advance(by: delay)
            try await playerEventually {
                try? await fixture.audio.prepareForRendering()
                return streams.starts.count == index + 2 && fixture.controller.isWaitingForConnection
            }
        }
        try await playerEventually { clock.pendingDelays == [.seconds(10)] }
        clock.advance(by: .seconds(9))
        #expect(fixture.controller.queue.current?.id == entry)
        #expect(fixture.controller.playbackFailure == nil)
        clock.advance(by: .seconds(1))
        try await playerEventually { fixture.controller.queue.current?.track == songs[1] }
        try await fixture.audio.prepareForRendering()
        #expect(streams.starts.count == 10)
        #expect(fixture.controller.playbackFailure?.message == "Couldn't play First. Skipped to the next song.")
        // Said by the notice pill, which shows over a search field and Now Playing, where an alert can't.
        #expect(fixture.controller.playbackFailure?.skipped == true)
        #expect(fixture.controller.playbackNotice?.kind == .skipped(title: "First"))
        #expect(!fixture.controller.isWaitingForConnection)
    }

    @Test func aServerFailureWhileResolvingIsRetried() async throws {
        let clock = PlayerTestRetryClock()
        let resolver = PlayerRetryResolver(
            failure: AllstarrServiceError.server(statusCode: 500, code: nil, message: nil))
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sourceResolver: resolver,
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        try await playerEventually { clock.pendingDelays == [.seconds(1)] }
        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(fixture.controller.status == .buffering)
        #expect(fixture.controller.playbackFailure == nil)

        resolver.failure = nil
        clock.advance(by: .seconds(1))
        try await playerEventually {
            try? await fixture.audio.prepareForRendering()
            return resolver.requests.filter { $0 == "first" }.count == 2
        }
        _ = try fixture.audio.render(frames: 4_410)
        try await playerEventually { !fixture.controller.isWaitingForConnection }
        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(fixture.controller.playbackFailure == nil)
    }

    @Test func resolvingCannotExtendTheOnlineDeadline() async throws {
        let clock = PlayerTestRetryClock()
        let resolver = PlayerRetryResolver(failure: URLError(.timedOut))
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sourceResolver: resolver,
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        try await playerEventually { clock.pendingDelays == [.seconds(1)] }
        resolver.failure = nil
        resolver.suspends = true
        clock.advance(by: .seconds(1))
        try await playerEventually { resolver.isSuspended && clock.pendingDelays == [.seconds(119)] }
        clock.advance(by: .seconds(119))
        try await playerEventually { fixture.controller.queue.current?.track == songs[1] }
        #expect(fixture.controller.playbackFailure?.message == "Couldn't play First. Skipped to the next song.")
    }

    @Test(arguments: [false, true])
    func aMissingSongSkipsImmediately(duringResolution: Bool) async throws {
        let clock = PlayerTestRetryClock()
        let streams = PlayerRetrySources(failure: StreamCache.Failure.httpStatus(404))
        let resolver = PlayerRetryResolver(failure: AllstarrServiceError.notFound)
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: duringResolution ? nil : streams.factory(for: songs),
            sourceResolver: duringResolution ? resolver : nil,
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current?.track == songs[1])
        #expect(fixture.controller.playbackFailure?.message == "Couldn't play First. Skipped to the next song.")
        #expect(!fixture.controller.isWaitingForConnection)
        #expect(clock.pendingDelays.isEmpty)
    }

    @Test func aDecodeFailureAfterPlayingGetsOneFreshRetryAtTheSamePosition() async throws {
        let streams = PlayerRetrySources()
        let fixture = try PlayerRegressionFixture(tracks: songs, sources: streams.factory(for: songs))
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        let position = fixture.audio.position
        streams.failure = ProgressiveDecoder.Failure.decode("Corrupt audio")
        fixture.audio.onError?(songs[0], ProgressiveDecoder.Failure.decode("Corrupt audio"))
        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(fixture.controller.status == .buffering)
        #expect(fixture.controller.playbackFailure == nil)
        try await playerEventually {
            try? await fixture.audio.prepareForRendering()
            return fixture.controller.queue.current?.track == songs[1]
        }
        #expect(streams.starts == [0, position])
        #expect(fixture.controller.playbackFailure?.message == "Couldn't play First. Skipped to the next song.")
    }

    @Test func aSongLoadedAgainPartwayIsStillTheSamePlay() async throws {
        let streams = PlayerRetrySources()
        let fixture = try PlayerRegressionFixture(tracks: songs, sources: streams.factory(for: songs))
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        // Far enough in that the retry is a reload partway, not a fresh start.
        _ = try fixture.audio.render(frames: 44_100 * 3)
        fixture.audio.onError?(songs[0], ProgressiveDecoder.Failure.decode("Corrupt audio"))
        try await playerEventually {
            try? await fixture.audio.prepareForRendering()
            return streams.starts.count == 2
        }
        // The reload is reported as progress in the same play: no stop (the server would read a skip at that
        // position for a song that plays on) and no second start.
        try await playerEventually { await fixture.reporter.events.contains { $0.kind == .progress } }
        await fixture.controller.flushReporting()
        let events = await fixture.reporter.events.filter { $0.trackId == songs[0].id }
        #expect(events.filter { $0.kind == .started }.count == 1)
        #expect(!events.contains { $0.kind == .stopped })
        #expect(events.last?.kind == .progress)
        #expect((events.last?.position ?? 0) > 1)
        #expect(Set(events.map(\.sessionId)).count == 1)
    }

    @Test func aDamagedStretchIsSkippedWithinTheSamePlay() async throws {
        let fixture = try PlayerRegressionFixture(
            tracks: songs,
            sources: playerTestSources([
                "first": .init(seconds: 180, unreadable: 2..<11), "next": .init(seconds: 180),
            ]))
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100 * 3)

        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(abs(fixture.audio.position - 12) < 0.1)
        #expect(fixture.controller.playbackNotice?.kind == .skippedDamagedPart)
        #expect(fixture.controller.playbackFailure == nil)
        await fixture.controller.flushReporting()
        let events = await fixture.reporter.events
        #expect(events.filter { $0.kind == .started }.count == 1)
        #expect(!events.contains { $0.kind == .stopped })
    }

    @Test func aFileThatEndsEarlyReportsWhereItEnded() async throws {
        let fixture = try PlayerRegressionFixture(
            tracks: songs,
            sources: playerTestSources(["first": .init(seconds: 180, endsAt: 21), "next": .init(seconds: 180)]))
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        for _ in 0..<22 {
            _ = try fixture.audio.render(frames: 44_100)
            try await fixture.audio.prepareForRendering()
        }

        #expect(fixture.controller.queue.current?.track == songs[1])
        await fixture.controller.flushReporting()
        let stop = await fixture.reporter.events.first { $0.kind == .stopped }
        #expect(stop?.trackId == "first")
        #expect(abs((stop?.position ?? 0) - 21) < 0.5)
    }

    @Test func aSongPlayedAgainFromItsStartIsANewPlay() async throws {
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await playerEventually { await fixture.reporter.events.contains { $0.kind == .started } }
        fixture.controller.play(songs)
        try await playerEventually { await fixture.reporter.events.filter { $0.kind == .started }.count == 2 }
        let starts = await fixture.reporter.events.filter { $0.kind == .started }
        #expect(Set(starts.map(\.sessionId)).count == 2)
    }

    @Test func aDecodeFailureBeforePlayingSkipsWithoutRetrying() async throws {
        let streams = PlayerRetrySources(failure: ProgressiveDecoder.Failure.decode("Corrupt audio"))
        let fixture = try PlayerRegressionFixture(tracks: songs, sources: streams.factory(for: songs))
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        #expect(streams.starts == [0])
        #expect(fixture.controller.queue.current?.track == songs[1])
        #expect(fixture.controller.playbackFailure?.message == "Couldn't play First. Skipped to the next song.")
    }

    @Test func pausingAFreshDecodeRetryKeepsTheSongPaused() async throws {
        let streams = PlayerRetrySources()
        let fixture = try PlayerRegressionFixture(tracks: songs, sources: streams.factory(for: songs))
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        let position = fixture.audio.position
        fixture.audio.onError?(songs[0], StreamDecoder.Failure.read(-1))
        fixture.controller.pause()
        await Task.yield()
        try await fixture.audio.prepareForRendering()
        #expect(streams.starts == [0])
        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(fixture.controller.position == position)
        #expect(fixture.controller.status == .paused)
        #expect(fixture.controller.playbackFailure == nil)
    }

    /// A song the server answers an error for is held like a lost connection, until Songbird's own server check
    /// passes: then it is tried once more, and when that fails too it is the song, which is skipped at once
    /// instead of sitting on "Waiting for connection" for two minutes.
    @Test func aSongThatFailsWhileTheServerAnswersIsSkipped() async throws {
        let clock = PlayerTestRetryClock()
        let streams = PlayerRetrySources(failure: StreamCache.Failure.httpStatus(500))
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: streams.factory(for: songs),
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        try await playerEventually { clock.pendingDelays == [.seconds(1)] && fixture.controller.isWaitingForConnection }
        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(fixture.controller.playbackFailure == nil)

        fixture.controller.serverAnsweredWhileWaiting()
        try await playerEventually {
            try? await fixture.audio.prepareForRendering()
            return fixture.controller.queue.current?.track == songs[1]
        }
        #expect(streams.starts.count == 2)
        #expect(fixture.controller.playbackFailure?.message == "Couldn't play First. Skipped to the next song.")
        #expect(!fixture.controller.isWaitingForConnection)
    }

    @Test func threeExhaustedConnectionHoldsDoNotTriggerTheSongFailureStop() async throws {
        let clock = PlayerTestRetryClock()
        let healthy = PlayableTrack(id: "healthy", title: "Healthy", artist: "Artist", duration: 180)
        let queue = songs + [healthy]
        let resolver = PlayerRetryResolver(failure: StreamCache.Failure.httpStatus(502), failing: Set(songs.map(\.id)))
        let fixture = try PlayerRegressionFixture(
            tracks: queue, sourceResolver: resolver,
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(queue)
        for song in songs {
            try await fixture.audio.prepareForRendering()
            try await playerEventually { clock.pendingDelays == [.seconds(1)] }
            #expect(fixture.controller.queue.current?.track == song)
            clock.advance(by: .seconds(120))
            try await playerEventually { fixture.controller.queue.current?.track != song }
        }
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current?.track == healthy)
        #expect(fixture.controller.isPlaying)
        #expect(fixture.controller.playbackFailure?.message == "Couldn't play Later. Skipped to the next song.")
    }

    @Test func pausingAnOnlineHoldCancelsItsRetries() async throws {
        let clock = PlayerTestRetryClock()
        let streams = PlayerRetrySources(failure: StreamCache.Failure.httpStatus(502))
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: streams.factory(for: songs),
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        try await playerEventually { clock.pendingDelays == [.seconds(1)] }
        fixture.controller.pause()
        try await playerEventually { clock.pendingDelays.isEmpty }
        clock.advance(by: .seconds(120))
        try await fixture.audio.prepareForRendering()
        #expect(streams.starts == [0])
        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(fixture.controller.status == .paused)
        #expect(!fixture.controller.isPlaying)
        #expect(!fixture.controller.isWaitingForConnection)
        #expect(fixture.controller.playbackFailure == nil)
    }

    @Test(arguments: [false, true])
    func changingTheSongCancelsItsHold(replacesQueue: Bool) async throws {
        let clock = PlayerTestRetryClock()
        let streams = PlayerRetrySources(failure: StreamCache.Failure.httpStatus(502))
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: streams.factory(for: songs),
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        try await playerEventually { clock.pendingDelays == [.seconds(1)] }
        if replacesQueue { fixture.controller.play([songs[2]]) } else { fixture.controller.next() }
        try await fixture.audio.prepareForRendering()
        try await playerEventually { clock.pendingDelays.isEmpty }
        clock.advance(by: .seconds(120))
        #expect(streams.starts == [0])
        #expect(fixture.controller.queue.current?.track == songs[replacesQueue ? 2 : 1])
        #expect(!fixture.controller.isWaitingForConnection)
    }

    @Test func anOfflineWaitKeepsItsTenMinuteLimit() async throws {
        let clock = PlayerTestRetryClock()
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: PlayerRetrySources(failure: URLError(.notConnectedToInternet)).factory(for: songs),
            isConnected: { false }, connectionRetryNow: { clock.now },
            connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        fixture.controller.seek(to: 20)
        try await fixture.audio.prepareForRendering()
        try await playerEventually { clock.pendingDelays == [.seconds(2)] }
        clock.advance(by: .seconds(120))
        try await playerEventually { clock.pendingDelays == [.seconds(4)] }
        #expect(fixture.controller.isWaitingForConnection)
        #expect(fixture.controller.playbackFailure == nil)
        clock.advance(by: .seconds(480))
        try await playerEventually { !fixture.controller.isWaitingForConnection }
        #expect(fixture.controller.status == .paused)
        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(
            fixture.controller.playbackFailure?.message
                == "There was no connection for 10 minutes. Press play to try again.")

        // Play goes on with the same play: a stop there left the rest of the song unreported.
        fixture.controller.resume()
        try await fixture.audio.prepareForRendering()
        try await playerEventually { await fixture.reporter.events.count >= 2 }
        let events = await fixture.reporter.events
        #expect(!events.contains { $0.kind == .stopped })
        #expect(Set(events.map(\.sessionId)).count == 1)
    }

    @Test func afterHalfAMinuteWithoutTheConnectionThePlayerPlaysOnWithWhatIsOnThePhone() async throws {
        let clock = PlayerTestRetryClock()
        let streams = PlayerRetrySources(failure: URLError(.notConnectedToInternet))
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: streams.factory(for: songs),
            isConnected: { false }, connectionRetryNow: { clock.now },
            connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        // The last of the three is on the phone; the one between is passed over with the one that waited.
        fixture.controller.isOnPhone = { $0.id == "later" }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        // The usual retries, and one cut short so it falls on the thirtieth second.
        for delay in [2, 4, 8, 15].map({ Duration.seconds($0) }) {
            try await playerEventually { clock.pendingDelays == [delay] }
            #expect(fixture.controller.queue.current?.track == songs[0])
            #expect(fixture.controller.playbackNotice == nil)
            clock.advance(by: delay)
        }
        try await playerEventually { clock.pendingDelays == [.seconds(1)] }
        #expect(fixture.controller.isWaitingForConnection)
        streams.failure = nil
        clock.advance(by: .seconds(1))
        try await playerEventually { fixture.controller.queue.current?.track == songs[2] }
        #expect(fixture.controller.playbackNotice?.kind == .playingOnFromThePhone)
        #expect(fixture.controller.playbackFailure == nil)
        #expect(!fixture.controller.isWaitingForConnection)
        #expect(fixture.controller.isPlaying)
        // The songs passed over are behind it in the queue, not lost.
        #expect(fixture.controller.queue.history.map(\.track).suffix(2) == songs.prefix(2))
    }

    @Test func withNothingOnThePhoneTheSongKeepsWaiting() async throws {
        let clock = PlayerTestRetryClock()
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: PlayerRetrySources(failure: URLError(.notConnectedToInternet)).factory(for: songs),
            isConnected: { false }, connectionRetryNow: { clock.now },
            connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        // No retry is cut short, and past half a minute the same song is still the one waited for.
        for delay in [2, 4, 8, 15, 30].map({ Duration.seconds($0) }) {
            try await playerEventually { clock.pendingDelays == [delay] }
            clock.advance(by: delay)
        }
        try await playerEventually { clock.pendingDelays == [.seconds(30)] }
        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(fixture.controller.isWaitingForConnection)
        #expect(fixture.controller.playbackNotice == nil)
    }

    @Test func timeOfflineDoesNotUseTheOnlineBudgetAndReconnectingRetriesImmediately() async throws {
        let clock = PlayerTestRetryClock()
        let connection = PlayerTestConnection(isConnected: true)
        let streams = PlayerRetrySources(failure: StreamCache.Failure.httpStatus(502))
        let fixture = try PlayerRegressionFixture(
            tracks: songs, sources: streams.factory(for: songs), isConnected: { connection.isConnected },
            connectionRetryNow: { clock.now }, connectionRetrySleep: { try await clock.sleep(for: $0) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        try await playerEventually { clock.pendingDelays == [.seconds(1)] }
        clock.advance(by: .seconds(30))
        try await playerEventually {
            try? await fixture.audio.prepareForRendering()
            return streams.starts.count == 2 && clock.pendingDelays == [.seconds(2)]
        }
        connection.isConnected = false
        fixture.controller.connectionDidChange(isConnected: false)
        try await playerEventually { clock.pendingDelays == [.seconds(4)] }
        clock.advance(by: .seconds(200))
        try await playerEventually { clock.pendingDelays == [.seconds(8)] }
        #expect(streams.starts.count == 2)
        #expect(fixture.controller.queue.current?.track == songs[0])
        #expect(fixture.controller.playbackFailure == nil)

        connection.isConnected = true
        fixture.controller.connectionDidChange(isConnected: true)
        try await playerEventually {
            try? await fixture.audio.prepareForRendering()
            return streams.starts.count == 3 && clock.pendingDelays == [.seconds(1)]
        }
        clock.advance(by: .seconds(89))
        try await playerEventually {
            try? await fixture.audio.prepareForRendering()
            return streams.starts.count == 4 && clock.pendingDelays == [.seconds(1)]
        }
        #expect(fixture.controller.queue.current?.track == songs[0])
        clock.advance(by: .seconds(1))
        try await playerEventually { fixture.controller.queue.current?.track == songs[1] }
        #expect(fixture.controller.playbackFailure?.message == "Couldn't play First. Skipped to the next song.")
    }
}

private final class PlayerRetrySources: Sendable {
    private struct State {
        var failure: (any Error)?
        var starts: [TimeInterval] = []
    }

    private let state: Mutex<State>

    init(failure: (any Error)? = nil) { state = Mutex(State(failure: failure)) }

    var failure: (any Error)? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }

    var starts: [TimeInterval] { state.withLock { $0.starts } }

    func factory(for songs: [PlayableTrack]) -> PCMSourceFactory {
        let base = playerTestSources(
            Dictionary(
                uniqueKeysWithValues: songs.map {
                    ($0.id, PlayerTestSourceSpec(seconds: $0.duration ?? 180))
                }))
        return PCMSourceFactory { [self] source, startAt in
            if case .file(let url, _, _) = source, url.lastPathComponent == "first" {
                let failure = state.withLock {
                    $0.starts.append(startAt)
                    return $0.failure
                }
                if let failure { throw failure }
            }
            return try base.open(source, startAt)
        }
    }
}

@MainActor
private final class PlayerRetryResolver: StreamResolving {
    var failure: (any Error)?
    private let failing: Set<String>
    var suspends = false
    private(set) var isSuspended = false
    private(set) var requests: [String] = []

    init(failure: (any Error)?, failing: Set<String> = ["first"]) {
        self.failure = failure
        self.failing = failing
    }

    func source(for track: PlayableTrack) async throws -> StreamSource {
        requests.append(track.id)
        if failing.contains(track.id) {
            if let failure { throw failure }
            if suspends {
                isSuspended = true
                try await Task.sleep(for: .seconds(600))
            }
        }
        return .file(url: URL(filePath: "/Player retry tests/\(track.id)"), headers: [:], container: "pcm")
    }
}
