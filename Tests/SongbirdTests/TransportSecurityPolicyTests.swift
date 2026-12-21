import Foundation
import HTTPTypes
import OpenAPIRuntime
import Persistence
import PlaybackEngine
import SongbirdModels
import Testing

@testable import ServerKit

struct TransportSecurityPolicyTests {
    @Test(arguments: ["music.example.com", "8.8.8.8", "[2001:4860:4860::8888]"])
    func remoteHTTPRequiresConsent(host: String) throws {
        let url = try #require(URL(string: "http://\(host):8096/jellyfin"))
        #expect(TransportSecurityPolicy.requiresInsecureHTTPApproval(url))
        #expect(throws: TransportSecurityError.insecureHTTP(host: try #require(TransportSecurityPolicy.host(for: url))))
        {
            try TransportSecurityPolicy().validate(url)
        }
    }

    @Test(arguments: [
        "10.0.0.1", "172.16.1.1", "192.168.1.20", "169.254.1.2", "127.0.0.1",
        "[fc00::1]", "[fdff::1]", "[fe80::1]", "[::1]", "nas.local", "nas",
    ])
    func localHTTPNeedsNoConsent(host: String) throws {
        let url = try #require(URL(string: "http://\(host):8096"))
        #expect(!TransportSecurityPolicy.requiresInsecureHTTPApproval(url))
        try TransportSecurityPolicy().validate(url)
    }

    @Test(arguments: ["music.example.com", "8.8.8.8", "[2001:4860:4860::8888]", "nas.local", "nas"])
    func httpsNeverNeedsConsent(host: String) throws {
        let url = try #require(URL(string: "https://\(host)/jellyfin"))
        #expect(!TransportSecurityPolicy.requiresInsecureHTTPApproval(url))
        try TransportSecurityPolicy().validate(url)
    }

    @Test func consentAppliesOnlyToTheExactHostAcrossPortsAndPaths() throws {
        let policy = TransportSecurityPolicy(approvedInsecureHTTPHosts: ["Music.Example.com."])
        try policy.validate(#require(URL(string: "http://music.example.com:8096/jellyfin")))
        try policy.validate(#require(URL(string: "http://MUSIC.EXAMPLE.COM.:8080/other")))
        for host in ["other.example.com", "sub.music.example.com", "music.example.com.evil.test", "example.com"] {
            let url = try #require(URL(string: "http://\(host)"))
            #expect(throws: TransportSecurityError.insecureHTTP(host: host)) { try policy.validate(url) }
        }
    }

    @Test func accountFlagAndApprovedHostAreBothRequired() throws {
        let approved = try #require(URL(string: "http://music.example.com"))
        let other = try #require(URL(string: "http://other.example.com"))
        var account = Account(
            serverId: "server", serverName: "Music", userId: "listener", userName: "Listener",
            addresses: [approved, other], allowsInsecureHTTP: true, insecureHTTPHosts: ["music.example.com"]
        )
        try TransportSecurityPolicy(account: account).validate(approved)
        #expect(throws: TransportSecurityError.insecureHTTP(host: "other.example.com")) {
            try TransportSecurityPolicy(account: account).validate(other)
        }
        account.allowsInsecureHTTP = false
        #expect(throws: TransportSecurityError.insecureHTTP(host: "music.example.com")) {
            try TransportSecurityPolicy(account: account).validate(approved)
        }
        account.allowsInsecureHTTP = true
        account.insecureHTTPHosts = []
        #expect(throws: TransportSecurityError.insecureHTTP(host: "music.example.com")) {
            try TransportSecurityPolicy(account: account).validate(approved)
        }
    }

    @Test func resourceAndArtworkURLsAreRefusedBeforeTheyCanBeLoaded() throws {
        let blocked = connection()
        #expect(throws: TransportSecurityError.insecureHTTP(host: "music.example.com")) {
            try blocked.url(path: ["Items", "album", "Images", "Primary"], query: [])
        }
        #expect(UserImage(connection: blocked).url(userId: "listener", tag: "tag") == nil)
        let approved = connection(policy: TransportSecurityPolicy(approvedInsecureHTTPHosts: ["music.example.com"]))
        #expect(
            try approved.url(path: ["Items", "album", "Images", "Primary"], query: []).host() == "music.example.com")
        #expect(UserImage(connection: approved).url(userId: "listener", tag: "tag") != nil)
    }

    @Test(arguments: [StreamingQuality.original, .high])
    func directAndTranscodedStreamsEnforceThePolicy(quality: StreamingQuality) async throws {
        let track = PlayableTrack(id: "song", title: "Song", artist: "Artist", container: "flac")
        let settings = StreamingQualitySettings(onWiFi: quality, onCellular: quality)
        let blocked = JellyfinStreamResolver(connection: connection(), settings: settings, networkKind: { .wifi })
        await #expect(throws: TransportSecurityError.insecureHTTP(host: "music.example.com")) {
            try await blocked.source(for: track)
        }
        let approved = JellyfinStreamResolver(
            connection: connection(policy: TransportSecurityPolicy(approvedInsecureHTTPHosts: ["music.example.com"])),
            settings: settings, networkKind: { .wifi }
        )
        let source = try await approved.source(for: track)
        switch source {
        case .file(let url, _, _), .transcode(let url, _, _):
            #expect(url.host() == "music.example.com")
        }
    }

    @Test func sharedJellyfinAndAllstarrMiddlewareBlocksBeforeForwarding() async throws {
        let recorder = SecurityRequestRecorder()
        let middleware = JellyfinAuthenticationMiddleware(connection: connection())
        let request = HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/allstarr/v1/mixes")
        await #expect(throws: TransportSecurityError.insecureHTTP(host: "music.example.com")) {
            try await middleware.intercept(request, body: nil, baseURL: connection().baseURL, operationID: "test") {
                request, _, _ in
                await recorder.record(request.headerFields[.authorization])
                return (HTTPResponse(status: .ok), nil)
            }
        }
        #expect(await recorder.count == 0)
        let approved = connection(policy: TransportSecurityPolicy(approvedInsecureHTTPHosts: ["music.example.com"]))
        _ = try await JellyfinAuthenticationMiddleware(connection: approved).intercept(
            request, body: nil, baseURL: approved.baseURL, operationID: "test"
        ) { request, _, _ in
            await recorder.record(request.headerFields[.authorization])
            return (HTTPResponse(status: .ok), nil)
        }
        #expect(await recorder.count == 1)
        #expect(await recorder.lastAuthorization == approved.authorization)
    }

    @Test func redirectsCannotDowngradeToAnUnapprovedHTTPHost() async throws {
        let source = try #require(URL(string: "https://music.example.com"))
        let redirect = try #require(HTTPURLResponse(url: source, statusCode: 307, httpVersion: nil, headerFields: nil))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: source)
        let unapproved = URLRequest(url: try #require(URL(string: "http://music.example.com/sign-in")))
        let secure = URLRequest(url: try #require(URL(string: "https://other.example.com/sign-in")))
        let other = URLRequest(url: try #require(URL(string: "http://other.example.com/sign-in")))
        let required = TransportSecurityRedirectDelegate(policy: TransportSecurityPolicy())
        #expect(
            await required.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: unapproved)
                == nil)
        #expect(
            await required.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: secure)
                == secure)
        let approved = TransportSecurityRedirectDelegate(
            policy: TransportSecurityPolicy(approvedInsecureHTTPHosts: ["music.example.com"]))
        #expect(
            await approved.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: unapproved)
                == unapproved)
        #expect(
            await approved.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: other)
                == nil)
    }

    private func connection(policy: TransportSecurityPolicy = TransportSecurityPolicy()) -> JellyfinConnection {
        JellyfinConnection(
            baseURL: URL(string: "http://music.example.com/jellyfin")!, authorization: "test-authorization",
            deviceId: "device", userId: "listener", isAllstarr: true, securityPolicy: policy
        )
    }
}

struct SecureServerProbeTests {
    @Test(arguments: [
        "nas", "nas.local", "10.0.0.1", "172.16.0.1", "192.168.1.20", "169.254.1.2", "127.0.0.1", "[fc00::1]",
        "[fe80::1]", "[::1]",
    ])
    func localBareHostsKeepHTTPFallbacks(host: String) {
        #expect(
            ServerProbe.candidates(for: host).map(\.absoluteString) == [
                "https://\(host)", "http://\(host)", "http://\(host):8096", "http://\(host):4533",
            ])
    }

    @Test(arguments: ["music.example.com", "music.example.com:8096", "8.8.8.8", "[2001:4860:4860::8888]"])
    func remoteBareHostsTryOnlyHTTPS(host: String) {
        #expect(ServerProbe.candidates(for: host).map(\.absoluteString) == ["https://\(host)"])
    }

    @Test func localDefaultPortPrecedesTheMountPath() {
        #expect(
            ServerProbe.candidates(for: "nas.local/jellyfin").map(\.absoluteString) == [
                "https://nas.local/jellyfin", "http://nas.local/jellyfin", "http://nas.local:8096/jellyfin",
                "http://nas.local:4533/jellyfin",
            ])
    }

    @Test func explicitRemoteHTTPIsAvailableOnlyWithConsentAtProbeTime() async throws {
        let recorder = SecurityRequestRecorder()
        let server = ServerTestSession { request in
            await recorder.record(request.value(forHTTPHeaderField: "Authorization"))
            let url = try #require(request.url)
            return (
                try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                Data(#"{"Id":"server","ServerName":"Music"}"#.utf8)
            )
        }
        defer { withExtendedLifetime(server) {} }
        var components = try #require(URLComponents(url: server.address, resolvingAgainstBaseURL: false))
        components.scheme = "http"
        let address = try #require(components.url)
        let host = try #require(TransportSecurityPolicy.host(for: address))
        let probe = ServerProbe(session: server.session)
        #expect(ServerProbe.candidates(for: address.absoluteString) == [address])
        await #expect(throws: TransportSecurityError.insecureHTTP(host: host)) {
            try await probe.summary(at: address)
        }
        #expect(await recorder.count == 0)
        let summary = try await probe.summary(
            at: address, securityPolicy: TransportSecurityPolicy(approvedInsecureHTTPHosts: [host]))
        #expect(summary.address == address)
        #expect(await recorder.count == 1)
    }
}

@MainActor
struct AccountHTTPConsentTests {
    @Test func authenticationConsentDoesNotAuthorizeADifferentHost() async throws {
        let recorder = SecurityRequestRecorder()
        let server = ServerTestSession { request in
            await recorder.record(request.value(forHTTPHeaderField: "Authorization"))
            let url = try #require(request.url)
            return (
                try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)),
                Data("[]".utf8)
            )
        }
        defer { withExtendedLifetime(server) {} }
        let identity = ClientIdentity(version: "1", deviceName: "Tests", deviceId: "device")
        let manager = AccountManager(
            database: try .makeInMemory(), tokens: InMemoryTokenStore(), identity: identity,
            auth: JellyfinAuthClient(identity: identity, session: server.session)
        )
        var components = try #require(URLComponents(url: server.address, resolvingAgainstBaseURL: false))
        components.scheme = "http"
        let address = try #require(components.url)
        let host = try #require(TransportSecurityPolicy.host(for: address))
        await #expect(throws: TransportSecurityError.insecureHTTP(host: host)) {
            try await manager.auth.publicUsers(at: address)
        }
        #expect(await recorder.count == 0)
        let auth = manager.authentication(at: address, allowsInsecureHTTP: true)
        #expect(try await auth.publicUsers(at: address).isEmpty)
        #expect(await recorder.count == 1)
        let other = try #require(URL(string: "http://other.example.com"))
        await #expect(throws: TransportSecurityError.insecureHTTP(host: "other.example.com")) {
            try await auth.signIn(at: other, username: "listener", password: "password")
        }
        #expect(await recorder.count == 1)
    }

    @Test func addingAndReloadingAnAccountRetainsOnlyItsApprovedHost() async throws {
        let server = ServerTestSession { request in
            let url = try #require(request.url)
            let isProbe = url.path(percentEncoded: false) == "/System/Info/Public"
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: isProbe ? 200 : 404, httpVersion: nil, headerFields: nil))
            return (response, isProbe ? Data(#"{"Id":"server","ServerName":"Music"}"#.utf8) : Data())
        }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let identity = ClientIdentity(version: "1", deviceName: "Tests", deviceId: "device")
        let tokens = InMemoryTokenStore()
        func manager() -> AccountManager {
            AccountManager(
                database: database, tokens: tokens, identity: identity,
                auth: JellyfinAuthClient(identity: identity, session: server.session),
                probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
            )
        }
        let first = manager()
        var components = try #require(URLComponents(url: server.address, resolvingAgainstBaseURL: false))
        components.scheme = "http"
        let address = try #require(components.url)
        let host = try #require(TransportSecurityPolicy.host(for: address))
        let summary = ServerSummary(id: "server", name: "Music", version: nil, address: address)
        let result = SignInResult(
            serverId: "server", userId: "listener", userName: "Listener", accessToken: "test-token")
        await #expect(throws: TransportSecurityError.insecureHTTP(host: host)) {
            try await first.addAccount(server: summary, result: result)
        }
        #expect(try database.accounts().isEmpty)
        let account = try await first.addAccount(server: summary, result: result, allowsInsecureHTTP: true)
        #expect(account.allowsInsecureHTTP)
        #expect(account.insecureHTTPHosts == [host])
        let restored = manager()
        await restored.load()
        let connection = try #require(restored.currentConnection)
        try connection.securityPolicy.validate(address)
        #expect(throws: TransportSecurityError.insecureHTTP(host: "other.example.com")) {
            try connection.securityPolicy.validate(#require(URL(string: "http://other.example.com")))
        }
    }
}

private actor SecurityRequestRecorder {
    private(set) var count = 0
    private(set) var lastAuthorization: String?

    func record(_ authorization: String?) {
        count += 1
        lastAuthorization = authorization
    }
}
