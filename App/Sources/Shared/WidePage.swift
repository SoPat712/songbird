import CoreGraphics

/// The room a page has in a wide iPad window, and the measures every page takes from it: one side margin, the columns
/// a list of songs has, the size of a header's cover. Pages ask for these instead of choosing widths of their own, so
/// headings, buttons, lists and grids start and end on the same two lines everywhere.
struct WidePage: Equatable, Sendable {
    /// Beside the bars and the player, in steps: a window being resized lays its page out every few points and not
    /// with each one.
    let width: CGFloat
    /// From the window's top to its bottom, bars included, so a bar or the keyboard coming and going changes nothing.
    let height: CGFloat

    init(width: CGFloat, height: CGFloat) {
        self.width = Self.stepped(width)
        self.height = Self.stepped(height)
    }

    /// An upright iPad, for a page that hasn't been measured yet.
    static let standard = WidePage(width: 820, height: 1_180)

    private static func stepped(_ length: CGFloat) -> CGFloat { (length / 10).rounded(.down) * 10 }

    /// The space at both sides of everything on the page, and between two columns.
    var margin: CGFloat { width >= 1_100 ? 32 : 24 }

    /// Between the margins.
    var contentWidth: CGFloat { max(0, width - 2 * margin) }

    // MARK: - Pages of one album or playlist

    /// The cover and the buttons stand in a column of their own beside the songs.
    var isSideways: Bool { width >= 800 && width > height }

    /// The cover in that column, which fills it between two margins: about a third of the page, and never so tall
    /// that the title and the buttons no longer fit under it.
    var sideCoverSize: CGFloat { min(400, max(320, min(width * 0.32, height * 0.42))).rounded() }

    var sideColumnWidth: CGFloat { sideCoverSize + 2 * margin }

    /// What the songs beside that column have between their margins.
    var sideListWidth: CGFloat { max(0, contentWidth - sideColumnWidth) }

    /// The cover at the left of an upright page's header.
    var headerCoverSize: CGFloat { min(300, max(200, contentWidth * 0.36)).rounded() }

    // MARK: - Home

    /// Two short sections stand beside each other instead of under each other.
    var pairsSections: Bool { width >= 1_000 && width > height }

    /// One of two columns with the margin between them.
    var halfWidth: CGFloat { Self.columnWidth(in: contentWidth, columns: 2, spacing: margin) }

    /// Mixes as large cards, `fitting` of them to a row. Every row is full: a second one only on a page much taller
    /// than it is wide and with mixes enough for both, and with fewer mixes than fit the cards are wider.
    func mixCards(count: Int, fitting: Int) -> (columns: Int, rows: Int) {
        let columns = max(1, min(count, fitting))
        return (columns, height > width * 1.2 && count >= 2 * columns ? 2 : 1)
    }

    /// A song's row, and with the gap under it a small card beside one.
    static let rowHeight: CGFloat = 60

    /// How many rows two sections beside each other have under one row of cards: as many as reach the player in the
    /// window's corner, and as both can fill, so that they end on one line. `tiles` stand two to a row.
    func pairedRows(underCards cardHeight: CGFloat, songs: Int, tiles: Int) -> Int {
        // The bar with the page's title, two rows of section names with their gaps, and the player's own height.
        let room = Int((height - cardHeight - 262) / Self.rowHeight)
        return max(4, min(room, songs, tiles / 2))
    }

    // MARK: - For You

    /// Covers in a row that lead a page, with words under them. They fill the row, square unless that would take more
    /// than a third of the page's height. With more covers than fit, the row scrolls.
    func leadingCovers(count: Int, narrowest: CGFloat, spacing: CGFloat) -> (columns: Int, height: CGFloat) {
        let fitting = Self.cardCount(in: contentWidth, narrowest: narrowest, spacing: spacing)
        let columns = min(fitting, max(2, count))
        let width = Self.columnWidth(in: contentWidth, columns: columns, spacing: spacing)
        return (columns, min(width, max(narrowest, height * 0.32)).rounded())
    }

    // MARK: - Lists and rows

    /// One of some equal columns.
    static func columnWidth(in width: CGFloat, columns: Int, spacing: CGFloat) -> CGFloat {
        let columns = CGFloat(max(1, columns))
        return max(0, (width - spacing * (columns - 1)) / columns)
    }

    /// How many cards at least `narrowest` wide stand beside each other; stretched evenly they fill the width.
    static func cardCount(in width: CGFloat, narrowest: CGFloat, spacing: CGFloat) -> Int {
        max(1, Int((max(0, width) + spacing) / (narrowest + spacing)))
    }

    /// Between two columns of songs. A row ends in its menu and the next one's star stands before its cover: with only
    /// the margin between them the two touched, and the columns read as one line.
    var songColumnGap: CGFloat { margin + 20 }

    /// One of two columns of songs.
    var songColumnWidth: CGFloat { Self.columnWidth(in: contentWidth, columns: 2, spacing: songColumnGap) }

    /// A short list of songs goes in two columns once each is about as wide as a phone's list.
    static func songColumns(in width: CGFloat, isAccessibilitySize: Bool) -> Int {
        !isAccessibilitySize && width >= 660 ? 2 : 1
    }

    /// Rows that open a page say only a name and a line under it: they stand side by side, each about as wide as a
    /// small phone's.
    static func openingRowColumns(in width: CGFloat, spacing: CGFloat, isAccessibilitySize: Bool) -> Int {
        isAccessibilitySize ? 1 : min(3, cardCount(in: width, narrowest: 340, spacing: spacing))
    }

    /// Small cards in stacks that scroll sideways: as few rows, three at most, as bring every stack on screen, and no
    /// more columns than there are stacks, so they end at the margin.
    static func stackShape(count: Int, columns: Int) -> (rows: Int, columns: Int) {
        let columns = max(1, columns)
        guard count > 0 else { return (2, columns) }
        let rows = min(3, (count + columns - 1) / columns)
        return (rows, min(columns, (count + rows - 1) / rows))
    }

    /// A handful of numbers in equal tiles: one row for up to four, then rows that come out even.
    static func tileColumns(count: Int) -> Int {
        if count <= 4 { return max(1, count) }
        return count.isMultiple(of: 4) ? 4 : count.isMultiple(of: 3) ? 3 : 2
    }

    /// As wide as Play and Shuffle get, with whatever stands beside them. Stretched over a whole page, two buttons
    /// were most of what it showed.
    static let widestButtons: CGFloat = 420

    /// The room the album has between a song's title and its length, or nil where the title needs it all. The wider
    /// the row, the larger its share: titles don't get longer, and most ended far before the album began.
    static func albumColumnWidth(rowWidth: CGFloat) -> CGFloat? {
        guard rowWidth >= 600 else { return nil }
        let wide = min(1, max(0, (rowWidth - 800) / 200))
        return min(480, (rowWidth * (0.28 + 0.08 * wide)).rounded())
    }

    /// The items of each column, to be read down the first and then the second. Earlier columns take the odd one.
    static func columnRanges(count: Int, columns: Int) -> [Range<Int>] {
        guard count > 0 else { return [] }
        let columns = min(count, max(1, columns))
        let rows = count / columns
        let longer = count % columns
        var start = 0
        return (0..<columns).map { column in
            let end = start + rows + (column < longer ? 1 : 0)
            defer { start = end }
            return start..<end
        }
    }
}
