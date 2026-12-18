import AVFAudio
import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerOccurrenceTests {
    @Test(arguments: [1, 2])
    func aFailedDuplicateOccurrenceDoesNotStopTheRemainingQueue(failedOpen: Int) async throws {
        let a = PlayableTrack(id: "A", title: "A", artist: "Artist", duration: 1, container: "flac")
        let b = PlayableTrack(id: "B", title: "B", artist: "Artist", duration: 1, container: "flac")
        let openings = Mutex(0)
        let base = playerTestSources(["A": .init(seconds: 1), "B": .init(seconds: 1)])
        let sources = PCMSourceFactory { source, startAt in
            if case .file(let url, _, _) = source, url.lastPathComponent == "A" {
                let attempt = openings.withLock { count in
                    count += 1
                    return count
                }
                if attempt == failedOpen { throw PlayerTestError.opening }
            }
            return try base.open(source, startAt)
        }
        let fixture = try PlayerRegressionFixture(tracks: [a, b], sources: sources)
        defer { fixture.cleanUp() }
        fixture.controller.play([a, a, b])
        let firstEntryId = fixture.controller.queue.current?.id
        let secondEntryId = fixture.controller.queue.continuePlaying.first?.id
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current?.track == b)
        #expect(fixture.audio.currentTrack == b)
        #expect(fixture.controller.queue.history.map(\.id) == [firstEntryId, secondEntryId].compactMap { $0 })
        #expect(fixture.controller.lastError == nil)
        #expect(openings.withLock { $0 } == 2)
    }

    @Test func repeatOneCrossfadesMakeEachPlayEligibleForItsOwnScrobble() async throws {
        let track = PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: 60, container: "flac")
        var settings = PlaybackSettings()
        settings.normalization = .off
        // Crossfade is off by default; these handoffs need it on.
        settings.crossfadeSeconds = 6
        let fixture = try PlayerRegressionFixture(tracks: [track], settings: settings)
        defer { fixture.cleanUp() }
        fixture.controller.setRepeat(.one)
        fixture.controller.play([track])
        try await fixture.audio.prepareForRendering()
        let entryId = try #require(fixture.controller.queue.current?.id)
        let firstPlaybackId = fixture.controller.playbackID
        var listening = PlayerScrobbleListeningState()
        let start = ContinuousClock.now
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: firstPlaybackId, position: 0, isPlaying: true, instant: start)
        _ = try fixture.audio.render(frames: 30 * 44_100)
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: fixture.controller.playbackID, position: fixture.audio.position,
            isPlaying: true, instant: start.advanced(by: .seconds(30)))
        let firstListen = try #require(listening.pendingListen(duration: 60))
        listening.submitted = true
        #expect(listening.pendingListen(duration: 60) == nil)
        _ = try fixture.audio.render(frames: 24 * 44_100)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current?.id == entryId)
        #expect(fixture.controller.playbackID != firstPlaybackId)
        #expect(fixture.audio.position < 1)
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: fixture.controller.playbackID, position: fixture.audio.position,
            isPlaying: true, instant: start.advanced(by: .seconds(54)))
        _ = try fixture.audio.render(frames: 30 * 44_100)
        _ = listening.sample(
            track: track, entryId: entryId, playbackId: fixture.controller.playbackID, position: fixture.audio.position,
            isPlaying: true, instant: start.advanced(by: .seconds(84)))
        let secondListen = try #require(listening.pendingListen(duration: 60))
        #expect(secondListen.id != firstListen.id)
        #expect(secondListen.track == firstListen.track)
    }
}
