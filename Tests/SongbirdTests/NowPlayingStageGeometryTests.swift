import CoreGraphics
import Foundation
import Testing

extension NowPlayingStageGeometry {
    /// As narrow as a small phone with Display Zoom, where every piece gets a little less room.
    fileprivate var isNarrow: Bool { min(size.width, size.height) <= 320 }

    fileprivate func arranged(_ layout: NowPlayingSidewaysLayout) -> Self {
        var geometry = self
        geometry.sidewaysLayout = layout
        return geometry
    }
}

struct NowPlayingStageGeometryTests {
    typealias Size = NowPlayingStageSize
    /// Stages as the phones give them: from the top safe area to the bottom of the screen, inside the side safe areas.
    static let upright = [
        NowPlayingStageGeometry(
            size: CGSize(width: 402, height: 812), bottomInset: 34, isSideways: false, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 375, height: 647), bottomInset: 0, isSideways: false, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 440, height: 894), bottomInset: 34, isSideways: false, nameHeight: 70),
        // The smallest phone with Display Zoom.
        NowPlayingStageGeometry(
            size: CGSize(width: 320, height: 548), bottomInset: 0, isSideways: false, nameHeight: 53),
        // iPad windows too narrow for the columns.
        NowPlayingStageGeometry(
            size: CGSize(width: 320, height: 1_000), bottomInset: 20, isSideways: false, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 507, height: 1_000), bottomInset: 20, isSideways: false, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 678, height: 1_000), bottomInset: 20, isSideways: false, nameHeight: 53),
    ]
    static let onItsSide = [
        NowPlayingStageGeometry(
            size: CGSize(width: 750, height: 402), bottomInset: 21, isSideways: true, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 667, height: 375), bottomInset: 0, isSideways: true, nameHeight: 53),
        NowPlayingStageGeometry(
            size: CGSize(width: 568, height: 320), bottomInset: 0, isSideways: true, nameHeight: 53),
    ]
    static let layouts: [NowPlayingSidewaysLayout] = {
        // The controls also lie under the lyrics, where the cover was made too small to hold them.
        let ready: [NowPlayingSidewaysLayout] = [.balanced, .init(controls: .belowLyrics), .sidePanel]
        return ready
            + ready.map { layout in
                var other = layout
                other.coverIsLeading = false
                return other
            }
    }()
    static let stages = upright + onItsSide.flatMap { stage in layouts.map { stage.arranged($0) } }

    @Test(arguments: stages)
    func everythingAtRestStaysOnTheScreenAndApart(stage: NowPlayingStageGeometry) {
        let bounds = CGRect(origin: .zero, size: stage.size)
        for size in Size.allCases {
            let placement = stage.placement(size)
            #expect(bounds.contains(placement.cover), "\(size)")
            #expect(placement.cover.width == placement.cover.height)
            #expect(bounds.contains(placement.name), "\(size)")
            #expect(!placement.cover.intersects(placement.name), "\(size)")
            #expect(placement.name.width > NowPlayingStageGeometry.actionsWidth + (stage.isNarrow ? 80 : 100))
            #expect(bounds.contains(placement.pane), "\(size)")
            #expect(!placement.pane.intersects(placement.cover), "\(size)")
            #expect(!placement.pane.intersects(placement.name), "\(size)")
            let rows = [placement.controls, placement.smallButtons].filter { $0.opacity > 0 }
            for row in rows {
                #expect(bounds.contains(row.frame), "\(size)")
                #expect(row.frame.maxY <= stage.size.height - stage.bottomInset, "\(size)")
                #expect(!row.frame.intersects(placement.pane), "\(size)")
                #expect(!row.frame.intersects(placement.name), "\(size)")
                #expect(placement.coverShade > 0 || !row.frame.intersects(placement.cover), "\(size)")
            }
            #expect(!placement.controls.frame.intersects(placement.smallButtons.frame), "\(size)")
        }
    }

    /// Beside the big cover there is room for two songs of a list, so upright it never shows there.
    @Test func upNextHasThePageUpright() {
        for request in NowPlayingStagePage.Request.allCases {
            for (isFull, hasLyrics) in [(false, false), (false, true), (true, false), (true, true)] {
                let page = NowPlayingStagePage(request, isSideways: false, isFull: isFull, hasLyrics: hasLyrics)
                #expect(!page.showsQueue || page.size == .full, "\(request) \(isFull) \(hasLyrics)")
            }
        }
        func page(_ request: NowPlayingStagePage.Request, isFull: Bool, hasLyrics: Bool = true) -> NowPlayingStagePage {
            NowPlayingStagePage(request, isSideways: false, isFull: isFull, hasLyrics: hasLyrics)
        }
        #expect(page(.queue, isFull: false).showsQueue)
        #expect(page(.lyrics, isFull: false).size == .half)
        #expect(page(.lyrics, isFull: true).size == .full)
        #expect(!page(.lyrics, isFull: true).showsQueue)
        #expect(page(.cover, isFull: true, hasLyrics: false).size == .half)
    }

    /// Up next came by itself where lyrics had the page, and pressing its button did not send it away.
    @Test(arguments: [false, true])
    func aSongWithoutLyricsHasTheCoverAndUpNextOnlyWhenAsked(isSideways: Bool) {
        for isFull in [false, true] {
            let page = NowPlayingStagePage(.lyrics, isSideways: isSideways, isFull: isFull, hasLyrics: false)
            #expect(!page.showsQueue && page.size == .half, "\(isFull)")
            #expect(
                NowPlayingStagePage(.queue, isSideways: isSideways, isFull: isFull, hasLyrics: false).showsQueue,
                "\(isFull)")
        }
    }

    @Test func sidewaysUpNextStandsBesideTheCover() {
        for isFull in [false, true] {
            let size: Size = isFull ? .full : .half
            let queue = NowPlayingStagePage(.queue, isSideways: true, isFull: isFull, hasLyrics: true)
            #expect(queue.showsQueue && queue.size == size)
            let lyrics = NowPlayingStagePage(.lyrics, isSideways: true, isFull: isFull, hasLyrics: true)
            #expect(!lyrics.showsQueue && lyrics.size == size)
            // Beside the cover, a server without lyrics has nothing else to show.
            #expect(NowPlayingStagePage(.cover, isSideways: true, isFull: isFull, hasLyrics: false).showsQueue)
        }
    }

    /// A second and third quick tap has to find the same button, whatever the first one started.
    @Test(arguments: upright)
    func uprightTheButtonsStayPutWhenTheLyricsGrow(stage: NowPlayingStageGeometry) {
        let half = stage.placement(.half)
        let full = stage.placement(.full)
        #expect(half.controls == full.controls)
        #expect(half.smallButtons == full.smallButtons)
        for step in 0...10 {
            let moving = half.mixed(with: full, by: CGFloat(step) / 10)
            #expect(moving.controls == half.controls)
            #expect(moving.smallButtons == half.smallButtons)
        }
    }

    @Test(arguments: upright)
    func bothRowsLieOnTheBar(stage: NowPlayingStageGeometry) throws {
        for size in Size.allCases {
            let placement = stage.placement(size)
            let bar = try #require(placement.bar)
            #expect(CGRect(origin: .zero, size: stage.size).contains(bar), "\(size)")
            #expect(bar.contains(placement.controls.frame), "\(size)")
            #expect(bar.contains(placement.smallButtons.frame), "\(size)")
            #expect(!bar.intersects(placement.pane), "\(size)")
            #expect(placement.barDrop == 0)
        }
    }

    /// Nothing but the bar and the lyrics' lower edge moves, so the lyrics aren't laid out again for it and the line
    /// being sung stays where it is.
    @Test(arguments: upright)
    func theBarLeavesOnlyRoomForLyricsBehind(stage: NowPlayingStageGeometry) throws {
        for size in Size.allCases {
            let shown = stage.placement(size)
            let away = stage.placement(size, barIsAway: true)
            let bar = try #require(away.bar)
            #expect(bar.minY + away.barDrop > stage.size.height, "\(size)")
            #expect(away.pane.maxY <= stage.size.height - stage.bottomInset, "\(size)")
            #expect(away.pane.height > shown.pane.height + 150, "\(size)")
            #expect(stage.lyricsLayout.height >= away.pane.height / away.lyricsScale - 0.5, "\(size)")
            var back = away
            back.pane = shown.pane
            back.barDrop = 0
            #expect(back == shown, "\(size)")
            for step in 0...10 {
                let moving = shown.mixed(with: away, by: CGFloat(step) / 10)
                #expect(moving.pane.maxY < bar.minY + moving.barDrop, "\(size) at \(step)")
            }
        }
    }

    @Test(arguments: onItsSide)
    func sidewaysThereIsNoBar(stage: NowPlayingStageGeometry) {
        for size in Size.allCases {
            #expect(stage.placement(size).bar == nil)
            #expect(stage.placement(size, barIsAway: true) == stage.placement(size))
        }
    }

    @Test(arguments: upright)
    func theHalfPaneKeepsRoomToRead(stage: NowPlayingStageGeometry) {
        let half = stage.placement(.half)
        #expect(half.pane.height >= (stage.isNarrow ? 120 : 145))
        #expect(half.cover.width >= (stage.isNarrow ? 120 : 200))
    }

    @Test(arguments: stages)
    func theScaledLyricsFitTheirPane(stage: NowPlayingStageGeometry) {
        for size in Size.allCases {
            let placement = stage.placement(size)
            let margins = NowPlayingStageGeometry.lyricsLeading + NowPlayingStageGeometry.lyricsTrailing
            #expect((stage.lyricsLayout.width - margins) * placement.lyricsScale <= placement.pane.width + 1, "\(size)")
            // What lies below the pane is counted as hidden.
            let shown = stage.lyricsLayout.height - stage.hiddenLyricsHeight(size)
            #expect(abs(shown - placement.pane.height / placement.lyricsScale) < 0.5, "\(size)")
        }
    }

    /// Where the lyrics are missing, the reason stands in the middle of the part that shows.
    @Test(arguments: stages)
    func aMessageInTheLyricsPlaceIsCentered(stage: NowPlayingStageGeometry) {
        for size in Size.allCases {
            let placement = stage.placement(size)
            let middle = stage.lyricsLayout.width / 2 + stage.lyricsCenterShift(size)
            let origin = placement.pane.minX - NowPlayingStageGeometry.lyricsLeading * placement.lyricsScale
            #expect(abs(origin + middle * placement.lyricsScale - placement.pane.midX) < 0.5, "\(size)")
        }
    }

    /// A cover caught on its way has the corner its size there asks for.
    @Test(arguments: stages)
    func aCaughtCoverKeepsItsCorner(stage: NowPlayingStageGeometry) {
        let half = stage.placement(.half)
        let full = stage.placement(.full)
        #expect(stage.coverRadius(at: full.cover.width) == full.coverRadius)
        #expect(stage.coverRadius(at: half.cover.width) == half.coverRadius)
        let middle = half.mixed(with: full, by: 0.4)
        #expect(abs(stage.coverRadius(at: middle.cover.width) - middle.coverRadius) < 0.01)
    }

    @Test func aPullMovesEveryPieceBetweenTheTwoRests() {
        let stage = Self.upright[0]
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
    }

    @Test(arguments: stages)
    func atRestOneNameShowsInItsRow(stage: NowPlayingStageGeometry) {
        for size in Size.allCases {
            let placement = stage.placement(size)
            let shown = [placement.nameBelow, placement.nameBeside].filter { $0.opacity > 0 }
            #expect(shown.map(\.opacity) == [1], "\(size)")
            #expect(shown.first?.frame == placement.name, "\(size)")
        }
    }

    @Test(arguments: stages)
    func nothingCrossesOnTheWay(stage: NowPlayingStageGeometry) {
        for (from, to) in [(Size.half, Size.full), (.full, .half)] {
            for step in 0...40 {
                let amount = CGFloat(step) / 40
                let placement = stage.placement(from).mixed(with: stage.placement(to), by: amount)
                let place = "\(from) to \(to) at \(amount)"
                // The words fade out towards the pane's lower edge, and a hair's breadth in motion doesn't show.
                var words = placement.pane.insetBy(dx: 4, dy: 4)
                #expect(!words.intersects(placement.cover), "lyrics and cover, \(place)")
                words.size.height -= NowPlayingStageGeometry.paneFade(placement.pane.height) / 2
                if !stage.isSideways {
                    for name in [placement.nameBelow, placement.nameBeside] where name.opacity > 0.01 {
                        #expect(!name.frame.intersects(placement.cover), "name and cover, \(place)")
                        #expect(!name.frame.intersects(placement.pane), "name and lyrics, \(place)")
                    }
                }
                for row in [placement.controls, placement.smallButtons] where row.opacity > 0.12 {
                    #expect(!row.frame.intersects(words), "buttons and lyrics, \(place)")
                }
            }
        }
    }

    @Test(arguments: stages)
    func upNextsRowsLineUpWithTheName(stage: NowPlayingStageGeometry) {
        for size in Size.allCases {
            let rows = stage.queueLayout(size).width - NowPlayingStageGeometry.queueMargin * 2
            #expect(rows == stage.placement(size).pane.width, "\(size)")
        }
    }

    @Test(arguments: onItsSide)
    func withNoCoverTheControlsTakeOneLine(stage: NowPlayingStageGeometry) {
        let full = stage.placement(.full)
        let half = stage.placement(.half)
        #expect(full.controls.isOneLine)
        #expect(!half.controls.isOneLine)
        #expect(full.pane.width * full.pane.height > 1.4 * half.pane.width * half.pane.height)
        #expect(full.cover.width == 48)
    }

    @Test(arguments: onItsSide)
    func theLineSetsTheCoversSize(stage: NowPlayingStageGeometry) {
        #expect(stage.withCover(260).placement(.half).cover.width.rounded() == min(260, stage.widestSidewaysCover))
        #expect(stage.withCover(2_000).sidewaysLayout.coverShare == 1)
        // The words fill the wider column, in larger letters, without a line breaking anywhere else.
        let small = stage.withCover(160).arranged(.init(coverShare: 0.45, controls: .belowLyrics))
        #expect(small.placement(.half).lyricsScale > stage.placement(.half).lyricsScale)
        #expect(small.lyricsLayout.width == stage.lyricsLayout.width)
    }

    /// Under the finger nothing jumps, in any layout: the line stays with it, and every piece goes a little at a time.
    @Test(arguments: onItsSide)
    func theLineStaysUnderTheFinger(stage: NowPlayingStageGeometry) throws {
        let step: CGFloat = 4
        for ready in NowPlayingReadyLayout.allCases {
            for coverIsLeading in [true, false] {
                var layout = ready.layout(isTablet: false)
                layout.coverIsLeading = coverIsLeading
                let page = stage.arranged(layout)
                for size in Size.allCases {
                    let start = page.placement(size)
                    var last: NowPlayingStagePlacement?
                    for cover in stride(from: page.widestSidewaysCover, through: 0, by: -step) {
                        let place = "\(ready), cover first \(coverIsLeading), from \(size), \(cover)"
                        let placement = page.divided(cover: cover, from: start)
                        let line = try #require(placement.divider)
                        if let last, let lastLine = last.divider {
                            let way = (lastLine - line) * (coverIsLeading ? 1 : -1)
                            #expect(way > step * 0.8 && way < step * 1.4, "the line, \(place)")
                            #expect(abs(last.pane.minX - placement.pane.minX) < step * 1.6, "lyrics, \(place)")
                            #expect(abs(last.pane.maxX - placement.pane.maxX) < step * 1.6, "lyrics' end, \(place)")
                            #expect(abs(last.pane.maxY - placement.pane.maxY) < step, "lyrics' foot, \(place)")
                            #expect(abs(last.cover.minY - placement.cover.minY) < step * 2.5, "cover, \(place)")
                            #expect(abs(last.cover.width - placement.cover.width) < step * 3, "cover's size, \(place)")
                            #expect(abs(last.lyricsScale - placement.lyricsScale) < 0.03, "words, \(place)")
                            #expect(abs(last.coverShade - placement.coverShade) < 0.06, "shade, \(place)")
                        }
                        last = placement
                    }
                }
            }
        }
    }

    /// The buttons get narrower and wider with the cover, a little at a time, and are where they belong when the line
    /// is let go. Only a row that changes places may fade.
    @Test(arguments: onItsSide)
    func theButtonsFollowTheCoversWidth(stage: NowPlayingStageGeometry) {
        let step: CGFloat = 4
        for ready in NowPlayingReadyLayout.allCases {
            for coverIsLeading in [true, false] {
                var layout = ready.layout(isTablet: false)
                layout.coverIsLeading = coverIsLeading
                let page = stage.arranged(layout)
                let start = page.placement(.half)
                var last: NowPlayingStagePlacement?
                var widest: CGFloat = 0
                var narrowest = CGFloat.infinity
                for cover in stride(from: page.widestSidewaysCover, through: page.smallestSidewaysCover, by: -step) {
                    let place = "\(ready), cover first \(coverIsLeading), \(cover)"
                    let held = page.divided(cover: cover, from: start)
                    let released = page.withCover(cover).placement(.half)
                    #expect(held.controls.matches(released.controls), "let go, \(place)")
                    #expect(held.smallButtons.matches(released.smallButtons), "let go, \(place)")
                    if layout.controls == .underCover {
                        #expect(held.controls.isSamePlace(as: start.controls), "\(place)")
                        widest = max(widest, held.controls.frame.width)
                        narrowest = min(narrowest, held.controls.frame.width)
                    }
                    if let last {
                        for (old, new) in [(last.controls, held.controls), (last.smallButtons, held.smallButtons)]
                        where old.opacity > 0 && new.isSamePlace(as: old) {
                            #expect(abs(old.frame.minX - new.frame.minX) < step * 1.6, "\(place)")
                            #expect(abs(old.frame.maxX - new.frame.maxX) < step * 1.6, "\(place)")
                            #expect(abs(old.frame.minY - new.frame.minY) < step * 2.5, "\(place)")
                        }
                    }
                    last = held
                }
                if layout.controls == .underCover { #expect(widest > narrowest + 40, "\(ready)") }
            }
        }
    }

    /// Taking hold of the line moves nothing yet.
    @Test(arguments: onItsSide)
    func holdingTheLineLeavesThePageAsItIs(stage: NowPlayingStageGeometry) {
        for ready in NowPlayingReadyLayout.allCases {
            let page = stage.arranged(ready.layout(isTablet: false))
            let half = page.placement(.half)
            let held = page.divided(cover: page.sidewaysCover, from: half)
            #expect(abs(held.cover.width - half.cover.width) < 1, "\(ready)")
            #expect(abs(held.pane.minX - half.pane.minX) < 1, "\(ready)")
            #expect(held.pane.maxY == half.pane.maxY, "\(ready)")
            #expect(page.divided(cover: 0, from: page.placement(.full)).cover == page.placement(.full).cover)
        }
    }

    @Test func aPullLeftOrUpGrowsTheLyricsAndRightOrDownShrinksThem() {
        #expect(NowPlayingStageDrag.size(after: -90, velocity: 0, from: .half) == .full)
        #expect(NowPlayingStageDrag.size(after: -90, velocity: 0, from: .full) == .full)
        #expect(NowPlayingStageDrag.size(after: 90, velocity: 0, from: .full) == .half)
        #expect(NowPlayingStageDrag.size(after: 90, velocity: 0, from: .half) == .half)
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

    @Test func aSwipeDownPutsTheBarAway() {
        typealias Drag = NowPlayingStageDrag
        #expect(Drag.putsBarAway(after: 60, velocity: 0))
        #expect(Drag.putsBarAway(after: 20, velocity: 900))
        #expect(!Drag.putsBarAway(after: 30, velocity: 100))
        #expect(!Drag.putsBarAway(after: 8, velocity: 900))
        // Thrown back up, it stays.
        #expect(!Drag.putsBarAway(after: 90, velocity: -900))
        #expect(Drag.takesBar(velocity: CGPoint(x: 80, y: 100), isOnPosition: false))
        #expect(!Drag.takesBar(velocity: CGPoint(x: 80, y: 100), isOnPosition: true))
        #expect(!Drag.takesBar(velocity: CGPoint(x: 0, y: -100), isOnPosition: false))
    }

    @Test func aDragFromTheLeadingEdgeStaysTheSwipeThatClosesThePlayer() {
        #expect(!NowPlayingStageDrag.begins(velocity: CGPoint(x: 300, y: 20), startX: 8))
        #expect(NowPlayingStageDrag.begins(velocity: CGPoint(x: -300, y: 20), startX: 8))
        #expect(NowPlayingStageDrag.begins(velocity: CGPoint(x: 300, y: 20), startX: 120))
        #expect(!NowPlayingStageDrag.begins(velocity: CGPoint(x: 100, y: 300), startX: 120))
    }

    @Test func downClosesThePlayerExceptFromTheSmallCover() {
        #expect(NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 10, y: -300), size: .half))
        #expect(!NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 10, y: 300), size: .half))
        #expect(!NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 10, y: 300), size: .full))
        #expect(!NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 10, y: -300), size: .full))
        #expect(!NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 300, y: 10), size: .full))
        #expect(NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 10, y: 300), size: .full, isOnSmallCover: true))
        #expect(!NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 300, y: 10), size: .full, isOnSmallCover: true))
    }

    @Test func aSlantedPullTakesTheSmallCoverDown() {
        typealias Drag = NowPlayingStageDrag
        #expect(Drag.pullsSmallCover(CGPoint(x: 0, y: 300)))
        #expect(Drag.pullsSmallCover(CGPoint(x: 160, y: 120)))
        #expect(Drag.pullsSmallCover(CGPoint(x: -160, y: 120)))
        #expect(!Drag.pullsSmallCover(CGPoint(x: 300, y: 60)))
        #expect(!Drag.pullsSmallCover(CGPoint(x: 0, y: -300)))
        #expect(!Drag.pullsSmallCover(.zero))
    }

    @Test func onlyAClearlySidewaysDragSwipesTheNameOrTurnsTheCover() {
        typealias Drag = NowPlayingStageDrag
        #expect(Drag.swipes(CGPoint(x: 100, y: 0)))
        #expect(Drag.swipes(CGPoint(x: -100, y: 50)))
        #expect(!Drag.swipes(CGPoint(x: 100, y: 80)))
        #expect(!Drag.swipes(CGPoint(x: 20, y: 100)))
        // Upward the two halves meet: there a drag asks for the big lyrics.
        #expect(Drag.swipes(CGPoint(x: 100, y: -80)))
        #expect(!Drag.swipes(CGPoint(x: 80, y: -100)))
        #expect(Drag.closesPlayer(after: 90, velocity: 0))
        #expect(Drag.closesPlayer(after: 30, velocity: 900))
        #expect(!Drag.closesPlayer(after: 40, velocity: 100))
        #expect(!Drag.closesPlayer(after: 90, velocity: -900))
    }

    /// Straight down iOS takes the player, up to about 20 degrees to a side. The page begins a hair before that, so no
    /// slant is left to neither.
    @Test func everySlantDownIsEitherAPullOrASwipe() {
        typealias Drag = NowPlayingStageDrag
        for degrees in stride(from: 0.0, through: 88, by: 4) {
            for side in [1.0, -1] {
                let way = CGPoint(x: side * 100 * sin(degrees * .pi / 180), y: 100 * cos(degrees * .pi / 180))
                let isIOSOwn = degrees < 20
                #expect(Drag.pullsPlayerAtSlant(way) == (!isIOSOwn && !Drag.swipes(way)), "\(degrees)")
                #expect(Drag.swipes(way) == (degrees > 58), "\(degrees)")
            }
        }
        #expect(!Drag.pullsPlayerAtSlant(CGPoint(x: 40, y: -60)))
    }

    @Test func aDragOnTheSmallCoverCanStillTurnOutToBeTheOtherKind() {
        typealias Drag = NowPlayingStageDrag
        #expect(Drag.swipeBecomesPull(CGPoint(x: 30, y: 34)))
        #expect(!Drag.swipeBecomesPull(CGPoint(x: 6, y: 12)))
        #expect(!Drag.swipeBecomesPull(CGPoint(x: 60, y: 34)))
        #expect(!Drag.swipeBecomesPull(CGPoint(x: 10, y: -40)))
        #expect(Drag.pullBecomesSwipe(CGPoint(x: -40, y: 10)))
        #expect(!Drag.pullBecomesSwipe(CGPoint(x: 12, y: 2)))
        #expect(!Drag.pullBecomesSwipe(CGPoint(x: 40, y: 30)))
        // Neither way, so a finger on the border between the two doesn't change back and forth.
        for way in [CGPoint(x: 40, y: 30), CGPoint(x: 60, y: 40)] {
            #expect(!Drag.swipeBecomesPull(way) && !Drag.pullBecomesSwipe(way))
        }
    }

    /// Let go on the way there, a pull keeps its speed; thrown back, it doesn't start off the wrong way.
    @Test func aPullKeepsItsSpeedWhenItIsLetGo() {
        #expect(NowPlayingStageDrag.approach(after: -140, velocity: -700, travel: 280, changesSize: true) == 5)
        #expect(NowPlayingStageDrag.approach(after: -140, velocity: 700, travel: 280, changesSize: true) == -5)
        #expect(NowPlayingStageDrag.approach(after: -70, velocity: 350, travel: 280, changesSize: false) == 5)
        #expect(NowPlayingStageDrag.approach(after: 70, velocity: 350, travel: 280, changesSize: false) == -5)
        #expect(NowPlayingStageDrag.approach(after: -279, velocity: -9_000, travel: 280, changesSize: true) == 12)
    }

    @Test func theCoverComesToRestTheShortWayFromAnyAngle() {
        // Let go short of a turn: back to the side it came from.
        #expect(NowPlayingStageDrag.restAngle(isTurned: false, from: 60, heading: nil) == 0)
        #expect(NowPlayingStageDrag.restAngle(isTurned: true, from: 100, heading: nil) == 180)
        #expect(NowPlayingStageDrag.restAngle(isTurned: true, from: -170, heading: nil) == -180)
        // Turned on: the other side, the way the finger went.
        #expect(NowPlayingStageDrag.restAngle(isTurned: true, from: 70, heading: 1) == 180)
        #expect(NowPlayingStageDrag.restAngle(isTurned: true, from: -70, heading: -1) == -180)
        #expect(NowPlayingStageDrag.restAngle(isTurned: false, from: 250, heading: 1) == 360)
        #expect(NowPlayingStageDrag.restAngle(isTurned: false, from: 110, heading: -1) == 0)
    }

    private static let phone = NowPlayingStageGeometry(
        size: CGSize(width: 750, height: 402), bottomInset: 20, isSideways: true, nameHeight: 51)
    private static let pad = NowPlayingStageGeometry(
        size: CGSize(width: 1080, height: 786), bottomInset: 20, isSideways: true, nameHeight: 51,
        sidewaysLayout: .tablet, isTablet: true)

    private func read(_ saved: String, isPad: Bool = false) -> NowPlayingSidewaysSettings {
        NowPlayingSidewaysSettings.read(Data(saved.utf8), isPad: isPad)
    }

    /// A setting this version doesn't know, or one that isn't there yet, costs only itself.
    @Test func aSavedPageIsReadAsFarAsItGoes() throws {
        let settings = read(
            """
            {"layout": {"coverShare": 0.6, "controls": "somewhereNew", "coverIsLeading": false}, "hidesCover": 3}
            """)
        #expect(settings.layout.coverShare == 0.6)
        #expect(!settings.layout.coverIsLeading)
        #expect(settings.layout.controls == .onCover)
        #expect(!settings.hidesCover)
        #expect(try NowPlayingSidewaysSettings.read(JSONEncoder().encode(settings), isPad: false) == settings)
        #expect(read("nothing").layout == .balanced)
        #expect(read("nothing", isPad: true).layout == .tablet)
    }

    /// The times, the quality and single buttons could be put away once. They all come back, and the page stays.
    @Test func whatWasHiddenOnceIsBack() {
        let saved = """
            {"layout": {"coverIsLeading": false, "coverShare": 0.7, "lyricsSize": 1.2, "name": "aboveLyrics",
            "controls": "onCover", "smallButtons": "belowLyrics"}, "hidesCover": false, "choseNoCover": false,
            "hiddenButtons": ["karaoke", "sleepTimer"], "showsTimes": false, "showsQuality": false}
            """
        let settings = read(saved)
        #expect(!settings.hidesSmallButtons)
        #expect(
            settings.layout == NowPlayingSidewaysLayout(coverIsLeading: false, coverShare: 0.7, lyricsSize: 1.2))
    }

    /// The layout with the largest cover and no small buttons is gone: its page has the balanced one's places.
    @Test(arguments: [true, false], [true, false])
    func aSavedCleanCoverIsBalancedOnTheSameSide(isPad: Bool, coverIsLeading: Bool) {
        func saved(share: Double, size: Double) -> String {
            """
            {"layout": {"coverIsLeading": \(coverIsLeading), "coverShare": \(share), "lyricsSize": \(size),
            "name": "aboveLyrics", "controls": "belowLyrics", "smallButtons": "hidden"}, "hidesCover": false}
            """
        }
        var usual = isPad ? NowPlayingSidewaysLayout.tablet : .balanced
        usual.coverIsLeading = coverIsLeading
        let settings = read(saved(share: 1, size: isPad ? 1 : 0.9), isPad: isPad)
        #expect(settings.layout == usual)
        #expect(settings.readyLayout == .balanced && !settings.hidesSmallButtons)
        // A width and a size of the listener's own are kept.
        usual.coverShare = 0.7
        usual.lyricsSize = 1.3
        #expect(read(saved(share: 0.7, size: 1.3), isPad: isPad).layout == usual)
    }

    /// The layout with the words alone was the balanced one with its cover away, and is that now.
    @Test func savedBigLyricsAreACoverPulledAway() {
        let saved = """
            {"layout": {"coverIsLeading": true, "coverShare": 0.96, "lyricsSize": 1, "name": "aboveLyrics",
            "controls": "belowLyrics", "smallButtons": "belowLyrics"}, "hidesCover": true, "choseNoCover": true}
            """
        let settings = read(saved)
        #expect(settings.hidesCover)
        #expect(settings.layout == .balanced)
        // Nothing on the page has moved.
        #expect(
            Self.phone.arranged(settings.layout).placement(.full)
                == Self.phone.arranged(.init(controls: .belowLyrics)).placement(.full))
    }

    /// The controls under the cover leave no room for the small buttons, which stay in the menu.
    @Test func aSavedSidePanelStaysAsItIs() {
        let saved = """
            {"layout": {"coverIsLeading": false, "coverShare": 0.79, "lyricsSize": 1.05, "name": "underCover",
            "controls": "underCover", "smallButtons": "hidden"}, "hidesCover": false}
            """
        var layout = NowPlayingSidewaysLayout.sidePanel
        layout.coverIsLeading = false
        layout.lyricsSize = 1.05
        #expect(read(saved).layout == layout)
        #expect(read(saved).hidesSmallButtons)
    }

    /// An iPad's narrow window has the phone's page, with the buttons on the cover if that was chosen there.
    @Test func anIPadKeepsWhatWasChosenInANarrowWindow() throws {
        for layout in [NowPlayingSidewaysLayout.balanced, .sidePanel, .tablet, .tabletSidePanel] {
            let saved = try JSONEncoder().encode(NowPlayingSidewaysSettings(layout: layout))
            #expect(NowPlayingSidewaysSettings.read(saved, isPad: true).layout == layout)
        }
    }

    @Test func aCoverPulledAwayIsBackOnAnIPadOnly() throws {
        for isPad in [true, false] {
            var settings = read("", isPad: isPad)
            settings.hidesCover = true
            let saved = try JSONEncoder().encode(settings)
            #expect(NowPlayingSidewaysSettings.read(saved, isPad: isPad).hidesCover == !isPad)
        }
    }

    @Test(arguments: [phone, pad])
    func aReadyLayoutKeepsTheCoversSideAndTheWordsSize(page: NowPlayingStageGeometry) {
        var settings = NowPlayingSidewaysSettings(layout: page.sidewaysLayout)
        settings.layout.coverIsLeading = false
        settings.resizeLyrics(to: 1.3)
        settings.hidesCover = true
        for ready in [NowPlayingReadyLayout.sidePanel, .balanced] {
            settings.use(ready, on: page)
            var layout = ready.layout(isTablet: page.isTablet)
            layout.coverIsLeading = false
            layout.lyricsSize = 1.3
            #expect(settings.layout == layout)
            #expect(!settings.hidesCover)
        }
    }

    /// One layout is always marked, also once the page is the listener's own, and pressed again it has its usual cover.
    @Test(arguments: [phone, pad], NowPlayingReadyLayout.allCases)
    func theChosenLayoutStaysMarked(page: NowPlayingStageGeometry, ready: NowPlayingReadyLayout) {
        var settings = NowPlayingSidewaysSettings(layout: page.sidewaysLayout)
        #expect(settings.readyLayout == .balanced)
        settings.use(ready, on: page)
        #expect(settings.readyLayout == ready)
        let usual = settings.layout.coverShare
        settings.layout.coverShare = 0.5
        settings.layout.coverIsLeading.toggle()
        settings.resizeLyrics(by: -0.2)
        #expect(settings.readyLayout == ready)
        settings.hidesCover = true
        #expect(settings.readyLayout == ready)
        settings.use(ready, on: page)
        #expect(settings.readyLayout == ready)
        #expect(settings.layout.coverShare == usual)
    }

    /// The page, the row of choices under it and the room between them, inside the screen's safe part.
    @Test(arguments: [
        CGSize(width: 667, height: 375), CGSize(width: 750, height: 402), CGSize(width: 874, height: 402),
        CGSize(width: 1080, height: 786), CGSize(width: 1366, height: 1000), CGSize(width: 810, height: 1056),
        CGSize(width: 700, height: 660),
    ])
    func theArrangedPageAndItsRowFit(_ size: CGSize) {
        let stage = NowPlayingStageGeometry(
            // Only a phone with a Home button has no inset at the bottom.
            size: size, bottomInset: size.height == 375 ? 0 : 20, isSideways: true, nameHeight: 51,
            isTablet: size.height > 450)
        let page = stage.arrangedPage
        let row = stage.arrangeRow
        let screen = CGRect(x: 0, y: 0, width: stage.size.width, height: stage.size.height - stage.bottomInset)
        #expect(screen.contains(page) && screen.contains(row))
        #expect(row.minY - page.maxY >= 10)
        #expect(stage.size.height - row.maxY >= 12)
        #expect(row.height >= 44)
        // In its own shape, in the middle, and as large as the row leaves room for.
        #expect(abs(page.width / page.height - stage.size.width / stage.size.height) < 0.001)
        #expect(abs(page.midX - stage.size.width / 2) < 0.001 && abs(row.midX - stage.size.width / 2) < 0.001)
        #expect(page.width / stage.size.width > 0.78)
    }

    @Test func anIPadHeldUprightHasNoLayoutsToChooseFrom() {
        #expect(tablet(CGSize(width: 810, height: 1056)).readyLayouts.isEmpty)
        #expect(tablet(CGSize(width: 1080, height: 786)).readyLayouts == NowPlayingReadyLayout.allCases)
        #expect(Self.phone.readyLayouts == NowPlayingReadyLayout.allCases)
        // Its cover and what is beside it still change sides.
        var layout = NowPlayingSidewaysLayout.tablet
        layout.coverIsLeading = false
        for size in NowPlayingStageSize.allCases {
            let upright = tablet(CGSize(width: 810, height: 1056))
            #expect(upright.arranged(layout).placement(size).cover.minX > upright.placement(size).cover.minX)
        }
    }

    // MARK: iPad

    /// 9th generation, 11 and 13 inches, both ways round, inside their safe areas.
    private static let uprightTablets = [
        CGSize(width: 810, height: 1056), CGSize(width: 834, height: 1170), CGSize(width: 1024, height: 1342),
        CGSize(width: 700, height: 1000),
    ]
    /// With windows that are wider than tall too, down to the narrowest.
    private static let tabletsOnTheirSide = [
        CGSize(width: 1080, height: 786), CGSize(width: 1180, height: 796), CGSize(width: 1194, height: 810),
        CGSize(width: 1366, height: 1000), CGSize(width: 1000, height: 560), CGSize(width: 890, height: 800),
        CGSize(width: 760, height: 700), CGSize(width: 700, height: 660),
    ]
    private static let tablets = uprightTablets + tabletsOnTheirSide

    private func tablet(
        _ size: CGSize, layout: NowPlayingSidewaysLayout = .tablet, smallButtons: Int = 4, nameHeight: CGFloat = 51,
        nameWidth: CGFloat? = nil
    ) -> NowPlayingStageGeometry {
        NowPlayingStageGeometry(
            size: size, bottomInset: 20, isSideways: true, nameHeight: nameHeight, smallButtonCount: smallButtons,
            sidewaysLayout: layout, isTablet: true, nameWidth: nameWidth)
    }

    /// Everything that shows, with a bar's own buttons one by one.
    private func shownPieces(_ placement: NowPlayingStagePlacement) -> [(name: String, frame: CGRect)] {
        var pieces = [("cover", placement.cover), ("lyrics", placement.pane)]
        if placement.actionsOpacity > 0 {
            // The name's letters end before its two buttons, whatever room its line has.
            pieces.append(("name", placement.name))
        }
        if placement.smallButtons.opacity > 0 { pieces.append(("small buttons", placement.smallButtons.frame)) }
        let controls = placement.controls
        guard let plan = controls.plan else { return pieces + [("controls", controls.frame)] }
        func add(_ name: String, _ frame: CGRect) {
            pieces.append((name, frame.offsetBy(dx: controls.frame.minX, dy: controls.frame.minY)))
        }
        // What is drawn of the playing position, rather than its touch area.
        add(
            "position",
            CGRect(
                x: plan.line.minX, y: plan.line.minY, width: plan.line.width,
                height: NowPlayingStageBarPlan.lineHeight))
        add("large buttons", plan.middle)
        for (name, middle) in [("lyrics button", plan.lyrics), ("queue button", plan.queue)] {
            guard let middle else { continue }
            add(name, CGRect(x: middle.x - 22, y: middle.y - 22, width: 44, height: 44))
        }
        return pieces
    }

    private func expectNoOverlap(
        _ placement: NowPlayingStagePlacement, on size: CGSize, _ comment: String, except: Set<String> = []
    ) {
        let page = CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5)
        let pieces = shownPieces(placement)
        for (index, piece) in pieces.enumerated() {
            #expect(page.contains(piece.frame), "\(comment): \(piece.name)")
            for other in pieces[(index + 1)...] where !(except.contains(piece.name) && except.contains(other.name)) {
                let shared = piece.frame.intersection(other.frame)
                #expect(
                    shared.isNull || shared.width < 1 || shared.height < 1,
                    "\(comment): \(piece.name) and \(other.name)")
            }
        }
    }

    @Test(arguments: tablets, [true, false])
    func nothingOverlapsOnAnIPad(_ size: CGSize, coverIsLeading: Bool) {
        var layout = NowPlayingSidewaysLayout.tablet
        layout.coverIsLeading = coverIsLeading
        for stageSize in [NowPlayingStageSize.half, .full] {
            let placement = tablet(size, layout: layout).placement(stageSize)
            expectNoOverlap(placement, on: size, "\(stageSize)")
            #expect(placement.bar == nil)
            // The title keeps a readable width beside the star and the menu.
            #expect(placement.name.width - NowPlayingStageGeometry.actionsWidth > 100)
            #expect(placement.controls.frame.width >= 300)
        }
    }

    /// Upright, the controls never run across the whole page of an iPad.
    @Test(arguments: uprightTablets)
    func theControlsShareTheirRowOnAnUprightIPad(_ size: CGSize) {
        for stageSize in [NowPlayingStageSize.half, .full] {
            #expect(tablet(size).placement(stageSize).controls.frame.width < size.width * 0.62)
        }
    }

    @Test func anIPadsLyricsAreUnderTheCoverOrBesideIt() {
        let upright = tablet(CGSize(width: 810, height: 1056)).placement(.half)
        #expect(upright.pane.minY > upright.cover.maxY)
        #expect(upright.divider == nil)
        let sideways = tablet(CGSize(width: 1080, height: 786)).placement(.half)
        #expect(sideways.pane.minX > sideways.cover.maxX)
        #expect(sideways.divider != nil)
        #expect(sideways.cover.width > 450)
    }

    /// One layout of the words serves both sizes, so its width has to suit both: long lines beside the cover would be
    /// tiny there, short ones would leave half of the whole page empty.
    @Test(arguments: tablets)
    func anIPadsWordsAreLargeAndFillTheirColumn(_ size: CGSize) {
        let stage = tablet(size)
        let margins = NowPlayingStageGeometry.lyricsLeading + NowPlayingStageGeometry.lyricsTrailing
        let column = stage.lyricsLayout.width - margins
        for stageSize in [NowPlayingStageSize.half, .full] {
            let placement = stage.placement(stageSize)
            #expect(column * placement.lyricsScale <= placement.pane.width + 1, "\(stageSize)")
            #expect(column * placement.lyricsScale > placement.pane.width * 0.7, "\(stageSize)")
            // At least 32 points, but for a window with little room beside its cover.
            #expect(placement.lyricsScale > (size.width >= 1_000 || stage.isStacked ? 0.9 : 0.55), "\(stageSize)")
        }
        #expect(stage.placement(.full).lyricsScale >= stage.placement(.half).lyricsScale)
    }

    @Test func turningAnIPadBreaksNoLineAnew() {
        let sideways = tablet(CGSize(width: 1080, height: 786))
        let upright = tablet(CGSize(width: 810, height: 1056))
        #expect(sideways.lyricsLayout.width == upright.lyricsLayout.width)
    }

    /// Over an upright iPad's full lyrics everything is in one strip: cover and playing position begin level, the large and the small
    /// buttons are in one line, and the first small symbol is under the name's first letter.
    @Test(arguments: uprightTablets, [true, false])
    func theStripOverFullLyricsLinesUp(_ size: CGSize, coverIsLeading: Bool) {
        var layout = NowPlayingSidewaysLayout.tablet
        layout.coverIsLeading = coverIsLeading
        for count in [2, 3, 4] {
            let strip = tablet(size, layout: layout, smallButtons: count).placement(.full)
            let largeButtons = strip.controls.frame.maxY - 28
            #expect(strip.smallButtons.frame.midY == largeButtons)
            #expect(strip.smallButtons.frame.minX == strip.name.minX - 13)
            #expect(strip.smallButtons.frame.maxX <= strip.name.maxX)
            #expect(abs(strip.cover.midY - (strip.controls.frame.minY + largeButtons + 20) / 2) < 1)
            if size.width >= 800 { #expect(strip.cover.minY == strip.controls.frame.minY) }
        }
    }

    /// A title of about nineteen letters, with its badge, on the smallest iPad.
    @Test func theStripHasRoomForAShortTitle() {
        let strip = tablet(CGSize(width: 810, height: 1056), smallButtons: 3).placement(.full)
        let letters = (strip.name.width - NowPlayingStageGeometry.actionsWidth) / strip.nameBeside.scale
        #expect(letters > 250)
        #expect(strip.name.maxX < strip.controls.frame.minX)
    }

    /// In the largest text the name is taller than the room over the small buttons.
    @Test func aTallNameKeepsClearOfTheSmallButtons() {
        let strip = tablet(CGSize(width: 810, height: 1056), nameHeight: 74).placement(.full)
        #expect(strip.name.maxY <= strip.smallButtons.frame.minY)
        #expect(strip.smallButtons.frame.maxY <= strip.pane.minY)
    }

    /// Rows across a whole iPad left the eye without a line to follow; beside the cover they line up with the name.
    @Test(arguments: tablets)
    func anIPadsUpNextIsNoWiderThanItsRowsShouldBe(_ size: CGSize) {
        let stage = tablet(size)
        for stageSize in [NowPlayingStageSize.half, .full] where !stage.isStacked || stageSize == .full {
            let pane = stage.placement(stageSize).pane
            let rows = stage.queueLayout(stageSize).width - NowPlayingStageGeometry.queueMargin * 2
            #expect(rows <= 760.01)
            #expect(abs(rows + stage.queueInset(pane) * 2 - pane.width) < 0.01)
            if pane.width <= 760 { #expect(stage.queueInset(pane) == 0) }
        }
    }

    /// The line beside an iPad's cover stays under the finger, and the controls stop growing with their column.
    @Test(
        arguments: [CGSize(width: 1080, height: 786), CGSize(width: 1366, height: 1000)], NowPlayingReadyLayout.allCases
    )
    func anIPadsLineMovesEverythingALittleAtATime(_ size: CGSize, ready: NowPlayingReadyLayout) throws {
        let step: CGFloat = 4
        for coverIsLeading in [true, false] {
            var layout = ready.layout(isTablet: true)
            layout.coverIsLeading = coverIsLeading
            let page = tablet(size, layout: layout)
            let start = page.placement(.half)
            var last: NowPlayingStagePlacement?
            for cover in stride(from: page.widestSidewaysCover, through: page.smallestSidewaysCover, by: -step) {
                let placement = page.divided(cover: cover, from: start)
                if layout.controls == .belowLyrics {
                    #expect(placement.controls == start.controls && placement.smallButtons == start.smallButtons)
                    #expect(placement.name == start.name)
                }
                let line = try #require(placement.divider)
                if let last, let lastLine = last.divider {
                    let way = lastLine - line
                    #expect(way * (coverIsLeading ? 1 : -1) > step * 0.8 && abs(way) < step * 1.4)
                    #expect(abs(last.pane.width - placement.pane.width) < step * 1.6)
                    #expect(abs(last.lyricsScale - placement.lyricsScale) < 0.03)
                    #expect(abs(last.controls.frame.width - placement.controls.frame.width) < step * 1.6)
                }
                last = placement
            }
        }
    }

    // MARK: The bar of an iPad on its side

    /// The cover comes and goes over a bar that stands still. Only the name makes room for the small one.
    @Test(arguments: tabletsOnTheirSide, [true, false])
    func theBarStandsStillWhileTheCoverComesAndGoes(_ size: CGSize, coverIsLeading: Bool) {
        var layout = NowPlayingSidewaysLayout.tablet
        layout.coverIsLeading = coverIsLeading
        for count in 0...4 {
            let stage = tablet(size, layout: layout, smallButtons: count, nameWidth: 110)
            let half = stage.placement(.half)
            let full = stage.placement(.full)
            #expect(half.controls == full.controls && half.smallButtons == full.smallButtons)
            #expect(half.pane.maxY == full.pane.maxY && half.pane.minY == full.pane.minY)
            #expect(half.name.minY == full.name.minY && half.name.width == full.name.width)
            #expect(abs(full.name.minX - half.name.minX) == 78)
            // The two edges of the page.
            let margin = coverIsLeading ? half.cover.minX : size.width - half.cover.maxX
            #expect(margin == (coverIsLeading ? full.cover.minX : size.width - full.cover.maxX))
            #expect(margin == (coverIsLeading ? half.name.minX : size.width - half.name.maxX))
            for step in 0...20 {
                let t = CGFloat(step) / 20
                for way in [half.mixed(with: full, by: t), full.mixed(with: half, by: t)] {
                    #expect(way.controls == half.controls && way.smallButtons == half.smallButtons)
                }
            }
        }
    }

    @Test(arguments: tabletsOnTheirSide)
    func theLargeButtonsAreInTheMiddleOfThePage(_ size: CGSize) throws {
        for count in 0...4 {
            for stageSize in [NowPlayingStageSize.half, .full] {
                let controls = tablet(size, smallButtons: count).placement(stageSize).controls
                let plan = try #require(controls.plan)
                #expect(abs(controls.frame.minX + plan.play.x - size.width / 2) < 0.01)
                #expect(abs(controls.frame.minX + plan.line.midX - size.width / 2) < 0.01)
            }
        }
    }

    /// The large buttons, the star with the menu, the small buttons and the last two: each on its own height made one row
    /// look like two.
    @Test(arguments: tabletsOnTheirSide.filter { $0.width >= 900 }, [true, false])
    func everyButtonInTheBarIsOnOneLine(_ size: CGSize, coverIsLeading: Bool) throws {
        var layout = NowPlayingSidewaysLayout.tablet
        layout.coverIsLeading = coverIsLeading
        for nameHeight in [51, 70] as [CGFloat] {
            for stageSize in [NowPlayingStageSize.half, .full] {
                let placement = tablet(size, layout: layout, nameHeight: nameHeight).placement(stageSize)
                let bar = placement.controls.frame
                let plan = try #require(placement.controls.plan)
                let line = bar.minY + plan.play.y
                #expect(abs(placement.name.midY - line) < 0.01 && abs(placement.smallButtons.frame.midY - line) < 0.01)
                #expect(plan.lyrics?.y == plan.play.y && plan.queue.y == plan.play.y)
                if stageSize == .full { #expect(abs(placement.cover.midY - line) < 0.01) }
                // The quality hangs under Play, inside the bar and clear of the edge a swipe home starts from.
                #expect(plan.label.minY >= plan.play.y + 22 && plan.label.maxY <= bar.height)
                #expect(size.height - bar.minY - plan.label.maxY >= 20)
            }
        }
    }

    /// On every page an iPad really has everything is in one row, which also has the usual three small buttons and
    /// karaoke. A narrow window puts the large buttons under the rest.
    @Test func onlyANarrowWindowHasASecondRow() throws {
        for size in Self.tabletsOnTheirSide {
            for (count, nameHeight) in [(3, 51), (4, 51), (4, 70)] as [(Int, CGFloat)] {
                let placement = tablet(size, smallButtons: count, nameHeight: nameHeight).placement(.full)
                let plan = try #require(placement.controls.plan)
                let isOneRow = plan.play.y == plan.queue.y
                #expect(isOneRow == (size.width >= (count == 4 ? 900 : 890)), "\(size.width)")
                #expect(isOneRow || plan.play.y - 28 >= plan.queue.y + 22)
                #expect(size.height - placement.controls.frame.maxY >= 20)
            }
        }
    }

    /// A name of any length ends before the large buttons, with the star right after it as long as there is room.
    @Test(arguments: tabletsOnTheirSide, [true, false])
    func aLongNameKeepsClearOfTheLargeButtons(_ size: CGSize, coverIsLeading: Bool) {
        var layout = NowPlayingSidewaysLayout.tablet
        layout.coverIsLeading = coverIsLeading
        for (nameHeight, count) in [(51, 3), (70, 3), (51, 4), (51, 0)] as [(CGFloat, Int)] {
            for nameWidth in [nil, 20, 110, 260, 5_000] as [CGFloat?] {
                let stage = tablet(
                    size, layout: layout, smallButtons: count, nameHeight: nameHeight, nameWidth: nameWidth)
                for stageSize in [NowPlayingStageSize.half, .full] {
                    let placement = stage.placement(stageSize)
                    expectNoOverlap(placement, on: size, "\(stageSize), name \(nameWidth ?? -1)")
                    let text = placement.nameBeside
                    // The room for the letters, as the page lays them out.
                    if (nameWidth ?? 5_000) >= 260 {
                        #expect(text.frame.width - NowPlayingStageGeometry.actionsWidth > 110)
                    }
                    #expect(placement.name.minX == text.frame.minX && placement.name.maxX <= text.frame.maxX + 0.01)
                    #expect(text.frame.height == nameHeight * text.scale)
                    guard let nameWidth, nameWidth == 110 else { continue }
                    let gap = placement.name.width - NowPlayingStageGeometry.actionsWidth - nameWidth * text.scale
                    #expect(gap >= 10 && gap < 11)
                }
            }
        }
    }

    /// The cover comes down over the row with the name: at no moment are the two seen in one place, nor does anything
    /// cross the lyrics. Only the playing position lies over the cover on its way.
    @Test(arguments: tabletsOnTheirSide, [true, false])
    func nothingCrossesOnTheWayBetweenAnIPadsTwoPages(_ size: CGSize, coverIsLeading: Bool) {
        for share in [NowPlayingSidewaysLayout.tablet.coverShare, 1] {
            var layout = NowPlayingSidewaysLayout.tablet
            layout.coverShare = share
            layout.coverIsLeading = coverIsLeading
            let stage = tablet(size, layout: layout, smallButtons: 3, nameWidth: 400)
            let half = stage.placement(.half)
            let full = stage.placement(.full)
            var last = half
            for step in 0...100 {
                let t = CGFloat(step) / 100
                for (start, end) in [(half, full), (full, half)] {
                    expectNoOverlap(
                        start.mixed(with: end, by: t), on: size, "\(t) of the way", except: ["cover", "position"])
                }
                // Small steps: nothing jumps, and the name fades rather than blinks.
                let next = half.mixed(with: full, by: t)
                #expect(abs(next.name.minX - last.name.minX) < 3)
                #expect(abs(next.actionsOpacity - last.actionsOpacity) < 0.7)
                last = next
            }
            #expect(half.actionsOpacity == 1 && full.actionsOpacity == 1)
            #expect(half.coversName(onTheWayTo: full) && full.coversName(onTheWayTo: half))
            // Let go at either end, or with another share for the cover, nothing has to make way.
            #expect(!half.mixed(with: full, by: 0.02).coversName(onTheWayTo: half))
            #expect(!half.mixed(with: full, by: 0.98).coversName(onTheWayTo: full))
            #expect(!half.coversName(onTheWayTo: stage.withCover(stage.smallestSidewaysCover).placement(.half)))
            #expect(half.mixed(with: full, by: 0.01).actionsOpacity == 1)
        }
    }

    /// The line dragged until the cover is gone, and out again.
    @Test(arguments: tabletsOnTheirSide, [true, false])
    func nothingCrossesWhileTheLineTakesAnIPadsCoverAway(_ size: CGSize, coverIsLeading: Bool) {
        var layout = NowPlayingSidewaysLayout.tablet
        layout.coverIsLeading = coverIsLeading
        let stage = tablet(size, layout: layout, smallButtons: 3, nameWidth: 400)
        let start = stage.placement(.half)
        for cover in stride(from: stage.widestSidewaysCover, through: 0, by: -4) {
            let placement = stage.divided(cover: cover, from: start)
            expectNoOverlap(placement, on: size, "cover \(cover)", except: ["cover", "position"])
            #expect(placement.controls == start.controls)
        }
    }

    /// Caught in the middle, everything goes on from where it shows.
    @Test func anInterruptedChangeGoesOnFromWhereItIs() {
        let stage = tablet(CGSize(width: 1080, height: 786), smallButtons: 3, nameWidth: 110)
        let half = stage.placement(.half)
        let full = stage.placement(.full)
        for step in 1..<20 {
            var caught = half.mixed(with: full, by: CGFloat(step) / 20)
            // A spring fades the name in its own time.
            caught.nameBeside.opacity = 0.4
            caught.actionsOpacity = 0.4
            for end in [half, full] {
                let next = caught.mixed(with: end, by: 0.001)
                #expect(abs(next.cover.minY - caught.cover.minY) < 2 && abs(next.name.minX - caught.name.minX) < 1)
                #expect(abs(next.nameBeside.opacity - 0.4) < 0.1)
                #expect(caught.mixed(with: end, by: 1) == end)
            }
        }
    }

    /// The lyrics lie in the middle of a page they have to themselves, no smaller than on the page this one replaced.
    @Test(arguments: tabletsOnTheirSide)
    func anIPadsFullLyricsAreInTheMiddle(_ size: CGSize) {
        let stage = tablet(size)
        let pane = stage.placement(.full).pane
        #expect(abs(pane.midX - size.width / 2) < 0.01)
        #expect(pane.width == min(size.width - (size.width < 900 ? 64 : 72), max(800, pane.width)))
        let column =
            stage.lyricsLayout.width - NowPlayingStageGeometry.lyricsLeading - NowPlayingStageGeometry.lyricsTrailing
        let before = min(size.height >= 900 ? 1.75 : 1.6, (size.width - 64) / column)
        #expect(stage.placement(.full).lyricsScale >= before - 0.001)
        #expect(stage.placement(.full).lyricsScale <= 1.76)
    }

    @Test func anIPadsCoverFillsTheHeightOverTheBar() {
        let half = tablet(CGSize(width: 1080, height: 786)).placement(.half)
        #expect(half.cover.width > 480 && half.cover.width < 530)
        // Nothing is over the lyrics.
        #expect(half.pane.minY == 40)
        #expect(half.pane.height > 550)
        #expect(half.divider.map { $0 > half.cover.maxX && $0 < half.pane.minX } == true)
        let largest = tablet(CGSize(width: 1080, height: 786)).withCover(2_000).placement(.half)
        #expect(largest.cover.width > half.cover.width)
        #expect(largest.cover.maxY < largest.controls.frame.minY)
    }

    /// Everything under the cover, as chosen or saved before: the page keeps it, and its lyrics page has the bar.
    @Test(arguments: [CGSize(width: 1080, height: 786), CGSize(width: 1366, height: 1000)])
    func theLayoutUnderTheCoverHasTheBarOnceTheCoverIsAway(_ size: CGSize) {
        let stage = tablet(size, layout: .tabletSidePanel, nameWidth: 110)
        let half = stage.placement(.half)
        #expect(half.controls.plan == nil && half.controls.frame.minY > half.cover.maxY)
        expectNoOverlap(half, on: size, "beside the cover")
        #expect(stage.placement(.full) == tablet(size, nameWidth: 110).placement(.full))
        #expect(half.actionsOpacity == 1 && half.mixed(with: stage.placement(.full), by: 0.001).actionsOpacity > 0.9)
    }

    /// From under the cover to beside it, the name is out of sight while the cover comes over it, and the controls have
    /// left before the bar comes in.
    @Test(arguments: [CGSize(width: 1080, height: 786), CGSize(width: 1366, height: 1000)], [true, false])
    func theNameGoesFromUnderTheCoverToTheBar(_ size: CGSize, coverIsLeading: Bool) {
        var layout = NowPlayingSidewaysLayout.tabletSidePanel
        layout.coverIsLeading = coverIsLeading
        let stage = tablet(size, layout: layout, smallButtons: 3, nameWidth: 110)
        let half = stage.placement(.half)
        let full = stage.placement(.full)
        for step in 0...100 {
            let t = CGFloat(step) / 100
            for placement in [half.mixed(with: full, by: t), full.mixed(with: half, by: t)] {
                if placement.actionsOpacity > 0 {
                    let shared = placement.cover.intersection(placement.nameArea)
                    #expect(shared.isNull || shared.width < 0.01 || shared.height < 0.01, "\(t)")
                }
                let isInBar = placement.controls.plan != nil
                #expect(isInBar == (placement.controls.frame == full.controls.frame))
            }
            #expect(t < 0.15 || t > 0.5 || half.mixed(with: full, by: t).controls.opacity < 0.01)
        }
    }

    /// What was under the bar's touches stays in reach: the name, the small cover and the small buttons.
    @Test(arguments: tabletsOnTheirSide, [true, false])
    func theBarLeavesTheOtherPiecesTheirTouches(_ size: CGSize, coverIsLeading: Bool) throws {
        var layout = NowPlayingSidewaysLayout.tablet
        layout.coverIsLeading = coverIsLeading
        for stageSize in [NowPlayingStageSize.half, .full] {
            let placement = tablet(size, layout: layout, smallButtons: 3, nameWidth: 110).placement(stageSize)
            let controls = placement.controls
            let plan = try #require(controls.plan)
            for piece in [placement.name, placement.smallButtons.frame, placement.cover] {
                #expect(!controls.contains(CGPoint(x: piece.midX, y: piece.midY)))
                #expect(!controls.contains(CGPoint(x: piece.minX + 6, y: piece.maxY - 6)))
            }
            for button in [plan.play, plan.queue, CGPoint(x: plan.play.x - plan.spacing, y: plan.play.y)] {
                let point = CGPoint(x: controls.frame.minX + button.x, y: controls.frame.minY + button.y)
                #expect(controls.contains(point))
            }
            #expect(controls.contains(CGPoint(x: controls.frame.minX + 100, y: controls.frame.minY + plan.line.minY)))
        }
    }

    /// Without lyrics on the server the small buttons move up to the last one.
    @Test func aServerWithoutLyricsLeavesNoGapInTheBar() throws {
        var stage = tablet(CGSize(width: 1080, height: 786), smallButtons: 2)
        let with = stage.placement(.half)
        stage.hasLyricsButton = false
        let without = stage.placement(.half)
        let plan = try #require(without.controls.plan)
        #expect(plan.lyrics == nil && plan.queue == with.controls.plan?.queue)
        #expect(without.smallButtons.frame.minX - with.smallButtons.frame.minX == 52)
    }

    /// The large buttons are 44 wide, the outer two at the row's edges.
    @Test(arguments: [300, 371, 427, 560] as [CGFloat])
    func anIPadsSmallButtonsStandUnderItsLargeOnes(width: CGFloat) {
        let large = (0..<5).map { 22 + CGFloat($0) * (width - 44) / 4 }
        for count in 1...4 {
            let small = NowPlayingSmallButtonColumns.tabletCenters(count: count, width: width)
            #expect(small.count == count)
            #expect(small.allSatisfy { center in large.contains { abs($0 - center) < 0.01 } })
            #expect(zip(small, small.dropFirst()).allSatisfy { $1 - $0 >= 44 })
        }
        // The strip's row is only as wide as its buttons.
        #expect(NowPlayingSmallButtonColumns.tabletCenters(count: 3, width: 138) == [23, 69, 115])
        #expect(NowPlayingSmallButtonColumns.tabletCenters(count: 0, width: width).isEmpty)
    }

    @Test(arguments: [280, 313, 342, 380] as [CGFloat])
    func theBarsSmallButtonsAndTheMarkStandUnderItsLargeOnes(width: CGFloat) {
        // The large row: five buttons 44 wide, the outer two at the edges and the rest evenly between.
        let large = (0..<5).map { 22 + CGFloat($0) * (width - 44) / 4 }
        let small = NowPlayingSmallButtonColumns.centers(count: 5, width: width)
        #expect(zip(small, large).allSatisfy { abs($0 - $1) < 0.01 })
    }

    /// Without the service's mark or the microphone there was a hole in the row.
    @Test(arguments: [280, 313, 342, 380] as [CGFloat])
    func fewerSmallButtonsShareTheRowEvenly(width: CGFloat) {
        for count in 2...4 {
            let centers = NowPlayingSmallButtonColumns.centers(count: count, width: width)
            #expect(centers.count == count)
            #expect(abs(centers[0] - 22) < 0.01 && abs(centers[count - 1] - (width - 22)) < 0.01)
            let gaps = zip(centers, centers.dropFirst()).map { $1 - $0 }
            #expect(gaps.allSatisfy { abs($0 - gaps[0]) < 0.01 && $0 >= 44 })
        }
        #expect(NowPlayingSmallButtonColumns.centers(count: 1, width: width) == [width / 2])
        #expect(NowPlayingSmallButtonColumns.centers(count: 0, width: width).isEmpty)
    }

    @Test func onlyAShortSongsBarRunsByItself() {
        // On a phone the bar is 342 points at three pixels a point.
        #expect(NowPlayingBarRun.isNeeded(total: 7, width: 342, scale: 3))
        #expect(NowPlayingBarRun.isNeeded(total: 90, width: 342, scale: 3))
        #expect(!NowPlayingBarRun.isNeeded(total: 210, width: 342, scale: 3))
        for total in [0, -1, .infinity, .nan] as [TimeInterval] {
            #expect(!NowPlayingBarRun.isNeeded(total: total, width: 342, scale: 3))
        }
    }

    @Test func aRunningBarKeepsGoingThroughLateReportsAndStopsForASeek() {
        let run = NowPlayingBarRun(total: 7, start: 2 / 7, startedAt: 100)
        #expect(run.duration == 5)
        #expect(abs(run.fraction(at: 101) - 3 / 7) < 1e-9)
        #expect(run.fraction(at: 200) == 1)
        #expect(run.agrees(with: 3 / 7, total: 7, at: 101))
        // A report a tenth of a second old, as after a busy moment.
        #expect(run.agrees(with: 2.9 / 7, total: 7, at: 101))
        #expect(!run.agrees(with: 5 / 7, total: 7, at: 101))
        #expect(!run.agrees(with: 0, total: 7, at: 101))
        #expect(!run.agrees(with: 3 / 7, total: 8, at: 101))
    }

    @Test func theLyricsSizeStopsAtItsEnds() {
        var settings = NowPlayingSidewaysSettings()
        for _ in 0..<20 { settings.resizeLyrics(by: 0.1) }
        #expect(settings.layout.lyricsSize == 1.6)
        for _ in 0..<20 { settings.resizeLyrics(by: -0.1) }
        #expect(settings.layout.lyricsSize == 0.6)
    }

    @Test func anArrangementSurvivesBeingSaved() throws {
        var settings = NowPlayingSidewaysSettings()
        settings.layout = .sidePanel
        settings.layout.coverIsLeading = false
        settings.hidesCover = true
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(NowPlayingSidewaysSettings.self, from: data) == settings)
    }
}
