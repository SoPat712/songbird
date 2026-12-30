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

    @Test func aServiceReachedInTwoWaysIsOnePlace() {
        let ways = [
            candidate("a", "tide", name: "Tide"), candidate("b", "orbit"), candidate("c", "tide-2", name: "Tide"),
        ]
        #expect(PlayFromChoices(match(ways, current: nil)).places.map(\.id) == ["a", "b"])
        #expect(PlayFromChoices(match(ways, current: ways[2])).places.map(\.id) == ["c", "b"])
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
