import Testing

struct LetterIndexSectionTests {
    @Test func aStrayTitleDoesNotPassForItsLettersSection() {
        // The end of a list in the server's order: L to Y, then titles its sort names put last.
        let tail = ["Long Road", "Maps", "Yellow", "Électronique", "\u{00A0}Halo", "Ça ira"]
        #expect(LetterIndexNavigation.holdsSection("M", titles: tail, windowStart: 1_800))
        #expect(LetterIndexNavigation.holdsSection("Y", titles: tail, windowStart: 1_800))
        // E, H and C only file there by their titles; their real sections are elsewhere.
        #expect(!LetterIndexNavigation.holdsSection("E", titles: tail, windowStart: 1_800))
        #expect(!LetterIndexNavigation.holdsSection("H", titles: tail, windowStart: 1_800))
        #expect(!LetterIndexNavigation.holdsSection("C", titles: tail, windowStart: 1_800))
        #expect(!LetterIndexNavigation.holdsSection("Z", titles: tail, windowStart: 1_800))
    }

    @Test func aWindowThatStartsPartwayMayStartPartwayThroughItsFirstLetter() {
        let window = ["Ride", "Run", "Sail", "Stay"]
        // From the top of the list the first letter is whole.
        #expect(LetterIndexNavigation.holdsSection("R", titles: window, windowStart: 0))
        // Partway through the list it is whole only when the letter is known to start inside the window.
        #expect(!LetterIndexNavigation.holdsSection("R", titles: window, windowStart: 1_271))
        #expect(LetterIndexNavigation.holdsSection("R", titles: window, windowStart: 1_271, knownStart: 1_271))
        #expect(!LetterIndexNavigation.holdsSection("R", titles: window, windowStart: 1_271, knownStart: 1_240))
        #expect(LetterIndexNavigation.holdsSection("S", titles: window, windowStart: 1_271))
    }

    @Test func titlesOutsideTheAlphabetSayNothingAboutTheOrder() {
        // Digits and punctuation sort first on the server; the letters after them are still in order.
        let top = ["(Just One) Touch", "99 Problems", "Alright", "Bad Idea"]
        #expect(LetterIndexNavigation.holdsSection("A", titles: top, windowStart: 0))
        #expect(LetterIndexNavigation.holdsSection("B", titles: top, windowStart: 0))
        #expect(LetterIndexNavigation.holdsSection("#", titles: top, windowStart: 0))
        #expect(!LetterIndexNavigation.holdsSection("#", titles: ["Alright"], windowStart: 0))
    }

    @Test func aLetterNearTheEndStillComesWithAFullPage() {
        // The page starts at the letter, unless that leaves less than a page: one song couldn't be scrolled.
        #expect(LetterIndexNavigation.pageStart(offset: 600, total: 1_471, pageSize: 200) == 600)
        #expect(LetterIndexNavigation.pageStart(offset: 1_470, total: 1_471, pageSize: 200) == 1_271)
        #expect(LetterIndexNavigation.pageStart(offset: 1_471, total: 1_471, pageSize: 200) == 1_271)
        #expect(LetterIndexNavigation.pageStart(offset: 40, total: 120, pageSize: 200) == 0)
        #expect(LetterIndexNavigation.pageStart(offset: 40, total: nil, pageSize: 200) == 40)
    }

    @Test func theIndexMarksTheLetterAtTheTopOfTheList() {
        let order = ["A", "B", "D", "#"]
        func top(_ passed: [String: Bool]) -> String? {
            LetterIndexNavigation.letterAtTop(passed: passed, order: order)
        }
        // At the top of the page no heading has passed yet.
        #expect(top(["A": false, "B": false]) == "A")
        #expect(top(["A": true, "B": false]) == "A")
        // Several short letters in view: the last one that passed.
        #expect(top(["A": true, "B": true, "D": false]) == "B")
        // Scrolling back up, D's heading comes down into view: the list stands under B again.
        #expect(top(["D": false]) == "B")
        // In the middle of a long letter no heading is near, and the mark stays.
        #expect(top([:]) == nil)
        #expect(top(["#": true]) == "#")
    }

    @Test func aTitleFilesUnderItsFirstLetterWithoutCaseOrAccent() {
        #expect(LetterIndexNavigation.letter(of: "  ride") == "R")
        #expect(LetterIndexNavigation.letter(of: "Électronique") == "E")
        #expect(LetterIndexNavigation.letter(of: "(Just One) Touch") == "#")
        #expect(LetterIndexNavigation.letter(of: "") == "#")
    }
}
