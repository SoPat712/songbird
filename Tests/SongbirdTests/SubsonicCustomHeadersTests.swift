import Foundation
import Persistence
import PlaybackEngine
import SongbirdModels
import SubsonicAPI
import Synchronization
import Testing

@testable import Player
@testable import ServerKit

#if canImport(DesignSystem)
import DesignSystem
#endif

/// The listener's own headers for a Subsonic server behind a protected address: every request to the server carries
/// them, whether the native client makes it or something else fetches an address the client signed.
struct SubsonicCustomHeadersTests {
    private static let headers = CustomHeaders([
        CustomHeader(name: "CF-Access-Client-Id", value: "id"),
        CustomHeader(name: "CF-Access-Client-Secret", value: "secret-value"),
    ])
    private static let track = PlayableTrack(id: "song-1", title: "Song", artist: "Artist", container: "flac")

    private func connection(
        to server: ProtectedSubsonicServer, headers: CustomHeaders = SubsonicCustomHeadersTests.headers
    ) -> SubsonicConnection {
        SubsonicConnection(
            baseURL: server.address, username: "listener", credentials: .password("fixture-password"),
            customHeaders: headers, transport: server.transport)
    }

    @Test func aProtectedServerIsFoundOnlyWithItsHeaders() async throws {
        let server = ProtectedSubsonicServer()
        // Turned away, and said so: the listener is pointed to the headers, not to a wrong address.
        await #expect(throws: ServerError.accessRefused) {
            try await ServerProbe(session: server.session).firstDetected([server.address])
        }
        let turnedAway = await server.requests.count

        let probe = ServerProbe(session: server.session, customHeaders: Self.headers)
        let detected = try await probe.firstDetected([server.address])
        #expect(detected.kind == .subsonic)
        // Asked in a request of its own, which has to get through as well.
        #expect(detected.supportsAPIKey)
        // The checks a saved account is looked for with.
        #expect(try await probe.probe(at: server.address).kind == .subsonic)
        let saved = SubsonicServerProbe(
            transport: server.transport, serverId: "saved-server", addresses: [server.address])
        #expect(try await saved.withCustomHeaders(Self.headers).summary(at: server.address).id == "saved-server")
        let later = await server.requests.dropFirst(turnedAway)
        #expect(later.allSatisfy { $0.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value" })
    }

    @Test func theLibrarysRequestsCarryThem() async throws {
        let server = ProtectedSubsonicServer()
        let connection = connection(to: server)
        #expect(try await connection.musicLibrary.musicLibraries().map(\.id) == ["folder-1"])
        let sent = try #require(await server.requests.first { $0.url?.lastPathComponent == "getMusicFolders.view" })
        #expect(sent.value(forHTTPHeaderField: "CF-Access-Client-Id") == "id")
        #expect(sent.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value")
        // They stay out of the address, which other things log and hand on.
        #expect(sent.url?.absoluteString.contains("secret-value") == false)
        #expect(!String(describing: MusicAccountConnection(connection, deviceId: "device")).contains("secret-value"))
    }

    @Test func aRequestsOwnHeadersAlwaysWin() async throws {
        let server = ProtectedSubsonicServer()
        let theirs = CustomHeaders(
            Self.headers.entries + [
                CustomHeader(name: "x-nd-authorization", value: "theirs"),
                CustomHeader(name: "accept", value: "theirs"),
            ])
        let connection = connection(to: server, headers: theirs)
        var request = URLRequest(url: server.address.appending(path: "rest/ping.view"))
        request.setValue("Bearer ours", forHTTPHeaderField: "X-ND-Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        _ = try await connection.transport.data(for: request)
        let sent = try #require(await server.requests.last)
        #expect(sent.value(forHTTPHeaderField: "X-ND-Authorization") == "Bearer ours")
        #expect(sent.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(sent.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value")
    }

    @Test(arguments: [StreamingQuality.original, .normal])
    func streamsAndDownloadsCarryThem(quality: StreamingQuality) async throws {
        let server = ProtectedSubsonicServer()
        let connection = connection(to: server)
        let source = try await connection.musicStreamResolver(
            settings: .init(onWiFi: quality, onCellular: quality), networkKind: { .wifi }
        ).source(for: Self.track, startOffset: 0)
        switch source {
        case .file(let url, let headers, _), .transcode(let url, let headers, _):
            #expect(url.lastPathComponent == "stream.view")
            #expect(headers == Self.headers.fields)
        }

        let download = try await DownloadEngine.request(
            track: Self.track, quality: quality == .original ? .original : .normal,
            musicConnection: MusicAccountConnection(connection, deviceId: "device"), allowsCellular: false)
        #expect(download.url?.lastPathComponent == "stream.view")
        #expect(download.value(forHTTPHeaderField: "CF-Access-Client-Id") == "id")
        #expect(download.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value")
        #expect(download.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aConnectionWithoutThemSendsWhatItAlwaysDid() async throws {
        let server = ProtectedSubsonicServer(isProtected: false)
        let connection = connection(to: server, headers: CustomHeaders())
        #expect(MusicAccountConnection(connection, deviceId: "device").headers.isEmpty)
        let source = try await connection.musicStreamResolver(networkKind: { .wifi }).source(for: Self.track)
        guard case .file(_, let headers, _) = source else {
            Issue.record("Original quality should resolve to a file stream")
            return
        }
        #expect(headers.isEmpty)
        #expect(
            await server.requests.allSatisfy { $0.value(forHTTPHeaderField: "CF-Access-Client-Secret") == nil })
    }

    @Test func coversCarryThemAtTheServerAlone() throws {
        let server = ProtectedSubsonicServer()
        let connection = connection(to: server)
        let account = MusicAccountConnection(connection, deviceId: "device")
        let cover = try #require(
            SubsonicLibrary(connection: connection).artworkURL(itemId: "song-1", tag: "cover-1", width: 320))
        let foreign = try #require(URL(string: "https://covers.example.com/rest/getCoverArt.view?id=cover-1"))
        // What the Lock Screen's cover is asked for with.
        #expect(account.customHeaderFields(for: cover) == Self.headers.fields)
        #expect(account.customHeaderFields(for: foreign).isEmpty)
        #expect(connection.customHeaderFields(for: foreign).isEmpty)
        #if canImport(DesignSystem)
        // And every other cover in the app.
        let authorization = ArtworkAuthorization(serverURL: account.baseURL, headers: account.headers)
        #expect(authorization.headers(for: cover) == Self.headers.fields)
        #expect(authorization.headers(for: foreign) == nil)
        #endif
    }

    @Test func aRedirectToAnotherHostIsNotFollowed() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ForeignRedirectProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let host = "\(UUID().uuidString.lowercased()).test"
        // The session itself goes where it is sent.
        _ = try? await session.data(from: try #require(URL(string: "https://plain-\(host)")))
        #expect(ForeignRedirectProtocol.hosts(asked: "plain-\(host)") == ["plain-\(host)", "elsewhere.plain-\(host)"])

        let connection = SubsonicConnection(
            baseURL: try #require(URL(string: "https://music-\(host)")), username: "listener",
            credentials: .password("fixture-password"), customHeaders: Self.headers,
            transport: SubsonicSessionTransport(session: session, securityPolicy: TransportSecurityPolicy()))
        await #expect(throws: (any Error).self) { try await connection.musicLibrary.musicLibraries() }
        #expect(ForeignRedirectProtocol.hosts(asked: "music-\(host)") == ["music-\(host)"])
    }
}

@MainActor
struct SubsonicAccountCustomHeadersTests {
    private static let headers = CustomHeaders([
        CustomHeader(name: "CF-Access-Client-Id", value: "id"),
        CustomHeader(name: "CF-Access-Client-Secret", value: "secret-value"),
    ])

    @Test(arguments: [false, true])
    func headersTypedAtSignInAreKeptAndSentFromThenOn(usesAPIKey: Bool) async throws {
        let fixture = try Fixture()
        let server = fixture.server
        let manager = fixture.manager()
        let detected = try await ServerProbe(session: server.session, customHeaders: Self.headers)
            .detect(at: server.address)
        let before = await server.requests.count
        let account =
            if usesAPIKey {
                try await manager.signIn(
                    server: detected, username: "listener", apiKey: "fixture-api-key", customHeaders: Self.headers)
            } else {
                try await manager.signIn(
                    server: detected, username: "listener", password: "fixture-password", customHeaders: Self.headers)
            }
        #expect(manager.customHeaders(for: account.id) == Self.headers)
        #expect(manager.currentMusicConnection?.subsonic?.customHeaders == Self.headers)
        #expect(try fixture.storedHeaders(for: account.id) == Self.headers)
        // Never in the credential beside them.
        let credential = try #require(
            try fixture.tokens.token(for: StoredSubsonicCredentials.storageID(for: account.id)))
        #expect(
            StoredSubsonicCredentials.decode(credential)
                == (usesAPIKey ? .apiKey("fixture-api-key") : .password("fixture-password")))

        // The next launch reads them back, finds the server with them and reads the library.
        let restored = fixture.manager()
        await restored.load()
        #expect(restored.currentReachability == .reachable)
        let library = try #require(restored.currentMusicConnection).musicLibrary
        #expect(try await library.musicLibraries().map(\.id) == ["folder-1"])
        let sent = await server.requests.dropFirst(before)
        #expect(!sent.isEmpty)
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value" })

        // Removing the account removes them.
        #expect(await restored.signOut(account.id))
        #expect(restored.customHeaders(for: account.id).isEmpty)
        #expect(try fixture.tokens.token(for: StoredCustomHeaders.storageID(for: account.id)) == nil)
        #expect(try fixture.database.setting(Bool.self, forKey: "customHeaders.\(account.id.uuidString)") == nil)
    }

    @Test func signingInAgainWithoutAnyKeepsTheOnesTheAccountHas() async throws {
        let fixture = try Fixture(isProtected: false)
        let manager = fixture.manager()
        let detected = try await ServerProbe(session: fixture.server.session).detect(at: fixture.server.address)
        let account = try await manager.signIn(
            server: detected, username: "listener", password: "fixture-password", customHeaders: Self.headers)
        let again = try await manager.signIn(server: detected, username: "listener", password: "fixture-password")
        #expect(again.id == account.id)
        #expect(manager.customHeaders(for: account.id) == Self.headers)
        #expect(try fixture.storedHeaders(for: account.id) == Self.headers)
        // The sign-in's own connection went without them; the account's doesn't.
        #expect(manager.currentMusicConnection?.subsonic?.customHeaders == Self.headers)
    }

    @Test func changingThemOnTheAccountPageRebuildsTheConnection() async throws {
        let fixture = try Fixture(isProtected: false)
        let manager = fixture.manager()
        let detected = try await ServerProbe(session: fixture.server.session).detect(at: fixture.server.address)
        let account = try await manager.signIn(server: detected, username: "listener", password: "fixture-password")
        let previous = try #require(manager.currentMusicConnection)
        #expect(previous.headers.isEmpty)
        #expect(try fixture.storedHeaders(for: account.id).isEmpty)

        let before = await fixture.server.requests.count
        try await manager.setCustomHeaders(Self.headers, for: account.id)
        let current = try #require(manager.currentMusicConnection)
        #expect(current.headers == Self.headers.fields)
        // Reads and prepared streams made without them are told apart from the ones made with them.
        #expect(current.credentialGeneration != previous.credentialGeneration)
        #expect(try fixture.storedHeaders(for: account.id) == Self.headers)
        // The look for the server that follows is made with them.
        let sent = await fixture.server.requests.dropFirst(before)
        #expect(!sent.isEmpty)
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value" })

        try await manager.setCustomHeaders(CustomHeaders(), for: account.id)
        #expect(manager.currentMusicConnection?.headers.isEmpty == true)
        #expect(try fixture.tokens.token(for: StoredCustomHeaders.storageID(for: account.id)) == nil)
    }

    private struct Fixture {
        let server: ProtectedSubsonicServer
        let database: AppDatabase
        let tokens = InMemoryTokenStore()

        init(isProtected: Bool = true) throws {
            server = ProtectedSubsonicServer(isProtected: isProtected)
            database = try AppDatabase.makeInMemory()
        }

        @MainActor func manager() -> AccountManager {
            let identity = ClientIdentity(version: "1", deviceName: "Tests", deviceId: "device")
            return AccountManager(
                database: database, tokens: tokens, identity: identity,
                auth: JellyfinAuthClient(identity: identity, session: server.session),
                probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session),
                subsonicTransport: server.transport
            )
        }

        func storedHeaders(for accountId: UUID) throws -> CustomHeaders {
            try StoredCustomHeaders.decode(tokens.token(for: StoredCustomHeaders.storageID(for: accountId)))
        }
    }
}

/// A Subsonic server that, while protected, has something in front of it turning away whatever comes without the
/// listener's headers.
private struct ProtectedSubsonicServer: Sendable {
    private actor Log {
        private(set) var values: [URLRequest] = []
        func record(_ request: URLRequest) { values.append(request) }
    }

    private let server: ServerTestSession
    private let log = Log()

    init(isProtected: Bool = true) {
        server = ServerTestSession { [log] request in
            await log.record(request)
            let url = try #require(request.url)
            let isAllowed =
                !isProtected || request.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value"
            let body: String? =
                switch url.lastPathComponent {
                case "ping.view": #""type":"navidrome","serverVersion":"0.54.4","openSubsonic":true"#
                case "getOpenSubsonicExtensions.view":
                    #""openSubsonicExtensions":[{"name":"apiKeyAuthentication","versions":[1]}]"#
                case "getMusicFolders.view": #""musicFolders":{"musicFolder":[{"id":"folder-1","name":"Music"}]}"#
                default: nil
                }
            let status = !isAllowed ? 403 : body == nil ? 404 : 200
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]))
            guard isAllowed, let body else { return (response, Data()) }
            return (response, Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1",\#(body)}}"#.utf8))
        }
    }

    var address: URL { server.address }
    var session: URLSession { server.session }
    var transport: SubsonicSessionTransport {
        SubsonicSessionTransport(session: server.session, securityPolicy: TransportSecurityPolicy())
    }
    var requests: [URLRequest] { get async { await log.values } }
}

/// Sends every request on to another host, which turns it away, and notes who was asked.
private final class ForeignRedirectProtocol: URLProtocol, @unchecked Sendable {
    private static let asked = Mutex<Set<String>>([])

    /// The hosts asked on account of `host`: itself, and the one it sends to.
    static func hosts(asked host: String) -> Set<String> {
        asked.withLock { $0.filter { $0.hasSuffix(host) } }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(), let client else { return }
        Self.asked.withLock { _ = $0.insert(host) }
        guard !host.hasPrefix("elsewhere."), let target = URL(string: "https://elsewhere.\(host)/"),
            let response = HTTPURLResponse(
                url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])
        else {
            client.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        var redirect = request
        redirect.url = target
        client.urlProtocol(self, wasRedirectedTo: redirect, redirectResponse: response)
        // What a redirect that isn't followed ends with.
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
