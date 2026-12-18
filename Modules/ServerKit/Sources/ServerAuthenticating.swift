import Foundation
import SongbirdModels

/// The result of a successful sign-in.
public struct SignInResult: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public let serverId: String
    public let userId: String
    public let userName: String
    public let accessToken: String

    public init(serverId: String, userId: String, userName: String, accessToken: String) {
        self.serverId = serverId
        self.userId = userId
        self.userName = userName
        self.accessToken = accessToken
    }

    /// A description that never reflects access tokens or native credential payloads.
    public var description: String { "SignInResult(authenticated)" }

    /// The same credential-safe representation used by logs.
    public var debugDescription: String { description }
}

/// A Quick Connect attempt: show `code` to the person, keep `secret` to poll and finish.
public struct QuickConnectSession: Sendable, Hashable {
    public let code: String
    public let secret: String

    public init(code: String, secret: String) {
        self.code = code
        self.secret = secret
    }
}

/// Everything sign-in needs before an account exists. A Subsonic backend returns its native authenticated
/// identity from sign-in, no public users, and false for Quick Connect support; unsupported Quick Connect
/// attempts throw `ServerError.quickConnectDisabled`.
public protocol ServerAuthenticating: Sendable {
    /// Applies the exact host permissions of a sign-in attempt to its transport.
    func withTransportSecurityPolicy(_ policy: TransportSecurityPolicy) -> any ServerAuthenticating
    /// Sends the listener's own headers with every request of a sign-in attempt, for a server behind a protected
    /// address.
    func withCustomHeaders(_ headers: CustomHeaders) -> any ServerAuthenticating
    func publicUsers(at address: URL) async throws -> [PublicUser]
    func signIn(at address: URL, username: String, password: String) async throws -> SignInResult
    func isQuickConnectEnabled(at address: URL) async throws -> Bool
    func startQuickConnect(at address: URL) async throws -> QuickConnectSession
    /// True once someone approved the code on another device.
    func isQuickConnectApproved(at address: URL, secret: String) async throws -> Bool
    func finishQuickConnect(at address: URL, secret: String) async throws -> SignInResult
}

extension ServerAuthenticating {
    /// Guards implementations that do not own an HTTP transport, such as previews.
    public func withTransportSecurityPolicy(_ policy: TransportSecurityPolicy) -> any ServerAuthenticating {
        TransportSecureAuthentication(auth: self, policy: policy)
    }

    /// Implementations that make no Jellyfin requests of their own, such as previews and Subsonic's, send none.
    public func withCustomHeaders(_ headers: CustomHeaders) -> any ServerAuthenticating { self }

    /// Servers without a public user directory do not offer user tiles.
    public func publicUsers(at address: URL) async throws -> [PublicUser] { [] }

    /// Servers without Quick Connect use password sign-in.
    public func isQuickConnectEnabled(at address: URL) async throws -> Bool { false }

    /// Servers without Quick Connect cannot start an approval session.
    public func startQuickConnect(at address: URL) async throws -> QuickConnectSession {
        throw ServerError.quickConnectDisabled
    }

    /// Servers without Quick Connect never approve a code.
    public func isQuickConnectApproved(at address: URL, secret: String) async throws -> Bool { false }

    /// Servers without Quick Connect cannot finish an approval session.
    public func finishQuickConnect(at address: URL, secret: String) async throws -> SignInResult {
        throw ServerError.quickConnectDisabled
    }
}
