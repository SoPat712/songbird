import Foundation
import Testing

struct SleepTimerRequestTests {
    @Test(arguments: [1, 30, 90, SleepTimerRequest.longestMinutes])
    func lengthsTheSheetCouldSetAreKept(_ minutes: Int) {
        #expect(SleepTimerRequest.length(minutes: minutes) == .minutes(minutes))
    }

    @Test(arguments: [0, -5, Int.min])
    func lengthsUnderAMinuteStartTheShortestTimer(_ minutes: Int) {
        #expect(SleepTimerRequest.length(minutes: minutes) == .minutes(1))
    }

    @Test(arguments: [SleepTimerRequest.longestMinutes + 1, 10_000, Int.max])
    func lengthsPastTheWheelStartTheLongestTimer(_ minutes: Int) {
        #expect(SleepTimerRequest.length(minutes: minutes) == .minutes(23 * 60 + 59))
    }
}
