import Testing

@testable import ServerKit

struct SearchNameMatchTests {
    @Test(arguments: [
        ("HUMBLE.", "humble", 0), ("HUMBLE. (Remix)", "humble", 1), ("Stay Humble", "humble", 2), ("DNA.", "humble", 3),
        ("Beyoncé", "beyonce", 0), ("That\u{2019}s What I Like", "thats what i like", 0), ("!!!", "!!!", 0),
    ])
    func marksCapitalsAndAccentsDoNotCount(name: String, term: String, tier: Int) {
        #expect(SearchNameMatch.tier(name: name, term: term) == tier)
    }

    @Test(arguments: [
        ("The Hills", "the hills the weeknd", 0), ("The Hills", "the weeknd the hills", 0),
        ("Starboy", "starboy by the weeknd", 0), ("Starboy (Remix)", "weeknd starboy", 1),
        ("The Hills", "the hills kendrick", 3), ("After Hours", "the weeknd", 3),
    ])
    func theArtistsNameIsNotPartOfTheTitle(name: String, term: String, tier: Int) {
        #expect(SearchNameMatch.tier(name: name, term: term, credits: ["The Weeknd"]) == tier)
    }
}
