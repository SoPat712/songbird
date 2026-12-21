import AllstarrAPI
import Foundation
import HTTPTypes
import JellyfinAPI
import OpenAPIRuntime
import OpenAPIURLSession
import SongbirdModels

/// A snapshot of an account's active server and authenticated identity.
public struct JellyfinConnection: Sendable {
    public let baseURL: URL
    public let authorization: String
    public let deviceId: String
    public let userId: String
    public let isAllstarr: Bool
    /// A nonsecret revision replaced when the account stores new credentials.
    public let credentialGeneration: UUID?
    /// The account's explicit remote HTTP permissions for this connection snapshot.
    public let securityPolicy: TransportSecurityPolicy
    /// The music libraries browse lists come from, in the server's order, or none for all of them
    /// Playlists are filtered by it too.
    public let musicLibraryIds: [String]
    /// The playlists the listener hid from Library on this device, which playlist lists leave out.
    public let hiddenPlaylistIds: Set<String>
    /// Whether the server announces a song's lyrics on their own route (`GET /allstarr/v1/tracks/{id}/lyrics`, session
    /// feature `trackLyrics`). The library reads lyrics without the account's capabilities at hand, so the snapshot
    /// carries it.
    public let allstarrTrackLyrics: Bool
    /// The listener's own headers for a server behind a protected address, such as Cloudflare Access service
    /// tokens. They go with every request to the server, beneath Songbird's own (`headers`).
    public let customHeaders: CustomHeaders
    /// Hears of answers that refuse the account's sign-in, for connections of a saved account.
    let signInWatch: SignInWatch?

    /// Creates a connection without placing credentials in resource URLs.
    public init(
        baseURL: URL, authorization: String, deviceId: String, userId: String, isAllstarr: Bool,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(),
        credentialGeneration: UUID? = nil, musicLibraryIds: [String] = [], hiddenPlaylistIds: Set<String> = [],
        allstarrTrackLyrics: Bool = false, customHeaders: CustomHeaders = CustomHeaders(),
        signInWatch: SignInWatch? = nil
    ) {
        self.signInWatch = signInWatch
        self.allstarrTrackLyrics = allstarrTrackLyrics
        self.customHeaders = customHeaders
        self.baseURL = baseURL
        self.authorization = authorization
        self.deviceId = deviceId
        self.userId = userId
        self.isAllstarr = isAllstarr
        self.securityPolicy = securityPolicy
        self.credentialGeneration = credentialGeneration
        self.musicLibraryIds = musicLibraryIds
        self.hiddenPlaylistIds = hiddenPlaylistIds
    }

    /// The same connection reading every music library, for downloads, which the choice doesn't cover.
    public var acrossMusicLibraries: JellyfinConnection {
        JellyfinConnection(
            baseURL: baseURL, authorization: authorization, deviceId: deviceId, userId: userId,
            isAllstarr: isAllstarr, securityPolicy: securityPolicy, credentialGeneration: credentialGeneration,
            hiddenPlaylistIds: hiddenPlaylistIds, allstarrTrackLyrics: allstarrTrackLyrics,
            customHeaders: customHeaders, signInWatch: signInWatch
        )
    }

    /// Headers shared by generated requests and audio streams: the listener's own, beneath the account's
    /// `Authorization` and Songbird's other headers, which always win.
    public var headers: [String: String] {
        var headers = ["Authorization": authorization]
        if isAllstarr {
            headers[AllstarrHeaders.titleMarkers] = AllstarrHeaders.titleMarkersNone
        }
        return customHeaders.merged(under: headers)
    }

    /// The listener's own headers for a request that carries no account header, such as a link the server signed:
    /// a protected address asks for them all the same. None for an address at another host.
    public func customHeaderFields(for url: URL) -> [String: String] {
        RedirectHeaders.isSameHost(url, baseURL) ? customHeaders.fields : [:]
    }

    /// Creates the generated client with authentication and title marker handling.
    public func makeClient(transport: any ClientTransport = URLSessionTransport.api) -> JellyfinAPI.Client {
        var middlewares: [any ClientMiddleware] = [JellyfinAuthenticationMiddleware(connection: self)]
        #if DEBUG
        middlewares.append(NetworkLogMiddleware())
        #endif
        return JellyfinAPI.Client(
            serverURL: baseURL, configuration: ServerDateTranscoder.configuration,
            transport: TransportSecurityClientTransport(policy: securityPolicy, transport: transport),
            middlewares: middlewares
        )
    }

    func url(path: [String], query: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func encode(_ value: String) throws -> String {
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw URLError(.badURL)
            }
            return encoded
        }
        let suffix = try path.map { try encode($0) }.joined(separator: "/")
        var prefix = components.percentEncodedPath
        while prefix.hasSuffix("/") { prefix.removeLast() }
        components.percentEncodedPath = prefix + "/" + suffix
        // Escape '+' as well: servers may decode query values as form data.
        components.percentEncodedQuery = try query.map { item in
            let name = try encode(item.name)
            guard let value = item.value else { return name }
            return name + "=" + (try encode(value))
        }.joined(separator: "&")
        components.fragment = nil
        guard let url = components.url else { throw URLError(.badURL) }
        try securityPolicy.validate(url)
        return url
    }
}

/// Adds account authentication and requests clean titles from allstarr.
public struct JellyfinAuthenticationMiddleware: ClientMiddleware {
    private let connection: JellyfinConnection

    /// Creates middleware for one connection snapshot.
    public init(connection: JellyfinConnection) {
        self.connection = connection
    }

    /// Applies account headers before forwarding a generated request.
    public func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        try connection.securityPolicy.validate(baseURL)
        if let path = request.path,
            let url = URL(string: path, relativeTo: baseURL)?.absoluteURL
        {
            try connection.securityPolicy.validate(url)
        }
        var request = request
        // The listener's own headers go on first, so the account's always replace one of the same name.
        for header in connection.customHeaders.entries {
            if let name = HTTPField.Name(header.name) { request.headerFields[name] = header.value }
        }
        request.headerFields[.authorization] = connection.authorization
        if connection.isAllstarr, let name = HTTPField.Name(AllstarrHeaders.titleMarkers) {
            request.headerFields[name] = AllstarrHeaders.titleMarkersNone
        }
        let answer = try await next(request, body, baseURL)
        connection.signInWatch?.note(status: answer.0.status.code)
        return answer
    }
}
