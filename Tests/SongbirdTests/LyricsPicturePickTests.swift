import Testing

struct LyricsPicturePickTests {
    private func pick(_ lines: Int..., fits: (ClosedRange<Int>) -> Bool = { _ in true }) -> LyricsPicturePick {
        var pick = LyricsPicturePick(lines[0])
        for line in lines.dropFirst() { _ = pick.tap(line, fits: fits) }
        return pick
    }

    @Test func aNeighbourJoinsOnEitherSide() {
        #expect(pick(4, 5, 3).range == 3...5)
    }

    @Test func aLineNearbyBringsTheLinesBetween() {
        #expect(pick(4, 7).range == 4...7)
    }

    @Test func aLineTooFarAwayStartsOver() {
        #expect(pick(4, 5, 20).range == 20...20)
    }

    @Test func anEndLineIsTakenAwayAgain() {
        #expect(pick(4, 5, 6, 6).range == 4...5)
        #expect(pick(4, 5, 6, 4).range == 5...6)
    }

    @Test func aLineInTheMiddleGoesWithTheShorterEnd() {
        #expect(pick(1, 6, 2).range == 3...6)
        #expect(pick(1, 6, 5).range == 1...4)
    }

    @Test func theLastLineStays() {
        #expect(pick(4, 4).range == 4...4)
    }

    @Test func aFullPictureKeepsItsLines() {
        var full = pick(1, LyricsPicturePick.limit)
        #expect(full.range.count == LyricsPicturePick.limit)
        let joined = full.tap(LyricsPicturePick.limit + 1) { _ in true }
        #expect(!joined)
        #expect(full.range == 1...LyricsPicturePick.limit)
    }

    @Test func aLineWithoutRoomIsRefused() {
        var two = pick(4, 5)
        let joined = two.tap(6) { $0.count <= 2 }
        #expect(!joined)
        #expect(two.range == 4...5)
    }

    @Test func linesThatNoLongerFitGoFromTheEnd() {
        var four = pick(4, 7)
        four.shrink { $0.count <= 2 }
        #expect(four.range == 4...5)
        four.shrink { _ in false }
        #expect(four.range == 4...4)
    }
}
