import Testing

struct LetterIndexMarksTests {
    private static func drawn(slot: Double, marked: String) -> String {
        zip(
            LetterIndexNavigation.letters,
            LetterIndexNavigation.marks(slot: slot, letterHeight: 12, marked: marked)
        ).map { letter, mark in
            switch mark {
            case .letter: letter
            case .dot: "."
            case .none: " "
            }
        }.joined()
    }

    @Test func everyLetterShowsWhereThereIsRoom() {
        #expect(Self.drawn(slot: 18, marked: "M") == "ABCDEFGHIJKLMNOPQRSTUVWXYZ#")
        #expect(Self.drawn(slot: 12, marked: "M") == "ABCDEFGHIJKLMNOPQRSTUVWXYZ#")
    }

    /// On a phone on its side the letters ran into each other.
    @Test func aShortIndexLeavesLettersOut() {
        #expect(Self.drawn(slot: 10, marked: "M") == "A.C.E.G.I.K.M.O.Q.S.U.W.Y.#")
    }

    @Test(arguments: [1.6, 5, 7, 9, 11.9]) func lettersNeverTouchAndTheMarkedOneAlwaysShows(slot: Double) {
        for marked in LetterIndexNavigation.letters {
            let marks = LetterIndexNavigation.marks(slot: slot, letterHeight: 12, marked: marked)
            #expect(marks.count == LetterIndexNavigation.letters.count)
            let shown = marks.indices.filter { marks[$0] == .letter }
            #expect(shown.contains { LetterIndexNavigation.letters[$0] == marked })
            #expect(zip(shown, shown.dropFirst()).allSatisfy { Double($1 - $0) * slot >= 12 })
        }
    }
}
