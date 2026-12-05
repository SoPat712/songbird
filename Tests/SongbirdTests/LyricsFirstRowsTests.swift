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

    /// Near a song's end the range stops at its last row; a song with no rows has none to build.
    @Test func theRangeStaysInsideTheSong() {
        #expect(LyricsFirstRows.range(around: 38, count: 40) == 36..<40)
        #expect(LyricsFirstRows.range(around: 0, count: 0).isEmpty)
        #expect(LyricsFirstRows.range(around: 3, count: 2) == 1..<2)
    }
}
