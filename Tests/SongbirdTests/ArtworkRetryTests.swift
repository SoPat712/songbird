import Foundation
import Testing

@testable import DesignSystem

struct ArtworkRetryTests {
    @Test func aDroppedConnectionIsTriedAgain() {
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .badServerResponse] {
            #expect(ArtworkRetry.isWorthRetrying(URLError(code)))
        }
    }

    @Test func aPictureThatDoesNotExistIsNot() {
        for code in [URLError.Code.fileDoesNotExist, .cannotDecodeContentData, .badURL, .zeroByteResource] {
            #expect(!ArtworkRetry.isWorthRetrying(URLError(code)))
        }
        #expect(!ArtworkRetry.isWorthRetrying(CancellationError()))
    }

    @Test func triesSpreadOutToOnceAMinute() {
        #expect((1...6).map { ArtworkRetry.delay(afterFailures: $0) } == [3, 10, 30, 60, 60, 60].map { .seconds($0) })
    }
}
