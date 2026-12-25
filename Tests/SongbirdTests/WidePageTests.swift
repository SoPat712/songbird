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
