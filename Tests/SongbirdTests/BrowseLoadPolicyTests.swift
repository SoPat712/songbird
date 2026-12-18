import Foundation
import Testing

struct BrowseLoadPolicyTests {
    @Test func aPageLoadedMomentsAgoIsFreshUntilTheIntervalOrAChange() {
        var reloads = ReloadThrottle<String>()
        let start = ContinuousClock.now
        #expect(!reloads.isFresh("playlist", now: start))

        reloads.markLoaded("playlist", startedAt: start)

        #expect(reloads.isFresh("playlist", now: start.advanced(by: .seconds(59))))
        #expect(!reloads.isFresh("playlist", now: start.advanced(by: .seconds(60))))
        #expect(!reloads.isFresh("other playlist", now: start.advanced(by: .seconds(1))))
        #expect(
            reloads.isFresh(
                "playlist", changedAt: start.advanced(by: .seconds(-1)), now: start.advanced(by: .seconds(2))))
        // Songs added while the playlist loaded, or after, make it load again.
        #expect(!reloads.isFresh("playlist", changedAt: start, now: start.advanced(by: .seconds(2))))
        #expect(
            !reloads.isFresh(
                "playlist", changedAt: start.advanced(by: .seconds(1)), now: start.advanced(by: .seconds(2))))
        reloads.reset()
        #expect(!reloads.isFresh("playlist", now: start.advanced(by: .seconds(1))))
    }

    @Test func factsPrefetchCoversTheVisibleRowsWithoutTheWholeList() {
        #expect(FactsPrefetchWindow.range(around: 0, count: 5_000) == 0..<400)
        #expect(FactsPrefetchWindow.range(around: 99, count: 5_000) == 0..<400)
        #expect(FactsPrefetchWindow.range(around: 4_999, count: 5_000) == 4_600..<5_000)
        #expect(FactsPrefetchWindow.range(around: 12, count: 30) == 0..<30)
        #expect(FactsPrefetchWindow.range(around: 0, count: 0).isEmpty)
        for index in stride(from: 0, to: 5_000, by: 37) {
            let range = FactsPrefetchWindow.range(around: index, count: 5_000)
            #expect(range.count == FactsPrefetchWindow.size)
            #expect(range.contains(max(0, index - 150)) && range.contains(min(4_999, index + 150)))
        }
    }
}
