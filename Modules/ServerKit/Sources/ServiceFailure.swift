import Foundation
import OpenAPIRuntime

/// Tells a streaming service's own failure from the listener's connection. A read of a service's item (an `ext-` id)
/// that the server answers with a 5xx is the service's source not answering, passed through: JioSaavn's did so seven
/// times on 2026-11-19 while its pages said only "Couldn't load artist".
public enum ServiceFailure {
    public static func isTheServices(_ error: any Error, itemID: String) -> Bool {
        guard itemID.hasPrefix("ext-"), let status = (error as? ClientError)?.response?.status.code else {
            return false
        }
        return (500..<600).contains(status)
    }
}
