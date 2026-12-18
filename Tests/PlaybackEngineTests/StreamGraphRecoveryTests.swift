import Foundation
import SongbirdModels
import Synchronization
import Testing

@testable import PlaybackEngine

@Suite(.serialized, .patientLimit)
@MainActor
struct StreamGraphRecoveryTests {
    @Test func rebuildingTheGraphKeepsTheOpenSourceAndItsPosition() async throws {
        let openings = Mutex(0)
        let base = engineTestSources(["song": .init(frames: 8 * 44_100, signal: .ramp)])
        let player = AudioPlayer(
            resolver: EngineTestResolver(),
            sources: PCMSourceFactory { source, startTime in
                openings.withLock { $0 += 1 }
                return try base.open(source, startTime)
            }, rendering: .offline(sampleRate: 44_100)
        )
        defer { player.stop() }
        let song = PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: 8)
        player.load(song, next: nil)
        try await player.prepareForRendering()
        _ = try player.render(frames: 22_050)
        let position = player.position

        player.handleConfigurationChange()
        try await player.prepareForRendering()

        #expect(openings.withLock { $0 } == 1)
        #expect(abs(player.position - position) < 1e-6)
        let next = try player.render(frames: 512)
        let channels = try #require(next.floatChannelData)
        #expect(abs(channels[0][0] - 0.02205) < 0.001)
        #expect(player.currentTrack == song)
    }

    @Test func rebuildingWhileResolutionIsPendingKeepsTheOriginalResolution() async throws {
        let resolver = PendingGraphResolver()
        let player = AudioPlayer(
            resolver: resolver, sources: engineTestSources(["song": .init(frames: 44_100, signal: .constant(0.1))]),
            rendering: .offline(sampleRate: 44_100)
        )
        defer { player.stop() }
        player.load(PlayableTrack(id: "song", title: "Song", artist: "Artist", duration: 1), next: nil)
        await Task.yield()
        player.handleConfigurationChange()
        await resolver.release()
        try await player.prepareForRendering()
        #expect(await resolver.requests == 1)
        #expect(player.status == .playing)
    }

    @Test func sourceOpeningReceivesTheSongDurationAndStartupGrace() async throws {
        let context = Mutex<StreamPlaybackContext?>(nil)
        let base = engineTestSources(["ext-song": .init(frames: 44_100, signal: .constant(0.1))])
        let player = AudioPlayer(
            resolver: EngineTestResolver(),
            sources: PCMSourceFactory { source, startTime in
                context.withLock { $0 = StreamCache.currentPlaybackContext }
                return try base.open(source, startTime)
            }, rendering: .offline(sampleRate: 44_100)
        )
        defer { player.stop() }
        player.load(PlayableTrack(id: "ext-song", title: "Song", artist: "Artist", duration: 180), next: nil)
        try await player.prepareForRendering()
        #expect(context.withLock { $0?.songID } == "ext-song")
        #expect(context.withLock { $0?.duration } == 180)
        #expect(context.withLock { $0?.startupTimeout } == 20)
        #expect(StreamCache.currentPlaybackContext?.songID == nil)
    }
}

private actor PendingGraphResolver: StreamResolving {
    private(set) var requests = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false

    func source(for track: PlayableTrack) async throws -> StreamSource {
        requests += 1
        if !released { await withCheckedContinuation { waiter = $0 } }
        return .file(url: URL(filePath: "/Graph recovery tests/\(track.id)"), headers: [:], container: "pcm")
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}
