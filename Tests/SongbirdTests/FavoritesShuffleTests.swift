import Foundation
import SongbirdModels
import Testing

@MainActor
struct FavoritesShuffleTests {
    private func track(_ id: String) -> PlayableTrack { PlayableTrack(id: id, title: id, artist: "Artist") }

    @Test func theShuffleDrawsFromEveryFavoriteNotOnlyThoseOnThePage() async {
        var asked: [Int] = []
        let tracks = await FavoritesShuffle.tracks(
            loaded: [track("a"), track("b")], nextStartIndex: 2, total: 5
        ) { offset in
            asked.append(offset)
            // The second page repeats a song already on the page; it isn't queued twice.
            return offset == 2 ? [track("c"), track("b")] : [track("e")]
        }
        #expect(tracks.map(\.id) == ["a", "b", "c", "e"])
        #expect(asked == [2, 4])
    }

    @Test func aPageThatFailsOrIsEmptyEndsTheFetchWithWhatThereIs() async {
        struct Failure: Error {}
        let failed = await FavoritesShuffle.tracks(loaded: [track("a")], nextStartIndex: 1, total: 400) { _ in
            throw Failure()
        }
        #expect(failed.map(\.id) == ["a"])
        let empty = await FavoritesShuffle.tracks(loaded: [track("a")], nextStartIndex: 1, total: 400) { _ in [] }
        #expect(empty.map(\.id) == ["a"])
        // Everything already on the page: nothing is asked.
        let whole = await FavoritesShuffle.tracks(loaded: [track("a")], nextStartIndex: 1, total: 1) { _ in
            Issue.record("No page expected")
            return []
        }
        #expect(whole.count == 1)
    }

    private func song(
        _ id: String, _ title: String, artist: String = "Artist", album: String? = nil, disc: Int? = nil,
        number: Int? = nil,
        favorited: Date? = nil, added: Date? = nil
    ) -> LibraryTrack {
        LibraryTrack(
            track: PlayableTrack(
                id: id, title: title, artist: artist, album: album, discNumber: disc, trackNumber: number),
            favoritedAt: favorited, dateAdded: added
        )
    }

    private func day(_ number: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(number) * 86_400) }

    @Test func favoritesByTitleCompareAsALibraryListDoes() {
        let songs = [song("ten", "Song 10"), song("b", "beta"), song("two", "Song 2"), song("a", "Alpha")]
        #expect(FavoritesSort.title.ordered(songs) { $0 }.map(\.id) == ["a", "b", "two", "ten"])
    }

    @Test func favoritesByArtistKeepAnAlbumTogetherInItsOwnOrder() {
        let songs = [
            song("z", "Zed", artist: "Low Hum", album: "Fields", number: 1),
            song("second", "Apple", artist: "Juno Reyes", album: "Paper Moons", number: 2),
            song("first", "Zebra", artist: "Juno Reyes", album: "Paper Moons", number: 1),
            song("single", "Middle", artist: "Juno Reyes"),
        ]
        // The artist's album in track order, then the song with no album named.
        #expect(FavoritesSort.artist.ordered(songs) { $0 }.map(\.id) == ["first", "second", "single", "z"])
    }

    @Test func favoritesByAlbumGoByDiscAndTrackAndPutSongsWithoutAnAlbumLast() {
        let songs = [
            song("loose", "Aardvark"),
            song("d2", "Opening", album: "Ember Season", disc: 2, number: 1),
            song("d1b", "Closer", album: "Ember Season", disc: 1, number: 2),
            song("d1a", "Intro", album: "Ember Season", disc: 1, number: 1),
            song("other", "Only", album: "Atlas", number: 1),
        ]
        #expect(FavoritesSort.album.ordered(songs) { $0 }.map(\.id) == ["other", "d1a", "d1b", "d2", "loose"])
    }

    @Test func songsThatTieKeepTheOrderTheyCameInAndOtherFavoritesFollowTheSongs() {
        let items: [(String, LibraryTrack?)] = [
            ("album", nil), ("later", song("later", "Same")), ("artist", nil), ("earlier", song("earlier", "Same")),
        ]
        #expect(FavoritesSort.title.ordered(items) { $0.1 }.map { $0.0 } == ["later", "earlier", "album", "artist"])
    }

    /// A star with its date is newer than any star from before the server kept dates, whatever the day
    /// that song's file joined the library; those older stars follow by the file's day.
    @Test func recentlyFavoritedPutsTheNewestStarFirstAndOlderStarsAfterByTheFilesDay() {
        let songs = [
            song("old-star-new-file", "A", added: day(900)),
            song("starred-first", "B", favorited: day(500), added: day(100)),
            song("old-star-old-file", "C", added: day(50)),
            song("starred-last", "D", favorited: day(700), added: day(10)),
            song("no-dates-z", "Zed"),
            song("no-dates-a", "Able"),
        ]
        #expect(
            FavoritesSort.recent.ordered(songs) { $0 }.map(\.id) == [
                "starred-last", "starred-first", "old-star-new-file", "old-star-old-file", "no-dates-a", "no-dates-z",
            ])
        // Two stars set at the same moment go by title, not by their files' days.
        let together = [
            song("b", "Beta", favorited: day(5), added: day(9)), song("a", "Alpha", favorited: day(5), added: day(1)),
        ]
        #expect(FavoritesSort.recent.ordered(together) { $0 }.map(\.id) == ["a", "b"])
    }

    /// A plain Jellyfin server keeps no day for a star: the order isn't offered there, and a remembered
    /// "Recently favorited" shows the list by title until a list has the dates.
    @Test func recentlyFavoritedIsOfferedOnlyWhereAStarSaysWhenItWasSet() {
        let undated = [song("a", "A", added: day(1)), song("b", "B")]
        let without = FavoritesSort.choices(for: undated) { $0 }
        #expect(without == [.title, .artist, .album])
        #expect(FavoritesSort.recent.resolved(among: without) == .title)
        #expect(FavoritesSort.album.resolved(among: without) == .album)
        let with = FavoritesSort.choices(for: undated + [song("c", "C", favorited: day(2))]) { $0 }
        #expect(with == [.title, .artist, .album, .recent])
        #expect(FavoritesSort.recent.resolved(among: with) == .recent)
        #expect(FavoritesSort.choices(for: [(String, LibraryTrack?)]()) { $0.1 } == [.title, .artist, .album])
    }

    /// The saved list (offline, and the quick copy) keeps both dates and the genres; one saved by an earlier build
    /// has none of them and still opens.
    @Test func aSavedFavoriteKeepsItsDatesAndAnOlderSavedOneStillOpens() throws {
        var favorite = song("a", "A", favorited: day(3), added: day(1))
        favorite.genres = ["Folk"]
        let saved = try JSONEncoder().encode(favorite.snapshot)
        let restored = LibraryTrack(snapshot: try JSONDecoder().decode(CachedSong.self, from: saved))
        #expect(restored.favoritedAt == day(3))
        #expect(restored.dateAdded == day(1))
        #expect(restored.genres == ["Folk"])
        var fields = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        fields["favoritedAt"] = nil
        fields["dateAdded"] = nil
        fields["genres"] = nil
        let older = LibraryTrack(
            snapshot: try JSONDecoder().decode(CachedSong.self, from: JSONSerialization.data(withJSONObject: fields)))
        #expect(older.id == "a")
        #expect(older.favoritedAt == nil && older.dateAdded == nil && older.genres.isEmpty)
    }
}
