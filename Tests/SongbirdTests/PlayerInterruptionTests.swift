import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerInterruptionTests {
    private let song = PlayableTrack(id: "cached", title: "Cached", artist: "Artist", duration: 20)

    private func cleanUp(_ fixture: PlayerRegressionFixture) {
        fixture.controller.pause()
        fixture.cleanUp()
    }

    @Test(arguments: [false, true])
    func aSessionOrPlayFailureKeepsTheSongAndRetriesWhenTheInterruptionEnds(failsActivation: Bool) async throws {
        let log = PlayerTestStreamLog()
        let fixture = try PlayerRegressionFixture(
            tracks: [song], sources: playerTestSources([song.id: .init(seconds: 20)], log: log)
        )
        defer { cleanUp(fixture) }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 15 * 44_100)
        fixture.controller.pause()
        let queue = fixture.controller.queue
        let position = fixture.controller.position
        var fails = true
        var attempts = 0
        fixture.controller.audioSystemRetryDelays = [.zero]
        if failsActivation {
            fixture.controller.activateSession = {
                attempts += 1
                if fails { throw NSError(domain: "AVAudioSessionErrorDomain", code: 0x2169_6E74) }
            }
        } else {
            fixture.controller.playEngine = { engine in
                attempts += 1
                if fails { throw NSError(domain: NSOSStatusErrorDomain, code: 0x2170_7269) }
                engine.play()
            }
        }
        fixture.controller.resume()
        try await playerEventually { attempts == 1 && fixture.controller.status == .paused }

        #expect(fixture.controller.queue == queue)
        #expect(fixture.controller.currentTrack == song)
        #expect(fixture.controller.position == position)
        #expect(position == 15)
        #expect(!fixture.controller.isPlaying)
        let failure = try #require(fixture.controller.playbackFailure)
        #expect(failure.message == PlayerController.audioSystemBusyMessage)

        fails = false
        fixture.controller.handleAudioSession(.interruptionEnded(shouldResume: true))
        try await playerEventually { fixture.controller.status == .playing }
        #expect(attempts == 2)
        #expect(fixture.controller.queue == queue)
        #expect(fixture.controller.position == position)
        #expect(fixture.audio.position == position)
        #expect(log.sources.count == 1)
        #expect(fixture.controller.playbackFailure == failure)
        #expect(fixture.controller.lastError == nil)
    }

    @Test func endingWithoutAResumeRecommendationPreparesWhilePausedThenResumesAtTheSamePosition() async throws {
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { cleanUp(fixture) }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 15 * 44_100)
        let queue = fixture.controller.queue
        var activations = 0
        var plays = 0
        fixture.controller.activateSession = { activations += 1 }
        fixture.controller.playEngine = { engine in
            plays += 1
            engine.play()
        }

        fixture.controller.handleAudioSession(.interruptionBegan)
        #expect(fixture.controller.status == .paused)
        #expect(fixture.controller.position == 15)
        fixture.controller.handleAudioSession(.interruptionEnded(shouldResume: false))
        try await playerEventually { activations == 1 && fixture.audio.status == .paused }
        #expect(!fixture.controller.isPlaying)
        #expect(plays == 0)
        #expect(fixture.controller.position == 15)
        #expect(fixture.controller.queue == queue)

        fixture.controller.resume()
        try await playerEventually { fixture.controller.status == .playing }
        #expect(plays == 1)
        #expect(fixture.controller.position == 15)
        #expect(fixture.audio.position == 15)
        #expect(fixture.controller.queue == queue)
        #expect(fixture.controller.lastError == nil)
    }

    @Test func playbackResumesAutomaticallyOnlyWhenItWasPlaying() async throws {
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { cleanUp(fixture) }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.seek(to: 15)
        fixture.controller.handleAudioSession(.interruptionBegan)
        fixture.controller.handleAudioSession(.interruptionEnded(shouldResume: true))
        try await playerEventually { fixture.controller.status == .playing }
        #expect(fixture.controller.position == 15)

        fixture.controller.pause()
        var prepared = false
        fixture.controller.activateSession = { prepared = true }
        fixture.controller.handleAudioSession(.interruptionBegan)
        fixture.controller.handleAudioSession(.interruptionEnded(shouldResume: true))
        try await playerEventually { prepared }
        #expect(fixture.controller.status == .paused)
        #expect(!fixture.controller.isPlaying)
        #expect(fixture.controller.position == 15)
    }

    @Test func fourFailedAttemptsWaitUntilTheAppBecomesActive() async throws {
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { cleanUp(fixture) }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.seek(to: 15)
        fixture.controller.pause()
        var attempts = 0
        var fails = true
        fixture.controller.audioSystemRetryDelays = Array(repeating: .zero, count: 4)
        fixture.controller.activateSession = {
            attempts += 1
            if fails { throw NSError(domain: "AVAudioSessionErrorDomain", code: 0x2170_7269) }
        }
        fixture.controller.resume()
        try await playerEventually { attempts == 4 && fixture.controller.playbackFailure != nil }
        try await Task.sleep(for: .milliseconds(25))
        #expect(attempts == 4)
        #expect(fixture.controller.status == .paused)
        #expect(fixture.controller.position == 15)
        let failure = try #require(fixture.controller.playbackFailure)
        #expect(failure.message == PlayerController.audioSystemBusyMessage)
        #expect(fixture.controller.lastError == PlayerController.audioSystemBusyMessage)

        fails = false
        fixture.controller.handleAudioSession(.applicationBecameActive)
        try await playerEventually { fixture.controller.status == .playing }
        #expect(attempts == 5)
        #expect(fixture.controller.position == 15)
        #expect(fixture.controller.playbackFailure == failure)
        #expect(fixture.controller.lastError == nil)
    }

    @Test func routeLossCancelsAutomaticRecoveryAndKeepsThePosition() async throws {
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { cleanUp(fixture) }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.seek(to: 15)
        var prepared = false
        fixture.controller.activateSession = { prepared = true }
        fixture.controller.handleAudioSession(.interruptionBegan)
        fixture.controller.handleAudioSession(.outputLost)
        fixture.controller.handleAudioSession(.interruptionEnded(shouldResume: true))
        try await playerEventually { prepared }
        #expect(fixture.controller.status == .paused)
        #expect(!fixture.controller.isPlaying)
        #expect(fixture.controller.position == 15)
        #expect(fixture.controller.playbackFailure == nil)
    }

    @Test func pausingWhileActivationIsPendingPreventsALateResume() async throws {
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { cleanUp(fixture) }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.seek(to: 15)
        fixture.controller.pause()
        let (releases, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        var started = false
        var plays = 0
        fixture.controller.activateSession = {
            started = true
            var iterator = releases.makeAsyncIterator()
            _ = await iterator.next()
        }
        fixture.controller.playEngine = { engine in
            plays += 1
            engine.play()
        }
        fixture.controller.resume()
        try await playerEventually { started }
        fixture.controller.pause()
        continuation.yield(())
        await Task.yield()

        #expect(plays == 0)
        #expect(fixture.controller.status == .paused)
        #expect(fixture.controller.position == 15)
        #expect(!fixture.controller.isPlaying)
    }

    /// Play and at once Next, while the audio session is still being made ready: the next song showed as playing and
    /// stayed silent, since the only attempt to start belonged to the song before.
    @Test func skippingWhileActivationIsPendingPlaysTheNextSong() async throws {
        let second = PlayableTrack(id: "second", title: "Second", artist: "Artist", duration: 20)
        let fixture = try PlayerRegressionFixture(tracks: [song, second])
        defer { cleanUp(fixture) }
        fixture.controller.play([song, second])
        try await fixture.audio.prepareForRendering()
        fixture.controller.pause()
        let (releases, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        var attempts = 0
        var played: [String] = []
        fixture.controller.activateSession = {
            attempts += 1
            guard attempts == 1 else { return }
            var iterator = releases.makeAsyncIterator()
            _ = await iterator.next()
        }
        fixture.controller.playEngine = { engine in
            played.append(engine.currentTrack?.id ?? "none")
            engine.play()
        }
        fixture.controller.resume()
        try await playerEventually { attempts == 1 }
        fixture.controller.next()
        continuation.yield(())

        try await playerEventually { fixture.controller.status == .playing }
        #expect(played == ["second"])
        #expect(fixture.controller.currentTrack == second)
        #expect(fixture.controller.isPlaying)
    }

    @Test func mediaServicesResetKeepsTheSongAndPositionPaused() async throws {
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { cleanUp(fixture) }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.seek(to: 15)
        let queue = fixture.controller.queue
        var prepared = false
        fixture.controller.activateSession = { prepared = true }
        fixture.controller.handleAudioSession(.mediaServicesReset)
        try await playerEventually { prepared }

        #expect(fixture.controller.currentTrack == song)
        #expect(fixture.controller.position == 15)
        #expect(fixture.controller.queue == queue)
        #expect(fixture.controller.status == .paused)
        #expect(fixture.controller.playbackFailure == nil)
        fixture.controller.resume()
        try await playerEventually { fixture.controller.status == .playing }
        #expect(fixture.controller.position == 15)
    }

    @Test func threeDecodeFailuresStillCountAndStopOnTheThirdSong() async throws {
        let songs = (1...4).map { PlayableTrack(id: "\($0)", title: "Song \($0)", artist: "Artist", duration: 20) }
        let fixture = try PlayerRegressionFixture(tracks: songs, sourceResolver: InterruptionDecodeFailureResolver())
        defer { cleanUp(fixture) }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()

        #expect(fixture.controller.currentTrack == songs[2])
        #expect(fixture.controller.queue.history.map(\.track) == Array(songs.prefix(2)))
        #expect(fixture.controller.status == .paused)
        #expect(!fixture.controller.isPlaying)
        #expect(
            fixture.controller.playbackFailure?.message
                == "Couldn't play Song 1 and the next 2 songs. Check your connection and try again.")
    }
}

private struct InterruptionDecodeFailureResolver: StreamResolving {
    func source(for track: PlayableTrack) async throws -> StreamSource {
        throw StreamDecoder.Failure.read(-1)
    }
}
