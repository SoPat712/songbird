import AVFAudio
import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.serialized, .patientLimit)
@MainActor
struct AudioInterruptionRecoveryTests {
    @Test func rebuildingAfterAnInterruptionRetainsCachedAudioAtThreeQuarters() async throws {
        let resolver = InterruptionCachedResolver()
        let openings = Mutex(0)
        let source = engineTestSources(["song": .init(frames: 8 * 44_100, signal: .ramp)])
        var settings = PlaybackSettings()
        settings.normalization = .off
        let player = AudioPlayer(
            resolver: resolver, settings: settings,
            sources: PCMSourceFactory { stream, startAt in
                openings.withLock { $0 += 1 }
                return try source.open(stream, startAt)
            }, rendering: .offline(sampleRate: 44_100)
        )
        defer { player.stop() }
        let song = PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: 8)
        player.load(song, next: nil)
        try await player.prepareForRendering()
        _ = try player.render(frames: 6 * 44_100)
        let position = player.position

        player.suspendForInterruption()
        #expect(player.status == .paused)
        #expect(player.position == position)
        try await player.prepareForPlayback()
        #expect(player.status == .paused)
        #expect(player.position == position)
        player.play()
        #expect(player.status == .playing)
        let resumed = try player.render(frames: 1)
        let channels = try #require(resumed.floatChannelData)
        #expect(abs(channels[0][0] - Float(6 * 44_100) / 1_000_000) < 1e-6)
        #expect(openings.withLock { $0 } == 1)
        #expect(await resolver.discarded == 0)
        #expect(player.currentTrack == song)
    }

    @Test func graphConstructionFailureNeverDiscardsTheCachedSongOrAdvances() async throws {
        let resolver = InterruptionCachedResolver()
        let player = AudioPlayer(
            resolver: resolver, sources: engineTestSources(["song": .init(frames: 8 * 44_100, signal: .constant(0.2))]),
            rendering: .offline(sampleRate: 44_100)
        )
        defer { player.stop() }
        var errors: [PlaybackErrorCategory] = []
        var finished = false
        player.onError = { _, error in errors.append(playbackErrorCategory(for: error)) }
        player.onFinished = { finished = true }
        player.makeGraph = { _ in throw NSError(domain: NSOSStatusErrorDomain, code: -50) }
        let song = PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: 8)
        player.load(song, next: nil, startAt: 6)

        #expect(errors == [.audioSystem])
        #expect(player.currentTrack == song)
        #expect(player.position == 6)
        #expect(player.status == .paused)
        #expect(!finished)
        #expect(await resolver.discarded == 0)

        player.makeGraph = { try AudioGraph(rendering: $0) }
        try await player.prepareForPlayback()
        try await player.prepareForRendering()
        player.play()
        #expect(player.status == .playing)
        #expect(player.position == 6)
        #expect(errors == [.audioSystem])
        #expect(await resolver.discarded == 0)
    }
}

private actor InterruptionCachedResolver: StreamResolving, LocalCopyDiscarding {
    private(set) var discarded = 0

    func source(for track: PlayableTrack) async throws -> StreamSource {
        .file(url: URL(filePath: "/Interruption cache tests/\(track.id)"), headers: [:], container: "pcm")
    }

    @MainActor func playsLocalCopy(of track: PlayableTrack) -> Bool { true }

    func discardLocalCopy(of track: PlayableTrack) async { discarded += 1 }
}
