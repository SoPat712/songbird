import Foundation
import ServerKit
import SongbirdModels
import Testing

@MainActor
struct ArtistSongsTests {
    private let credit = ArtistSongCredit(name: "Lena Hart", ids: ["lib-1", "ext-deezer-artist-7"])

    private func song(
        _ id: String, _ title: String, artist: String = "Lena Hart", artistID: String? = "lib-1",
        album: String? = "First Light", disc: Int? = nil, track: Int? = nil, length: TimeInterval? = 200,
        featuring: [String] = []
    ) -> LibraryTrack {
        LibraryTrack(
            track: PlayableTrack(
                id: id, title: title, artist: artist, artistId: artistID, album: album, discNumber: disc,
                trackNumber: track, duration: length),
            featuring: featuring)
    }

    @Test func aSongIsTheArtistsByAnyOfTheirIDs() {
        #expect(credit.holds(song("a", "Tide", artistID: "ext-deezer-artist-7")))
        #expect(credit.holds(song("b", "Tide", artist: "LENA HART", artistID: nil)))
    }

    @Test func anotherArtistOfTheSameNameIsLeftOut() {
        #expect(!credit.holds(song("a", "Tide", artistID: "ext-deezer-artist-99")))
        #expect(!credit.holds(song("b", "Tide", artist: "Somebody Else", artistID: nil)))
    }

    @Test func aSongTheArtistIsAGuestOnCounts() {
        #expect(credit.holds(song("a", "Tide", artist: "Somebody Else, Lena Hart", artistID: "ext-deezer-artist-3")))
        #expect(
            credit.holds(
                song("b", "Tide", artist: "Somebody Else", artistID: "ext-deezer-artist-3", featuring: ["Lena Hart"])))
    }

    @Test func theSameSongFromTwoListsIsListedOnce() {
        let own = [song("lib", "Tide", length: 200)]
        let service = [
            song("ext-1", "Tide", length: 201), song("ext-2", "Tide (Live)", length: 200),
            song("ext-3", "Tide", length: 260),
        ]
        #expect(ArtistSongsModel.merged([own, service]).map(\.id) == ["lib", "ext-2", "ext-3"])
    }

    @Test func twoSongsOfOneListStayTwoSongs() {
        let own = [song("a", "Intro", length: 60), song("b", "Intro", length: 60)]
        #expect(ArtistSongsModel.merged([own]).map(\.id) == ["a", "b"])
    }

    @Test func theTitleItselfComesBeforeItsVersionsAndAnAlbumOfThatName() {
        let model = ArtistSongsModel()
        let listed = [
            song("album", "Other", album: "Tide"), song("remix", "Tide (Night Remix)"), song("longer", "Tidewater"),
            song("title", "Tide"), song("no", "Harbor"),
        ]
        #expect(model.matches("tide", in: listed).map(\.id) == ["title", "longer", "remix", "album"])
        #expect(model.matches("  ", in: listed).map(\.id) == listed.map(\.id))
        #expect(model.matches("night ti", in: listed).map(\.id) == ["remix"])
    }

    @Test func accentsAndCaseDoNotMatterWhenFinding() {
        let model = ArtistSongsModel()
        #expect(model.matches("tous les memes", in: [song("a", "Tous Les Mêmes")]).map(\.id) == ["a"])
    }

    @Test func songsAreSortedByTitleAndByTheirPlaceOnTheAlbum() {
        let songs = [
            song("1", "Zest", album: "B", track: 1), song("2", "Amber", album: nil, track: 1),
            song("3", "Moss", album: "A", disc: 2, track: 1), song("4", "Fern", album: "A", track: 9),
        ]
        #expect(ArtistSongSort.popular.sorted(songs).map(\.id) == ["1", "2", "3", "4"])
        #expect(ArtistSongSort.title.sorted(songs).map(\.id) == ["2", "4", "3", "1"])
        #expect(ArtistSongSort.album.sorted(songs).map(\.id) == ["4", "3", "1", "2"])
    }

    @Test func anArtistPageNamesItsServicesAndTopSongs() throws {
        let data = Data(
            """
            {"page": {"complete": true, "ids": ["art_1", "art_2"],
            "artist": {"id": "art_1", "name": "Lena Hart", "libraryId": "lib-1"},
            "services": [{"id": "art_2", "name": "Lena Hart", "aliases": ["ext-deezer-artist-7"],
            "provider": {"id": "deezer", "name": "Deezer"}, "by": "songs"}]}}
            """.utf8)
        let connection = JellyfinConnection(
            baseURL: try #require(URL(string: "https://jfm.example.com")), authorization: "authorization",
            deviceId: "device", userId: "user", isAllstarr: true)
        let page = try #require(try AllstarrService.artistPage(from: data, connection: connection))
        #expect(page.artistIDs == ["art_1", "art_2", "lib-1", "ext-deezer-artist-7"])
        #expect(page.services.map(\.artistID) == ["ext-deezer-artist-7"])
        #expect(page.services.map(\.source) == ["deezer"])
        #expect(page.topSongs.isEmpty)
    }
}
