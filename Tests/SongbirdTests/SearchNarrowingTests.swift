import Foundation
import ServerKit
import SongbirdModels
import Testing

@MainActor
struct SearchNarrowingTests {
    private static func song(_ id: String, _ title: String, by artist: String, album: String? = nil) -> SearchHit {
        .song(LibraryTrack(track: PlayableTrack(id: id, title: title, artist: artist, album: album, duration: 200)))
    }

    private static func album(_ id: String, _ title: String, by artist: String) -> SearchHit {
        .album(AlbumSummary(id: id, title: title, artist: artist))
    }

    private static func lyric(_ id: String, _ title: String, by artist: String) -> LyricSearchHit {
        LyricSearchHit(
            itemId: id, title: title, artist: artist, album: nil, albumId: nil, isExternal: false,
            text: "slow light over the water", startMs: nil, endMs: nil, before: nil, after: nil, highlights: [],
            score: 1, source: .init(id: "stored", name: "Stored lyrics"))
    }

    private static let tidal = SearchResultSource(id: "tidal", name: "Tidal")
    private static let hits: [SearchHit] = [
        song("own-1", "Halcyon Days", by: "Marlowe Kane"),
        song("ext-tidal-song-2", "Halcyon Days (Live in Lisbon)", by: "Marlowe Kane"),
        song("ext-deezer-song-3", "Long Days", by: "Véra Lune"),
        album("ext-tidal-album-4", "Halcyon", by: "The Tidelines"),
        .artist(ArtistSummary(id: "ext-deezer-artist-5", name: "Marlowe Days")),
    ]
    private static let sources: [String: SearchResultSource] = [
        "song-own-1": .init(id: "jellyfin", name: "Jellyfin"),
        "song-ext-tidal-song-2": tidal,
        "song-ext-deezer-song-3": .init(id: "deezer", name: "Deezer"),
        "album-ext-tidal-album-4": tidal,
        "artist-ext-deezer-artist-5": .init(id: "deezer", name: "Deezer"),
    ]

    private static func listed(
        _ words: String, from place: SearchPlace? = nil, in hits: [SearchHit] = hits
    ) -> [String] {
        SearchNarrowing(isOpen: true, words: words, place: place)
            .listing(of: hits, sources: sources, names: SearchNameIndex()).hits.map(\.id)
    }

    @Test func everyWordHasToBeInTheTitleOrTheArtist() {
        #expect(Self.listed("halcyon") == ["song-own-1", "song-ext-tidal-song-2", "album-ext-tidal-album-4"])
        #expect(Self.listed("kane live") == ["song-ext-tidal-song-2"])
        #expect(Self.listed("kane remix").isEmpty)
        // A word counts from its first letter, and wherever it stands in a name.
        #expect(Self.listed("lis") == ["song-ext-tidal-song-2"])
        #expect(Self.listed("lines") == ["album-ext-tidal-album-4"])
    }

    @Test func caseAccentsAndSignsDoNotMatter() {
        #expect(Self.listed("VERA") == ["song-ext-deezer-song-3"])
        #expect(Self.listed("lisbôn)") == ["song-ext-tidal-song-2"])
        let signs = [
            Self.song("1", "Back in Black", by: "AC/DC"), Self.song("2", "Don\u{2019}t Wait", by: "P!nk"),
            Self.song("3", "夜に駆ける", by: "YOASOBI"),
        ]
        #expect(Self.listed("acdc", in: signs) == ["song-1"])
        #expect(Self.listed("ac/dc", in: signs) == ["song-1"])
        #expect(Self.listed("don't pink", in: signs) == ["song-2"])
        #expect(Self.listed("駆ける", in: signs) == ["song-3"])
    }

    /// Letters that only meet where one word ends and the next begins are in no name.
    @Test func aWordIsNotFoundAcrossTwoOthers() {
        #expect(Self.listed("ondays", in: [Self.song("1", "Halcyon Days", by: "Juno")]).isEmpty)
    }

    /// The rows don't name a song's album, so finding one by it would look like a mistake.
    @Test func aSongIsNotFoundByItsAlbum() {
        let hits = [Self.song("1", "Undertow", by: "Marlowe Kane", album: "Weather Reports")]
        #expect(Self.listed("weather", in: hits).isEmpty)
    }

    @Test func aPlaceNarrowsAloneAndTogetherWithWords() {
        #expect(
            Self.listed("", from: .service(named: "Deezer"))
                == ["song-ext-deezer-song-3", "artist-ext-deezer-artist-5"])
        #expect(Self.listed("", from: .library()) == ["song-own-1"])
        #expect(Self.listed("days", from: .service(named: "Tidal")) == ["song-ext-tidal-song-2"])
        #expect(Self.listed("lisbon", from: .library()).isEmpty)
    }

    @Test func placesAreNamedOnceTheLibraryFirst() {
        var sources = Self.sources
        // The listener's own account and a relay are two ways to one service.
        sources["song-ext-tidal-song-2"] = SearchResultSource(id: "tidal-relay", name: "TIDAL")
        let places = SearchPlace.places(of: Self.hits, sources: sources, library: nil)
        #expect(places.map(\.id) == [SearchPlace.library().id, "service deezer", "service tidal"])
        #expect(places.first?.name == SearchPlace.library().name)
        #expect(places.dropFirst().map(\.provider?.id) == ["deezer", "tidal-relay"])
    }

    /// The server lists a song's copies as one result, the listener's own first. Narrowed to a service the song is on
    /// too, it has to stay.
    @Test func aJoinedResultIsInThePlacesOfAllItsCopies() {
        var sources = Self.sources
        sources["song-own-1"] = SearchResultSource(
            id: "jellyfin", name: "Jellyfin",
            alsoOn: [
                .init(id: "deezer", name: "Deezer", itemID: "ext-deezer-song-9"),
                .init(id: "comet", name: "Comet", itemID: "ext-comet-song-9"),
            ])
        // An artist that allstarr put together names the library's own among the parts.
        sources["artist-ext-deezer-artist-5"] = SearchResultSource(
            id: "allstarr", name: "allstarr",
            alsoOn: [
                .init(id: "jellyfin", name: "Jellyfin", itemID: "own-5"),
                .init(id: "tidal", name: "Tidal", itemID: "ext-tidal-artist-5"),
            ])
        #expect(
            SearchPlace.places(of: Self.hits, sources: sources, library: nil).map(\.id)
                == [SearchPlace.library().id, "service comet", "service deezer", "service tidal"])
        func listed(from place: SearchPlace) -> [String] {
            SearchNarrowing(isOpen: true, place: place)
                .listing(of: Self.hits, sources: sources, names: SearchNameIndex()).hits.map(\.id)
        }
        #expect(listed(from: .library()) == ["song-own-1", "artist-ext-deezer-artist-5"])
        #expect(listed(from: .service(named: "Comet")) == ["song-own-1"])
        #expect(listed(from: .service(named: "Deezer")) == ["song-own-1", "song-ext-deezer-song-3"])
        #expect(
            listed(from: .service(named: "Tidal"))
                == ["song-ext-tidal-song-2", "album-ext-tidal-album-4", "artist-ext-deezer-artist-5"])
    }

    @Test func aServerWithoutServicesHasOnePlace() {
        let hits = [Self.song("1", "Undertow", by: "Marlowe Kane"), Self.album("2", "Weather Reports", by: "Kane")]
        #expect(SearchPlace.places(of: hits, sources: [:], library: nil) == [.library()])
        #expect(SearchPlace.places(of: [], sources: [:], library: nil).isEmpty)
    }

    /// A streamed result without a named service, one that allstarr itself put together, and a playlist, which no tab
    /// lists: none of them is a place to choose.
    @Test func resultsWithoutAPlaceOfferNone() {
        let hits = [
            Self.song("ext-1", "Undertow", by: "Kane"), Self.song("ext-2", "Undertow", by: "Kane"),
            SearchHit.playlist(PlaylistSummary(id: "list", name: "Undertow", songCount: 3, duration: 600)),
        ]
        let sources = ["song-ext-2": SearchResultSource(id: "allstarr", name: "allstarr")]
        #expect(SearchPlace.places(of: hits, sources: sources, library: nil).isEmpty)
    }

    /// The results are ranked again as services answer, and another id of the same service can come first.
    @Test func aChosenPlaceStaysChosenAsResultsArrive() {
        let first = SearchPlace.places(of: [Self.hits[1]], sources: Self.sources, library: nil)
        let relay = ["song-ext-tidal-song-2": SearchResultSource(id: "tidal-relay", name: "Tidal")]
        let later = SearchPlace.places(of: [Self.hits[1]], sources: relay, library: nil)
        #expect(first == later)
    }

    /// A relay that answers after its service was chosen is searched too.
    @Test func aChosenPlaceTakesInItsLaterIDs() {
        let chosen = SearchPlace.service(named: "Tidal", sourceIDs: ["tidal"])
        let places = [
            SearchPlace.service(named: "Tidal", sourceIDs: ["tidal-relay"]),
            SearchPlace.service(named: "Deezer", sourceIDs: ["deezer"]),
        ]
        #expect(chosen.joining(places).sourceIDs == ["tidal", "tidal-relay"])
        #expect(chosen.joining([]).sourceIDs == ["tidal"])
    }

    /// Coming back to the page with a whole answer asks nothing; one that a service missed, or that lacks an id of the
    /// place, is asked for again and stays on the page meanwhile.
    @Test func onlyAWholeAnswerIsNotAskedForAgain() {
        let account = LibrarySourceID(accountID: UUID(), musicConnection: nil)
        let place = SearchPlace.service(named: "Tidal", sourceIDs: ["tidal"])
        func answer(isWhole: Bool) -> SearchPlaceAnswer {
            SearchPlaceAnswer(
                place: place, query: "days", source: account, results: SearchResults(top: nil, merged: []),
                sections: .init(songs: Self.hits), isWhole: isWhole)
        }
        let relayed = SearchPlace.service(named: "Tidal", sourceIDs: ["tidal", "tidal-relay"])
        #expect(answer(isWhole: true).covers(place))
        #expect(!answer(isWhole: false).covers(place))
        #expect(!answer(isWhole: true).covers(relayed))
        #expect(answer(isWhole: true).isAbout(relayed, query: "days", source: account))
        #expect(!answer(isWhole: true).isAbout(place, query: "nights", source: account))
        #expect(!answer(isWhole: true).isAbout(.library(), query: "days", source: account))
        #expect(answer(isWhole: true).count == Self.hits.count)
    }

    @Test func lateResultsJoinWhatIsLeft() {
        let narrowing = SearchNarrowing(isOpen: true, words: "days", place: .service(named: "Tidal"))
        let names = SearchNameIndex()
        let early = narrowing.listing(of: [Self.hits[0]], sources: Self.sources, names: names)
        #expect(early.hits.isEmpty && early.shown == 0 && early.found == 1)
        let late = narrowing.listing(of: Self.hits, sources: Self.sources, names: names)
        #expect(late.hits.map(\.id) == ["song-ext-tidal-song-2"] && late.shown == 1 && late.found == 5)
    }

    /// A name can change between two answers for the same id, such as the library's and then the services'.
    @Test func aRenamedResultIsFoundByItsNewName() {
        let names = SearchNameIndex()
        let narrowing = SearchNarrowing(isOpen: true, words: "deluxe")
        let before = narrowing.listing(of: [Self.album("1", "Halcyon", by: "Kane")], sources: [:], names: names)
        let after = narrowing.listing(of: [Self.album("1", "Halcyon (Deluxe)", by: "Kane")], sources: [:], names: names)
        #expect(before.shown == 0 && after.shown == 1)
    }

    @Test func theCountIsOfWhatTheTabLists() {
        let playlist = SearchHit.playlist(
            PlaylistSummary(id: "list", name: "Halcyon Days", songCount: 3, duration: 600))
        let lyrics = [
            Self.lyric("own-1", "Halcyon Days", by: "Marlowe Kane"), Self.lyric("own-9", "Undertow", by: "Kane"),
        ]
        let listing = SearchNarrowing(isOpen: true, words: "kane").listing(
            of: Self.hits + [playlist], lyrics: lyrics, sources: Self.sources, names: SearchNameIndex())
        // The song that is both among the songs and among the lyrics is one result; the playlist has no section.
        #expect(listing.found == 6)
        #expect(listing.shown == 3)
        #expect(listing.lyrics.map(\.id) == ["own-1", "own-9"])
    }

    /// Its card goes while the results are narrowed, so the result itself has to be in the list.
    @Test func aTopResultMissingFromItsCategoryIsListed() {
        let top = Self.song("own-7", "Halcyon", by: "Marlowe Kane")
        let narrowing = SearchNarrowing(isOpen: true, words: "marlowe kane")
        let added = narrowing.listing(of: Self.hits, top: top, sources: Self.sources, names: SearchNameIndex())
        #expect(added.hits.map(\.id) == ["song-own-7", "song-own-1", "song-ext-tidal-song-2"])
        #expect(added.found == 6)
        let listed = narrowing.listing(
            of: Self.hits, top: Self.hits[0], sources: Self.sources, names: SearchNameIndex())
        #expect(listed.shown == 2 && listed.found == 5)
    }

    /// ArtistGrid's songs rank behind two hundred others: the count is all that says it has some.
    @Test func aServiceWithoutAListedResultIsAPlaceByItsCount() throws {
        ServiceNames.shared.remember("QuietGrid", for: "quietgrid")
        let library = AllstarrProvider(id: "jellyfin", name: "Jellyfin", iconURL: nil, glyphURL: nil)
        let places = SearchPlace.places(
            of: Self.hits, sources: Self.sources,
            matches: [
                "quietgrid": .init(songs: 3), "tidal": .init(songs: 9), "jellyfin": .init(songs: 1),
                "deezer-relay": .init(songs: 2), "allstarr": .init(songs: 40),
                "mute": .init(songs: 0, playlists: 5),
            ],
            library: library)
        #expect(places.map(\.name).contains("QuietGrid"))
        #expect(!places.contains { $0.name.lowercased().contains("mute") || $0.name.lowercased() == "allstarr" })
        #expect(places.filter { $0 == .library() }.count == 1)
        let grid = try #require(places.first { $0.name == "QuietGrid" })
        #expect(grid.sourceIDs == ["quietgrid"])
        #expect(places.first { $0.name == "Tidal" }?.sourceIDs == ["tidal"])
        #expect(places.first { $0 == .library() }?.sourceIDs == ["jellyfin"])
    }

    /// One service under two ids is one place, and searching it asks both.
    @Test func aServiceReachedTwoWaysIsOnePlaceWithBothIDs() {
        ServiceNames.shared.remember("Tidal", for: "tidal-relay")
        let places = SearchPlace.places(
            of: Self.hits, sources: Self.sources, matches: ["tidal-relay": .init(songs: 2), "tidal": .init(songs: 1)],
            library: nil)
        #expect(places.filter { $0.name == "Tidal" }.map(\.sourceIDs) == [["tidal", "tidal-relay"]])
    }

    @Test func onlyWordsOrAPlaceNarrow() {
        #expect(!SearchNarrowing(isOpen: true).isActive)
        #expect(!SearchNarrowing(isOpen: true, words: "  ( ").isActive)
        #expect(SearchNarrowing(isOpen: true, words: "live").isActive)
        let place = SearchNarrowing(isOpen: true, place: .library())
        #expect(place.isActive && !place.hasWords)
    }

    @Test func anotherSearchEmptiesTheFilterAndLeavesItOpen() {
        var narrowing = SearchNarrowing(isOpen: true, words: "live", place: .library())
        narrowing.clear()
        #expect(narrowing == SearchNarrowing(isOpen: true))
    }

    // MARK: Marks

    private static let jellyfin = SearchResultSource(id: "jellyfin", name: "Jellyfin").searchProvider(library: nil)

    private static func origin(_ source: String, alsoOn: [String] = []) -> SearchResultOrigin {
        func named(_ id: String) -> SearchResultSource { .init(id: id, name: id.capitalized) }
        return SearchResultOrigin(
            provider: named(source).searchProvider(library: jellyfin),
            alsoOn: alsoOn.map { named($0).searchProvider(library: jellyfin) },
            source: .init(id: source, name: source.capitalized, alsoOn: alsoOn.map(named)), library: jellyfin)
    }

    /// The mark and the small logos beside it, by their ids.
    private static func marks(_ hit: SearchHit, _ origin: SearchResultOrigin) -> [String] {
        [origin.mark(for: hit).id] + origin.logos(for: hit).map(\.id)
    }

    @Test func whatSeveralServicesHaveIsAllstarrs() {
        let streamed = Self.album("ext-deezer-album-1", "Halcyon", by: "Marlowe Kane")
        #expect(Self.marks(streamed, Self.origin("deezer")) == ["deezer"])
        #expect(Self.marks(streamed, Self.origin("deezer", alsoOn: ["tidal"])) == ["allstarr", "deezer", "tidal"])
        // allstarr itself is none of the services, and one service is still one when the server joined it.
        #expect(
            Self.marks(streamed, Self.origin("allstarr", alsoOn: ["deezer", "tidal"])) == [
                "allstarr", "deezer", "tidal",
            ])
        #expect(Self.marks(streamed, Self.origin("allstarr", alsoOn: ["deezer"])) == ["deezer"])
    }

    @Test func whatTheListenerOwnsKeepsTheLibrarysMark() {
        let own = Self.song("own-1", "Halcyon Days", by: "Marlowe Kane")
        #expect(Self.marks(own, Self.origin("jellyfin")) == ["jellyfin"])
        #expect(Self.marks(own, Self.origin("jellyfin", alsoOn: ["deezer"])) == ["jellyfin", "deezer"])
        // Whoever the server names first: it brought the copies together, or a service delivered the file.
        #expect(
            Self.marks(own, Self.origin("allstarr", alsoOn: ["jellyfin", "deezer"])) == ["jellyfin", "deezer"])
        #expect(
            Self.marks(own, Self.origin("deezer", alsoOn: ["deezer", "tidal"])) == ["jellyfin", "deezer", "tidal"])
    }
}
