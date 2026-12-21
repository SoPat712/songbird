import Foundation

/// When a cover that couldn't load is asked for again while it stays on screen. A cover whose connection dropped
/// kept its stand-in until it was scrolled away and back.
enum ArtworkRetry {
    /// Whether asking again may bring the picture: the connection or the server failed, not the picture itself.
    static func isWorthRetrying(_ error: any Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
            .dnsLookupFailed, .badServerResponse, .secureConnectionFailed, .dataNotAllowed, .callIsActive,
            .internationalRoamingOff:
            true
        default: false
        }
    }

    /// The wait before the try after `failures` failed ones: soon after a short drop, then once a minute.
    static func delay(afterFailures failures: Int) -> Duration {
        switch failures {
        case ...1: .seconds(3)
        case 2: .seconds(10)
        case 3: .seconds(30)
        default: .seconds(60)
        }
    }
}
