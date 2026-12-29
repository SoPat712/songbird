import Foundation
import ServerKit
import SongbirdModels
import Testing

struct AlbumSourcesTests {
    private static let album = AlbumSummary(id: "album-1", title: "Paper Moons", artist: "Juno Reyes")

    private static func song(_ id: String, title: String? = nil, track: Int) -> LibraryTrack {
        LibraryTrack(
            track: PlayableTrack(
                id: id, title: title ?? id, artist: "Juno Reyes", discNumber: 1, trackNumber: track, duration: 100)
        )
    }

    private static func detail(_ tracks: [LibraryTrack]) -> AlbumDetail {
        AlbumDetail(
            summary: album, genres: [], songCount: tracks.count, totalDuration: Double(tracks.count) * 100,
            playCount: 0, quality: nil, releaseDate: nil, label: nil, tracks: tracks, moreFromArtist: [])
    }

    private static let service = AllstarrAlbumTwins.Twin(
        id: "alb_1", pageID: "ext-deezer-album-1", title: "Paper Moons")

    /// The media server stands first, and a service reached two ways once.
    @Test func everyPlaceIsNamedOnce() {
        func provider(_ id: String, _ name: String) -> AllstarrProvider {
            AllstarrProvider(id: id, name: name, iconURL: nil, isNamedByServer: false)
        }
        func version(_ id: String, _ provider: AllstarrProvider) -> AllstarrAlbumTwins.Twin {
            AllstarrAlbumTwins.Twin(id: id, pageID: "ext-\(id)", title: "Paper Moons", provider: provider)
        }
        let twins = AllstarrAlbumTwins(versions: [
            version("1", provider("deezer", "Deezer")), version("2", provider("relay-deezer", "Deezer")),
            version("3", provider("tidal", "Tidal")),
        ])
        let library = provider("jellyfin", "Jellyfin")
        #expect(twins.places(library: library).map(\.name) == ["Jellyfin", "Deezer", "Tidal"])
        #expect(twins.places(library: nil).map(\.name) == ["Deezer", "Tidal"])
        #expect(AllstarrAlbumTwins().places(library: library).map(\.id) == ["jellyfin"])
    }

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

    /// allstarr can join a missing song into the album's own list under another service's id than it names it by. The
    /// album then listed it twice.
    @Test func aSongJoinedUnderAnotherIDIsListedOnce() {
        let twins = AllstarrAlbumTwins(
            serviceAlbum: Self.service,
            missingSongs: [
                Self.song("ext-allstarr-song-2", title: "Déjà Vu (feat. Mira Lund)", track: 2),
                Self.song("ext-allstarr-song-3", title: "Harbor", track: 3),
                Self.song("ext-allstarr-song-4", title: "Deja Vu", track: 4),
            ])
        let whole = twins.wholeAlbum(
            Self.detail([
                Self.song("own-1", title: "Paper", track: 1),
                Self.song("ext-deezer-song-2", title: "Deja vu", track: 2),
                Self.song("own-3", title: "Lanterns", track: 3),
            ]))
        #expect(
            whole.tracks.map(\.id) == [
                "own-1", "ext-deezer-song-2", "own-3", "ext-allstarr-song-3", "ext-allstarr-song-4",
            ])
    }

    /// The media server's own songs stay a list of their own when allstarr joined others into its answer.
    @Test func songsJoinedByTheServerArentTheLibrarys() {
        let library = Self.detail([Self.song("own-1", track: 1), Self.song("ext-deezer-song-2", track: 2)])
        #expect(library.libraryOnly.tracks.map(\.id) == ["own-1"])
        #expect(library.libraryOnly.songCount == 1 && library.libraryOnly.totalDuration == 100)
        #expect(library.joinedSongs.map(\.id) == ["ext-deezer-song-2"])
        let origin = AlbumSourceOrigin(
            accountID: nil, summary: Self.album, library: library, twins: AllstarrAlbumTwins(serviceAlbum: Self.service)
        )
        #expect(origin.librarySongCount == 1 && origin.wholeSongCount == 2)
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
