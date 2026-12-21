import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

/// Radio on a server that recommends nothing, or gives back only the song it was asked about.
@Suite(.patientLimit)
@MainActor
struct PlayerRadioFallbackTests {
    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist", duration: 20, container: "flac")
    }

    @Test(arguments: [false, true])
    func radioWithNothingToAddLeavesTheQueueAlone(returnsTheSeed: Bool) async throws {
        let seed = track("Seed")
        let playing = track("Playing")
        let queued = track("Queued")
        let recommendations = PlayerTestSimilarTracks(result: returnsTheSeed ? [seed] : [])
        let fixture = try PlayerRegressionFixture(
            tracks: [seed, playing, queued],
            similar: { try await recommendations.tracks(to: $0, limit: $1) })
        defer { fixture.cleanUp() }
        await fixture.controller.waitForQueueRestoration()
        fixture.controller.play([playing])
        fixture.controller.playLast([queued])
        fixture.controller.startRadio(from: seed)
        try await playerEventually { fixture.controller.radioFailure != nil }
        #expect(fixture.controller.radioFailure?.message == "Your server has no songs to play with it.")
        #expect(fixture.controller.currentTrack == playing)
        #expect(fixture.controller.queue.playingNext.map(\.track) == [queued])
        #expect(fixture.controller.isPlaying)
    }

    @Test func aRadioThatStartsClearsTheLastFailure() async throws {
        let seed = track("Seed")
        let mix = track("Mix")
        let recommendations = PlayerTestSimilarTracks(result: [mix], fails: true)
        let fixture = try PlayerRegressionFixture(
            tracks: [seed, mix], similar: { try await recommendations.tracks(to: $0, limit: $1) })
        defer { fixture.cleanUp() }
        await fixture.controller.waitForQueueRestoration()
        fixture.controller.startRadio(from: seed)
        try await playerEventually { fixture.controller.radioFailure != nil }
        #expect(fixture.controller.radioFailure?.message == "Check your connection and try again.")
        await recommendations.hold(failing: false)
        await recommendations.release()
        fixture.controller.startRadio(from: seed)
        #expect(fixture.controller.radioFailure == nil)
        try await playerEventually { fixture.controller.queue.context?.title == "Seed Radio" }
        #expect(fixture.controller.radioFailure == nil)
    }
}
