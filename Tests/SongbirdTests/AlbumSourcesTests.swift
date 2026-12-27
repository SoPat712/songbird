import Foundation
import ServerKit
import SongbirdModels
import Testing

struct AlbumSourcesTests {
    private static let album = AlbumSummary(id: "album-1", title: "Paper Moons", artist: "Juno Reyes")

    private static func song(_ id: String, track: Int) -> LibraryTrack {
        LibraryTrack(
            track: PlayableTrack(
                id: id, title: id, artist: "Juno Reyes", discNumber: 1, trackNumber: track, duration: 100)
        )
    }

    private static func detail(_ tracks: [LibraryTrack]) -> AlbumDetail {
        AlbumDetail(
            summary: album, genres: [], songCount: tracks.count, totalDuration: Double(tracks.count) * 100,
            playCount: 0, quality: nil, releaseDate: nil, label: nil, tracks: tracks, moreFromArtist: [])
    }

    private static let service = AllstarrAlbumTwins.Twin(
        id: "alb_1", pageID: "ext-deezer-album-1", title: "Paper Moons")

    @Test func missingSongsJoinInAlbumOrder() {
        let twins = AllstarrAlbumTwins(
            serviceAlbum: Self.service, missingSongs: [Self.song("ext-1", track: 1), Self.song("ext-3", track: 3)])
        let whole = twins.wholeAlbum(Self.detail([Self.song("own-2", track: 2)]))
        #expect(whole.tracks.map(\.id) == ["ext-1", "own-2", "ext-3"])
        #expect(whole.songCount == 3)
        #expect(whole.totalDuration == 300 && whole.knownDuration == 300)
    }

    @Test func aSongWithoutALengthLeavesTheAlbumsUnknown() {
        var unmeasured = Self.song("ext-1", track: 1)
        unmeasured.track.duration = nil
        let twins = AllstarrAlbumTwins(serviceAlbum: Self.service, missingSongs: [unmeasured])
        let whole = twins.wholeAlbum(Self.detail([Self.song("own-2", track: 2)]))
        #expect(whole.songCount == 2)
        #expect(whole.knownDuration == nil)
    }

    /// A song the library already lists was counted twice in the source menu but shown once on the page.
    @Test func theMenuCountsTheSongsThePageShows() {
        let twins = AllstarrAlbumTwins(
            serviceAlbum: Self.service, missingSongs: [Self.song("own-1", track: 1), Self.song("ext-2", track: 2)])
        let library = Self.detail([Self.song("own-1", track: 1)])
        let origin = AlbumSourceOrigin(accountID: nil, summary: Self.album, library: library, twins: twins)
        #expect(origin.librarySongCount == 1)
        #expect(origin.wholeSongCount == 2)
        #expect(origin.wholeSongCount == twins.wholeAlbum(library).tracks.count)
    }

    /// Songs of an album nothing proves aren't shown, so they aren't counted either.
    @Test func songsWithoutAProvenAlbumStayOut() {
        let twins = AllstarrAlbumTwins(missingSongs: [Self.song("ext-2", track: 2)])
        let library = Self.detail([Self.song("own-1", track: 1)])
        #expect(twins.wholeAlbum(library) == library)
        let origin = AlbumSourceOrigin(accountID: nil, summary: Self.album, library: library, twins: twins)
        #expect(origin.wholeSongCount == 1)
    }

    @Test func countsStayUnknownUntilTheLibrarysAlbumLoads() {
        let origin = AlbumSourceOrigin(
            accountID: nil, summary: Self.album, library: nil, twins: AllstarrAlbumTwins(serviceAlbum: Self.service))
        #expect(origin.librarySongCount == nil && origin.wholeSongCount == nil)
    }

    private static func server(isAllstarr: Bool = true) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "https://jfm.example.com")!, authorization: "test-authorization",
            deviceId: "device-1", userId: "user-1", isAllstarr: isAllstarr)
    }

    private static func capabilities(search: Bool = true) -> AllstarrCapabilities {
        AllstarrCapabilities(
            serverVersion: "test", apiVersion: 1, features: ["search": search, "albumTwins": true])
    }

    /// The Search page asks the services only on an allstarr server that announces its search, and offline it looks
    /// through the phone alone.
    @Test func moreIsSearchedForOnlyWhereTheServicesAreAsked() {
        func words(
            _ connection: JellyfinConnection?, _ capabilities: AllstarrCapabilities?, isOffline: Bool = false
        ) -> String? {
            AlbumSourceChoices.moreSearch(
                for: Self.album, connection: connection, capabilities: capabilities, isOffline: isOffline)
        }
        #expect(words(Self.server(), Self.capabilities()) == "Paper Moons Juno Reyes")
        #expect(words(Self.server(), Self.capabilities(), isOffline: true) == nil)
        #expect(words(Self.server(), Self.capabilities(search: false)) == nil)
        #expect(words(Self.server(), nil) == nil)
        #expect(words(Self.server(isAllstarr: false), nil) == nil)
        // A capability left over from another server doesn't make a plain one search the services.
        #expect(words(Self.server(isAllstarr: false), Self.capabilities()) == nil)
        #expect(words(nil, nil) == nil)
    }

    @Test func theAlbumIsSearchedForWithItsArtist() {
        func words(_ title: String, by artist: String) -> String? {
            AlbumSourceChoices.searchWords(for: AlbumSummary(id: "album-1", title: title, artist: artist))
        }
        #expect(words("Fields", by: "Low Hum") == "Fields Low Hum")
        #expect(words(" Fields ", by: "") == "Fields")
        #expect(words("Fields", by: "<Unknown>") == "Fields")
        // Named after its artist, the album would be asked for by the same word twice.
        #expect(words("Beyoncé", by: "BEYONCE") == "Beyoncé")
        #expect(words("<Unknown>", by: "Low Hum") == nil)
        #expect(words("", by: "Low Hum") == nil)
        // The server refuses more than 200 characters.
        let long = String(repeating: "a", count: 195)
        #expect(words(long, by: "Hum") == long + " Hum")
        #expect(words(long, by: "Low Hum") == long)
    }

    /// Without the search the line is a menu only for another source or version its page can open, as before.
    @Test func theSourceLineIsAMenuOnlyWithSomethingToChoose() {
        let unopenable = AllstarrAlbumTwins(couldBe: [.init(id: "alb_2", title: "Paper Moons")])
        #expect(!AlbumSourceChoices.offersChoices(nil, moreSearch: nil))
        #expect(!AlbumSourceChoices.offersChoices(AllstarrAlbumTwins(), moreSearch: nil))
        #expect(!AlbumSourceChoices.offersChoices(unopenable, moreSearch: nil))
        #expect(AlbumSourceChoices.offersChoices(AllstarrAlbumTwins(serviceAlbum: Self.service), moreSearch: nil))
        #expect(AlbumSourceChoices.offersChoices(AllstarrAlbumTwins(couldBe: [Self.service]), moreSearch: nil))
        #expect(AlbumSourceChoices.offersChoices(nil, moreSearch: "Paper Moons Juno Reyes"))
        #expect(AlbumSourceChoices.offersChoices(unopenable, moreSearch: "Paper Moons Juno Reyes"))
    }
}
