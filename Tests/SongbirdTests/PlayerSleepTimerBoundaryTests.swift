import AVFAudio
import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

/// Where a sleep timer that ends with a song or an album stops: at the end of the right song, not before it.
@Suite(.patientLimit)
@MainActor
struct PlayerSleepTimerBoundaryTests {
    private func track(_ id: String, album: String? = nil, seconds: TimeInterval = 20) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Artist", albumId: album, duration: seconds, container: "flac")
    }

    private func crossfading() -> PlaybackSettings {
        var settings = PlaybackSettings()
        settings.normalization = .off
        settings.crossfadeSeconds = 6
        return settings
    }

    @Test func endOfSongPlaysPastWhereACrossfadeWouldBegin() async throws {
        let songs = [track("first", seconds: 60), track("second", seconds: 60)]
        let fixture = try PlayerRegressionFixture(tracks: songs, settings: crossfading())
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        try await playerEventually { fixture.controller.status == .playing }
        fixture.controller.startSleepTimerAtEndOfTrack()
        _ = try fixture.audio.render(frames: 50 * 44_100)
        try await fixture.audio.prepareForRendering()
        // The six-second overlap would begin at 54 s and make the second song the current one.
        _ = try fixture.audio.render(frames: 8 * 44_100)
        #expect(fixture.audio.currentTrack?.id == "first")
        #expect(fixture.audio.crossfade == nil)
        #expect(fixture.controller.isPlaying)
        _ = try fixture.audio.render(frames: 2 * 44_100 + 22_050)
        try await playerEventually { fixture.controller.sleepTimer == nil }
        #expect(!fixture.controller.isPlaying)
    }

    @Test func turningTheTimerOffBringsTheCrossfadeBack() async throws {
        let songs = [track("first", seconds: 60), track("second", seconds: 60)]
        let fixture = try PlayerRegressionFixture(tracks: songs, settings: crossfading())
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        fixture.controller.startSleepTimerAtEndOfTrack()
        #expect(fixture.audio.holdsNextSong)
        fixture.controller.cancelSleepTimer()
        #expect(!fixture.audio.holdsNextSong)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 50 * 44_100)
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 5 * 44_100)
        #expect(fixture.audio.currentTrack?.id == "second")
        #expect(fixture.controller.isPlaying)
    }

    @Test func anAlbumFromTheLibraryAndAServiceEndsWithItsLastSong() async throws {
        var own = track("one", album: "album")
        var streamed = track("ext-deezer-song-2", album: "ext-deezer-album-1")
        own.album = "So Close to What"
        streamed.album = "So Close To What"
        let fixture = try PlayerRegressionFixture(tracks: [own, streamed])
        defer { fixture.cleanUp() }
        fixture.controller.play([own, streamed])
        fixture.controller.startSleepTimerAtEndOfAlbum()
        #expect(!fixture.audio.holdsNextSong)
        fixture.controller.remove(try #require(fixture.controller.queue.continuePlaying.first).id)
        try await playerEventually { fixture.audio.holdsNextSong }
    }

    @Test func removingTheAlbumsLastSongMovesTheEndToTheOneBeforeIt() async throws {
        let songs = [track("one", album: "album"), track("two", album: "album"), track("other")]
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        fixture.controller.startSleepTimerAtEndOfAlbum()
        #expect(!fixture.audio.holdsNextSong)
        let last = try #require(fixture.controller.queue.continuePlaying.first)
        fixture.controller.remove(last.id)
        try await playerEventually { fixture.audio.holdsNextSong }
        try await fixture.audio.prepareForRendering()
        _ = try fixture.audio.render(frames: 20 * 44_100 + 22_050)
        try await playerEventually { fixture.controller.sleepTimer == nil }
        #expect(!fixture.controller.isPlaying)
    }

    @Test func goingBackWithinTheAlbumKeepsTheTimer() async throws {
        let songs = [track("one", album: "album"), track("two", album: "album")]
        let fixture = try PlayerRegressionFixture(tracks: songs)
        defer { fixture.cleanUp() }
        fixture.controller.play(songs)
        try await fixture.audio.prepareForRendering()
        // Only a song that was played can be gone back to.
        fixture.controller.next()
        try await fixture.audio.prepareForRendering()
        fixture.controller.startSleepTimerAtEndOfAlbum()
        #expect(fixture.audio.holdsNextSong)
        fixture.controller.previous()
        #expect(fixture.controller.queue.current?.track.id == "one")
        try await playerEventually { !fixture.audio.holdsNextSong }
        #expect(fixture.controller.sleepTimer?.end == .endOfAlbum)
        #expect(fixture.controller.isPlaying)
    }

    @Test func aDeadlinePassedWhilePausedDoesNotStopTheNextSession() async throws {
        let song = track("song", seconds: 120)
        let fixture = try PlayerRegressionFixture(tracks: [song])
        defer { fixture.cleanUp() }
        fixture.controller.play([song])
        try await fixture.audio.prepareForRendering()
        fixture.controller.pause()
        // Suspended, the app's own deadline task has had no chance to run; here it hasn't had one yet either.
        fixture.controller.startSleepTimer(until: .distantPast)
        fixture.controller.resume()
        #expect(fixture.controller.sleepTimer == nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.controller.isPlaying)
    }
}
