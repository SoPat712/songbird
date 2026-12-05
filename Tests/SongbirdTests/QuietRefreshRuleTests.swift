import Foundation
import Testing

/// Pages reload by themselves when shown again, once what they hold is older than a minute.
struct QuietRefreshRuleTests {
    @Test func aPageReloadsOnceWhatItShowsIsAMinuteOld() {
        let loaded = ContinuousClock.now
        #expect(!QuietRefreshRule.isDue(loadedAt: loaded, now: loaded))
        #expect(!QuietRefreshRule.isDue(loadedAt: loaded, now: loaded.advanced(by: .seconds(59))))
        #expect(QuietRefreshRule.isDue(loadedAt: loaded, now: loaded.advanced(by: .seconds(60))))
        #expect(QuietRefreshRule.isDue(loadedAt: loaded, now: loaded.advanced(by: .seconds(3_600))))
    }
}
