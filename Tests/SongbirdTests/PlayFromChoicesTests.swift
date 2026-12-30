import SongbirdModels
import Testing

struct PlayFromChoicesTests {
    private func candidate(
        _ id: String, _ provider: String, name: String? = nil, reasons: [String] = [], isExternal: Bool = true
    )
        -> AllstarrMatchCandidate
    {
        AllstarrMatchCandidate(
            id: id, title: "Paper Moons", artist: "Juno Reyes", album: "Paper Moons", duration: 200, isrc: nil,
            provider: AllstarrProvider(id: provider, name: name ?? provider.capitalized, iconURL: nil),
            isExternal: isExternal,
            confidence: 0.9, reasons: reasons)
    }

    private func match(
        _ candidates: [AllstarrMatchCandidate], current: AllstarrMatchCandidate?, authority: String = "automatic"
    ) -> AllstarrMatch {
        AllstarrMatch(
            state: "matched", confidence: 0.9, authority: authority, current: current, candidates: candidates,
            revision: "1")
    }

    @Test func eachServiceIsListedOnceWithTheCopyThatPlaysNow() {
        let playing = candidate("b2", "orbit")
        let choices = PlayFromChoices(
            match(
                [candidate("a", "tide"), candidate("b1", "orbit"), playing, candidate("c", "wave")], current: playing))
        #expect(choices.places.map(\.id) == ["a", "b2", "c"])
        #expect(choices.chosen == .automatic)
    }

    @Test func anExtensionWithABuiltInServicesNameIsAPlaceOfItsOwn() {
        let ways = [
            candidate("a", "blue-tide", name: "Blue Tide"), candidate("b", "orbit"),
            candidate("c", "helper-tide", name: "Blue Tide"), candidate("d", "helper-tide", name: "Blue Tide"),
        ]
        let choices = PlayFromChoices(match(ways, current: nil))
        #expect(choices.places.map(\.id) == ["a", "b", "c"])
        #expect(choices.places.map(choices.name) == ["Blue Tide", "Orbit", "Blue Tide (extension)"])
    }

    @Test func appleMusicsOwnIDIsKnownAsTheBuiltInOne() {
        let ways = [
            candidate("a", "spotiflac-apple-music", name: "Apple Music"),
            candidate("b", "apple-download", name: "Apple Music"),
            candidate("c", "deezer"), candidate("d", "spotiflac-deezer", name: "Deezer"),
        ]
        let choices = PlayFromChoices(match(ways, current: nil))
        #expect(
            choices.places.map(choices.name) == [
                "Apple Music (extension)", "Apple Music", "Deezer", "Deezer (extension)",
            ])
    }

    @Test func theBuiltInAppleMusicIsOnePlaceUnderEachOfItsIDs() {
        let ways = [
            candidate("a", "apple-musickit", name: "Apple Music"), candidate("b", "deezer"),
            candidate("c", "apple-download", name: "Apple Music"),
        ]
        let choices = PlayFromChoices(match(ways, current: nil))
        #expect(choices.places.map(\.id) == ["a", "b"])
        #expect(choices.places.map(choices.name) == ["Apple Music", "Deezer"])
        #expect(PlayFromChoices(match(ways, current: ways[2])).places.map(\.id) == ["c", "b"])
    }

    @Test func extensionsOfOneNameAreToldApartByTheirID() {
        let ways = [candidate("a", "one", name: "Tide"), candidate("b", "two", name: "Tide")]
        let choices = PlayFromChoices(match(ways, current: nil))
        #expect(choices.places.map(choices.name) == ["Tide (one)", "Tide (two)"])
    }

    @Test func aServiceTheServerToldApartKeepsTheNameItGave() {
        let ways = [candidate("a", "tide"), candidate("b", "helper", name: "Tide (extension)")]
        let choices = PlayFromChoices(match(ways, current: nil))
        #expect(choices.places.map(choices.name) == ["Tide", "Tide (extension)"])
    }

    @Test func anotherRecordingIsNoPlaceToPlayFromUnlessItPlays() {
        let live = candidate("live", "wave", reasons: ["isrc_conflict"])
        #expect(PlayFromChoices(match([candidate("a", "tide"), live], current: nil)).places.map(\.id) == ["a"])
        #expect(
            PlayFromChoices(match([candidate("a", "tide"), live], current: live)).places.map(\.id) == ["a", "live"])
    }

    @Test func aCopyTheListLeavesOutComesFirstWhenItPlays() {
        let playing = candidate("own", "library", isExternal: false)
        let choices = PlayFromChoices(match([candidate("a", "tide")], current: playing))
        #expect(choices.places.map(\.id) == ["own", "a"])
    }

    @Test func onlyAChoiceOfOnesOwnIsTicked() {
        let playing = candidate("a", "tide")
        let own = PlayFromChoices(match([playing], current: playing, authority: "personal"))
        #expect(own.chosen == .candidate("a"))
        #expect(PlayFromChoices(match([playing], current: playing, authority: "household")).chosen == .automatic)
        #expect(PlayFromChoices(match([playing], current: nil, authority: "personal")).chosen == .automatic)
    }
}
