import Foundation

/// Why a signed-in account can't be used although its server answers. Nothing the listener does to the connection
/// helps, so pages say this in place of "check your connection".
public enum AccountIssue: Hashable, Sendable {
    /// The server no longer takes the account's sign-in: it was revoked, or the listener was signed out there.
    /// Signing in again to the same server with the same name replaces it and keeps everything on the phone.
    case signInExpired
    /// The server runs a Jellyfin older than `JellyfinVersion.minimum`.
    case serverTooOld(version: String)

    /// What to tell the listener, in one or two short sentences.
    public var message: String {
        switch self {
        case .signInExpired: String(localized: "Your server signed you out. Sign in again to keep listening.")
        case .serverTooOld(let version): ServerError.jellyfinTooOld(version: version).localizedDescription
        }
    }
}

/// Passes on that the server refused an account's sign-in (401) to whoever keeps the account.
///
/// One refusal proves little, since a proxy can answer the same way for one path; `AccountManager` asks the server
/// about the sign-in itself before it says anything. An account's connections share one watch, so two snapshots of
/// the same connection still compare as equal.
public final class SignInWatch: Sendable {
    private let onRefusal: @Sendable () -> Void

    public init(onRefusal: @escaping @Sendable () -> Void) {
        self.onRefusal = onRefusal
    }

    func note(status: Int) {
        if status == 401 { onRefusal() }
    }
}
