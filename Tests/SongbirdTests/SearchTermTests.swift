import Testing

@testable import ServerKit

struct SearchTermTests {
    @Test func searchTermsTakeStraightQuotesAndAlsoSearchWithoutApostrophes() {
        let term = JellyfinLibrary.searchableTerm("  That\u{2019}s what they all say ")
        #expect(term == "That's what they all say")
        #expect(JellyfinLibrary.searchVariants(of: term) == ["That's what they all say", "Thats what they all say"])
        #expect(JellyfinLibrary.searchVariants(of: "Paper Moons") == ["Paper Moons"])
        #expect(JellyfinLibrary.searchVariants(of: "'") == ["'"])
    }
}
