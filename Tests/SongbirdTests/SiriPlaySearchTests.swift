import Foundation
import ServerKit
import Testing

struct SiriPlaySearchTests {
    @Test(arguments: [
        SiriMediaQuery(), SiriMediaQuery(kind: .song), SiriMediaQuery(kind: .playlist, name: " \n "),
        SiriMediaQuery(name: "music"), SiriMediaQuery(name: "some music"), SiriMediaQuery(name: "my music"),
        SiriMediaQuery(name: "something"), SiriMediaQuery(name: "anything"), SiriMediaQuery(name: "all my music"),
        SiriMediaQuery(name: "my library"), SiriMediaQuery(name: "Your music"),
        SiriMediaQuery(kind: .song, name: "my music"),
        SiriMediaQuery(name: "  MY   MUSIC!  "),
    ])
    func genericRequestsResumeAPausedQueueOrShuffleSongs(_ query: SiriMediaQuery) {
        #expect(SiriPlaySearch(query, hasPausedQueue: true) == .resume)
        #expect(SiriPlaySearch(query, hasPausedQueue: false) == .shuffleLibrary)
    }

    @Test func musicWithoutANameUsesTheLibrary() {
        // SiriKit's .music and .unknown media types are copied as .unspecified.
        let query = SiriMediaQuery(kind: .unspecified)
        #expect(SiriPlaySearch(query, hasPausedQueue: false) == .shuffleLibrary)
        #expect(SiriPlaySearch(query, hasPausedQueue: true) == .resume)
    }

    @Test(arguments: [
        "favorites", "my favorites", "favorite songs", "my favorite songs", "my favourite songs",
        "liked songs", "my liked songs", "starred songs", "my starred songs", "saved songs",
        "  MY LIKED SONGS!  ",
    ])
    func favoritesMeanStarredSongsEvenWithAPausedQueue(_ name: String) {
        for kind in [SiriMediaQuery.Kind.unspecified, .song, .playlist] {
            let query = SiriMediaQuery(kind: kind, name: name)
            #expect(SiriPlaySearch(query, hasPausedQueue: false) == .favorites)
            #expect(SiriPlaySearch(query, hasPausedQueue: true) == .favorites)
        }
    }

    @Test(arguments: [
        SiriMediaQuery(kind: .song, name: "Northbound"),
        SiriMediaQuery(kind: .song, name: "Something", artist: "The Tidelines"),
        SiriMediaQuery(kind: .song, name: "Music", album: "Open Roads"),
        SiriMediaQuery(kind: .album, name: "My Music"),
        SiriMediaQuery(kind: .artist, name: "Favorites"),
        SiriMediaQuery(kind: .playlist, name: "Music"),
        SiriMediaQuery(kind: .playlist, name: "My Favorites 2026"),
        SiriMediaQuery(kind: .genre, name: "Music"),
        SiriMediaQuery(name: "my music", artist: "Juno Reyes"),
        SiriMediaQuery(name: "favorites", album: "Open Roads"),
        SiriMediaQuery(name: "some music", genres: ["Jazz"]),
        SiriMediaQuery(artist: "Juno Reyes"), SiriMediaQuery(album: "Open Roads"),
        SiriMediaQuery(genres: ["Jazz"]), SiriMediaQuery(name: "Something Else"),
    ])
    func namedOrQualifiedRequestsStillSearchForAnItem(_ query: SiriMediaQuery) {
        #expect(SiriPlaySearch(query, hasPausedQueue: true) == .specificItem)
        #expect(SiriPlaySearch(query, hasPausedQueue: false) == .specificItem)
    }

    @Test func currentlyPlayingReferencesResumeRatherThanSearch() {
        let query = SiriMediaQuery(kind: .song, name: "Northbound", meansNowPlaying: true)
        #expect(SiriPlaySearch(query, hasPausedQueue: true) == .resume)
        // Playback falls back to library shuffle if the referenced queue no longer exists.
        #expect(SiriPlaySearch(query, hasPausedQueue: false) == .resume)
    }

    @Test(arguments: [
        SiriPlayIdentifier.yourMusic, .favorites, .media(.resume), .media(.library),
        .media(.song("song-1")), .media(.album("album-1")), .media(.artist("artist-1")),
        .media(.playlist("favorites")), .media(.genre("Jazz")), .media(.song("ext-provider-song-a:b")),
    ])
    func resolvedItemsSurviveSiriDroppingTheSearch(_ identifier: SiriPlayIdentifier) {
        #expect(SiriPlayIdentifier(identifier.rawValue) == identifier)
    }

    @Test func collectionsHaveDistinctIdentifiersFromServerItems() {
        #expect(SiriPlayIdentifier.favorites.rawValue != SiriPlayIdentifier.media(.playlist("favorites")).rawValue)
        #expect(SiriPlayIdentifier.yourMusic.rawValue != SiriPlayIdentifier.media(.song("your-music")).rawValue)
        #expect(SiriPlayIdentifier("favorites") == .favorites)
        #expect(SiriPlayIdentifier("your-music") == .yourMusic)
        for invalid in [nil, "", "song:", "station:1", "favorites:1"] {
            #expect(SiriPlayIdentifier(invalid) == nil)
        }
    }

    @Test func resumingTheResolvedCurrentSongKeepsItsQueue() {
        let song = SiriPlayIdentifier.media(.song("song-1"))
        #expect(song.resumingCurrentSong("song-1", whenRequested: true) == .media(.resume))
        #expect(song.resumingCurrentSong("song-1", whenRequested: false) == song)
        #expect(song.resumingCurrentSong("song-2", whenRequested: true) == song)
        #expect(song.resumingCurrentSong(nil, whenRequested: true) == song)
        #expect(SiriPlayIdentifier.favorites.resumingCurrentSong("song-1", whenRequested: true) == .favorites)
    }
}
