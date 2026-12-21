import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerRadioTests {
    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist", duration: 20, container: "flac")
    }

    @Test func songRadioStartsWithItsSeedAndReplacesTheUpcomingQueue() async throws {
        let seed = track("Seed")
        let mix = [track("First"), track("Second")]
        let recommendations = PlayerTestSimilarTracks(result: [mix[0], seed, mix[0], mix[1]])
        let fixture = try PlayerRegressionFixture(
            tracks: [seed] + mix,
            similar: {
                try await recommendations.tracks(to: $0, limit: $1)
            })
        defer { fixture.cleanUp() }
        fixture.controller.play([mix[0]])
        fixture.controller.playLast([track("Previously queued")])
        #expect(fixture.controller.queue.playingNext.count == 1)
        fixture.controller.startRadio(from: seed)
        try await playerEventually { fixture.controller.queue.context?.title == "Seed Radio" }
        #expect(await recommendations.requests == [seed.id])
        #expect(fixture.controller.queue.context?.kind == .mix)
        #expect(fixture.controller.queue.current?.track == seed)
        #expect(fixture.controller.queue.playingNext.isEmpty)
        #expect(fixture.controller.queue.continuePlaying.map(\.track) == mix)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack == seed)
        #expect(fixture.controller.isPlaying)
    }

    @Test func artistRadioUsesTheArtistIdAndStartsWithTheMix() async throws {
        let mix = [track("First"), track("Second")]
        let recommendations = PlayerTestSimilarTracks(result: mix)
        let fixture = try PlayerRegressionFixture(
            tracks: mix,
            similar: {
                try await recommendations.tracks(to: $0, limit: $1)
            })
        defer { fixture.cleanUp() }
        fixture.controller.startRadio(artist: ArtistSummary(id: "artist-id", name: "Artist"))
        try await playerEventually { fixture.controller.queue.context?.title == "Artist Radio" }
        #expect(await recommendations.requests == ["artist-id"])
        #expect(fixture.controller.queue.current?.track == mix[0])
        #expect(fixture.controller.queue.continuePlaying.map(\.track) == [mix[1]])
    }

    /// Album radio asks for songs like the album's first and plays the mix, not the album's own first song.
    @Test func albumRadioMixesFromItsFirstSongWithoutPlayingIt() async throws {
        let first = track("Opener")
        let mix = [track("First"), track("Second")]
        let recommendations = PlayerTestSimilarTracks(result: mix)
        let fixture = try PlayerRegressionFixture(
            tracks: [first] + mix,
            similar: {
                try await recommendations.tracks(to: $0, limit: $1)
            })
        defer { fixture.cleanUp() }
        fixture.controller.startRadio(albumTitle: "Record", firstSong: first)
        try await playerEventually { fixture.controller.queue.context?.title == "Record Radio" }
        #expect(await recommendations.requests == [first.id])
        #expect(fixture.controller.queue.current?.track == mix[0])
        #expect(fixture.controller.queue.continuePlaying.map(\.track) == [mix[1]])
    }

    @Test func replacingPlaybackDiscardsPendingRadioResultsAndErrors() async throws {
        for fails in [false, true] {
            let seed = track("Seed")
            let replacement = track("Replacement")
            let recommendations = PlayerTestSimilarTracks(result: [track("Mix")], suspended: true, fails: fails)
            let fixture = try PlayerRegressionFixture(
                tracks: [seed, replacement],
                similar: {
                    try await recommendations.tracks(to: $0, limit: $1)
                })
            defer { fixture.cleanUp() }
            fixture.controller.startRadio(from: seed)
            try await playerEventually { await recommendations.requests.count == 1 }
            let request = try radioRequest(in: fixture.controller)
            fixture.controller.play([replacement])
            await recommendations.release()
            await request.value
            try await fixture.audio.prepareForRendering()
            #expect(fixture.controller.currentTrack == replacement)
            #expect(fixture.controller.queue.context == nil)
            #expect(fixture.controller.queue.continuePlaying.isEmpty)
            #expect(fixture.controller.lastError == nil)
        }
    }

    @Test func switchingAccountsDiscardsAPendingRadioMix() async throws {
        let recommendations = PlayerTestSimilarTracks(result: [track("Mix")], suspended: true)
        let fixture = try PlayerRegressionFixture(similar: { try await recommendations.tracks(to: $0, limit: $1) })
        defer { fixture.cleanUp() }
        fixture.controller.startRadio(from: track("Seed"))
        try await playerEventually { await recommendations.requests.count == 1 }
        let request = try radioRequest(in: fixture.controller)
        fixture.controller.activateAccount(UUID())
        await recommendations.release()
        await request.value
        #expect(fixture.controller.queue.current == nil)
        #expect(!fixture.controller.isPlaying)
    }

    @Test func failedAndEmptyArtistMixesSurfaceTheExistingErrorState() async throws {
        for fails in [false, true] {
            let recommendations = PlayerTestSimilarTracks(fails: fails)
            let fixture = try PlayerRegressionFixture(similar: { try await recommendations.tracks(to: $0, limit: $1) })
            defer { fixture.cleanUp() }
            fixture.controller.startRadio(artist: ArtistSummary(id: "artist", name: "Artist"))
            try await playerEventually { fixture.controller.lastError != nil }
            #expect(fixture.controller.lastError == "Couldn't start Artist Radio.")
            #expect(fixture.controller.status == .failed("Couldn't start Artist Radio."))
            #expect(!fixture.controller.isPlaying)
        }
    }

    private func radioRequest(in controller: PlayerController) throws -> Task<Void, Never> {
        // Retain the request before cancellation clears it, then await the controller's entire task.
        try #require(
            Mirror(reflecting: controller).children.first { $0.label == "radioTask" }?.value as? Task<Void, Never>)
    }
}
