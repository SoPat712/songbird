import Foundation
import SongbirdModels
import Testing

@testable import ServerKit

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

    /// Opened offline the page has the songs on the phone, and all of them once the server answers, in its order.
    @Test func aPageOpenedOfflineFillsUpWhenTheServerAnswers() async {
        var popular = song("2", "Harbour")
        popular.playCount = 9
        let library = InMemoryMusicLibrary(tracks: [song("1", "Lanterns"), popular, song("3", "Tidelight")])
        let account = LibrarySourceID(accountID: UUID(), musicConnection: nil)
        let page = ArtistSongsPage(
            artist: ArtistSummary(id: "lib-1", name: "Lena Hart"), topSongs: [song("3", "Tidelight")], services: [],
            credit: credit, source: account, isFromPhone: true)
        let model = ArtistSongsModel()

        await model.load(page, library: nil, source: account)
        #expect(model.songs.map(\.id) == ["3"] && !model.isLoading)

        await model.load(page, library: library, source: account)
        #expect(model.songs.map(\.id) == ["2", "1", "3"] && !model.hasError)

        // Without the server again, what was read stays.
        await model.load(page, library: nil, source: account)
        #expect(model.songs.map(\.id) == ["2", "1", "3"])
    }

    private let account = LibrarySourceID(accountID: UUID(), musicConnection: nil)

    private func page(
        top: [LibraryTrack] = [],
        services: [AllstarrArtistPage.Service] = [
            AllstarrArtistPage.Service(artistID: "ext-deezer-artist-7", source: "deezer")
        ]
    ) -> ArtistSongsPage {
        ArtistSongsPage(
            artist: ArtistSummary(id: "lib-1", name: "Lena Hart"), topSongs: top, services: services, credit: credit,
            source: account)
    }

    private func popular(_ id: String, _ title: String, length: TimeInterval = 200) -> LibraryTrack {
        song(id, title, artistID: "ext-deezer-artist-7", length: length)
    }

    /// The library's songs and a service's went into one list, where the same song counts as two.
    @Test func aSongOwnedAndPopularIsListedOnce() async {
        let library = InMemoryMusicLibrary(tracks: [
            song("lib-a", "Tide"), popular("ext-a", "Tide", length: 201), popular("ext-b", "Harbor"),
        ])
        let model = ArtistSongsModel()
        await model.load(page(), library: library, source: account)
        #expect(model.songs.map(\.id) == ["lib-a", "ext-b"] && !model.hasError)
    }

    @Test func aListThatIsNotWholeSaysSoAndReadsOnlyTheRestAgain() async {
        let tracks = [song("lib-a", "Tide"), popular("ext-b", "Harbor")]
        let model = ArtistSongsModel()
        await model.load(
            page(top: tracks), library: InMemoryMusicLibrary(tracks: tracks, silentArtists: ["lib-1"]), source: account)
        #expect(model.songs.map(\.id) == ["lib-a", "ext-b"] && model.hasError && !model.isLoading)

        await model.load(
            page(), library: InMemoryMusicLibrary(tracks: tracks, silentArtists: ["ext-deezer-artist-7"]),
            source: account)
        #expect(model.songs.map(\.id) == ["lib-a"] && model.hasError)

        await model.load(
            page(), library: InMemoryMusicLibrary(tracks: tracks, silentArtists: ["lib-1"]), source: account)
        #expect(model.songs.map(\.id) == ["lib-a", "ext-b"] && !model.hasError)
    }

    /// The page can be opened before the services have answered the artist's own page.
    @Test func aServiceThatIsKnownLaterAddsItsSongs() async {
        let library = InMemoryMusicLibrary(tracks: [song("lib-a", "Tide"), popular("ext-b", "Harbor")])
        let model = ArtistSongsModel()
        var opened = page(services: [])
        opened.credit = ArtistSongCredit(name: "Lena Hart", ids: ["lib-1"])
        await model.load(opened, library: library, source: account)
        #expect(model.songs.map(\.id) == ["lib-a"])

        let known = opened.adding(
            AllstarrArtistPage(artistIDs: ["ext-deezer-artist-7"], services: page().services))
        #expect(known.credit.ids == ["lib-1", "ext-deezer-artist-7"])
        await model.load(known, library: library, source: account)
        #expect(model.songs.map(\.id) == ["lib-a", "ext-b"])
        // An answer that names no service takes none away.
        #expect(known.adding(AllstarrArtistPage()).services == known.services)
    }

    @Test func wordsAreAskedUntilTheServicesHaveAnsweredToTheEnd() async {
        let model = ArtistSongsModel()
        let (first, second) = (popular("ext-a", "Tide"), popular("ext-b", "Tide (Live)"))
        let stranger = song("ext-c", "Tide", artist: "Somebody Else", artistID: "ext-deezer-artist-9")
        // The line goes after the first answer: what came is listed, and the words aren't settled.
        await model.find("tide", page: page(), after: .zero) { _, found in
            await found([first, stranger])
            throw URLError(.networkConnectionLost)
        }
        #expect(model.listed(by: .popular, finding: "tide").map(\.id) == ["ext-a"])
        #expect(model.couldNotFind && !model.isFinding)

        await model.find(" tide ", page: page(), after: .zero) { words, found in
            #expect(words == "tide")
            await found([first])
            await found([first, second])
        }
        #expect(model.listed(by: .popular, finding: "tide").map(\.id) == ["ext-a", "ext-b"])
        #expect(!model.couldNotFind && !model.isFinding)

        // Answered to the end, the same words aren't asked again, and nothing stays waiting.
        await model.find("tide", page: page(), after: .zero) { _, _ in Issue.record("Asked twice") }
        #expect(!model.isFinding)
    }

    /// The first answers for "tides" replace those for "tide". Back at "tide" these have to be asked for again.
    @Test func wordsTypedBackToAreAskedAgainOnceTheirSongsAreGone() async {
        let model = ArtistSongsModel()
        let (tide, tides) = (popular("ext-a", "Tide"), popular("ext-b", "Tides"))
        await model.find("tide", page: page(), after: .zero) { _, found in await found([tide, tides]) }
        let (arrived, arrives) = AsyncStream<Void>.makeStream()
        let longer = Task {
            await model.find("tides", page: page(), after: .zero) { _, found in
                await found([tides])
                arrives.yield()
                try await Task.sleep(for: .seconds(60))
            }
        }
        for await _ in arrived { break }
        longer.cancel()
        await model.find("tide", page: page(), after: .zero) { _, found in await found([tide, tides]) }
        #expect(model.listed(by: .popular, finding: "tide").map(\.id) == ["ext-a", "ext-b"])
        #expect(!model.isFinding)
        await longer.value
    }

    /// Try Again asks in a task of its own, which typing on doesn't end.
    @Test func aLateAnswerDoesNotReplaceTheNewerOne() async {
        let model = ArtistSongsModel()
        let (tide, dawn) = (popular("ext-a", "Tide"), popular("ext-b", "Dawn"))
        let (asked, asks) = AsyncStream<Void>.makeStream()
        let (released, releases) = AsyncStream<Void>.makeStream()
        let again = Task {
            await model.find("tide", page: page(), after: .zero) { _, found in
                asks.yield()
                for await _ in released { break }
                await found([tide])
            }
        }
        for await _ in asked { break }
        await model.find("dawn", page: page(), after: .zero) { _, found in await found([dawn]) }
        releases.yield()
        await again.value
        #expect(model.found.map(\.id) == ["ext-b"])
        await model.find("dawn", page: page(), after: .zero) { _, _ in Issue.record("Asked twice") }
        #expect(!model.isFinding)
    }

    @Test func servicesThatDoNotAnswerAreNotTheSameAsNoSuchSong() async {
        let model = ArtistSongsModel()
        await model.find("tide", page: page(), after: .zero) { _, _ in throw URLError(.timedOut) }
        #expect(model.couldNotFind && !model.isFinding && model.found.isEmpty)
        await model.find("tide", page: page(), after: .zero) { _, _ in }
        #expect(!model.couldNotFind && !model.isFinding && model.found.isEmpty)
        // Offline nobody is asked; the words are looked for once somebody can be.
        await model.find("tide", page: page(), search: nil)
        #expect(!model.couldNotFind && !model.isFinding)
    }

    @Test func theListFollowsItsSongsTheirOrderAndTheWords() async {
        let model = ArtistSongsModel()
        let library = InMemoryMusicLibrary(tracks: [song("a", "Tide"), song("b", "Amber")])
        await model.load(page(services: []), library: library, source: account)
        #expect(model.listed(by: .popular, finding: "").map(\.id) == ["a", "b"])
        #expect(model.listed(by: .title, finding: "").map(\.id) == ["b", "a"])
        #expect(model.listed(by: .title, finding: "tide").map(\.id) == ["a"])
        await model.load(page(top: [song("c", "Tidelight")], services: []), library: library, source: account)
        #expect(model.listed(by: .title, finding: "tide").map(\.id) == ["a", "c"])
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
