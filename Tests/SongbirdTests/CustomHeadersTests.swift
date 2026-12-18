import Foundation
import HTTPTypes
import OpenAPIRuntime
import Persistence
import PlaybackEngine
import SongbirdModels
import Testing

@testable import ServerKit

/// The listener's own headers for a server behind a protected address (Cloudflare Access service tokens and the
/// like): what may be one, where they are kept, which requests carry them and where they must never go.
struct CustomHeadersTests {
    @Test func namesAndValuesAreTrimmedAndEmptyOnesLeftOut() {
        let headers = CustomHeaders([
            CustomHeader(name: "  CF-Access-Client-Id ", value: " id.access\n"),
            CustomHeader(name: "", value: "orphan"),
            CustomHeader(name: "   ", value: "orphan"),
            CustomHeader(name: "X-Empty", value: "   "),
        ])
        #expect(headers.entries == [CustomHeader(name: "CF-Access-Client-Id", value: "id.access")])
        #expect(headers.count == 1)
        #expect(!headers.isEmpty)
        #expect(CustomHeaders().isEmpty)
        #expect(CustomHeaders().fields.isEmpty)
    }

    @Test(arguments: [
        "Authorization", "authorization", " AUTHORIZATION ", "Host", "Content-Length", "content-type",
        "X-Emby-Authorization", "x-emby-token", "X-MediaBrowser-Token",
    ])
    func reservedNamesAreNeverTaken(name: String) {
        #expect(CustomHeaders.problem(withName: name) == .reserved)
        #expect(CustomHeaders([CustomHeader(name: name, value: "value")]).isEmpty)
    }

    @Test(arguments: ["Has Space", "Colon:Name", "Naïve", "Line\nBreak", ""])
    func whatIsNotAHeaderNameIsLeftOut(name: String) {
        #expect(CustomHeaders.problem(withName: name) == .invalid)
        #expect(CustomHeaders([CustomHeader(name: name, value: "value")]).isEmpty)
    }

    @Test(arguments: ["CF-Access-Client-Id", "X-Proxy-Key", "User-Agent", "x_custom.header~1"])
    func ordinaryNamesHaveNoProblem(name: String) {
        #expect(CustomHeaders.problem(withName: name) == nil)
        #expect(CustomHeaders([CustomHeader(name: name, value: "value")]).fields == [name: "value"])
    }

    @Test func aNameIsKeptOnceWhateverItsLetterCase() {
        let headers = CustomHeaders([
            CustomHeader(name: "X-Proxy-Key", value: "first"),
            CustomHeader(name: "x-proxy-key", value: "second"),
            CustomHeader(name: "X-Other", value: "third"),
            CustomHeader(name: " X-PROXY-KEY ", value: "fourth"),
        ])
        #expect(headers.entries.map(\.name) == ["X-Proxy-Key", "X-Other"])
        #expect(headers.fields == ["X-Proxy-Key": "first", "X-Other": "third"])
    }

    @Test func aValueThatWouldStartAnotherHeaderIsLeftOut() {
        let headers = CustomHeaders([
            CustomHeader(name: "X-Proxy-Key", value: "secret\r\nAuthorization: theirs"),
            CustomHeader(name: "X-Other", value: "kept value"),
        ])
        #expect(headers.fields == ["X-Other": "kept value"])
    }

    @Test func savedHeadersAreCheckedAgainWhenRead() throws {
        let saved = Data(#"[{"name":"Authorization","value":"theirs"},{"name":" X-Proxy-Key ","value":"secret"}]"#.utf8)
        let headers = try JSONDecoder().decode(CustomHeaders.self, from: saved)
        #expect(headers.entries == [CustomHeader(name: "X-Proxy-Key", value: "secret")])
        #expect(try JSONDecoder().decode(CustomHeaders.self, from: JSONEncoder().encode(headers)) == headers)
    }

    @Test func theKeychainPayloadRoundTripsAndUnreadableOnesAreNoHeaders() throws {
        let headers = CustomHeaders([CustomHeader(name: "CF-Access-Client-Secret", value: "secret-value")])
        #expect(try StoredCustomHeaders.decode(StoredCustomHeaders.encode(headers)) == headers)
        #expect(StoredCustomHeaders.decode(nil).isEmpty)
        #expect(StoredCustomHeaders.decode("an access token").isEmpty)
        let accountId = UUID()
        // Apart from the account's own token and from its native Subsonic credentials.
        #expect(StoredCustomHeaders.storageID(for: accountId) != accountId)
        #expect(StoredCustomHeaders.storageID(for: accountId) != StoredSubsonicCredentials.storageID(for: accountId))
        #expect(StoredCustomHeaders.storageID(for: accountId) == StoredCustomHeaders.storageID(for: accountId))
    }

    @Test func descriptionsNeverShowValues() {
        let headers = CustomHeaders([CustomHeader(name: "X-Proxy-Key", value: "secret-value")])
        #expect(!String(describing: headers).contains("secret-value"))
        #expect(!String(reflecting: headers).contains("secret-value"))
        #expect(!String(describing: headers.entries[0]).contains("secret-value"))
        #expect(!String(reflecting: headers.entries[0]).contains("secret-value"))
    }
}

struct CustomHeadersConnectionTests {
    private static let accessHeaders = [
        CustomHeader(name: "CF-Access-Client-Id", value: "id"),
        CustomHeader(name: "CF-Access-Client-Secret", value: "secret-value"),
    ]

    private func connection(
        isAllstarr: Bool = false, baseURL: URL = URL(string: "https://music.example/jellyfin")!,
        headers: [CustomHeader] = CustomHeadersConnectionTests.accessHeaders
    ) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: baseURL, authorization: "test-authorization", deviceId: "device", userId: "listener",
            isAllstarr: isAllstarr, customHeaders: CustomHeaders(headers)
        )
    }

    @Test func aConnectionWithoutCustomHeadersSendsWhatItAlwaysDid() {
        #expect(connection(headers: []).headers == ["Authorization": "test-authorization"])
        #expect(
            connection(isAllstarr: true, headers: []).headers == [
                "Authorization": "test-authorization", "X-Allstarr-Title-Markers": "none",
            ])
    }

    @Test func headersCarryTheListenersOwnBeneathTheAccounts() {
        let connection = connection()
        #expect(
            connection.headers == [
                "Authorization": "test-authorization", "CF-Access-Client-Id": "id",
                "CF-Access-Client-Secret": "secret-value",
            ])
        // Downloads read every library through a copy of the connection, which must stay behind the same address.
        #expect(connection.acrossMusicLibraries.headers == connection.headers)
    }

    @Test func songbirdsOwnHeadersAlwaysWin() {
        // A reserved name never gets as far as a connection, whatever its letter case.
        #expect(
            connection(headers: [CustomHeader(name: "authorization", value: "theirs")]).headers == [
                "Authorization": "test-authorization"
            ])
        // Songbird's other headers win over a custom one spelled another way.
        let markers = connection(
            isAllstarr: true, headers: [CustomHeader(name: "x-allstarr-title-markers", value: "all")])
        #expect(markers.headers == ["Authorization": "test-authorization", "X-Allstarr-Title-Markers": "none"])
        // The merge itself keeps the account's header, should a list ever name it.
        let merged = CustomHeaders([
            CustomHeader(name: "x-own", value: "theirs"), CustomHeader(name: "X-Proxy-Key", value: "key"),
        ])
        .merged(under: ["X-Own": "ours"])
        #expect(merged == ["X-Own": "ours", "X-Proxy-Key": "key"])
    }

    @Test func aSignedLinkGetsTheListenersHeadersOnlyAtTheServersHost() throws {
        let connection = connection()
        let own = try #require(URL(string: "https://MUSIC.example:8443/allstarr/v1/playback/file?token=signed"))
        let other = try #require(URL(string: "https://cdn.example/file?token=signed"))
        #expect(
            connection.customHeaderFields(for: own) == [
                "CF-Access-Client-Id": "id", "CF-Access-Client-Secret": "secret-value",
            ])
        #expect(connection.customHeaderFields(for: other).isEmpty)
        // Never the account's own header: the link's token stands in for it.
        #expect(connection.customHeaderFields(for: own)["Authorization"] == nil)
    }

    @Test func generatedRequestsCarryThemWithTheAccountsAuthorization() async throws {
        let connection = connection(isAllstarr: true)
        let sent = CustomHeaderGeneratedRequests()
        _ = try await JellyfinAuthenticationMiddleware(connection: connection).intercept(
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/Items"), body: nil,
            baseURL: connection.baseURL, operationID: "test"
        ) { request, _, _ in
            await sent.record(request)
            return (HTTPResponse(status: .ok), nil)
        }
        let recorded = await sent.values
        let fields = try #require(recorded.first).headerFields
        let clientId = try #require(HTTPField.Name("CF-Access-Client-Id"))
        let clientSecret = try #require(HTTPField.Name("CF-Access-Client-Secret"))
        let titleMarkers = try #require(HTTPField.Name("X-Allstarr-Title-Markers"))
        #expect(fields[.authorization] == "test-authorization")
        #expect(fields[clientId] == "id")
        #expect(fields[clientSecret] == "secret-value")
        #expect(fields[titleMarkers] == "none")
    }

    @Test func streamsCarryThem() async throws {
        let track = PlayableTrack(id: "song", title: "Song", artist: "Artist", container: "flac")
        let source = try await JellyfinStreamResolver(connection: connection(), networkKind: { .wifi }).source(
            for: track)
        switch source {
        case .file(_, let headers, _), .transcode(_, let headers, _):
            #expect(headers["CF-Access-Client-Secret"] == "secret-value")
            #expect(headers["Authorization"] == "test-authorization")
        }
    }

    @Test func allstarrRoutesOutsideTheGeneratedClientCarryThem() async throws {
        let server = ServerTestSession { request in
            #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Id") == "id")
            #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "test-authorization")
            let url = try #require(request.url)
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                ))
            return (response, Data(#"{"heartAction":"addToLibrary"}"#.utf8))
        }
        defer { withExtendedLifetime(server) {} }
        let client = AllstarrJSONClient(
            connection: connection(isAllstarr: true, baseURL: server.address), session: server.session)
        let preferences: AllstarrPreferences = try await client.get("allstarr/v1/me/preferences")
        #expect(preferences.heartAction == .addToLibrary)
    }

    @Test func signInRequestsCarryTheHeadersTypedBeforeAnAccountExists() async throws {
        let requests = CustomHeaderRequests()
        let server = ServerTestSession { request in
            await requests.record(request)
            let url = try #require(request.url)
            return (
                try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                Data("[]".utf8)
            )
        }
        defer { withExtendedLifetime(server) {} }
        let identity = ClientIdentity(version: "1", deviceName: "Tests", deviceId: "device")
        let auth = JellyfinAuthClient(identity: identity, session: server.session)
            .withCustomHeaders(CustomHeaders(Self.accessHeaders))
            // The attempt's host permissions are applied afterwards and must keep the headers.
            .withTransportSecurityPolicy(TransportSecurityPolicy())
        #expect(try await auth.publicUsers(at: server.address).isEmpty)
        let recorded = await requests.values
        let sent = try #require(recorded.first)
        #expect(sent.value(forHTTPHeaderField: "CF-Access-Client-Id") == "id")
        #expect(sent.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == identity.authorizationHeader(token: nil))
    }

    @Test func aServerBehindAProtectedAddressIsFoundOnlyWithItsHeaders() async throws {
        let requests = CustomHeaderRequests()
        let server = ServerTestSession { request in
            await requests.record(request)
            let url = try #require(request.url)
            // The address in front of the server turns away whatever comes without its headers.
            let isAllowed = request.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value"
            let isProbe = url.path(percentEncoded: false) == "/System/Info/Public"
            let status = !isAllowed ? 403 : isProbe ? 200 : 404
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (response, isAllowed && isProbe ? Data(#"{"Id":"server","ServerName":"Music"}"#.utf8) : Data())
        }
        defer { withExtendedLifetime(server) {} }
        // Turned away, and said so: the listener is pointed to the headers, not to a wrong address.
        await #expect(throws: ServerError.accessRefused) {
            try await ServerProbe(session: server.session).firstDetected([server.address])
        }
        let turnedAway = await requests.values.count
        let probe = ServerProbe(session: server.session, customHeaders: CustomHeaders(Self.accessHeaders))
        let detected = try await probe.firstDetected([server.address])
        #expect(detected.summary.id == "server")
        #expect(detected.kind == .jellyfin)
        let later = await requests.values.dropFirst(turnedAway)
        #expect(later.allSatisfy { $0.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value" })
        // The allstarr check that follows the Jellyfin one is made with them too.
        #expect(later.contains { $0.url?.path(percentEncoded: false).contains("allstarr") == true })
        // The address check a saved account is looked for with carries them as well.
        #expect(try await probe.summary(at: server.address).id == "server")
    }
}

struct RedirectHeadersTests {
    private let origin = URL(string: "https://music.example/jellyfin")

    private func redirect(to address: String) throws -> URLRequest {
        var request = URLRequest(url: try #require(URL(string: address)))
        request.setValue("test-authorization", forHTTPHeaderField: "Authorization")
        request.setValue("secret-value", forHTTPHeaderField: "CF-Access-Client-Secret")
        request.setValue("bytes=100-", forHTTPHeaderField: "Range")
        return request
    }

    @Test(arguments: [
        "https://music.example/web/index.html", "https://MUSIC.Example:8443/Audio/song/stream",
        "http://music.example./jellyfin/Items",
    ])
    func aRedirectAtTheSameHostIsFollowedAsItIs(address: String) throws {
        let request = try redirect(to: address)
        #expect(RedirectHeaders.request(request, from: origin, withholding: ["CF-Access-Client-Secret"]) == request)
    }

    @Test(arguments: [
        "https://cdn.example/file.flac", "https://music.example.evil.test/jellyfin",
        "https://sub.music.example/jellyfin",
        "https://example/jellyfin",
    ])
    func aRedirectToAnotherHostLeavesTheAccountsHeadersBehind(address: String) throws {
        let request = try redirect(to: address)
        // Names are matched whatever their letter case, and `Authorization` goes without being named.
        let followed = RedirectHeaders.request(request, from: origin, withholding: ["cf-access-client-secret"])
        #expect(followed.url == request.url)
        #expect(followed.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(followed.value(forHTTPHeaderField: "CF-Access-Client-Secret") == nil)
        // What says which bytes to send is no secret and stays: a service's own file is asked for from the same place.
        #expect(followed.value(forHTTPHeaderField: "Range") == "bytes=100-")
    }

    @Test func anUnknownOriginCountsAsAnotherHost() throws {
        let request = try redirect(to: "https://music.example/jellyfin/Items")
        let followed = RedirectHeaders.request(request, from: nil, withholding: ["CF-Access-Client-Secret"])
        #expect(followed.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(followed.value(forHTTPHeaderField: "CF-Access-Client-Secret") == nil)
    }

    @Test func aRedirectWithNothingToWithholdIsUnchanged() throws {
        let request = URLRequest(url: try #require(URL(string: "https://cdn.example/file.flac")))
        #expect(RedirectHeaders.request(request, from: origin, withholding: ["CF-Access-Client-Secret"]) == request)
    }

    @Test func sameHostIgnoresLetterCasePortPathAndATrailingDot() throws {
        let server = try #require(origin)
        let sameHost = try #require(URL(string: "http://Music.Example.:8096/other"))
        let longerName = try #require(URL(string: "https://music.example.com/jellyfin"))
        let noHost = try #require(URL(string: "file:///jellyfin"))
        #expect(RedirectHeaders.isSameHost(server, sameHost))
        #expect(!RedirectHeaders.isSameHost(server, longerName))
        #expect(!RedirectHeaders.isSameHost(server, noHost))
    }

    @Test func foregroundRedirectsToAnotherHostCarryNothingTheRequestSet() async throws {
        let source = try #require(URL(string: "https://music.example/Items"))
        var original = URLRequest(url: source)
        original.setValue("test-authorization", forHTTPHeaderField: "Authorization")
        original.setValue("secret-value", forHTTPHeaderField: "CF-Access-Client-Secret")
        // A custom header may have any name, so none the request set is taken for harmless.
        original.setValue("a-secret-agent", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: original)
        let response = try #require(HTTPURLResponse(url: source, statusCode: 307, httpVersion: nil, headerFields: nil))
        let delegate = TransportSecurityRedirectDelegate(policy: TransportSecurityPolicy())

        var sameHost = original
        sameHost.url = try #require(URL(string: "https://music.example/web/Items"))
        #expect(
            await delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: sameHost)
                == sameHost)

        var otherHost = original
        otherHost.url = try #require(URL(string: "https://other.example/Items"))
        let proposed = await delegate.urlSession(
            session, task: task, willPerformHTTPRedirection: response, newRequest: otherHost)
        let followed = try #require(proposed)
        #expect(followed.url == otherHost.url)
        #expect(followed.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(followed.value(forHTTPHeaderField: "CF-Access-Client-Secret") == nil)
        #expect(followed.value(forHTTPHeaderField: "User-Agent") == nil)
    }
}

@MainActor
struct AccountCustomHeadersTests {
    private static let headers = CustomHeaders([
        CustomHeader(name: "CF-Access-Client-Id", value: "id"),
        CustomHeader(name: "CF-Access-Client-Secret", value: "secret-value"),
    ])

    @Test func headersTypedAtSignInAreKeptInTheKeychainAndSentFromThenOn() async throws {
        let fixture = try Fixture()
        defer { withExtendedLifetime(fixture.server) {} }
        let first = fixture.manager()
        let account = try await first.addAccount(
            server: fixture.summary, result: fixture.result, customHeaders: Self.headers)

        #expect(first.customHeaders(for: account.id) == Self.headers)
        #expect(first.currentConnection?.headers["CF-Access-Client-Secret"] == "secret-value")
        // Beside the token, under a key of their own, and never in the token itself.
        #expect(try fixture.tokens.token(for: account.id) == "test-token")
        #expect(
            try StoredCustomHeaders.decode(fixture.tokens.token(for: StoredCustomHeaders.storageID(for: account.id)))
                == Self.headers)

        // The next launch reads them back and asks the server with them.
        let before = await fixture.requests.values.count
        let restored = fixture.manager()
        await restored.load()
        #expect(restored.currentConnection?.customHeaders == Self.headers)
        let asked = await fixture.requests.values.dropFirst(before)
        #expect(!asked.isEmpty)
        #expect(asked.allSatisfy { $0.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "secret-value" })

        // Signing in again without typing any keeps the ones the account has.
        _ = try await restored.addAccount(server: fixture.summary, result: fixture.result)
        #expect(restored.customHeaders(for: account.id) == Self.headers)

        // Removing the account removes them.
        #expect(await restored.signOut(account.id))
        #expect(restored.customHeaders(for: account.id).isEmpty)
        #expect(try fixture.tokens.token(for: StoredCustomHeaders.storageID(for: account.id)) == nil)
        #expect(try fixture.tokens.token(for: account.id) == nil)
        #expect(try fixture.database.setting(Bool.self, forKey: "customHeaders.\(account.id.uuidString)") == nil)
    }

    @Test func changingThemOnTheAccountPageRebuildsTheConnection() async throws {
        let fixture = try Fixture()
        defer { withExtendedLifetime(fixture.server) {} }
        let manager = fixture.manager()
        let account = try await manager.addAccount(server: fixture.summary, result: fixture.result)
        #expect(manager.customHeaders(for: account.id).isEmpty)
        #expect(try fixture.tokens.token(for: StoredCustomHeaders.storageID(for: account.id)) == nil)
        let previous = try #require(manager.currentConnection)
        #expect(previous.headers == ["Authorization": previous.authorization])

        try await manager.setCustomHeaders(Self.headers, for: account.id)
        let current = try #require(manager.currentConnection)
        #expect(current.customHeaders == Self.headers)
        #expect(current.headers["CF-Access-Client-Id"] == "id")
        // Reads and prepared streams made without them are told apart from the ones made with them.
        #expect(current.credentialGeneration != previous.credentialGeneration)
        #expect(
            try StoredCustomHeaders.decode(fixture.tokens.token(for: StoredCustomHeaders.storageID(for: account.id)))
                == Self.headers)

        try await manager.setCustomHeaders(CustomHeaders(), for: account.id)
        #expect(manager.currentConnection?.customHeaders.isEmpty == true)
        #expect(try fixture.tokens.token(for: StoredCustomHeaders.storageID(for: account.id)) == nil)
        #expect(try fixture.database.setting(Bool.self, forKey: "customHeaders.\(account.id.uuidString)") == nil)
    }

    private struct Fixture {
        let server: ServerTestSession
        let requests = CustomHeaderRequests()
        let database: AppDatabase
        let tokens = InMemoryTokenStore()
        let identity = ClientIdentity(version: "1", deviceName: "Tests", deviceId: "device")
        let summary: ServerSummary
        let result = SignInResult(
            serverId: "server", userId: "listener", userName: "Listener", accessToken: "test-token")

        init() throws {
            let requests = requests
            server = ServerTestSession { request in
                await requests.record(request)
                let url = try #require(request.url)
                let isProbe = url.path(percentEncoded: false) == "/System/Info/Public"
                let response = try #require(
                    HTTPURLResponse(
                        url: url, statusCode: isProbe ? 200 : 404, httpVersion: nil, headerFields: nil
                    ))
                return (response, isProbe ? Data(#"{"Id":"server","ServerName":"Music"}"#.utf8) : Data())
            }
            database = try AppDatabase.makeInMemory()
            summary = ServerSummary(id: "server", name: "Music", version: nil, address: server.address)
        }

        @MainActor func manager() -> AccountManager {
            AccountManager(
                database: database, tokens: tokens, identity: identity,
                auth: JellyfinAuthClient(identity: identity, session: server.session),
                probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
            )
        }
    }
}

private actor CustomHeaderRequests {
    private(set) var values: [URLRequest] = []
    func record(_ request: URLRequest) { values.append(request) }
}

private actor CustomHeaderGeneratedRequests {
    private(set) var values: [HTTPRequest] = []
    func record(_ request: HTTPRequest) { values.append(request) }
}
