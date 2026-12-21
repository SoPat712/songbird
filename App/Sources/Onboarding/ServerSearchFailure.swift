import Foundation
import Network
import ServerKit
import SongbirdModels

/// Why no server was found at a typed address. The search itself only says that nothing answered as a music
/// server, and advice to give up HTTPS is wrong for a phone that is offline or a server that is down.
enum ServerSearchFailure: Equatable, Sendable {
    /// The phone has no connection at all.
    case offline
    /// The phone is connected, but iOS keeps Songbird off the home network.
    case localNetworkDenied
    /// The name in the address doesn't exist.
    case unknownHost
    /// The address exists and nothing answered in time.
    case noAnswer
    /// The address turned down HTTPS itself.
    case httpsFailed
    /// Something answered with this HTTP status, and it wasn't a music server Songbird knows.
    case answered(status: Int)

    /// Reads the error a request to `address` ended with.
    static func cause(of code: URLError.Code, address: URL, hasNetwork: Bool) -> Self {
        guard hasNetwork else { return .offline }
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            // A connected phone gets this for a home address when Local Network is off for the app.
            return address.isPrivateNetworkAddress ? .localNetworkDenied : .offline
        case .cannotFindHost, .dnsLookupFailed:
            return .unknownHost
        case .timedOut, .networkConnectionLost, .callIsActive, .cancelled:
            return .noAnswer
        default:
            return .httpsFailed
        }
    }

    /// Asks `address` once, for its answer or the error that kept it away.
    static func find(
        at address: URL, securityPolicy: TransportSecurityPolicy, customHeaders: CustomHeaders
    ) async -> Self {
        var request = URLRequest(url: address.appending(path: "System/Info/Public"))
        request.timeoutInterval = 10
        customHeaders.apply(to: &request)
        do {
            let (_, response) = try await securityPolicy.data(for: request)
            return .answered(status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            let code = (error as? URLError)?.code ?? .unknown
            return cause(of: code, address: address, hasNetwork: await hasNetwork())
        }
    }

    private static func hasNetwork() async -> Bool {
        for await path in NWPathMonitor() { return path.status == .satisfied }
        return true
    }

    /// Whether connecting without HTTPS could be the way in, so the listener may be shown that choice and its risks.
    var offersInsecureHTTP: Bool { self == .httpsFailed }

    var message: String {
        switch self {
        case .offline:
            return String(localized: "You're offline. Check your connection and try again.")
        case .localNetworkDenied:
            return String(
                localized:
                    "Songbird can't use your home network. Allow Local Network for Songbird in the Settings app, then try again."
            )
        case .unknownHost:
            return String(localized: "There's no server with that name. Check the address and try again.")
        case .noAnswer:
            return String(localized: "The server didn't answer. Make sure it's running, then try again.")
        case .httpsFailed:
            return String(
                localized:
                    "Couldn't connect with HTTPS. Check the address, or review the risks of connecting without it.")
        case .answered(let status):
            return status == 429 || status >= 500
                ? ServerError.serverProblem.localizedDescription : ServerError.notJellyfin.localizedDescription
        }
    }
}
