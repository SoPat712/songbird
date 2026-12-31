import Testing

struct LibraryTileGridTests {
    @Test(
        "No place in the grid stays empty, with or without Genres",
        arguments: [6, 7], [1, 2, 3, 4])
    func noHoles(count: Int, columns: Int) {
        let rows = LibraryTileGrid.rows(count: count, columns: columns)

        #expect(rows.flatMap { $0.map(\.tile) } == Array(0..<count))
        for row in rows { #expect(row.reduce(0) { $0 + $1.span } == columns) }
    }

    @Test("On a phone the last tile goes across both columns, and Favorites does where Genres is missing")
    func lastTileIsWide() {
        #expect(LibraryTileGrid.spans(count: 7, columns: 2) == [1, 1, 1, 1, 1, 1, 2])
        #expect(LibraryTileGrid.spans(count: 6, columns: 2) == [1, 1, 1, 1, 2, 2])
    }

    @Test("Fewer tiles than columns still fill their row")
    func fewTiles() {
        #expect(LibraryTileGrid.spans(count: 0, columns: 2).isEmpty)
        #expect(LibraryTileGrid.spans(count: 1, columns: 2) == [2])
        #expect(LibraryTileGrid.spans(count: 2, columns: 2) == [2, 2])
    }
}
