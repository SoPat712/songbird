import Foundation
import ServerKit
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

    @Test func aQuestionThatFailsKeepsThePlacesNamedBefore() {
        var offers: [String: PlayFromOffer] = [:]
        offers["song", default: PlayFromOffer()].ask(UUID())
        #expect(offers["song"]?.isLoading == true)
        offers["song"]?.fail()
        #expect(offers["song"]?.isLoading == false && offers["song"]?.hasFailed == true)

        offers["song"]?.ask(UUID())
        #expect(offers["song"]?.hasFailed == false)
        offers["song"]?.answer(match([candidate("a", "tide")], current: nil))
        offers["song"]?.ask(UUID())
        offers["song"]?.fail()
        #expect(offers["song"]?.hasFailed == false && offers["song"]?.choices?.places.map(\.id) == ["a"])
    }

    @Test func aSongTheServerKnowsNowhereElseIsAnAnswer() {
        var offer = PlayFromOffer()
        offer.ask(UUID())
        offer.answer(nil)
        #expect(!offer.isLoading && !offer.hasFailed && offer.choices == nil)
    }

    /// "No other sources" takes the place of "Looking for sources…", which can count as the list opening once more.
    @Test func oneOpeningAsksOnce() {
        let opened = ContinuousClock.now
        var offer = PlayFromOffer()
        #expect(offer.canAsk(now: opened))
        offer.ask(UUID())
        #expect(!offer.canAsk(now: opened) && !offer.canAsk(isRetry: true, now: opened))
        offer.answer(nil, now: opened)
        #expect(!offer.canAsk(now: opened + .milliseconds(50)))
        #expect(offer.canAsk(now: opened + .seconds(2)))

        offer.ask(UUID())
        offer.fail(now: opened)
        #expect(!offer.canAsk(now: opened + .milliseconds(50)))
        #expect(offer.canAsk(isRetry: true, now: opened + .milliseconds(50)))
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

    @Test func theServiceThatIsHeardIsListedWithAnotherRecordingToo() {
        let ways = [
            candidate("a", "tide"), candidate("b", "wave", reasons: ["isrc_conflict"]),
            candidate("c", "orbit", reasons: ["isrc_conflict"]),
        ]
        #expect(PlayFromChoices(match(ways, current: ways[0]), heard: ["wave"]).places.map(\.id) == ["a", "b"])
        #expect(PlayFromChoices(match(ways, current: ways[0]), heard: ["elsewhere"]).places.map(\.id) == ["a"])
        #expect(PlayFromChoices(match(ways, current: ways[0]), heard: ["wave"]).chosen == .automatic)
    }

    /// The chosen service was busy and another one plays the song: the tick stayed at the one that doesn't.
    @Test func theTickIsAtTheServiceThatIsHeard() {
        let ways = [candidate("a", "tide"), candidate("b", "wave"), candidate("c", "library", isExternal: false)]
        let picked = PlayFromChoices(match(ways, current: ways[1], authority: "personal"))
        #expect(picked.ticked(heardFrom: "wave") == .candidate("b"))
        #expect(picked.ticked(heardFrom: "tide") == .candidate("a"))
        // Until somebody knows what is heard, the pick stands; a service the list lacks gets no tick, and neither does
        // the pick.
        #expect(picked.ticked(heardFrom: nil) == .candidate("b"))
        #expect(picked.ticked(heardFrom: "elsewhere") == nil)
        // The server's choice is no promise of a service.
        #expect(PlayFromChoices(match(ways, current: ways[1])).ticked(heardFrom: "tide") == .automatic)
        #expect(
            PlayFromChoices(match(ways, current: ways[2], authority: "personal")).ticked(heardFrom: "navidrome")
                == .candidate("c"))
        // One service by two of its ids.
        let apple = [candidate("a", "apple-musickit"), candidate("b", "wave")]
        #expect(
            PlayFromChoices(match(apple, current: apple[0], authority: "personal")).ticked(heardFrom: "apple-download")
                == .candidate("a"))
    }

    @Test func aServiceThatIsHeardIsListedWithThisRecordingWhereItHasBoth() {
        let ways = [
            candidate("live", "tide", reasons: ["isrc_conflict"]), candidate("a", "tide"), candidate("b", "wave"),
        ]
        #expect(PlayFromChoices(match(ways, current: nil), heard: ["tide"]).places.map(\.id) == ["a", "b"])
    }

    @Test func noRowGoesWhileTheListShows() {
        let ways = [
            candidate("a", "tide"), candidate("b", "apple-musickit", reasons: ["isrc_conflict"]),
            candidate("c", "orbit", reasons: ["isrc_conflict"]),
        ]
        var offer = PlayFromOffer()
        // The service that delivers can go by an older id than the one that is listed.
        offer.ask(UUID(), heardFrom: "apple-download")
        offer.answer(match(ways, current: ways[0]))
        #expect(offer.choices?.places.map(\.id) == ["a", "b"])
        offer.hear("orbit")
        offer.hear(nil)
        #expect(offer.choices?.places.map(\.id) == ["a", "b", "c"])
        // A pick of a row like that one has to find it in a newer list as well.
        let newer = PlayFromChoices(match(ways, current: ways[0]), heard: offer.heard)
        #expect(offer.choices.flatMap { newer.same(as: .candidate("b"), from: $0) } == .candidate("b"))

        offer.ask(UUID(), heardFrom: "orbit")
        #expect(offer.choices?.places.map(\.id) == ["a", "c"])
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

    @Test func aPickIsTheSamePlaceInANewerList() {
        let shown = PlayFromChoices(match([candidate("a", "tide"), candidate("b", "orbit")], current: nil))
        let latest = PlayFromChoices(match([candidate("c", "orbit"), candidate("a", "wave")], current: nil))
        #expect(latest.same(as: .candidate("b"), from: shown) == .candidate("c"))
        #expect(latest.same(as: .candidate("a"), from: shown) == nil)
        #expect(latest.same(as: .automatic, from: shown) == .automatic)
    }
}

struct SourcePickNoticeTests {
    private let tide = AllstarrProvider(id: "tide", name: "Tide", iconURL: nil)
    private let orbit = AllstarrProvider(id: "orbit", name: "Orbit", iconURL: nil)

    private func attempts(
        _ outcome: AllstarrPlaybackAttempts.Attempt.Outcome?, failed: Bool = false, provider: AllstarrProvider? = nil
    ) -> AllstarrPlaybackAttempts {
        AllstarrPlaybackAttempts(
            failed: failed,
            attempts: outcome.map { [.init(providerId: "tide", providerName: "Tide", outcome: $0)] } ?? [],
            provider: provider)
    }

    @Test func aPickThatPlaysNeedsNoWords() {
        #expect(SourcePickNotice.text(wanted: tide, attempts: attempts(nil, provider: tide)) == nil)
        // It failed at first, and played after all.
        #expect(SourcePickNotice.text(wanted: tide, attempts: attempts(.timedOut, provider: tide)) == nil)
        #expect(SourcePickNotice.text(wanted: tide, attempts: attempts(nil)) == nil)
    }

    @Test func aPickAnotherServicePlaysForSaysWhichAndWhy() {
        #expect(
            SourcePickNotice.text(wanted: tide, attempts: attempts(.rateLimited, provider: orbit))
                == "Tide is busy. Playing from Orbit.")
        #expect(
            SourcePickNotice.text(wanted: tide, attempts: attempts(.timedOut, provider: orbit))
                == "Tide took too long. Playing from Orbit.")
        #expect(
            SourcePickNotice.text(wanted: tide, attempts: attempts(nil, provider: orbit))
                == "Tide isn't available. Playing from Orbit.")
    }

    @Test func aPickNobodyCouldPlayForSaysOnlyWhy() {
        #expect(
            SourcePickNotice.text(wanted: tide, attempts: attempts(.notFound, failed: true))
                == "Tide doesn't have this song.")
    }

    @Test func aSourceGivenUpSaysThatTheOldOnePlaysOn() {
        #expect(
            SourcePickNotice.text(wanted: tide, givenUpAfter: nil, playing: orbit)
                == "Couldn't play from Tide. Still playing from Orbit.")
        // The server delivered it, and nothing of it could be played.
        #expect(
            SourcePickNotice.text(wanted: tide, givenUpAfter: attempts(.timedOut, provider: tide), playing: orbit)
                == "Couldn't play from Tide. Still playing from Orbit.")
        #expect(
            SourcePickNotice.text(wanted: tide, givenUpAfter: attempts(.notFound, failed: true), playing: orbit)
                == "Tide doesn't have this song. Still playing from Orbit.")
        #expect(SourcePickNotice.text(wanted: tide, givenUpAfter: nil, playing: nil) == "Couldn't play from Tide.")
    }

    @Test func theBuiltInAppleMusicIsOneServiceUnderEachOfItsIDs() {
        let wanted = AllstarrProvider(id: "apple-download", name: "Apple Music", iconURL: nil)
        let playing = AllstarrProvider(id: "apple-musickit", name: "Apple Music", iconURL: nil)
        #expect(SourcePickNotice.text(wanted: wanted, attempts: attempts(nil, provider: playing)) == nil)
    }
}
