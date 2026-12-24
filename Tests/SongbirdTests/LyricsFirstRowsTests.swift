import Testing

struct LyricsFirstRowsTests {
    /// At a song's start the first screen is its first six rows, built from the top.
    @Test func aSongsStartBuildsItsFirstRowsFromTheTop() {
        let range = LyricsFirstRows.range(around: 0, count: 40)
        #expect(range == 0..<6)
        #expect(LyricsFirstRows.order(of: range, around: 0) == [0, 1, 2, 3, 4, 5])
    }

    /// Mid-song the current line comes first, then the rows next to it, the earlier of two as near first.
    @Test func midSongTheCurrentLineComesFirst() {
        let range = LyricsFirstRows.range(around: 10, count: 40)
        #expect(range == 8..<16)
        #expect(LyricsFirstRows.order(of: range, around: 10) == [10, 9, 11, 8, 12, 13, 14, 15])
    }

    /// Half lyrics under the cover show no more than the first rows; a page full of them can show a dozen.
    @Test func aTallerPaneReachesFurtherDown() {
        #expect(LyricsFirstRows.reach(ofPane: 230) == 5)
        #expect(LyricsFirstRows.reach(ofPane: 620) == 12)
        #expect(LyricsFirstRows.reach(ofPane: 0) == 0)
    }

    /// The rows above the current line are out of sight, however near: those below that show come before them.
    @Test func rowsThatShowComeBeforeTheOthers() {
        let rest = LyricsFirstRows.rest(of: 24, without: Set(8..<16), around: 10, reach: 8)
        #expect(rest.prefix(3) == [16, 17, 18])
        #expect(rest[3] == 7)
        #expect(Set(rest) == Set(0..<8).union(16..<24))
    }

    /// Near a song's end the range stops at its last row; a song with no rows has none to build.
    @Test func theRangeStaysInsideTheSong() {
        #expect(LyricsFirstRows.range(around: 38, count: 40) == 36..<40)
        #expect(LyricsFirstRows.range(around: 0, count: 0).isEmpty)
        #expect(LyricsFirstRows.range(around: 3, count: 2) == 1..<2)
    }
}
