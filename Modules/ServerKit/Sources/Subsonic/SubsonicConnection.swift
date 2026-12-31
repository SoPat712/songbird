import Foundation
import SongbirdModels
import SubsonicAPI
import Synchronization

/// Credentials used locally to sign Subsonic requests or authenticate with an advertised API key.
public enum SubsonicCredentials: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// A password hashed with a fresh salt for each request; the password is never transmitted.
    case password(String)
    /// An OpenSubsonic key, usable only when the server advertises API key authentication.
    case apiKey(String)

    /// A credential-safe description.
    public var description: String {
        switch self {
        case .password: "password(***)"
        case .apiKey: "apiKey(***)"
        }
    }

    /// A credential-safe debugger description.
    public var debugDescription: String { description }
}

/// An immutable account connection sharing its client and one capability discovery across consumers.
public struct SubsonicConnection: Sendable {
    /// The server root, including any reverse-proxy path prefix.
    public let baseURL: URL
    /// The listener's username, also used to determine playlist ownership.
    public let username: String
    /// Account-specific transport permissions.
    public let securityPolicy: TransportSecurityPolicy
    /// Selected music folders in server order; an empty array includes every folder.
    public let musicFolderIds: [String]
    /// Playlists hidden on this device.
    public let hiddenPlaylistIds: Set<String>
    /// The listener's own headers for a server behind a protected address, such as Cloudflare Access service
    /// tokens. They go with every request to the server.
    public let customHeaders: CustomHeaders

    let client: SwiftSonicClient
    let writingClient: SwiftSonicClient
    let transport: any HTTPTransport
    let configuration: ServerConfiguration
    let state: SubsonicLibraryState
    let playlistEdits: SubsonicPlaylistEdits
    private let discovery: SubsonicCapabilityDiscovery
    private let credentials: SubsonicCredentials
    private let transportIdentity: SubsonicTransportIdentity

    /// Creates a connection using the shared API session unless a test transport is supplied.
    /// Call `loadCapabilities()` during connection setup before reading the initial feature snapshot.
    public init(
        baseURL: URL, username: String, credentials: SubsonicCredentials,
        securityPolicy: TransportSecurityPolicy = TransportSecurityPolicy(),
        musicFolderIds: [String] = [], hiddenPlaylistIds: Set<String> = [],
        customHeaders: CustomHeaders = CustomHeaders(), transport: (any HTTPTransport)? = nil
    ) {
        self.baseURL = baseURL
        self.username = username
        self.credentials = credentials
        self.securityPolicy = securityPolicy
        var seen: Set<String> = []
        self.musicFolderIds = musicFolderIds.filter { !$0.isEmpty && seen.insert($0).inserted }
        self.hiddenPlaylistIds = hiddenPlaylistIds
        self.customHeaders = customHeaders
        let auth: AuthMethod
        switch credentials {
        case .password(let password):
            auth = .tokenAuth(username: username, password: password, reusesSalt: false)
        case .apiKey(let key):
            auth = .apiKey(key)
        }
        let configuration = ServerConfiguration(
            serverURL: baseURL, auth: auth, clientName: "Songbird", requestTimeout: Self.requestTimeout)
        self.configuration = configuration
        let underlying = transport ?? SubsonicSessionTransport(session: .api, securityPolicy: securityPolicy)
        let secured = SubsonicPolicyTransport(
            underlying: underlying, securityPolicy: securityPolicy, customHeaders: customHeaders)
        self.transport = secured
        if let transport {
            transportIdentity =
                type(of: transport) is AnyObject.Type
                ? .object(SubsonicTransportObject(value: transport)) : .instance(UUID())
        } else {
            transportIdentity = .shared
        }
        let client = SwiftSonicClient(
            configuration: configuration, transport: secured, retryPolicy: Self.readRetries)
        self.client = client
        // Writes and scrobbles have no idempotency key, so an ambiguous delivery must not be retried.
        writingClient = SwiftSonicClient(configuration: configuration, transport: secured, retryPolicy: .none)
        discovery = SubsonicCapabilityDiscovery(client: client)
        state = SubsonicLibraryState()
        playlistEdits = SubsonicPlaylistEdits()
    }

    /// A read gives up after two tries of this many seconds; the client's own three tries of thirty left a page
    /// loading for a minute and a half before it said anything.
    private static let requestTimeout: TimeInterval = 20
    private static let readRetries = RetryPolicy(maxAttempts: 2)

    /// The last discovered server metadata, including implementation and OpenSubsonic information.
    public var serverCapabilities: SubsonicAPI.ServerCapabilities? { discovery.current }

    /// Optional app features; extension-dependent features stay unavailable until discovery completes.
    public var capabilities: MusicServerCapabilities {
        Self.musicCapabilities(discovery.current)
    }

    /// Pings and detects OpenSubsonic extensions once, sharing concurrent discovery requests.
    @discardableResult
    public func loadCapabilities() async throws -> MusicServerCapabilities {
        try Task.checkCancellation()
        let native = try await discovery.load()
        try Task.checkCancellation()
        if case .apiKey = credentials, !Self.takesAPIKeys(native) {
            throw SubsonicLibraryError.apiKeyAuthenticationUnavailable
        }
        return Self.musicCapabilities(native)
    }

    /// Creates the library behind the app's server-neutral interfaces.
    public var musicLibrary: any MusicLibraryClient { SubsonicLibrary(connection: self) }

    /// Creates a resolver using the current network's quality preference.
    public func musicStreamResolver(
        settings: StreamingQualitySettings = StreamingQualitySettings(),
        networkKind: @escaping @Sendable () -> NetworkKind
    ) -> any MusicStreamResolving {
        SubsonicStreamResolver(connection: self, settings: settings, networkKind: networkKind)
    }

    /// Creates an ordered reporter that does not make playback wait for the server.
    public func musicPlaybackReporter() -> any MusicPlaybackReporting {
        SubsonicPlaybackReporter(connection: self)
    }

    var scope: MusicLibraryScope {
        MusicLibraryScope(
            SubsonicConnectionScope(
                baseURL: baseURL, username: username, credentials: credentials, securityPolicy: securityPolicy,
                transport: transportIdentity, musicFolderIds: musicFolderIds, hiddenPlaylistIds: hiddenPlaylistIds
            ))
    }

    var folderScopes: [String?] { musicFolderIds.isEmpty ? [nil] : musicFolderIds.map(Optional.some) }

    func client(for session: URLSession) -> SwiftSonicClient {
        guard session !== URLSession.api else { return client }
        return SwiftSonicClient(
            configuration: configuration,
            transport: SubsonicPolicyTransport(
                underlying: SubsonicSessionTransport(session: session, securityPolicy: securityPolicy),
                securityPolicy: securityPolicy, customHeaders: customHeaders
            ),
            retryPolicy: Self.readRetries
        )
    }

    /// The listener's own headers for a request made outside the native client, such as a stream or a cover: its
    /// address carries the sign-in, and a protected address asks for them all the same. None for another host.
    public func customHeaderFields(for url: URL) -> [String: String] {
        RedirectHeaders.isSameHost(url, baseURL) ? customHeaders.fields : [:]
    }

    func mediaURL(endpoint: String, parameters: [String: String]) throws -> URL {
        if case .apiKey = credentials, !Self.takesAPIKeys(serverCapabilities) {
            throw SubsonicLibraryError.apiKeyAuthenticationUnavailable
        }
        // Reuse the client's signing without exposing its password or duplicating its token algorithm.
        guard let signed = client.streamURL(id: ""),
            var components = URLComponents(url: signed, resolvingAgainstBaseURL: false)
        else {
            throw URLError(.badURL)
        }
        // deletingLastPathComponent leaves a trailing slash ("/music/rest/"); a doubled slash broke servers.
        var prefix = signed.deletingLastPathComponent().path(percentEncoded: false)
        while prefix.hasSuffix("/") { prefix.removeLast() }
        components.path = prefix + "/" + endpoint + ".view"
        components.queryItems =
            (components.queryItems ?? []).filter { $0.name != "id" }
            + parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // Some servers decode query values as form data; '+' must survive that decoding.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components.fragment = nil
        guard let url = components.url else { throw URLError(.badURL) }
        try securityPolicy.validate(url)
        return url
    }

    static func supports(_ name: String, in capabilities: SubsonicAPI.ServerCapabilities?) -> Bool {
        capabilities?.extensions[name]?.contains { $0 >= 1 } == true
    }

    /// While the server's extensions are unknown, the ping it accepted with the key says as much.
    private static func takesAPIKeys(_ capabilities: SubsonicAPI.ServerCapabilities?) -> Bool {
        supports("apiKeyAuthentication", in: capabilities) || capabilities?.extensionsAreKnown == false
    }

    /// Whether to ask for lyrics by song: also while the server's extensions are unknown, or one failed request
    /// would take lyrics out of the app until the next connection.
    static func mayHaveSongLyrics(_ capabilities: SubsonicAPI.ServerCapabilities?) -> Bool {
        supports("songLyrics", in: capabilities) || capabilities?.extensionsAreKnown == false
    }

    static func apiVersion(_ version: String, atLeast major: Int, _ minor: Int, _ patch: Int = 0) -> Bool {
        let parts = version.split(separator: ".").map { Int($0) ?? 0 }
        let value = ((parts.first ?? 0), parts.count > 1 ? parts[1] : 0, parts.count > 2 ? parts[2] : 0)
        return value >= (major, minor, patch)
    }

    private static func musicCapabilities(_ native: SubsonicAPI.ServerCapabilities?) -> MusicServerCapabilities {
        MusicServerCapabilities(
            jumpBackIn: native.map { apiVersion($0.apiVersion, atLeast: 1, 8) } ?? false,
            albumLists: native.map { apiVersion($0.apiVersion, atLeast: 1, 8) } ?? false,
            homeAlbums: native.map { apiVersion($0.apiVersion, atLeast: 1, 8) } ?? false,
            lyrics: mayHaveSongLyrics(native),
            similarTracks: native.map { apiVersion($0.apiVersion, atLeast: 1, 11) } ?? false,
            playlistEditing: true, musicFolders: true
        )
    }
}

/// Errors for unavailable features, invalid pages and playlist snapshots that can no longer be edited safely.
public enum SubsonicLibraryError: LocalizedError, Equatable, Sendable {
    /// A page offset or size is invalid.
    case invalidPage
    /// The server does not advertise API key authentication.
    case apiKeyAuthenticationUnavailable
    /// The operation has no Subsonic equivalent.
    case unsupportedOperation
    /// The listener does not own this playlist.
    case playlistNotEditable
    /// A playlist occurrence belongs to an older snapshot; reload before editing it.
    case stalePlaylistEntry
    /// A requested playlist position is outside its entries.
    case invalidPlaylistPosition
    /// A native ID was observed for multiple item kinds that the shared item API cannot distinguish.
    case ambiguousItemIdentity
    /// The playlist holds entries that couldn't be read, so its positions aren't the server's.
    case unreadablePlaylistEntries
    /// The server refused the length of the playlist's new order.
    case playlistTooLongToReorder
    /// The address did not return a Subsonic response.
    case notSubsonic
    /// None of the candidate addresses matched the requested server identity.
    case unreachable

    /// A readable explanation suitable for the app's existing error presentation.
    public var errorDescription: String? {
        switch self {
        case .invalidPage: "That page could not be loaded."
        case .apiKeyAuthenticationUnavailable: "This server does not offer API key authentication."
        case .unsupportedOperation: "This server does not offer that operation."
        case .playlistNotEditable: "Only the playlist's owner can edit it."
        case .stalePlaylistEntry: "This playlist changed. Reload it before editing its songs."
        case .invalidPlaylistPosition: "That playlist position is no longer available."
        case .ambiguousItemIdentity: "This server uses the same identity for different kinds of music items."
        case .unreadablePlaylistEntries:
            "Some of this playlist's songs couldn't be read, so its songs can't be moved or removed here."
        case .playlistTooLongToReorder: "This playlist is too long for your server to reorder."
        case .notSubsonic: "That address did not return a Subsonic response."
        case .unreachable: "Couldn't reach a Subsonic server at those addresses."
        }
    }
}

private actor SubsonicCapabilityDiscovery {
    private let client: SwiftSonicClient
    private nonisolated let snapshot = Mutex<SubsonicAPI.ServerCapabilities?>(nil)
    private var pending: Task<SubsonicAPI.ServerCapabilities, any Error>?
    private var loaded: ContinuousClock.Instant?

    /// How long an answer without the server's extensions stands before they are asked for again.
    private static let retryPause: Duration = .seconds(30)

    init(client: SwiftSonicClient) { self.client = client }

    nonisolated var current: SubsonicAPI.ServerCapabilities? { snapshot.withLock { $0 } }

    func load() async throws -> SubsonicAPI.ServerCapabilities {
        if let current, current.extensionsAreKnown || loaded.map({ $0.duration(to: .now) < Self.retryPause }) ?? false {
            return current
        }
        if let pending { return try await pending.value }
        let task = Task { [client] in try await client.loadCapabilities() }
        pending = task
        do {
            let capabilities = try await task.value
            snapshot.withLock { $0 = capabilities }
            loaded = .now
            pending = nil
            return capabilities
        } catch {
            pending = nil
            throw error
        }
    }
}

private struct SubsonicConnectionScope: Equatable, Sendable {
    let baseURL: URL
    let username: String
    let credentials: SubsonicCredentials
    let securityPolicy: TransportSecurityPolicy
    let transport: SubsonicTransportIdentity
    let musicFolderIds: [String]
    let hiddenPlaylistIds: Set<String>
}

private enum SubsonicTransportIdentity: Equatable, Sendable {
    case shared
    case object(SubsonicTransportObject)
    case instance(UUID)
}

private struct SubsonicTransportObject: Equatable, Sendable {
    let value: any HTTPTransport

    static func == (lhs: Self, rhs: Self) -> Bool {
        ObjectIdentifier(lhs.value as AnyObject) == ObjectIdentifier(rhs.value as AnyObject)
    }
}

struct SubsonicPolicyTransport: HTTPTransport {
    let underlying: any HTTPTransport
    let securityPolicy: TransportSecurityPolicy
    /// The listener's own headers for the one server this transport asks.
    var customHeaders = CustomHeaders()

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            request.url = components.url
        }
        guard let url = request.url, url.user == nil, url.password == nil else { throw URLError(.badURL) }
        try securityPolicy.validate(url)
        if !customHeaders.isEmpty {
            // Beneath the headers the request already has. They can't reach another host: a redirect that leaves
            // the server is refused.
            request.allHTTPHeaderFields = customHeaders.merged(under: request.allHTTPHeaderFields ?? [:])
        }
        let result = try await underlying.data(for: request)
        guard let finalURL = result.1.url, SubsonicRedirectDelegate.sameOrigin(url, finalURL) else {
            throw URLError(.badServerResponse)
        }
        try securityPolicy.validate(finalURL)
        if url.lastPathComponent == "getOpenSubsonicExtensions.view" {
            return (Self.mergingExtensions(result.0), result.1)
        }
        return result
    }

    private static func mergingExtensions(_ data: Data) -> Data {
        guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            var response = root["subsonic-response"] as? [String: Any],
            let extensions = response["openSubsonicExtensions"] as? [[String: Any]]
        else { return data }
        var merged: [String: Set<Int>] = [:]
        for entry in extensions {
            guard let name = entry["name"] as? String, let versions = entry["versions"] as? [Int] else { return data }
            merged[name, default: []].formUnion(versions)
        }
        // The copied client's capability dictionary requires unique names; servers sometimes repeat them.
        response["openSubsonicExtensions"] = merged.keys.sorted().map { name in
            ["name": name, "versions": (merged[name] ?? []).sorted()] as [String: Any]
        }
        root["subsonic-response"] = response
        return (try? JSONSerialization.data(withJSONObject: root)) ?? data
    }
}

struct SubsonicSessionTransport: HTTPTransport {
    let session: URLSession
    let securityPolicy: TransportSecurityPolicy

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        try securityPolicy.validate(url)
        let delegate = SubsonicRedirectDelegate(origin: url, securityPolicy: securityPolicy)
        let (data, response) = try await session.data(for: request, delegate: delegate)
        guard !delegate.wasRejected, let response = response as? HTTPURLResponse,
            let finalURL = response.url, SubsonicRedirectDelegate.sameOrigin(url, finalURL)
        else {
            throw URLError(.badServerResponse)
        }
        try securityPolicy.validate(finalURL)
        return (data, response)
    }
}

private final class SubsonicRedirectDelegate: NSObject, URLSessionTaskDelegate {
    private let origin: URL
    private let securityPolicy: TransportSecurityPolicy
    private let rejected = Mutex(false)

    init(origin: URL, securityPolicy: TransportSecurityPolicy) {
        self.origin = origin
        self.securityPolicy = securityPolicy
    }

    var wasRejected: Bool { rejected.withLock { $0 } }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host(percentEncoded: false)?.lowercased() == rhs.host(percentEncoded: false)?.lowercased()
            && port(lhs) == port(rhs) && rhs.user == nil && rhs.password == nil
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let url = request.url, Self.sameOrigin(origin, url), (try? securityPolicy.validate(url)) != nil else {
            rejected.withLock { $0 = true }
            return nil
        }
        return request
    }

    /// A Subsonic server whose certificate the listener chose to trust is let through (`ServerTrust`), also on a
    /// session without a delegate of its own.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        ServerTrust.shared.answer(challenge, completionHandler: completionHandler)
    }
}
