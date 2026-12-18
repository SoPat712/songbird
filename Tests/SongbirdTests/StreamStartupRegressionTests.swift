import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct StreamStartupRegressionTests {
    @Test func aRefreshedResultCannotReinstallTheSamePendingPlaybackRequest() async throws {
        let song = PlayableTrack(id: "ext-cold-song", title: "Song", artist: "Artist", duration: 180, container: "aac")
        let resolver = ColdStartResolver()
        let fixture = try PlayerRegressionFixture(tracks: [song], sourceResolver: resolver)
        defer { fixture.cleanUp() }
        let context = QueueContext(kind: .playlist, id: "synced", title: "Synced playlist")
        let token = fixture.controller.beginPlaybackRequest()
        fixture.controller.play([song], context: context, requestToken: token)
        try await playerEventually { await resolver.requests == 1 }
        let entry = fixture.controller.queue.current
        let playback = fixture.controller.playbackID
        let generation = fixture.controller.playGeneration

        var refreshed = song
        refreshed.bitrate = 256_000
        fixture.controller.play([refreshed], context: context, requestToken: token)
        fixture.controller.appendToContext([song])
        fixture.controller.setContextLoading(true)
        fixture.controller.setContextLoading(false)

        #expect(fixture.controller.queue.current == entry)
        #expect(fixture.controller.playbackID == playback)
        #expect(fixture.controller.playGeneration == generation)
        #expect(fixture.controller.isPlaying)
        #expect(fixture.controller.playbackFailure == nil)
        await resolver.release()
        try await fixture.audio.prepareForRendering()
        await fixture.controller.flushReporting()
        #expect(await resolver.requests == 1)
        #expect(await fixture.reporter.events.filter { $0.kind == .started }.count == 1)
        #expect(await fixture.reporter.events.filter { $0.kind == .stopped }.isEmpty)
    }

    @Test func anExplicitNewRequestStillRestartsTheSameSong() async throws {
        let song = PlayableTrack(id: "ext-song", title: "Song", artist: "Artist", duration: 180, container: "aac")
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        let first = fixture.controller.beginPlaybackRequest()
        fixture.controller.play([song], requestToken: first)
        let playback = fixture.controller.playbackID
        let second = fixture.controller.beginPlaybackRequest()
        fixture.controller.play([song], requestToken: second)
        #expect(fixture.controller.playbackID != playback)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.currentTrack == song)
    }
}

private actor ColdStartResolver: StreamResolving {
    private(set) var requests = 0
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func source(for track: PlayableTrack) async throws -> StreamSource {
        requests += 1
        if !released { await withCheckedContinuation { waiters.append($0) } }
        try Task.checkCancellation()
        return .file(url: URL(filePath: "/Cold start tests/\(track.id)"), headers: [:], container: "pcm")
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}
