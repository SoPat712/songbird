import Foundation
import SongbirdModels
import Testing

@testable import PlaybackEngine
@testable import Player

/// A list can name fewer artists of a song than the song's own answer does.
struct SongCreditsTests {
    private let juno = TrackArtist(id: "juno", name: "Juno Reyes")
    private let ada = TrackArtist(id: "ada", name: "Ada Mirren")

    @Test func aLineThatNamesOnlyTheFirstArtistNamesThemAll() {
        let song = PlayableTrack(id: "song", title: "Northbound", artist: "Juno Reyes").crediting([juno, ada])

        #expect(song.artist == "Juno Reyes & Ada Mirren")
        #expect(song.artists == [juno, ada])
    }

    @Test(arguments: ["Juno Reyes feat. Ada Mirren", "Ada Mirren, JUNO REYES", "Juno Reyes & Ada Mirren"])
    func aLineThatNamesEveryoneStays(line: String) {
        let song = PlayableTrack(id: "song", title: "Northbound", artist: line).crediting([juno, ada])

        #expect(song.artist == line)
        #expect(song.artists == [juno, ada])
    }

    @Test func aNameInsideAnotherOneIsNotNamed() {
        #expect(TrackArtist.line("Kanye West", naming: ["Kanye West", "Ye"]) == "Kanye West & Ye")
        #expect(TrackArtist.line("Jay-Z", naming: ["JAY Z", "Kanye West"]) == "JAY Z & Kanye West")
        #expect(TrackArtist.line("JAY-Z/Kanye West", naming: ["Jay Z", "Kanye West"]) == "JAY-Z/Kanye West")
    }

    @Test func oneArtistChangesNothing() {
        let song = PlayableTrack(id: "song", title: "Northbound", artist: "Juno Reyes & Ada Mirren")

        #expect(song.crediting([juno]) == song)
        #expect(song.crediting([]) == song)
        #expect(TrackArtist.line("Juno", naming: ["Juno", "Ada", "ada"]) == "Juno & Ada")
    }

    /// An artist without a page is named in the line and left out of the menu.
    @Test func anArtistWithoutAPageIsNamedToo() {
        let song = PlayableTrack(id: "song", title: "Northbound", artist: "Juno Reyes")
            .crediting([juno, TrackArtist(id: "", name: "Ada Mirren")])

        #expect(song.artist == "Juno Reyes & Ada Mirren")
        #expect(song.artists == nil)
    }

    @Test func everyPlaceInTheQueueNamesThem() {
        var queue = PlayQueue()
        queue.start(
            ["a", "b", "a"].map { PlayableTrack(id: $0, title: $0, artist: "Juno Reyes") }, at: 0)
        queue.advance()
        let entries = (queue.history + queue.continuePlaying).map(\.id)

        queue.credit([juno, ada], to: "a")

        #expect(queue.history.map(\.track.artist) == ["Juno Reyes & Ada Mirren"])
        #expect(queue.current?.track.artist == "Juno Reyes")
        #expect(queue.continuePlaying.map(\.track.artist) == ["Juno Reyes & Ada Mirren"])
        #expect((queue.history + queue.continuePlaying).map(\.id) == entries)
    }
}

@Suite(.patientLimit)
@MainActor
struct PlayerSongCreditsTests {
    private let credits = [TrackArtist(id: "juno", name: "Juno Reyes"), TrackArtist(id: "ada", name: "Ada Mirren")]

    private func track(_ id: String) -> PlayableTrack {
        PlayableTrack(id: id, title: id, artist: "Juno Reyes", duration: 2, container: "flac")
    }

    /// The engine keeps the song as it was loaded; its next report must not take the names away again.
    @Test func thePlayingSongKeepsItsArtists() async throws {
        let fixture = try PlayerRegressionFixture(tracks: [track("a"), track("b")])
        defer { fixture.cleanUp() }
        fixture.controller.play([track("a"), track("b")])
        try await fixture.audio.prepareForRendering()

        fixture.controller.credit(credits, to: "a")
        #expect(fixture.controller.currentTrack?.artist == "Juno Reyes & Ada Mirren")

        _ = try fixture.audio.render(frames: 22_050)
        try await fixture.audio.prepareForRendering()
        #expect(fixture.audio.currentTrack?.artist == "Juno Reyes")
        #expect(fixture.controller.currentTrack?.artist == "Juno Reyes & Ada Mirren")
        #expect(fixture.controller.currentTrack?.artists == credits)
    }

    @Test func theNextSongIsNamedInFullWithoutLoadingItAgain() async throws {
        let resolver = PlayerTestResolver()
        let fixture = try PlayerRegressionFixture(tracks: [track("a"), track("b")], sourceResolver: resolver)
        defer { fixture.cleanUp() }
        fixture.controller.play([track("a"), track("b")])
        try await fixture.audio.prepareForRendering()
        #expect(await resolver.requests == ["a", "b"])

        fixture.controller.credit(credits, to: "b")
        fixture.controller.setShuffle(false)
        #expect(fixture.controller.currentTrack?.artist == "Juno Reyes")
        _ = try fixture.audio.render(frames: 99_225)
        try await fixture.audio.prepareForRendering()

        #expect(fixture.controller.currentTrack?.id == "b")
        #expect(fixture.controller.currentTrack?.artist == "Juno Reyes & Ada Mirren")
        #expect(await resolver.requests == ["a", "b"])
    }
}
