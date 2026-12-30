import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.serialized, .patientLimit)
@MainActor
struct PlayerAutomaticContinuationTests {
    private func track(_ id: String, seconds: TimeInterval = 20) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist", duration: seconds, container: "flac")
    }

    @Test(arguments: [false, true])
    func lateRecommendationsContinueTheExhaustedQueue(pausedWhileWaiting: Bool) async throws {
        let last = track("last", seconds: 1)
        let recommendations = (1...3).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations, suspended: true)
        let fixture = try PlayerRegressionFixture(
            tracks: [last] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([last])
        let lastEntryId = try #require(fixture.controller.queue.current?.id)
        let generation = fixture.controller.playGeneration
        try await playerEventually { await similar.requests.count == 1 }
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        #expect(fixture.controller.status == .buffering)
        #expect(fixture.controller.isPlaying)
        if pausedWhileWaiting { fixture.controller.pause() }

        await similar.release()
        try await playerEventually { fixture.controller.queue.current?.track == recommendations[0] }
        #expect(fixture.controller.queue.history.map(\.id) == [lastEntryId])
        #expect(fixture.controller.playGeneration == generation)
        #expect(fixture.controller.isPlaying == !pausedWhileWaiting)
        if pausedWhileWaiting {
            #expect(fixture.controller.status == .paused)
            fixture.controller.resume()
        }
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack == recommendations[0])
        #expect(fixture.controller.isPlaying)
        await fixture.controller.flushReporting()
        #expect(
            await fixture.reporter.events.filter { $0.kind == .started }.map(\.trackId) == [
                last.id, recommendations[0].id,
            ])
    }

    @Test(arguments: [false, true])
    func missingRecommendationsFinishThePendingContinuation(fails: Bool) async throws {
        let last = track("last", seconds: 1)
        let similar = PlayerTestSimilarTracks(suspended: true, fails: fails)
        let fixture = try PlayerRegressionFixture(
            tracks: [last], similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([last])
        try await playerEventually { await similar.requests.count == 1 }
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)
        #expect(fixture.controller.isPlaying)

        await similar.release()
        try await playerEventually { fixture.controller.status == .idle && !fixture.controller.isPlaying }
        #expect(!fixture.controller.isLoadingAutoplay)
        #expect(fixture.controller.queue.current?.track == last)
        #expect(fixture.controller.queue.history.isEmpty)
        fixture.controller.resume()
        #expect(fixture.audio.currentTrack == last)
        #expect(fixture.audio.position == 0)
    }

    @Test func renewingAutoplayReplacesItsSongsWithOnesItHadNotPicked() async throws {
        let first = track("first", seconds: 200)
        let recommendations = (1...30).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let fixture = try PlayerRegressionFixture(
            tracks: [first] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([first])
        try await playerEventually { fixture.controller.queue.autoplay.count == 20 }
        #expect(fixture.controller.queue.autoplay.map(\.track.id) == recommendations.prefix(20).map(\.id))

        fixture.controller.renewAutoplay()
        try await playerEventually {
            fixture.controller.queue.autoplay.map(\.track.id) == recommendations.suffix(10).map(\.id)
        }
        #expect(fixture.controller.queue.isAutoplayOn)
        #expect(fixture.controller.queue.current?.track == first)
    }

    /// Repeat All stayed on after its list was cleared, and kept Autoplay from filling the empty queue.
    @Test func clearingARepeatedListLetsAutoplayFollow() async throws {
        let list = (1...4).map { track("list-\($0)", seconds: 200) }
        let recommendations = (1...5).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let fixture = try PlayerRegressionFixture(
            tracks: list + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play(list)
        fixture.controller.setRepeat(.all)
        #expect(fixture.controller.queue.autoplay.isEmpty)

        fixture.controller.clear(.continuePlaying)
        #expect(fixture.controller.queue.repeatMode == .off)
        try await playerEventually {
            fixture.controller.queue.autoplay.map(\.track.id) == recommendations.map(\.id)
        }
        #expect(fixture.controller.queue.current?.track == list[0])
    }

    @Test func clearingAListLeavesRepeatWhereAutoplayIsOffOrOneSongRepeats() throws {
        let list = (1...4).map { track("list-\($0)", seconds: 200) }
        for (autoplay, mode) in [(false, RepeatMode.all), (true, .one)] {
            let fixture = try PlayerRegressionFixture(tracks: list)
            defer { fixture.cleanUp() }
            fixture.controller.setAutoplay(autoplay)
            fixture.controller.play(list)
            fixture.controller.setRepeat(mode)
            fixture.controller.clear(.continuePlaying)
            #expect(fixture.controller.queue.repeatMode == mode)
        }
    }

    @Test func askingForAutoplayTurnsRepeatOff() async throws {
        let first = track("first", seconds: 200)
        let recommendations = (1...5).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let fixture = try PlayerRegressionFixture(
            tracks: [first] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.setRepeat(.one)
        fixture.controller.play([first])
        #expect(fixture.controller.queue.autoplay.isEmpty)

        await similar.hold()
        fixture.controller.renewAutoplay()
        #expect(fixture.controller.queue.repeatMode == .off)
        #expect(fixture.controller.isRenewingAutoplay)
        await similar.release()
        try await playerEventually { fixture.controller.queue.autoplay.count == 5 }
        #expect(!fixture.controller.isRenewingAutoplay)

        fixture.controller.setAutoplay(false)
        fixture.controller.setRepeat(.all)
        fixture.controller.setAutoplay(true)
        #expect(fixture.controller.queue.repeatMode == .off)
    }

    @Test func disablingAutoplayEndsTheWaitAndIgnoresTheLateResponse() async throws {
        let last = track("last", seconds: 1)
        let recommendations = (1...3).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations, suspended: true)
        let fixture = try PlayerRegressionFixture(
            tracks: [last] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([last])
        try await playerEventually { await similar.requests.count == 1 }
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)

        fixture.controller.setAutoplay(false)
        #expect(!fixture.controller.isLoadingAutoplay)
        #expect(fixture.controller.status == .idle)
        #expect(!fixture.controller.isPlaying)
        await similar.release()
        fixture.controller.resume()
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current?.track == last)
        #expect(fixture.audio.position == 0)
        #expect(fixture.controller.queue.autoplay.isEmpty)
    }

    @Test func contextPagingCanTakeOverThePendingContinuation() async throws {
        let last = track("last", seconds: 1)
        let following = track("following")
        let recommendations = (1...3).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations, suspended: true)
        let fixture = try PlayerRegressionFixture(
            tracks: [last, following] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([last])
        try await playerEventually { await similar.requests.count == 1 }
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)

        fixture.controller.setContextLoading(true)
        #expect(fixture.controller.isPlaying)
        #expect(fixture.controller.status == .buffering)
        fixture.controller.appendToContext([following])
        fixture.controller.setContextLoading(false)
        await similar.release()
        try await playerEventually { fixture.controller.queue.autoplay.count == 3 }
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack == following)
        #expect(fixture.controller.queue.history.map(\.track) == [last])
        #expect(fixture.controller.isPlaying)
    }

    @Test func seekingWhileWaitingPlaysTheSelectedPositionWithoutALateHandoff() async throws {
        let last = track("last", seconds: 1)
        let recommendations = (1...3).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations, suspended: true)
        let fixture = try PlayerRegressionFixture(
            tracks: [last] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([last])
        let entryId = try #require(fixture.controller.queue.current?.id)
        try await playerEventually { await similar.requests.count == 1 }
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)

        fixture.controller.seek(to: 0.4)
        await similar.release()
        try await playerEventually { fixture.controller.queue.autoplay.count == 3 }
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.queue.current?.id == entryId)
        #expect(fixture.audio.currentTrack == last)
        #expect(fixture.audio.position == 0.4)
        #expect(fixture.controller.isPlaying)
    }

    @Test(arguments: [false, true])
    func replacingTheExhaustedQueueUsesRecommendationsForTheReplacement(replacementFinishes: Bool) async throws {
        let last = track("last", seconds: 1)
        let replacement = track("replacement", seconds: 1)
        let recommendations = (1...3).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations, suspended: true)
        let fixture = try PlayerRegressionFixture(
            tracks: [last, replacement] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([last])
        try await playerEventually { await similar.requests.count == 1 }
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 44_100)

        fixture.controller.play([replacement])
        let entryId = try #require(fixture.controller.queue.current?.id)
        let generation = fixture.controller.playGeneration
        if replacementFinishes {
            try await fixture.audio.prepareForRendering()
            _ = try fixture.audio.render(frames: 44_100)
            #expect(fixture.controller.status == .buffering)
        }
        await similar.release()
        try await playerEventually {
            replacementFinishes
                ? fixture.controller.queue.current?.track == recommendations[0]
                : fixture.controller.queue.autoplay.count == 3
        }
        try await fixture.audio.prepareForRendering()
        #expect(fixture.controller.playGeneration == generation)
        if replacementFinishes {
            #expect(fixture.controller.queue.history.map(\.track) == [last, replacement])
            #expect(fixture.audio.currentTrack == recommendations[0])
        } else {
            #expect(fixture.controller.queue.current?.id == entryId)
            #expect(fixture.audio.currentTrack == replacement)
            #expect(fixture.controller.queue.history.map(\.track) == [last])
        }
        #expect(await similar.requests.prefix(2) == [last.id, replacement.id])
    }
}
