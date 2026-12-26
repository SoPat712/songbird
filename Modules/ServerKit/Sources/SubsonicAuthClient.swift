import CryptoKit
import Foundation
import SongbirdModels
import SubsonicAPI

/// Native token-and-salt authentication for Subsonic and OpenSubsonic accounts.
public struct SubsonicAuthClient: ServerAuthenticating {
    private let transport: (any HTTPTransport)?
    private let securityPolicy: TransportSecurityPolicy
    /// The headers the listener entered for a server behind a protected address, sent before an account exists.
    private let customHeaders: CustomHeaders

    /// Creates an authenticator using the native API transport or an injected test transport.
    public init(
        transport: (any HTTPTransport)? = nil,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(),
        customHeaders: CustomHeaders = CustomHeaders()
    ) {
        self.transport = transport
        self.securityPolicy = securityPolicy
        self.customHeaders = customHeaders
    }

    /// Restricts authentication and redirects to the permissions confirmed during sign-in.
    public func withTransportSecurityPolicy(_ policy: TransportSecurityPolicy) -> any ServerAuthenticating {
        SubsonicAuthClient(transport: transport, securityPolicy: policy, customHeaders: customHeaders)
    }

    /// Copies this client sending the listener's own headers with each sign-in request.
    public func withCustomHeaders(_ headers: CustomHeaders) -> any ServerAuthenticating {
        SubsonicAuthClient(transport: transport, securityPolicy: securityPolicy, customHeaders: headers)
    }

    /// Verifies a native signed ping before returning credentials for secure account storage.
    public func signIn(at address: URL, username: String, password: String) async throws -> SignInResult {
        let connection = try await authenticate(at: address, username: username, credentials: .password(password))
        let summary = try await SubsonicServerProbe(transport: transport, customHeaders: customHeaders).summary(
            at: address, securityPolicy: securityPolicy)
        return SignInResult(
            serverId: summary.id, userId: connection.username, userName: connection.username,
            accessToken: try StoredSubsonicCredentials.encode(.password(password))
        )
    }

    func authenticate(
        at address: URL, username: String, credentials: SubsonicCredentials
    ) async throws -> SubsonicConnection {
        try securityPolicy.validate(address)
        guard address.user == nil, address.password == nil, !username.isEmpty else {
            throw ServerError.wrongCredentials
        }
        let underlying = transport ?? SubsonicSessionTransport(session: .api, securityPolicy: securityPolicy)
        let connection = SubsonicConnection(
            baseURL: address, username: username, credentials: credentials, securityPolicy: securityPolicy,
            customHeaders: customHeaders, transport: AccountSubsonicTransport(underlying: underlying)
        )
        do {
            _ = try await connection.loadCapabilities()
            try Task.checkCancellation()
            return connection
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as SwiftSonicError where error.isAuthenticationFailure {
            throw ServerError.signInFailure(error, credentials: credentials)
        } catch SubsonicLibraryError.apiKeyAuthenticationUnavailable {
            throw SubsonicLibraryError.apiKeyAuthenticationUnavailable
        } catch  where KeptLibraryWrites.isUnreachable(error) {
            throw ServerError.unreachable
        } catch {
            // Native error payloads and URL-loading errors may carry signed URLs or server text.
            throw ServerError.serverProblem
        }
    }
}

extension ServerError {
    /// What a refused Subsonic sign-in means for the listener. A server that won't take a signed password (41, 42)
    /// refuses the right one too, so it isn't called wrong.
    fileprivate static func signInFailure(_ error: SwiftSonicError, credentials: SubsonicCredentials) -> ServerError {
        if case .apiKey = credentials { return .wrongAPIKey }
        guard case .api(let detail) = error else { return .wrongCredentials }
        switch detail.code {
        case .tokenAuthNotSupportedForLDAP, .authMechanismNotSupported: return .signInMethodRefused
        case .invalidAPIKey: return .wrongAPIKey
        case .conflictingAuthMechanisms: return .serverProblem
        default: return .wrongCredentials
        }
    }

    /// Whether a server turned the account's saved sign-in down, as after a changed password: every request fails
    /// the same way until the listener signs in again. A Subsonic server says so inside an ordinary answer (codes
    /// 40 to 44, HTTP 200), so the status alone doesn't show it. Code 50 and HTTP 403 refuse one operation, not
    /// the sign-in.
    public static func refusesSignIn(_ error: any Error) -> Bool {
        switch error {
        case let error as ServerError:
            return [.wrongCredentials, .signInMethodRefused, .wrongAPIKey].contains(error)
        case SwiftSonicError.api(let detail):
            return (40...44).contains(detail.code.rawValue)
        case SwiftSonicError.httpError(let status, _, _):
            return status == 401
        default:
            return false
        }
    }

    /// Whether a Subsonic request failed for a reason that says nothing about what was asked for: no connection, a
    /// server that is busy or restarting, or a page of something in between, as a hotel's Wi-Fi sends.
    public static func isPassing(_ error: any Error) -> Bool {
        switch error {
        case SwiftSonicError.network(let failure): failure.code != .badURL && failure.code != .unsupportedURL
        case SwiftSonicError.httpError(let status, _, _): NetworkRetryPolicy.isTransient(status: status)
        case SwiftSonicError.rateLimited, SwiftSonicError.decoding: true
        default: false
        }
    }
}

// The versioned payload is written only to TokenStore, never to database settings or account rows.
enum StoredSubsonicCredentials {
    private struct Payload: Codable, CustomStringConvertible, CustomDebugStringConvertible {
        let version: Int
        let kind: String
        let secret: String
        var description: String { "StoredSubsonicCredentials(***)" }
        var debugDescription: String { description }
    }

    private static let prefix = "songbird.subsonic.v1."

    static func isStoredCredential(_ token: String?) -> Bool { token?.hasPrefix(prefix) == true }

    // Native secrets use a version-5 UUID namespace, separate from ordinary version-4 account token keys.
    static func storageID(for accountId: UUID) -> UUID {
        let namespace = "me.joshpatra.songbird.subsonic.credentials.v1.\(accountId.uuidString.lowercased())"
        var bytes = Array(SHA256.hash(data: Data(namespace.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }

    static func encode(_ credentials: SubsonicCredentials) throws -> String {
        let payload: Payload
        switch credentials {
        case .password(let value): payload = Payload(version: 1, kind: "password", secret: value)
        case .apiKey(let value): payload = Payload(version: 1, kind: "apiKey", secret: value)
        }
        return prefix + (try JSONEncoder().encode(payload)).base64EncodedString()
    }

    static func decode(_ token: String?) -> SubsonicCredentials? {
        guard let token, token.hasPrefix(prefix), let data = Data(base64Encoded: String(token.dropFirst(prefix.count))),
            let payload = try? JSONDecoder().decode(Payload.self, from: data), payload.version == 1
        else { return nil }
        switch payload.kind {
        case "password": return .password(payload.secret)
        case "apiKey": return payload.secret.isEmpty ? nil : .apiKey(payload.secret)
        default: return nil
        }
    }
}

// Strip server-provided failure text before the native client's capability-discovery logging can see it.
struct AccountSubsonicTransport: HTTPTransport {
    let underlying: any HTTPTransport

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let result: (Data, HTTPURLResponse)
        do {
            result = try await underlying.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            throw URLError(error.code)
        } catch {
            throw URLError(.badServerResponse)
        }
        guard var root = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
            var response = root["subsonic-response"] as? [String: Any],
            let failure = response["error"] as? [String: Any]
        else { return result }
        response["error"] = [
            "code": failure["code"] ?? 0,
            "message": "The server could not complete this request.",
        ]
        root["subsonic-response"] = response
        return ((try? JSONSerialization.data(withJSONObject: root)) ?? result.0, result.1)
    }
}
