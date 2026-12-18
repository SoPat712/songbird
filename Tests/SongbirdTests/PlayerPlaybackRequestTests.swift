import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

@Suite(.patientLimit)
@MainActor
struct PlayerPlaybackRequestTests {
    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist", duration: 20, container: "flac")
    }

    @Test func aNewPendingRequestInvalidatesThePreviousTokenBeforeReplacingTheQueue() throws {
        let songs = [track("current"), track("stale"), track("latest")]
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        fixture.controller.play([songs[0]])
        let generation = fixture.controller.playGeneration
        let queue = fixture.controller.queue
        let stale = fixture.controller.beginPlaybackRequest()
        let latest = fixture.controller.beginPlaybackRequest()
        #expect(latest != stale)
        #expect(fixture.controller.playGeneration == generation)
        #expect(fixture.controller.queue == queue)

        fixture.controller.play([songs[1]], requestToken: stale)
        #expect(fixture.controller.queue == queue)
        #expect(fixture.controller.playGeneration == generation)
        #expect(fixture.controller.playbackRequestToken == latest)
        fixture.controller.play([songs[2]], requestToken: latest)
        #expect(fixture.controller.currentTrack == songs[2])
        #expect(fixture.controller.playGeneration != generation)
        #expect(fixture.controller.playbackRequestToken == latest)
    }

    @Test func directPlaybackInvalidatesPendingRequestsAndPagingKeepsItsToken() throws {
        let songs = [track("first"), track("second")]
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let pending = fixture.controller.beginPlaybackRequest()
        fixture.controller.play([songs[0]])
        let token = fixture.controller.playbackRequestToken
        #expect(token != pending)
        fixture.controller.setContextLoading(true)
        fixture.controller.appendToContext([songs[1]])
        fixture.controller.setShuffle(true)
        fixture.controller.playNext([songs[1]])
        fixture.controller.playLast([songs[1]])
        fixture.controller.setContextLoading(false)
        #expect(fixture.controller.playbackRequestToken == token)
        fixture.controller.play([songs[1]], requestToken: pending)
        #expect(fixture.controller.currentTrack == songs[0])
    }

    @Test func aDelayedPlaylistCannotReplaceANewerAlbumQueue() async throws {
        let songs = [track("playlist-song"), track("album-song")]
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        let fetched = PlaylistPlaybackGate()
        let requestToken = fixture.controller.beginPlaybackRequest()
        let pendingPlaylist = Task {
            await fetched.wait()
            fixture.controller.play(
                [songs[0]], context: QueueContext(kind: .playlist, id: "playlist", title: "Playlist"),
                requestToken: requestToken
            )
        }
        let album = QueueContext(kind: .album, id: "album", title: "Album")
        fixture.controller.play([songs[1]], context: album)
        let generation = fixture.controller.playGeneration
        await fetched.release()
        await pendingPlaylist.value

        #expect(fixture.controller.currentTrack == songs[1])
        #expect(fixture.controller.queue.context == album)
        #expect(fixture.controller.playGeneration == generation)
    }

    @Test(arguments: [false, true])
    func startingAnIdleQueuedSongInvalidatesPendingPlaybackRequests(_ next: Bool) async throws {
        let song = track("queued")
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        // Queue actions wait for the saved queue to finish restoring; start from a settled player.
        await fixture.controller.waitForQueueRestoration()
        let token = fixture.controller.beginPlaybackRequest()
        if next { fixture.controller.playNext([song]) } else { fixture.controller.playLast([song]) }
        #expect(fixture.controller.playbackRequestToken != token)
        #expect(fixture.controller.currentTrack == song)
        fixture.controller.play([track("stale")], requestToken: token)
        #expect(fixture.controller.currentTrack == song)
    }

    @Test func radioInvalidatesAPendingPageBeforeItsMixArrivesAndRejectsTheStalePlay() async throws {
        let songs = [track("current"), track("stale-page"), track("seed"), track("mix")]
        let recommendations = PlayerTestSimilarTracks(result: [songs[3]], suspended: true)
        let fixture = try PlayerRegressionFixture(
            tracks: songs,
            similar: {
                try await recommendations.tracks(to: $0, limit: $1)
            })
        defer { fixture.cleanUp() }
        fixture.controller.play([songs[0]])
        let pageToken = fixture.controller.beginPlaybackRequest()
        let generation = fixture.controller.playGeneration
        fixture.controller.startRadio(from: songs[2])
        let radioToken = fixture.controller.playbackRequestToken
        #expect(radioToken != pageToken)
        #expect(fixture.controller.playGeneration == generation)
        #expect(fixture.controller.currentTrack == songs[0])
        try await playerEventually { await recommendations.requests.count == 1 }

        fixture.controller.play([songs[1]], requestToken: pageToken)
        #expect(fixture.controller.currentTrack == songs[0])
        #expect(fixture.controller.playbackRequestToken == radioToken)
        await recommendations.release()
        try await playerEventually { fixture.controller.queue.context?.kind == .mix }
        #expect(fixture.controller.currentTrack == songs[2])
        #expect(fixture.controller.queue.continuePlaying.map(\.track) == [songs[3]])
        #expect(fixture.controller.playbackRequestToken == radioToken)
    }

    @Test(arguments: [false, true])
    func beginningANewRequestDiscardsAPendingRadioResultOrError(_ fails: Bool) async throws {
        let recommendations = PlayerTestSimilarTracks(result: [track("mix")], suspended: true, fails: fails)
        let fixture = try PlayerRegressionFixture(similar: {
            try await recommendations.tracks(to: $0, limit: $1)
        })
        defer { fixture.cleanUp() }
        fixture.controller.startRadio(artist: ArtistSummary(id: "artist", name: "Artist"))
        try await playerEventually { await recommendations.requests.count == 1 }
        let request = try #require(
            Mirror(reflecting: fixture.controller).children.first {
                $0.label == "radioTask"
            }?.value as? Task<Void, Never>)
        let previous = fixture.controller.playbackRequestToken
        let token = fixture.controller.beginPlaybackRequest()
        #expect(token != previous)
        await recommendations.release()
        await request.value
        #expect(fixture.controller.playbackRequestToken == token)
        #expect(fixture.controller.queue.current == nil)
        #expect(fixture.controller.lastError == nil)
    }

    @Test func switchingAccountsInvalidatesAPendingPlaybackRequest() throws {
        let fixture = try PlayerRegressionFixture()
        defer { fixture.cleanUp() }
        let token = fixture.controller.beginPlaybackRequest()
        fixture.controller.activateAccount(UUID())
        #expect(fixture.controller.playbackRequestToken != token)
        fixture.controller.play([track("old-account")], requestToken: token)
        #expect(fixture.controller.queue.current == nil)
    }
}

private actor PlaylistPlaybackGate {
    private var isReleased = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        if !isReleased { await withCheckedContinuation { waiter = $0 } }
    }

    func release() {
        isReleased = true
        waiter?.resume()
        waiter = nil
    }
}
