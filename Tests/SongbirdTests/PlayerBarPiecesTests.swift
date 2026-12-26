import CoreGraphics
import Testing

@Suite("The wide window's player bar") struct PlayerBarPiecesTests {
    @Test func theBarStaysClearOfThePagesEdgesAndStopsGrowing() {
        #expect(PlayerBarPieces.barWidth(in: 530) == 498)
        #expect(PlayerBarPieces.barWidth(in: 800) == 760)
        #expect(PlayerBarPieces.barWidth(in: 1_366) == 760)
        #expect(PlayerBarPieces.barWidth(in: 0) == 0)
    }

    /// Beside the sidebar, sideways and with the tabs at the top.
    @Test(arguments: [800, 810, 1_080, 1_366] as [CGFloat])
    func aWidePageHasEveryButton(room: CGFloat) {
        #expect(PlayerBarPieces(room: room) == .all)
    }

    @Test func anUprightPageBesideTheSidebarKeepsLyricsAndUpNext() {
        let pieces = PlayerBarPieces(room: 530)
        #expect(pieces == PlayerBarPieces(pages: true, menu: false, star: false, modes: false))
        #expect(pieces.titleWidth(in: 530) >= PlayerBarPieces.narrowestTitle)
    }

    @Test func buttonsLeaveInTheirOrder() {
        var last = PlayerBarPieces.all
        for room in stride(from: 1_000, through: 300, by: -1) as StrideThrough<CGFloat> {
            let pieces = PlayerBarPieces(room: room)
            #expect(pieces.pages || !pieces.menu)
            #expect(pieces.menu || !pieces.star)
            #expect(pieces.star || !pieces.modes)
            // Nothing comes back on the way down.
            #expect(last.pages || !pieces.pages)
            #expect(last.menu || !pieces.menu)
            #expect(last.star || !pieces.star)
            #expect(last.modes || !pieces.modes)
            last = pieces
        }
        #expect(last == PlayerBarPieces(pages: false, menu: false, star: false, modes: false))
    }

    @Test func theTitleHasItsRoomWhileAnyButtonIsLeftToTakeAway() {
        for room in stride(from: 450, through: 1_000, by: 1) as StrideThrough<CGFloat> {
            for title in [150, 210] as [CGFloat] {
                let pieces = PlayerBarPieces(room: room, narrowestTitle: title)
                #expect(pieces.titleWidth(in: room) >= title || !pieces.pages)
            }
        }
    }

    @Test func largeTextTakesTheRoomFromTheButtons() {
        let largest = PlayerBarPieces.narrowestTitle(textScale: 3)
        #expect(largest == 210)
        #expect(PlayerBarPieces.narrowestTitle(textScale: 0.8) == PlayerBarPieces.narrowestTitle)
        #expect(PlayerBarPieces(room: 700) == .all)
        #expect(PlayerBarPieces(room: 700, narrowestTitle: largest).modes == false)
        #expect(PlayerBarPieces(room: 800, narrowestTitle: largest) == .all)
    }
}
