import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.serialized, .patientLimit)
@MainActor
struct AutoplayPicksTests {
    private func track(_ id: String, artist: String = "Artist", seconds: TimeInterval = 20) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: artist, duration: seconds, container: "flac")
    }

    @Test func aSongSuggestedForSeveralRecentSongsMovesUp() {
        let blended = AutoplayPicks.blend([
            [track("a"), track("b"), track("shared")],
            [track("shared"), track("c")],
        ])
        // Last for the playing song alone, but suggested for the song before too.
        #expect(blended.map(\.id) == ["a", "shared", "b", "c"])
    }

    @Test func removedSongsComeBackLastAndPlayedOnesOnlyWhenTooFewAreLeft() {
        var picks = AutoplayPicks()
        picks.noteRemoval(of: track("removed"), id: "removed")
        let suggestions = ["removed", "played", "new-1", "new-2"].map { track($0) }
        #expect(
            picks.choose(suggestions, played: ["played"], renewing: false, minimum: 2).map(\.id)
                == ["new-1", "new-2", "removed"])
        // Too few new songs: one played long enough ago may return, one of the last 30 played may not.
        let older = (0..<30).map { "recent-\($0)" }
        #expect(
            picks.choose(suggestions, played: ["played"] + older, renewing: false, minimum: 4).map(\.id)
                == ["new-1", "new-2", "played", "removed"])
        #expect(
            picks.choose(suggestions, played: older + ["played"], renewing: false, minimum: 4).map(\.id)
                == ["new-1", "new-2", "removed"])
    }

    @Test func aFreshListPutsAnArtistTakenOutTwiceLast() {
        var picks = AutoplayPicks()
        picks.noteRemoval(of: track("x-1", artist: "X"), id: "x-1")
        picks.noteRemoval(of: track("x-2", artist: "X"), id: "x-2")
        let suggestions = [track("x-3", artist: "X"), track("y-1", artist: "Y")]
        #expect(picks.choose(suggestions, played: [], renewing: false).map(\.id) == ["x-3", "y-1"])
        #expect(picks.choose(suggestions, played: [], renewing: true).map(\.id) == ["y-1", "x-3"])
    }

    @Test func aSongTakenOutOfAutoplayGoesAfterTheRestOfTheFreshList() async throws {
        let first = track("first", seconds: 200)
        let recommendations = (1...40).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let fixture = try PlayerRegressionFixture(
            tracks: [first] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([first])
        try await playerEventually { fixture.controller.queue.autoplay.count == 20 }
        let removed = try #require(fixture.controller.queue.autoplay.first { $0.track.id == "similar-3" })
        fixture.controller.remove([removed.id])
        // Removing doesn't rebuild the list.
        #expect(
            fixture.controller.queue.autoplay.map(\.track.id)
                == recommendations.prefix(20).map(\.id).filter { $0 != "similar-3" })

        fixture.controller.renewAutoplay()
        try await playerEventually {
            fixture.controller.queue.autoplay.map(\.track.id) == recommendations.suffix(20).map(\.id)
        }
    }

    @Test func holdingAutoplayKeepsTheListUntilTheNewOneArrives() async throws {
        let first = track("first", seconds: 200)
        let recommendations = (1...40).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let fixture = try PlayerRegressionFixture(
            tracks: [first] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([first])
        try await playerEventually { fixture.controller.queue.autoplay.count == 20 }
        let before = fixture.controller.queue.autoplay.map(\.track.id)

        await similar.hold()
        fixture.controller.renewAutoplay()
        try await playerEventually { fixture.controller.isLoadingAutoplay }
        #expect(fixture.controller.queue.autoplay.map(\.track.id) == before)
        await similar.release()
        try await playerEventually {
            fixture.controller.queue.autoplay.map(\.track.id) == recommendations.suffix(20).map(\.id)
        }
    }

    /// A second hold left out only the list on screen, so the first one came back and the two took turns.
    @Test func everyHoldBringsAnotherListUntilTheServerHasNoMore() async throws {
        let first = track("first", seconds: 200)
        let recommendations = (1...60).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let fixture = try PlayerRegressionFixture(
            tracks: [first] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        let queue = { fixture.controller.queue.autoplay.map(\.track.id) }
        let songs = recommendations.map(\.id)
        fixture.controller.setAutoplay(true)
        fixture.controller.play([first])
        try await playerEventually { queue() == Array(songs[0..<20]) }

        fixture.controller.renewAutoplay()
        try await playerEventually { queue() == Array(songs[20..<40]) }
        fixture.controller.renewAutoplay()
        try await playerEventually { queue() == Array(songs[40..<60]) }
        // Nothing else is left, so the round begins again with the first list.
        fixture.controller.renewAutoplay()
        try await playerEventually { queue() == Array(songs[0..<20]) }
        fixture.controller.renewAutoplay()
        try await playerEventually { queue() == Array(songs[20..<40]) }
    }

    @Test func holdingAutoplayWhileTheServerIsDownKeepsTheList() async throws {
        let first = track("first", seconds: 200)
        let recommendations = (1...40).map { track("similar-\($0)") }
        let similar = PlayerTestSimilarTracks(result: recommendations)
        let fixture = try PlayerRegressionFixture(
            tracks: [first] + recommendations, similar: { try await similar.tracks(to: $0, limit: $1) }
        )
        defer { fixture.cleanUp() }
        fixture.controller.setAutoplay(true)
        fixture.controller.play([first])
        try await playerEventually { fixture.controller.queue.autoplay.count == 20 }
        let before = fixture.controller.queue.autoplay.map(\.track.id)

        await similar.hold(failing: true)
        fixture.controller.renewAutoplay()
        try await playerEventually { fixture.controller.isLoadingAutoplay }
        await similar.release()
        try await playerEventually { !fixture.controller.isLoadingAutoplay }
        #expect(fixture.controller.queue.autoplay.map(\.track.id) == before)
    }
}
