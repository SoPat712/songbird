import Foundation
import SongbirdModels

/// The six digits another device shows while it waits to be signed in by Quick Connect.
public enum QuickConnectCode {
    /// Jellyfin's codes always have six digits, zeros at the front included.
    public static let length = 6

    /// The digits of what was typed or pasted: spaces, dashes and words around them go, digits of other scripts become
    /// the ones the server knows, and nothing follows the last one a code has.
    public static func cleaned(_ typed: String) -> String {
        let digits = typed.unicodeScalars.compactMap { scalar -> String? in
            guard scalar.properties.numericType == .decimal, let value = scalar.properties.numericValue else {
                return nil
            }
            return String(Int(value))
        }
        return digits.prefix(length).joined()
    }

    /// Whether a cleaned code has all its digits.
    public static func isComplete(_ code: String) -> Bool { code.count == length }

    /// Whether the change from what was in the field to this cleaned code put its last digit in.
    public static func isCompleted(by code: String, after before: String) -> Bool {
        isComplete(code) && code != cleaned(before)
    }
}

/// Signs in another device by the Quick Connect code it shows, as the listener of a signed-in account. Jellyfin and
/// allstarr's Jellyfin side offer it; the code is never written to a log.
public struct QuickConnectApproval: Sendable {
    private let connection: JellyfinConnection
    private let session: URLSession

    /// Asks the connection's server, with its account's sign-in.
    public init(connection: JellyfinConnection, session: URLSession = .api) {
        self.connection = connection
        self.session = session
    }

    /// Whether the server has Quick Connect turned on.
    public func isEnabled() async throws -> Bool {
        let (data, status) = try await send("GET", "Enabled")
        guard (200..<300).contains(status), let isEnabled = try? JSONDecoder().decode(Bool.self, from: data) else {
            throw QuickConnectApprovalError.serverProblem
        }
        return isEnabled
    }

    /// Signs in the device that shows `code` to this account. The device notices by itself within a few seconds.
    public func approve(_ code: String) async throws {
        let (data, status) = try await send("POST", "Authorize", query: [URLQueryItem(name: "code", value: code)])
        switch status {
        case 200..<300:
            // Only the server's own yes counts: a proxy's sign-in page is an answer of 200 as well.
            guard let isApproved = try? JSONDecoder().decode(Bool.self, from: data) else {
                throw QuickConnectApprovalError.serverProblem
            }
            guard isApproved else { throw QuickConnectApprovalError.wrongCode }
        case 404:
            throw QuickConnectApprovalError.wrongCode
        case 401, 403:
            // The server refuses in the same way when Quick Connect is off and when it no longer takes the account's
            // sign-in, so it is asked which of the two the listener should hear about.
            let isStillEnabled = (try? await isEnabled()) == true
            throw isStillEnabled ? QuickConnectApprovalError.accountRefused : .turnedOff
        default:
            throw QuickConnectApprovalError.serverProblem
        }
    }

    private func send(
        _ method: String, _ action: String, query: [URLQueryItem] = []
    ) async throws -> (data: Data, status: Int) {
        var request = URLRequest(url: try connection.url(path: ["QuickConnect", action], query: query))
        request.httpMethod = method
        request.timeoutInterval = 15
        // The listener's own headers first, for a server behind a protected address; the account's stay on top.
        connection.customHeaders.apply(to: &request)
        request.setValue(connection.authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (ask, policy, session) = (request, connection.securityPolicy, session)
        // The question may be asked again after a dropped connection or a busy server; an approval is sent once.
        let retries = NetworkRetryPolicy.isIdempotent(method) ? NetworkRetryPolicy.standard : .never
        do {
            let (data, response) = try await retries.run { _ -> NetworkAttemptResult<(Data, URLResponse)> in
                let (data, response) = try await policy.data(for: ask, session: session)
                return NetworkRetryPolicy.outcome(data, response)
            }
            guard let status = (response as? HTTPURLResponse)?.statusCode else {
                throw QuickConnectApprovalError.serverProblem
            }
            connection.signInWatch?.note(status: status)
            return (data, status)
        } catch let error as TransportSecurityError {
            throw error
        } catch {
            throw KeptLibraryWrites.isUnreachable(error) ? QuickConnectApprovalError.unreachable : .serverProblem
        }
    }
}

/// Why another device's code wasn't approved, in words for the listener.
public enum QuickConnectApprovalError: LocalizedError, Equatable {
    /// The server knows no device waiting with this code: it was mistyped, or it expired.
    case wrongCode
    /// Quick Connect was turned off on the server.
    case turnedOff
    /// Quick Connect is on, and the server still won't take an approval from this account.
    case accountRefused
    case unreachable
    case serverProblem

    public var errorDescription: String? {
        switch self {
        case .wrongCode:
            String(localized: "That code is wrong or has expired. Check it on the other device and try again.")
        case .turnedOff: String(localized: "Quick Connect is turned off on this server.")
        case .accountRefused:
            String(localized: "Your server didn't allow this for your account. Signing in again may help.")
        case .unreachable:
            String(localized: "Couldn't reach your server. Check your connection and try again.")
        case .serverProblem: String(localized: "The server is having trouble. Try again in a moment.")
        }
    }
}
