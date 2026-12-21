import SongbirdModels
import Testing

struct SearchCompletionsTests {
    @Test func recentSearchesLeadThenNamesThenTheLastWordFinished() {
        let completions = SearchCompletions.completions(
            for: "kim pe",
            recents: ["Kim Petras Detour", "something else"],
            names: ["Kim Petras", "Detour", "Petrichor", "kim petras"]
        )
        #expect(completions == ["Kim Petras Detour", "Kim Petras", "kim petrichor"])
    }

    @Test func oneLetterOffersNothing() {
        #expect(SearchCompletions.completions(for: "d", recents: ["detour"], names: ["Detour"]).isEmpty)
    }

    @Test func accentsAndCaseDontMatterAndWhatWasTypedIsntOffered() {
        let completions = SearchCompletions.completions(
            for: "beyonce", recents: [], names: ["Beyoncé", "BEYONCÉ", "Beyoncé Live"])
        #expect(completions == ["Beyoncé Live"])
    }

    @Test func whatStandsInBracketsIsntOffered() {
        let completions = SearchCompletions.completions(
            for: "detour", recents: [],
            names: [
                "Detour (feat. Emmylou Harris)", "detour (Explicit Version)", "Detour - Remastered 2011", "Detours",
            ])
        #expect(completions == ["Detours"])
    }
}
