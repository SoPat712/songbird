import Foundation
import SongbirdModels
import Testing

struct GenreFilterTests {
    private func song(_ id: String, _ genres: String...) -> LibraryTrack {
        LibraryTrack(track: PlayableTrack(id: id, title: id, artist: "Juno Reyes"), genres: genres)
    }

    /// `count` songs with these tags, by ids of their own.
    private func songs(_ count: Int, _ genres: String...) -> [LibraryTrack] {
        (0..<count).map {
            LibraryTrack(
                track: PlayableTrack(id: "\(genres)-\($0)", title: "Song \($0)", artist: "Juno Reyes"), genres: genres)
        }
    }

    private func filter(_ songs: [LibraryTrack], choosing names: String...) -> GenreFilter {
        var filter = GenreFilter()
        filter.take(GenreCounts(songs))
        choose(names, in: &filter)
        return filter
    }

    private func choose(_ names: [String], in filter: inout GenreFilter) {
        for name in names {
            guard let chip = filter.chips.first(where: { $0.name == name }) else {
                Issue.record("No chip says \(name)")
                continue
            }
            filter.toggle(chip.id)
        }
    }

    private func names(_ songs: [LibraryTrack]) -> [String] { filter(songs).chips.map(\.name) }

    @Test func theGenresOfTheMostSongsComeFirst() {
        #expect(names(songs(2, "Jazz") + songs(5, "Rock") + songs(3, "Folk")) == ["Rock", "Folk", "Jazz"])
        #expect(names(songs(2, "Soul") + songs(2, "Ambient")) == ["Ambient", "Soul"])
        #expect(names((1...20).map { song("\($0)", "Style \($0)") }).count == 12)
    }

    /// Files tagged by different programs spell one genre in several ways.
    @Test(arguments: [
        ["Hip-Hop", "hip hop", "HipHop", "HIP HOP"], ["R&B", "RnB", "r & b", "R 'n' B"],
        ["Drum & Bass", "Drum and Bass", "drum n bass", "Drum'n'Bass"], ["Lo-Fi", "lofi", "Lo Fi"],
        ["Singer/Songwriter", "Singer-Songwriter", "singer songwriter"], ["Música", "Musica"],
    ])
    func spellingsOfOneGenreShareAChip(spellings: [String]) {
        let tagged = spellings.enumerated().map { song("\($0)", $1) }
        #expect(names(tagged + songs(3, "Classical")).count == 2)
    }

    @Test func aChipHasTheNameMostSongsHave() {
        #expect(
            names([song("a", "Hip-Hop"), song("b", "Hip Hop"), song("c", "hip hop")] + songs(2, "Jazz")).first
                == "Hip Hop")
    }

    @Test func genresThatAreOnlyAlikeStayApart() {
        #expect(
            Set(names([song("a", "Rock"), song("b", "Rock & Roll"), song("c", "Pop Rock"), song("d", "Pop")])).count
                == 4)
    }

    @Test func aTagThatListsGenresCountsForEachOfThem() {
        let songs = [
            song("a", "Pop; Dance"), song("b", "Hip Hop/Rap"), song("c", "Folk, World, & Country"),
            song("d", "Pop", "pop", "Pop;POP"),
        ]
        #expect(names(songs) == ["Pop", "Country", "Dance", "Folk", "Hip Hop", "Rap", "World"])
        let dance = filter(songs, choosing: "Dance")
        #expect(songs.filter(dance.shows).map(\.id) == ["a"])
    }

    @Test func aGenreWithASlashInItsNameStaysWholeInAList() {
        let songs = [song("a", "Folk; Singer/Songwriter"), song("b", "singer / songwriter, Pop")]
        #expect(names(songs + self.songs(2, "Jazz")) == ["Jazz", "Singer-Songwriter", "Folk", "Pop"])
    }

    @Test func tagsThatSayNothingAreNoGenre() {
        #expect(names([song("a", "<Unknown>", " ", ";"), song("b", "Jazz"), song("c", "Soul")]) == ["Jazz", "Soul"])
    }

    @Test func thereAreNoChipsWhereTheyWouldChangeNothing() {
        #expect(names([]).isEmpty)
        #expect(names([song("a"), song("b")]).isEmpty)
        #expect(names(songs(5, "Rock")).isEmpty)
        // One genre and songs without any, as streamed songs may be.
        #expect(names(songs(5, "Rock") + [song("a"), song("b")]).isEmpty)
        #expect(names(songs(19, "Rock") + [song("a", "Jazz")]).isEmpty)
        #expect(names(songs(8, "Rock") + songs(2, "Jazz")) == ["Rock", "Jazz"])
    }

    @Test func severalGenresShowTheSongsOfAnyOfThemInTheListsOrder() {
        let list = [song("a", "Jazz"), song("b", "Rock"), song("c"), song("d", "Soul", "Jazz"), song("e", "Rock")]
        var filter = filter(list)
        #expect(list.filter(filter.shows).count == 5)
        choose(["Jazz"], in: &filter)
        #expect(list.filter(filter.shows).map(\.id) == ["a", "d"])
        choose(["Rock"], in: &filter)
        #expect(list.filter(filter.shows).map(\.id) == ["a", "b", "d", "e"])
        choose(["Jazz", "Rock"], in: &filter)
        #expect(!filter.isOn && list.filter(filter.shows).count == 5)
    }

    /// The rest of a long playlist arrives after the tap that asked for it.
    @Test func chipsKeepTheirPlacesWhileOneIsChosen() {
        let first = songs(3, "Rock") + songs(2, "Jazz")
        let all = first + songs(9, "Soul") + songs(4, "Jazz", "Blues")
        var filter = filter(first, choosing: "Jazz")
        filter.take(GenreCounts(all))
        #expect(filter.chips.map(\.name) == ["Rock", "Jazz", "Soul", "Blues"])
        #expect(all.filter(filter.shows).count == 6)
        choose(["Jazz"], in: &filter)
        #expect(filter.chips.map(\.name) == ["Soul", "Jazz", "Blues", "Rock"])
    }

    /// More of a long playlist arrives while it is scrolled: chips that came or went would move the songs.
    @Test func chipsNeitherAppearNorVanishInTheMiddleOfAScroll() {
        let first = songs(6, "Rock") + songs(2, "Jazz")
        var filter = filter(first)
        filter.take(GenreCounts(first + songs(90, "rock")), keepsRow: true)
        #expect(filter.chips.map(\.name) == ["Rock", "Jazz"])
        // The songs that came with it count all the same.
        choose(["Rock"], in: &filter)
        #expect((first + songs(90, "rock")).filter(filter.shows).count == 96)

        filter = self.filter(songs(6, "Rock"))
        filter.take(GenreCounts(first), keepsRow: true)
        #expect(filter.chips.isEmpty)
        filter.take(GenreCounts(first))
        #expect(filter.chips.count == 2)
    }

    /// The last song of a chosen genre was taken off the list: nothing would be left of it.
    @Test func aChosenGenreWithoutSongsIsLetGo() {
        let list = songs(4, "Rock") + songs(4, "Folk") + [song("a", "Jazz")]
        var filter = filter(list, choosing: "Jazz")
        filter.take(GenreCounts(list.filter { $0.id != "a" }))
        #expect(!filter.isOn)
        #expect(filter.chips.map(\.name) == ["Folk", "Rock"])
    }

    /// Without its chip a genre couldn't be switched off again.
    @Test func aChosenGenreKeepsItsChipWhenAllSongsLeftHaveIt() {
        let list = songs(6, "Rock") + songs(2, "Jazz")
        var filter = filter(list, choosing: "Rock")
        filter.take(GenreCounts(songs(6, "Rock")))
        #expect(filter.isOn && filter.chips.map(\.name) == ["Rock"])
        filter.showAll()
        #expect(filter.chips.isEmpty)
    }

    @Test func theListIsNamedWithTheChosenGenres() {
        let list = songs(3, "Rock") + songs(2, "Jazz") + songs(1, "Soul")
        #expect(filter(list).title(of: "Night Drive") == "Night Drive")
        #expect(filter(list, choosing: "Jazz").title(of: "Night Drive") == "Night Drive · Jazz")
        #expect(filter(list, choosing: "Soul", "Rock").title(of: "Night Drive") == "Night Drive · Rock, Soul")
    }
}
