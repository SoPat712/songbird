import CoreGraphics
import Testing

extension NowPlayingStageGeometry {
    /// As narrow as a small phone with Display Zoom, where every piece gets a little less room.
    fileprivate var isNarrow: Bool { min(size.width, size.height) <= 320 }
}

struct NowPlayingStageGeometryTests {
    /// Stages as the phones give them: from the top safe area to the bottom of the screen, inside the side safe areas.
    static let stages = [
        NowPlayingStageGeometry(
            size: CGSize(width: 402, height: 812), bottomInset: 34, isSideways: false, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 375, height: 647), bottomInset: 0, isSideways: false, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 440, height: 894), bottomInset: 34, isSideways: false, nameHeight: 70),
        NowPlayingStageGeometry(
            size: CGSize(width: 750, height: 402), bottomInset: 21, isSideways: true, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 667, height: 375), bottomInset: 0, isSideways: true, nameHeight: 53),
        // The smallest phone with Display Zoom.
        NowPlayingStageGeometry(
            size: CGSize(width: 320, height: 548), bottomInset: 0, isSideways: false, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 568, height: 320), bottomInset: 0, isSideways: true, nameHeight: 53),
        // iPad windows too narrow for the columns.
        NowPlayingStageGeometry(
            size: CGSize(width: 320, height: 1_000), bottomInset: 20, isSideways: false, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 507, height: 1_000), bottomInset: 20, isSideways: false, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 678, height: 1_000), bottomInset: 20, isSideways: false, nameHeight: 53),
    ]

    @Test(arguments: stages)
    func everythingAtRestStaysOnTheScreenAndApart(stage: NowPlayingStageGeometry) {
        let bounds = CGRect(origin: .zero, size: stage.size)
        for size in NowPlayingStageSize.allCases {
            let placement = stage.placement(size)
            #expect(bounds.contains(placement.cover), "\(size)")
            #expect(placement.cover.width == placement.cover.height)
            #expect(bounds.contains(placement.name), "\(size)")
            #expect(!placement.cover.intersects(placement.name), "\(size)")
            #expect(placement.name.width > NowPlayingStageGeometry.actionsWidth + (stage.isNarrow ? 100 : 120))
            guard size != .cover else { continue }
            #expect(bounds.contains(placement.pane), "\(size)")
            #expect(!placement.pane.intersects(placement.cover), "\(size)")
            #expect(!placement.pane.intersects(placement.name), "\(size)")
        }
    }

    @Test(arguments: stages)
    func theHalfPaneKeepsRoomToRead(stage: NowPlayingStageGeometry) {
        let half = stage.placement(.half)
        #expect(half.pane.height >= (stage.isNarrow ? 180 : 190))
        #expect(half.cover.width >= (stage.isNarrow ? 250 : 280))
        // The scaled lyrics fit the pane's width, and what lies below it is counted as hidden.
        let shownWidth = (stage.lyricsLayout.width - 46) * half.lyricsScale
        #expect(shownWidth <= half.pane.width + 0.5)
        for size in [NowPlayingStageSize.half, .full] {
            let placement = stage.placement(size)
            let shown = stage.lyricsLayout.height - stage.hiddenLyricsHeight(size)
            #expect(abs(shown - placement.pane.height / placement.lyricsScale) < 0.5, "\(size)")
        }
    }

    @Test func aPullMovesEveryPieceBetweenTheTwoRests() {
        let stage = Self.stages[0]
        let half = stage.placement(.half)
        let full = stage.placement(.full)
        #expect(half.mixed(with: full, by: 0) == half)
        #expect(half.mixed(with: full, by: 1) == full)
        #expect(half.mixed(with: full, by: 2) == full)
        let middle = half.mixed(with: full, by: 0.5)
        #expect(abs(middle.lyricsScale - (half.lyricsScale + 1) / 2) < 0.0001)
        // The cover makes room ahead of the lyrics, and waits for them on the way back.
        #expect(middle.cover.width < (half.cover.width + full.cover.width) / 2)
        #expect(full.mixed(with: half, by: 0.5).cover.width < (half.cover.width + full.cover.width) / 2)
        // The cover's buttons are gone before it is half way.
        #expect(middle.coverControls == 0)
        #expect(half.mixed(with: full, by: 0.1).coverControls > 0.5)
        #expect(full.mixed(with: half, by: 0.5).coverControls == 0.5)
    }

    @Test(arguments: stages)
    func atRestOneNameShowsInItsRow(stage: NowPlayingStageGeometry) {
        for size in NowPlayingStageSize.allCases {
            let placement = stage.placement(size)
            let shown = [placement.nameBelow, placement.nameBeside].filter { $0.opacity > 0 }
            #expect(shown.map(\.opacity) == [1], "\(size)")
            #expect(shown.first?.frame == placement.name, "\(size)")
        }
    }

    @Test(arguments: stages)
    func theNameTheCoverAndTheLyricsNeverCross(stage: NowPlayingStageGeometry) {
        for (from, to) in [
            (NowPlayingStageSize.half, NowPlayingStageSize.full), (.full, .half), (.cover, .half), (.half, .cover),
        ] {
            for step in 0...40 {
                let amount = CGFloat(step) / 40
                let placement = stage.placement(from).mixed(with: stage.placement(to), by: amount)
                for name in [placement.nameBelow, placement.nameBeside] where name.opacity > 0.01 {
                    #expect(!name.frame.intersects(placement.cover), "cover, \(from) to \(to) at \(amount)")
                    if placement.paneOpacity > 0.01 {
                        #expect(!name.frame.intersects(placement.pane), "lyrics, \(from) to \(to) at \(amount)")
                    }
                }
                if placement.paneOpacity > 0.01 {
                    #expect(!placement.pane.intersects(placement.cover), "words, \(from) to \(to) at \(amount)")
                }
            }
        }
    }

    @Test(arguments: stages)
    func upNextsRowsLineUpWithTheName(stage: NowPlayingStageGeometry) {
        for size in [NowPlayingStageSize.half, .full] {
            let rows = stage.queueLayout(size).width - NowPlayingStageGeometry.queueMargin * 2
            #expect(rows == stage.placement(size).pane.width, "\(size)")
        }
    }

    @Test func aPullLeftGrowsTheLyricsAndRightShrinksThem() {
        #expect(NowPlayingStageDrag.size(after: -90, velocity: 0, from: .cover) == .half)
        #expect(NowPlayingStageDrag.size(after: -90, velocity: 0, from: .half) == .full)
        #expect(NowPlayingStageDrag.size(after: -90, velocity: 0, from: .full) == .full)
        #expect(NowPlayingStageDrag.size(after: 90, velocity: 0, from: .full) == .half)
        #expect(NowPlayingStageDrag.size(after: 90, velocity: 0, from: .half) == .cover)
        #expect(NowPlayingStageDrag.size(after: 90, velocity: 0, from: .cover) == .cover)
    }

    @Test func aShortDragOnlyCountsAsAFlick() {
        #expect(NowPlayingStageDrag.size(after: -60, velocity: 0, from: .half) == .half)
        #expect(NowPlayingStageDrag.size(after: -40, velocity: -900, from: .half) == .full)
        // Thrown back the other way, or barely moved: nothing changes.
        #expect(NowPlayingStageDrag.size(after: -40, velocity: 900, from: .half) == .half)
        #expect(NowPlayingStageDrag.size(after: -12, velocity: -2000, from: .half) == .half)
        #expect(NowPlayingStageDrag.turnsCover(after: 100, velocity: 0))
        #expect(!NowPlayingStageDrag.turnsCover(after: 70, velocity: 0))
        #expect(NowPlayingStageDrag.turnsCover(after: -40, velocity: -900))
    }

    @Test func aDragFromTheLeadingEdgeStaysTheSwipeThatClosesThePlayer() {
        #expect(!NowPlayingStageDrag.begins(velocity: CGPoint(x: 300, y: 20), startX: 8))
        #expect(NowPlayingStageDrag.begins(velocity: CGPoint(x: -300, y: 20), startX: 8))
        #expect(NowPlayingStageDrag.begins(velocity: CGPoint(x: 300, y: 20), startX: 120))
        #expect(!NowPlayingStageDrag.begins(velocity: CGPoint(x: 100, y: 300), startX: 120))
    }
}
