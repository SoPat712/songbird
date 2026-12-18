import Foundation
import PlaybackEngine
import ServerKit
import SongbirdModels
import Testing

struct SiriMediaTests {
    // MARK: Requests

    @Test func bareRequestsResumeTheQueueOrShuffleTheLibrary() {
        #expect(SiriMediaQuery().isBare)
        #expect(SiriMediaQuery(kind: .song).isBare)
        #expect(SiriMediaQuery(kind: .playlist, name: "  ").isBare)
        #expect(SiriMediaQuery(kind: .song, name: "Northbound", meansNowPlaying: true).isBare)
        #expect(!SiriMediaQuery(name: "Northbound").isBare)
        #expect(!SiriMediaQuery(genres: ["Jazz"]).isBare)
    }

    @Test func targetsFollowWhatWasNamed() {
        #expect(SiriMediaQuery(kind: .artist, name: "Juno Reyes").target == .init(kind: .artist, term: "Juno Reyes"))
        #expect(SiriMediaQuery(kind: .artist, artist: "Juno Reyes").target == .init(kind: .artist, term: "Juno Reyes"))
        #expect(SiriMediaQuery(kind: .album, album: "Open Roads").target == .init(kind: .album, term: "Open Roads"))
        #expect(
            SiriMediaQuery(kind: .song, name: "Northbound", artist: "Juno Reyes").target
                == .init(kind: .song, term: "Northbound"))
        // "Play songs from Open Roads", "play music by Juno Reyes", "play some jazz".
        #expect(SiriMediaQuery(kind: .song, album: "Open Roads").target == .init(kind: .album, term: "Open Roads"))
        #expect(SiriMediaQuery(artist: "Juno Reyes").target == .init(kind: .artist, term: "Juno Reyes"))
        #expect(SiriMediaQuery(genres: ["Jazz"]).target == .init(kind: .genre, term: "Jazz"))
        #expect(SiriMediaQuery(kind: .genre, name: "Jazz").target == .init(kind: .genre, term: "Jazz"))
        #expect(SiriMediaQuery(kind: .playlist, artist: "Juno Reyes").target == nil)
    }

    @Test(arguments: [
        SiriMediaIdentifier.song("song-1"), .album("album-1"), .artist("artist-1"), .playlist("playlist-1"),
        .genre("Hip-Hop"), .resume, .library, .song("ext-provider-song-a:b"),
    ])
    func identifiersRoundTrip(_ identifier: SiriMediaIdentifier) {
        #expect(SiriMediaIdentifier(identifier.rawValue) == identifier)
    }

    @Test func identifiersEncodeKindAndID() {
        #expect(SiriMediaIdentifier.album("album-1").rawValue == "album:album-1")
        #expect(
            SiriMediaIdentifier(.playlist(PlaylistSummary(id: "gym", name: "Gym", songCount: 3, duration: 0)))
                == .playlist("gym"))
        #expect(
            SiriMediaIdentifier(.song(LibraryTrack(track: PlayableTrack(id: "s", title: "S", artist: "A"))))
                == .song("s"))
        for invalid in [nil, "", "song", "song:", "station:1", "apple-music:123"] {
            #expect(SiriMediaIdentifier(invalid) == nil)
        }
    }

    @Test func queueLocationsMapToPlayNowNextAndLast() {
        #expect(SiriQueueLocation.unspecified.placement == .replace)
        #expect(SiriQueueLocation.now.placement == .replace)
        #expect(SiriQueueLocation.next.placement == .playNext)
        #expect(SiriQueueLocation.later.placement == .playLast)
        #expect(SiriRepeat.unspecified.mode == nil)
        #expect(SiriRepeat.off.mode == .off)
        #expect(SiriRepeat.all.mode == .all)
        #expect(SiriRepeat.one.mode == .one)
    }

    // MARK: Names

    @Test func namesFoldCasePunctuationAccentsAndALeadingThe() {
        #expect(SiriMediaMatching.normalized("The Tidelines") == "tidelines")
        #expect(SiriMediaMatching.normalized("Beyoncé") == "beyonce")
        #expect(SiriMediaMatching.normalized("AC/DC") == "ac dc")
        #expect(SiriMediaMatching.normalized("Don’t Stop") == "dont stop")
        #expect(SiriMediaMatching.normalized("Rock & Roll") == "rock and roll")
        #expect(SiriMediaMatching.normalized("  Half   Moon Bay! ") == "half moon bay")
        #expect(SiriMediaMatching.normalized("The") == "the")
    }

    @Test func closenessRanksExactBeforeLooserMatches() {
        #expect(SiriMediaMatching.closeness(of: "The Tidelines", to: "tidelines") == .exact)
        #expect(SiriMediaMatching.closeness(of: "Northbound (2024 Remaster)", to: "northbound") == .core)
        #expect(SiriMediaMatching.closeness(of: "Northbound [E]", to: "Northbound") == .core)
        #expect(SiriMediaMatching.closeness(of: "Northbound - Live", to: "Northbound") == .core)
        #expect(SiriMediaMatching.closeness(of: "Two Moons (feat. Ada Mirren)", to: "two moons") == .core)
        #expect(SiriMediaMatching.closeness(of: "Daft Punk", to: "daftpunk") == .core)
        #expect(SiriMediaMatching.closeness(of: "Half Moon Bay Sessions", to: "half moon bay") == .prefix)
        #expect(SiriMediaMatching.closeness(of: "Live at Half Moon Bay", to: "half moon bay") == .contains)
        #expect(SiriMediaMatching.closeness(of: "Moon Bay Half", to: "half moon bay") == .words)
        #expect(SiriMediaMatching.closeness(of: "Paper Moons", to: "northbound") == .none)
        // A short name inside a long request isn't a match.
        #expect(SiriMediaMatching.closeness(of: "A", to: "a day in the life") == .none)
    }

    // MARK: Ranking

    @Test func exactNamesWinThenTheLibraryBeforeAllstarr() {
        let results: [SearchHit] = [
            song("lib-loose", "Northbound Train", "Juno Reyes"),
            song("ext-provider-song-1", "Northbound", "Juno Reyes"),
            song("lib-exact", "Northbound", "Juno Reyes"),
        ]
        let ranked = SiriMediaMatching.rank(
            results, for: SiriMediaQuery(kind: .song, name: "northbound"), allowsAllstarr: true)
        #expect(ranked.map(\.id) == ["song-lib-exact", "song-ext-provider-song-1", "song-lib-loose"])
    }

    @Test func allstarrSourcesFillInWhatTheLibraryLacks() {
        let results: [SearchHit] = [
            song("lib", "Northbound Train", "Juno Reyes"),
            song("ext-provider-song-1", "Northbound", "Juno Reyes"),
        ]
        let query = SiriMediaQuery(kind: .song, name: "Northbound")
        #expect(
            SiriMediaMatching.rank(results, for: query, allowsAllstarr: true).first?.id == "song-ext-provider-song-1")
    }

    @Test func plainServersNeverOfferAllstarrSources() {
        let results: [SearchHit] = [
            song("ext-provider-song-1", "Northbound", "Juno Reyes"),
            .album(AlbumSummary(id: "ext-provider-album-1", title: "Northbound", artist: "Juno Reyes")),
        ]
        #expect(SiriMediaMatching.rank(results, for: SiriMediaQuery(name: "Northbound"), allowsAllstarr: false).isEmpty)
        #expect(SiriMediaMatching.isAllstarrSource("ext-provider-song-1"))
        #expect(!SiriMediaMatching.isAllstarrSource("0f8d2c"))
    }

    @Test func theNamedArtistOutranksTheSameTitleByAnother() {
        let results: [SearchHit] = [
            song("other", "Two Moons", "Vale Static"),
            song("live", "Two Moons (Live)", "Juno Reyes & Ada Mirren"),
            song("ext-provider-song-2", "Two Moons", "Juno Reyes"),
        ]
        let query = SiriMediaQuery(kind: .song, name: "Two Moons", artist: "Juno Reyes")
        #expect(
            SiriMediaMatching.rank(results, for: query, allowsAllstarr: true).map(\.id) == [
                "song-live", "song-ext-provider-song-2", "song-other",
            ])
    }

    @Test func theNamedAlbumPicksAmongSongsOfOneTitle() {
        let results: [SearchHit] = [
            song("single", "Northbound", "Juno Reyes", album: "Northbound - Single"),
            song("album", "Northbound", "Juno Reyes", album: "Open Roads"),
        ]
        let query = SiriMediaQuery(kind: .song, name: "Northbound", album: "Open Roads")
        #expect(SiriMediaMatching.rank(results, for: query, allowsAllstarr: false).first?.id == "song-album")
    }

    @Test func theAskedForKindComesFirst() {
        let results: [SearchHit] = [
            song("song", "Open Roads", "Juno Reyes"),
            .album(AlbumSummary(id: "album", title: "Open Roads Deluxe", artist: "Juno Reyes")),
            .playlist(PlaylistSummary(id: "playlist", name: "Open Roads", songCount: 4, duration: 0)),
        ]
        let album = SiriMediaMatching.rank(
            results, for: SiriMediaQuery(kind: .album, name: "Open Roads"), allowsAllstarr: false)
        #expect(album.first?.id == "album-album")
        let playlist = SiriMediaMatching.rank(
            results, for: SiriMediaQuery(kind: .playlist, name: "open roads"), allowsAllstarr: false)
        #expect(playlist.first?.id == "playlist-playlist")
        // Without a kind, exact names tie and Search's order decides: artists, albums, songs, playlists.
        let any = SiriMediaMatching.rank(results, for: SiriMediaQuery(name: "Open Roads"), allowsAllstarr: false)
        #expect(any.map(\.id) == ["song-song", "playlist-playlist", "album-album"])
    }

    @Test func artistRequestsMatchArtistNames() {
        let results: [SearchHit] = [
            .album(AlbumSummary(id: "album", title: "The Tidelines Live", artist: "The Tidelines")),
            .artist(ArtistSummary(id: "artist", name: "The Tidelines")),
        ]
        let ranked = SiriMediaMatching.rank(
            results, for: SiriMediaQuery(kind: .artist, artist: "tidelines"), allowsAllstarr: false)
        #expect(ranked.first?.id == "artist-artist")
    }

    @Test func unrelatedResultsAreDropped() {
        let results: [SearchHit] = [song("1", "Paper Moons", "Juno Reyes")]
        #expect(SiriMediaMatching.rank(results, for: SiriMediaQuery(name: "Northbound"), allowsAllstarr: true).isEmpty)
        #expect(SiriMediaMatching.rank(results, for: SiriMediaQuery(), allowsAllstarr: true).isEmpty)
        #expect(SiriMediaMatching.rank(results, for: SiriMediaQuery(genres: ["Jazz"]), allowsAllstarr: true).isEmpty)
    }

    @Test func genresPreferExactNames() {
        #expect(SiriMediaMatching.bestGenre(["Jazz Fusion", "Jazz", "Acid Jazz"], spoken: "jazz") == "Jazz")
        #expect(SiriMediaMatching.bestGenre(["Hip-Hop"], spoken: "hip hop") == "Hip-Hop")
        #expect(SiriMediaMatching.bestGenre(["Jazz Fusion", "Acid Jazz"], spoken: "jazz") == "Jazz Fusion")
        #expect(SiriMediaMatching.bestGenre(["Rock"], spoken: "jazz") == nil)
    }

    // MARK: Playlist destinations

    @Test func anExactPlaylistNameWins() {
        let playlists = [playlist("new", "Gym Mix"), playlist("gym", "Gym"), playlist("old", "gym!")]
        #expect(SiriPlaylistMatch(spoken: "gym", playlists: playlists) == .one(playlists[1]))
    }

    @Test func loosePlaylistMatchesAskWhich() {
        let playlists = [playlist("a", "Road Trip 2025"), playlist("b", "Road Trip Classics"), playlist("c", "Gym")]
        #expect(SiriPlaylistMatch(spoken: "road trip", playlists: playlists) == .several([playlists[0], playlists[1]]))
    }

    @Test func oneLooseMatchIsTheAnswer() {
        let playlists = [playlist("a", "Road Trip 2025"), playlist("c", "Gym")]
        #expect(SiriPlaylistMatch(spoken: "road trip", playlists: playlists) == .one(playlists[0]))
    }

    @Test func sameSoundingLooseMatchesGoToTheNewest() {
        let playlists = [playlist("new", "Road Trip 2025"), playlist("old", "Road-Trip 2025")]
        #expect(SiriPlaylistMatch(spoken: "road trip", playlists: playlists) == .one(playlists[0]))
    }

    @Test func noPlaylistMatchSaysSo() {
        #expect(SiriPlaylistMatch(spoken: "gym", playlists: [playlist("a", "Road Trip")]) == .missing)
        #expect(SiriPlaylistMatch(spoken: "gym", playlists: []) == .missing)
    }

    @Test func disambiguationIsCapped() {
        let playlists = (1...6).map { playlist("\($0)", "Focus \($0)") }
        #expect(SiriPlaylistMatch(spoken: "focus", playlists: playlists) == .several(Array(playlists.prefix(4))))
    }

    private func song(_ id: String, _ title: String, _ artist: String, album: String? = nil) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: title, artist: artist, album: album)))
    }

    private func playlist(_ id: String, _ name: String) -> PlaylistSummary {
        PlaylistSummary(id: id, name: name, songCount: 10, duration: 0)
    }
}
