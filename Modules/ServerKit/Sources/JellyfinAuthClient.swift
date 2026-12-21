import Foundation
import SongbirdModels

/// Sign-in calls against Jellyfin's public endpoints: public users, password sign-in and Quick Connect.
public struct JellyfinAuthClient: ServerAuthenticating {
    private let identity: ClientIdentity
    private let session: URLSession
    private let securityPolicy: TransportSecurityPolicy
    /// The headers the listener entered for a server behind a protected address, sent before an account exists.
    private let customHeaders: CustomHeaders

    /// Uses the permissions of one sign-in attempt, including all of its redirects.
    public init(
        identity: ClientIdentity, session: URLSession = .api,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(),
        customHeaders: CustomHeaders = CustomHeaders()
    ) {
        self.identity = identity
        self.session = session
        self.securityPolicy = securityPolicy
        self.customHeaders = customHeaders
    }

    /// Copies this client with the host permissions confirmed during onboarding.
    public func withTransportSecurityPolicy(_ policy: TransportSecurityPolicy) -> any ServerAuthenticating {
        JellyfinAuthClient(identity: identity, session: session, securityPolicy: policy, customHeaders: customHeaders)
    }

    /// Copies this client sending the listener's own headers with each sign-in request.
    public func withCustomHeaders(_ headers: CustomHeaders) -> any ServerAuthenticating {
        JellyfinAuthClient(identity: identity, session: session, securityPolicy: securityPolicy, customHeaders: headers)
    }

    public func publicUsers(at address: URL) async throws -> [PublicUser] {
        struct User: Decodable {
            let Id: String
            let Name: String
            let HasPassword: Bool?
        }
        let users: [User] = try await get(address, "Users/Public")
        return users.map { PublicUser(id: $0.Id, name: $0.Name, hasPassword: $0.HasPassword ?? true) }
    }

    public func signIn(at address: URL, username: String, password: String) async throws -> SignInResult {
        struct Body: Encodable {
            let Username: String
            let Pw: String
        }
        do {
            let result: AuthenticationResult = try await post(
                address, "Users/AuthenticateByName", body: Body(Username: username, Pw: password))
            return try result.signInResult()
        } catch HTTPFailure.status(let code) where code == 401 || code == 400 {
            throw ServerError.wrongCredentials
        } catch HTTPFailure.status {
            throw ServerError.serverProblem
        }
    }

    public func isQuickConnectEnabled(at address: URL) async throws -> Bool {
        try await get(address, "QuickConnect/Enabled")
    }

    public func startQuickConnect(at address: URL) async throws -> QuickConnectSession {
        do {
            let state: QuickConnectState = try await post(address, "QuickConnect/Initiate", body: Optional<String>.none)
            return QuickConnectSession(code: state.Code, secret: state.Secret)
        } catch HTTPFailure.status(401) {
            throw ServerError.quickConnectDisabled
        } catch HTTPFailure.status {
            throw ServerError.serverProblem
        }
    }

    public func isQuickConnectApproved(at address: URL, secret: String) async throws -> Bool {
        do {
            let state: QuickConnectState = try await get(
                address, "QuickConnect/Connect", query: [URLQueryItem(name: "secret", value: secret)])
            return state.Authenticated ?? false
        } catch HTTPFailure.status(404) {
            throw ServerError.quickConnectExpired
        } catch HTTPFailure.status {
            throw ServerError.serverProblem
        }
    }

    public func finishQuickConnect(at address: URL, secret: String) async throws -> SignInResult {
        struct Body: Encodable { let Secret: String }
        do {
            let result: AuthenticationResult = try await post(
                address, "Users/AuthenticateWithQuickConnect", body: Body(Secret: secret))
            return try result.signInResult()
        } catch HTTPFailure.status(let code) where [400, 401, 404].contains(code) {
            // The approval was used up or timed out between the last look and this one.
            throw ServerError.quickConnectExpired
        } catch HTTPFailure.status {
            throw ServerError.serverProblem
        }
    }

    // MARK: - Transport

    private struct AuthenticationResult: Decodable {
        struct SignedInUser: Decodable {
            let Id: String
            let Name: String?
        }
        let User: SignedInUser?
        let AccessToken: String?
        let ServerId: String?

        func signInResult() throws -> SignInResult {
            guard let user = User, let token = AccessToken else {
                throw ServerError.unexpected("The server didn't return a session.")
            }
            return SignInResult(
                serverId: ServerId ?? "", userId: user.Id, userName: user.Name ?? "", accessToken: token)
        }
    }

    private struct QuickConnectState: Decodable {
        let Secret: String
        let Code: String
        let Authenticated: Bool?
    }

    private enum HTTPFailure: Error {
        case status(Int)
    }

    private func get<Response: Decodable>(
        _ address: URL, _ path: String, query: [URLQueryItem] = []
    ) async throws -> Response {
        var url = address.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        return try await send(URLRequest(url: url))
    }

    private func post<Body: Encodable, Response: Decodable>(
        _ address: URL, _ path: String, body: Body?
    ) async throws -> Response {
        var request = URLRequest(url: address.appending(path: path))
        request.httpMethod = "POST"
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await send(request)
    }

    private func send<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        var request = request
        request.timeoutInterval = 15
        customHeaders.apply(to: &request)
        request.setValue(identity.authorizationHeader(token: nil), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await securityPolicy.data(for: request, session: session)
        guard let http = response as? HTTPURLResponse else { throw ServerError.unreachable }
        if (500..<600).contains(http.statusCode) { throw ServerError.serverProblem }
        // Jellyfin answers so for an account that is turned off or outside its hours, by password and by code.
        if http.statusCode == 403 { throw ServerError.signInNotAllowed }
        guard (200..<300).contains(http.statusCode) else { throw HTTPFailure.status(http.statusCode) }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw ServerError.unexpected("Unexpected reply from the server.")
        }
    }
}
