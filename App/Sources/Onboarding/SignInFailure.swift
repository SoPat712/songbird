import Foundation
import ServerKit

/// Words for a sign-in that failed, by password or by Quick Connect. Only the server can say that a password is
/// wrong; a dropped connection can't, and a system error's own text means nothing to a listener.
enum SignInFailure {
    static func message(for error: any Error, usesAPIKey: Bool = false) -> String {
        if usesAPIKey, error as? ServerError == .wrongCredentials {
            return String(localized: "That username and API key didn't work.")
        }
        if let known = error as? ServerError { return known.localizedDescription }
        if let insecure = error as? TransportSecurityError { return insecure.localizedDescription }
        if error as? SubsonicLibraryError == .apiKeyAuthenticationUnavailable {
            return String(localized: "This server doesn't take API keys. Use your password.")
        }
        let failure: ServerError = KeptLibraryWrites.isUnreachable(error) ? .unreachable : .serverProblem
        return failure.localizedDescription
    }
}
