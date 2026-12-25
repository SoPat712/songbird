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
        let ready: [NowPlayingSidewaysLayout] = [.balanced, .bigLyrics, .cleanCover, .sidePanel]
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
        // A song without lyrics keeps the big cover if that is what shows, and has Up next where lyrics had the page.
        #expect(!page(.lyrics, isFull: false, hasLyrics: false).showsQueue)
        #expect(page(.lyrics, isFull: true, hasLyrics: false).showsQueue)
        #expect(page(.cover, isFull: true, hasLyrics: false).size == .half)
    }

    @Test func sidewaysUpNextStandsBesideTheCover() {
        for isFull in [false, true] {
            let size: Size = isFull ? .full : .half
            let queue = NowPlayingStagePage(.queue, isSideways: true, isFull: isFull, hasLyrics: true)
            #expect(queue.showsQueue && queue.size == size)
            let lyrics = NowPlayingStagePage(.lyrics, isSideways: true, isFull: isFull, hasLyrics: true)
            #expect(!lyrics.showsQueue && lyrics.size == size)
            #expect(NowPlayingStagePage(.lyrics, isSideways: true, isFull: isFull, hasLyrics: false).showsQueue)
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

    @Test func downIsLeftToTheSwipeThatClosesThePlayerFromEveryPage() {
        #expect(NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 10, y: -300), size: .half))
        #expect(!NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 10, y: 300), size: .half))
        #expect(!NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 10, y: 300), size: .full))
        #expect(!NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 10, y: -300), size: .full))
        #expect(!NowPlayingStageDrag.beginsUpright(velocity: CGPoint(x: 300, y: 10), size: .full))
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

    /// A setting this version doesn't know, or one that isn't there yet, costs only itself.
    @Test func aSavedPageIsReadAsFarAsItGoes() throws {
        let saved = """
            {"layout": {"coverShare": 0.6, "controls": "somewhereNew", "coverIsLeading": false},
            "hiddenButtons": ["karaoke", "aButtonThatWas"], "showsTimes": false}
            """
        let settings = try JSONDecoder().decode(NowPlayingSidewaysSettings.self, from: Data(saved.utf8))
        #expect(settings.layout.coverShare == 0.6)
        #expect(!settings.layout.coverIsLeading)
        #expect(settings.layout.controls == .onCover)
        #expect(settings.hiddenButtons == [.karaoke])
        #expect(!settings.showsTimes)
        #expect(settings.showsQuality)
        let copy = try JSONDecoder().decode(
            NowPlayingSidewaysSettings.self, from: JSONEncoder().encode(settings))
        #expect(copy == settings)
    }

    @Test func aCoverThatWasOnlySwipedAwayComesBack() throws {
        var settings = NowPlayingSidewaysSettings(layout: .tablet)
        settings.putCoverAway(true)
        #expect(settings.hidesCover)
        settings.bringCoverBack()
        #expect(!settings.hidesCover)

        // Chosen on the arrange page it stays away, also once the player has been closed.
        settings.use(.bigLyrics, on: tablet(CGSize(width: 1080, height: 786)))
        settings = try JSONDecoder().decode(
            NowPlayingSidewaysSettings.self, from: JSONEncoder().encode(settings))
        settings.bringCoverBack()
        #expect(settings.hidesCover)

        // Shown by a tap and swiped away again, it was no longer chosen.
        settings.putCoverAway(false)
        settings.putCoverAway(true)
        settings.bringCoverBack()
        #expect(!settings.hidesCover)
    }

    @Test func aReadyLayoutKeepsTheCoversSide() {
        let page = NowPlayingStageGeometry(
            size: CGSize(width: 750, height: 402), bottomInset: 20, isSideways: true, nameHeight: 51)
        var settings = NowPlayingSidewaysSettings()
        #expect(settings.uses(.balanced, on: page))
        settings.layout.coverIsLeading = false
        #expect(settings.uses(.balanced, on: page))
        settings.use(.bigLyrics, on: page)
        #expect(settings.hidesCover)
        #expect(!settings.layout.coverIsLeading)
        #expect(settings.uses(.bigLyrics, on: page))
        #expect(!settings.uses(.balanced, on: page))
        settings.use(.sidePanel, on: page)
        #expect(!settings.hidesCover)
        // Once anything is moved the page is the listener's own.
        settings.layout.coverShare = 0.7
        #expect(NowPlayingReadyLayout.allCases.allSatisfy { !settings.uses($0, on: page) })
    }

    @Test func aButtonAskedForInALayoutWithoutAnyComesAlone() {
        let page = NowPlayingStageGeometry(
            size: CGSize(width: 750, height: 402), bottomInset: 20, isSideways: true, nameHeight: 51)
        var settings = NowPlayingSidewaysSettings()
        settings.toggle(.karaoke)
        #expect(NowPlayingSmallButton.allCases.filter(settings.hides) == [.karaoke])
        settings.toggle(.karaoke)
        #expect(!settings.hides(.karaoke))
        settings.use(.cleanCover, on: page)
        #expect(NowPlayingSmallButton.allCases.allSatisfy(settings.hides))
        settings.toggle(.translate)
        #expect(NowPlayingSmallButton.allCases.filter { !settings.hides($0) } == [.translate])
        // Going back to a layout that has them brings them all.
        settings.use(.balanced, on: page)
        #expect(!NowPlayingSmallButton.allCases.contains(where: settings.hides))
    }

    // MARK: iPad

    /// 9th generation, 11 and 13 inches, both ways round, inside their safe areas.
    private static let tablets = [
        CGSize(width: 1080, height: 786), CGSize(width: 810, height: 1056), CGSize(width: 1194, height: 810),
        CGSize(width: 834, height: 1170), CGSize(width: 1366, height: 1000), CGSize(width: 1024, height: 1342),
        CGSize(width: 700, height: 1000),
    ]

    private func tablet(
        _ size: CGSize, layout: NowPlayingSidewaysLayout = .tablet, smallButtons: Int = 4
    ) -> NowPlayingStageGeometry {
        NowPlayingStageGeometry(
            size: size, bottomInset: 20, isSideways: true, nameHeight: 51, smallButtonCount: smallButtons,
            sidewaysLayout: layout, isTablet: true)
    }

    @Test(arguments: tablets, [true, false])
    func nothingOverlapsOnAnIPad(_ size: CGSize, coverIsLeading: Bool) {
        var layout = NowPlayingSidewaysLayout.tablet
        layout.coverIsLeading = coverIsLeading
        let page = CGRect(origin: .zero, size: size)
        for stageSize in [NowPlayingStageSize.half, .full] {
            let placement = tablet(size, layout: layout).placement(stageSize)
            let pieces = [
                placement.cover, placement.name, placement.pane, placement.controls.frame,
                placement.smallButtons.frame,
            ]
            for (index, piece) in pieces.enumerated() {
                #expect(page.insetBy(dx: -0.5, dy: -0.5).contains(piece), "\(stageSize) \(index)")
                for other in pieces[(index + 1)...] {
                    let shared = piece.intersection(other)
                    #expect(shared.isNull || shared.width < 1 || shared.height < 1, "\(stageSize) \(index)")
                }
            }
            #expect(placement.bar == nil)
            // The title keeps a readable width beside the star and the menu.
            #expect(placement.name.width - NowPlayingStageGeometry.actionsWidth > 100)
            #expect(placement.controls.frame.width >= 300)
        }
    }

    /// The controls never run along the whole lower edge of an iPad.
    @Test(arguments: tablets)
    func theControlsShareTheirRowOnAnIPad(_ size: CGSize) {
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

    @Test func aReadyLayoutLeavesAnUprightIPadsArrangementAlone() {
        let upright = tablet(CGSize(width: 810, height: 1056))
        var settings = NowPlayingSidewaysSettings(layout: .tabletSidePanel)
        settings.use(.bigLyrics, on: upright)
        #expect(settings.hidesCover)
        #expect(settings.layout == .tabletSidePanel)
        settings.use(.balanced, on: tablet(CGSize(width: 1080, height: 786)))
        #expect(settings.layout == .tablet)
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
            // At least 32 points.
            #expect(placement.lyricsScale > 0.9, "\(stageSize)")
        }
        #expect(stage.placement(.full).lyricsScale >= stage.placement(.half).lyricsScale)
    }

    @Test func turningAnIPadBreaksNoLineAnew() {
        let sideways = tablet(CGSize(width: 1080, height: 786))
        let upright = tablet(CGSize(width: 810, height: 1056))
        #expect(sideways.lyricsLayout.width == upright.lyricsLayout.width)
    }

    /// Over full lyrics everything is in one strip: cover and playing position begin level, the large and the small
    /// buttons are in one line, and the first small symbol is under the name's first letter.
    @Test(arguments: tablets, [true, false])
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

    /// In the largest text the name is taller than the room over the small buttons.
    @Test func aTallNameKeepsClearOfTheSmallButtons() {
        var stage = tablet(CGSize(width: 1080, height: 786))
        stage = NowPlayingStageGeometry(
            size: stage.size, bottomInset: 0, isSideways: true, nameHeight: 74, smallButtonCount: 4,
            sidewaysLayout: .tablet, isTablet: true)
        let strip = stage.placement(.full)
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
                if layout.controls == .belowLyrics { #expect(placement.controls.frame.width <= 560) }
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

    /// Without a quality to say, the small buttons bunched up at the edges with two holes between them.
    @Test(arguments: [280, 313, 342, 380] as [CGFloat])
    func theBarsSmallButtonsStandUnderItsLargeOnes(width: CGFloat) {
        // The large row: five buttons 44 wide, the outer two at the edges and the rest evenly between.
        let large = (0..<5).map { 22 + CGFloat($0) * (width - 44) / 4 }
        for labelWidth in [0, 20, 40] as [CGFloat] {
            let small = NowPlayingSmallButtonColumns.centers(width: width, labelWidth: labelWidth)
            #expect(zip(small, large).allSatisfy { abs($0 - $1) < 0.01 })
        }
    }

    @Test(arguments: [280, 313, 342, 380] as [CGFloat])
    func aWideSoundLabelMovesItsNeighborsAndNeverTouchesThem(width: CGFloat) {
        let room = NowPlayingSmallButtonColumns.labelRoom(width: width)
        for labelWidth in stride(from: 0, through: room, by: 4) {
            let centers = NowPlayingSmallButtonColumns.centers(width: width, labelWidth: labelWidth)
            #expect(centers[2] == width / 2)
            #expect(centers[1] + 22 <= centers[2] - labelWidth / 2 - 5.99)
            #expect(centers[1] - 22 >= centers[0] + 21.99)
            #expect(abs((centers[2] - centers[1]) - (centers[3] - centers[2])) < 0.01)
        }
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
        settings.hiddenButtons = [.karaoke, .sleepTimer]
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(NowPlayingSidewaysSettings.self, from: data) == settings)
    }
}
