import CoreGraphics
import Testing

@Suite("Wide pages") struct WidePageTests {
    private static let upright = WidePage(width: 810, height: 1_080)
    private static let sideways = WidePage(width: 1_080, height: 810)
    private static let largeUpright = WidePage(width: 1_024, height: 1_366)
    private static let largeSideways = WidePage(width: 1_366, height: 1_024)

    @Test func theMarginGrowsOnTheWidestPages() {
        #expect(Self.upright.margin == 24)
        #expect(Self.sideways.margin == 24)
        #expect(WidePage(width: 1_100, height: 800).margin == 32)
        #expect(Self.largeSideways.margin == 32)
    }

    /// A window being resized would otherwise lay its page out with every point.
    @Test func aFewPointsMoreAreTheSamePage() {
        #expect(WidePage(width: 1_081, height: 812) == WidePage(width: 1_088, height: 819))
        #expect(WidePage(width: 1_079, height: 810) != Self.sideways)
    }

    @Test func aWideLowPageHasTheCoverBesideTheSongs() {
        #expect(Self.sideways.isSideways)
        #expect(Self.largeSideways.isSideways)
        #expect(!Self.upright.isSideways)
        #expect(!Self.largeUpright.isSideways)
        // Too narrow for two columns, though wider than tall.
        #expect(!WidePage(width: 760, height: 600).isSideways)
    }

    @Test(arguments: [
        WidePage(width: 800, height: 600), WidePage(width: 1_080, height: 810), WidePage(width: 1_180, height: 820),
        WidePage(width: 1_366, height: 1_024),
    ])
    func theCoverAndTheSongsShareTheWholePage(page: WidePage) {
        #expect((320...400).contains(page.sideCoverSize))
        #expect(page.sideColumnWidth + page.sideListWidth + 2 * page.margin == page.width)
        #expect(page.sideListWidth >= 380)
    }

    @Test func anUprightHeaderHasACoverOfAboutAThird() {
        #expect((260...300).contains(Self.upright.headerCoverSize))
        #expect(Self.largeUpright.headerCoverSize == 300)
    }

    @Test func shortSongListsHaveTwoColumnsWhereEachIsAsWideAsAPhone() {
        for page in [Self.upright, Self.sideways, Self.largeUpright, Self.largeSideways] {
            #expect(WidePage.songColumns(in: page.contentWidth, isAccessibilitySize: false) == 2)
            #expect(WidePage.songColumns(in: page.contentWidth, isAccessibilitySize: true) == 1)
        }
        #expect(WidePage.songColumns(in: Self.sideways.halfWidth, isAccessibilitySize: false) == 1)
        #expect(WidePage.songColumns(in: 0, isAccessibilitySize: false) == 1)
        #expect(Self.sideways.songColumnGap >= Self.sideways.margin + 20)
        #expect(2 * Self.sideways.songColumnWidth + Self.sideways.songColumnGap == Self.sideways.contentWidth)
    }

    @Test func rowsThatOpenAPageStandSideBySide() {
        func columns(_ page: WidePage, isAccessibilitySize: Bool = false) -> Int {
            WidePage.openingRowColumns(
                in: page.contentWidth, spacing: page.margin, isAccessibilitySize: isAccessibilitySize)
        }
        #expect(columns(Self.upright) == 2)
        #expect(columns(Self.sideways) == 2)
        #expect(columns(Self.largeSideways) == 3)
        #expect(columns(Self.largeSideways, isAccessibilitySize: true) == 1)
    }

    @Test func theAlbumHasAColumnOnlyInAWideRow() {
        #expect(WidePage.albumColumnWidth(rowWidth: Self.upright.contentWidth) != nil)
        #expect(WidePage.albumColumnWidth(rowWidth: Self.sideways.sideListWidth) != nil)
        #expect(WidePage.albumColumnWidth(rowWidth: Self.sideways.halfWidth) == nil)
        #expect(WidePage.albumColumnWidth(rowWidth: 370) == nil)
        // More than a third of the widest rows, where a short title ended far before the album.
        #expect(WidePage.albumColumnWidth(rowWidth: 750) == 210)
        #expect(WidePage.albumColumnWidth(rowWidth: 1_000) == 360)
        #expect(WidePage.albumColumnWidth(rowWidth: 1_300) == 468)
    }

    @Test func equalCardsFillTheWidth() {
        let width: CGFloat = 1_032
        let count = WidePage.cardCount(in: width, narrowest: 240, spacing: 16)
        #expect(count == 4)
        let card = WidePage.columnWidth(in: width, columns: count, spacing: 16)
        #expect(card >= 240)
        #expect(card * CGFloat(count) + 16 * CGFloat(count - 1) == width)
        #expect(WidePage.cardCount(in: 0, narrowest: 240, spacing: 16) == 1)
    }

    @Test(arguments: [
        (1, 1, 1), (4, 1, 4), (6, 2, 3), (8, 2, 4), (9, 3, 3), (12, 3, 4), (20, 3, 4), (0, 2, 4),
    ])
    func stacksOfMixesEndAtTheMargin(count: Int, rows: Int, columns: Int) {
        let shape = WidePage.stackShape(count: count, columns: 4)
        #expect(shape.rows == rows)
        #expect(shape.columns == columns)
    }

    @Test func rowsOfMixesAreFull() {
        /// Cards to a row, and rows.
        func cards(_ page: WidePage, count: Int, fitting: Int) -> [Int] {
            let shape = page.mixCards(count: count, fitting: fitting)
            return [shape.columns, shape.rows]
        }
        // Four mixes and room for three: one row of three, not a fourth alone or cut off at the edge.
        #expect(cards(Self.upright, count: 4, fitting: 3) == [3, 1])
        #expect(cards(Self.upright, count: 12, fitting: 3) == [3, 2])
        #expect(cards(Self.sideways, count: 12, fitting: 4) == [4, 1])
        #expect(cards(Self.upright, count: 2, fitting: 3) == [2, 1])
        #expect(cards(Self.upright, count: 0, fitting: 3) == [1, 1])
        // Beside the sidebar a page is about as wide as it is tall.
        #expect(cards(WidePage(width: 800, height: 810), count: 12, fitting: 3) == [3, 1])
    }

    @Test func sectionsBesideEachOtherFillThePageAndEndTogether() {
        #expect(Self.sideways.pairedRows(underCards: 246, songs: 10, tiles: 18) == 5)
        #expect(WidePage(width: 1_096, height: 1_024).pairedRows(underCards: 250, songs: 10, tiles: 18) == 8)
        // No more rows than both have something for.
        #expect(Self.largeSideways.pairedRows(underCards: 250, songs: 10, tiles: 12) == 6)
        #expect(Self.largeSideways.pairedRows(underCards: 250, songs: 5, tiles: 40) == 5)
        #expect(Self.largeSideways.pairedRows(underCards: 250, songs: 2, tiles: 3) == 4)
        // While both load.
        #expect(Self.sideways.pairedRows(underCards: 246, songs: .max, tiles: .max) == 5)
    }

    @Test func coversThatLeadAPageFillIt() {
        /// Covers to a row, and how tall they are.
        func covers(_ page: WidePage, count: Int) -> [CGFloat] {
            let shape = page.leadingCovers(count: count, narrowest: 164, spacing: 12)
            return [CGFloat(shape.columns), shape.height]
        }
        #expect(covers(WidePage(width: 800, height: 810), count: 4) == [4, 179])
        #expect(covers(Self.upright, count: 6) == [4, 182])
        #expect(covers(Self.sideways, count: 4) == [4, 249])
        #expect(covers(Self.largeSideways, count: 4) == [4, 315])
        // One alone keeps to half the page, and isn't as tall as that is wide.
        #expect(covers(Self.upright, count: 1) == [2, 346])
    }

    @Test func tilesComeOutEven() {
        #expect((1...9).map(WidePage.tileColumns) == [1, 2, 3, 4, 2, 3, 2, 4, 3])
    }

    @Test func twoColumnsAreReadDownTheFirstAndThenTheSecond() {
        #expect(WidePage.columnRanges(count: 8, columns: 2) == [0..<4, 4..<8])
        #expect(WidePage.columnRanges(count: 5, columns: 2) == [0..<3, 3..<5])
        #expect(WidePage.columnRanges(count: 1, columns: 2) == [0..<1])
        #expect(WidePage.columnRanges(count: 0, columns: 2).isEmpty)
        #expect(WidePage.columnRanges(count: 4, columns: 1) == [0..<4])
    }
}
