import ServerKit
import SongbirdModels
import Testing

struct SiriSpokenRequestTests {
    @Test(arguments: [
        ("Papaoutai by Stromae", SiriMediaQuery(name: "Papaoutai", artist: "Stromae")),
        ("the song Papaoutai by Stromae", SiriMediaQuery(kind: .song, name: "Papaoutai", artist: "Stromae")),
        ("the album Multitude by Stromae", SiriMediaQuery(kind: .album, name: "Multitude", artist: "Stromae")),
        ("the Multitude album", SiriMediaQuery(kind: .album, name: "Multitude")),
        ("Santé from the album Multitude", SiriMediaQuery(name: "Santé", album: "Multitude")),
        ("songs by Stromae", SiriMediaQuery(kind: .artist, name: "Stromae")),
        ("Some music by  Stromae.", SiriMediaQuery(kind: .artist, name: "Stromae")),
        ("music from Multitude", SiriMediaQuery(kind: .album, name: "Multitude")),
        ("my gym playlist", SiriMediaQuery(kind: .playlist, name: "gym")),
        ("my playlist called Songs by Candlelight", SiriMediaQuery(kind: .playlist, name: "Songs by Candlelight")),
        ("some jazz", SiriMediaQuery(kind: .genre, name: "jazz")),
        ("jazz music", SiriMediaQuery(kind: .genre, name: "jazz")),
    ])
    func readsTheWordsAsASentence(_ words: String, _ expected: SiriMediaQuery) throws {
        let readings = SiriSpokenRequest.readings(of: words)
        #expect(readings.count >= 2)
        #expect(readings[1] == expected)
    }

    /// A name can hold any of the words a sentence is recognized by, so the words themselves are always tried first.
    @Test(arguments: ["Stand by Me", "Song 2", "Papaoutai", "Album of the Year", "Letter from America"])
    func theWordsThemselvesComeFirst(_ words: String) {
        #expect(SiriSpokenRequest.readings(of: words).first == SiriMediaQuery(name: words))
    }

    @Test func aPlainNameHasOneReading() {
        #expect(SiriSpokenRequest.readings(of: "Papaoutai").count == 1)
        #expect(SiriSpokenRequest.readings(of: "  ").isEmpty)
    }

    @Test func onlyAnExactNameOfTheRightKindIsSure() {
        let song = SearchHit.song(
            LibraryTrack(track: PlayableTrack(id: "1", title: "Papaoutai", artist: "Stromae", album: "Racine carrée")))
        #expect(SiriMediaMatching.isSure(song, for: SiriMediaQuery(name: "papaoutai")))
        #expect(SiriMediaMatching.isSure(song, for: SiriMediaQuery(name: "papaoutai", artist: "stromae")))
        #expect(SiriMediaMatching.isSure(song, for: SiriMediaQuery(name: "papaoutai by stromae")))
        #expect(!SiriMediaMatching.isSure(song, for: SiriMediaQuery(name: "papaoutai by pentatonix")))
        #expect(!SiriMediaMatching.isSure(song, for: SiriMediaQuery(name: "papaoutai", artist: "Pentatonix")))
        #expect(!SiriMediaMatching.isSure(song, for: SiriMediaQuery(kind: .album, name: "papaoutai")))
    }

    /// Siri writes "and" for a name's "&", which a server looking for every word doesn't find.
    @Test func aNameWithAndIsAlsoLookedForWithoutIt() {
        #expect(SiriMediaMatching.searchTerms(for: "Salt and Static") == ["Salt and Static", "Salt Static"])
        #expect(SiriMediaMatching.searchTerms(for: "Wild Sands") == ["Wild Sands"])
        #expect(SiriMediaMatching.searchTerms(for: "And") == ["And"])
    }

    /// The library's version came first by the title alone, whoever was named behind it.
    @Test(arguments: [
        "Mary did you know Pentatonix", "pentatonix mary did you know", "Mary, did you know by Pentatonix",
    ])
    func anArtistNamedBesideTheTitlePicksTheVersion(_ words: String) throws {
        func version(_ id: String, by artist: String) -> SearchHit {
            .song(LibraryTrack(track: PlayableTrack(id: id, title: "Mary, Did You Know?", artist: artist)))
        }
        let hits = [version("library", by: "Dolly Parton"), version("ext-deezer-song-1", by: "Pentatonix")]
        let query = SiriMediaQuery(name: words)
        let first = try #require(SiriMediaMatching.rank(hits, for: query, allowsAllstarr: true).first)
        #expect(first == hits[1])
        #expect(SiriMediaMatching.isSure(first, for: query))
        #expect(!SiriMediaMatching.isSure(hits[0], for: query))
    }

    /// A song that is called all of the words comes before one that shares some of them with its artist.
    @Test func aWholeTitleComesBeforeATitleAndAnArtist() {
        let hits = [
            SearchHit.song(LibraryTrack(track: PlayableTrack(id: "1", title: "Sweet Home", artist: "Alabama"))),
            SearchHit.song(
                LibraryTrack(track: PlayableTrack(id: "2", title: "Sweet Home Alabama", artist: "Lynyrd Skynyrd"))),
        ]
        let ranked = SiriMediaMatching.rank(
            hits, for: SiriMediaQuery(name: "sweet home alabama"), allowsAllstarr: false)
        #expect(ranked == [hits[1], hits[0]])
    }

    @Test func titlesAreAlsoLookedForWithoutTheLastWords() {
        #expect(SiriMediaMatching.titleTerms(for: "Hello Adele") == ["Hello"])
        #expect(SiriMediaMatching.titleTerms(for: "Papaoutai").isEmpty)
    }
}
