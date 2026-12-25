import Foundation
import OpenAPIRuntime
import OpenAPIURLSession
import Persistence
import SongbirdModels
import Synchronization
import Testing

@testable import Player
@testable import ServerKit

struct RequestPathSecurityTests {
    @Test(arguments: RequestSecurityScenario.allCases, AuthenticationRequest.allCases)
    func authenticationChecksEveryPublicRoute(
        scenario: RequestSecurityScenario, route: AuthenticationRequest
    ) async throws {
        let server = RequestSecuritySession(scenario: scenario) { request in
            let path = request.url?.path(percentEncoded: false) ?? ""
            let body: String
            if path.hasSuffix("Users/Public") {
                body = "[]"
            } else if path.hasSuffix("QuickConnect/Enabled") {
                body = "true"
            } else if path.hasSuffix("QuickConnect/Initiate") || path.hasSuffix("QuickConnect/Connect") {
                body = #"{"Code":"123456","Secret":"secret","Authenticated":true}"#
            } else {
                body = #"{"User":{"Id":"user","Name":"Listener"},"AccessToken":"token"}"#
            }
            return .json(body)
        }
        defer { server.close() }
        let auth = JellyfinAuthClient(
            identity: ClientIdentity(version: "1", deviceName: "Tests", deviceId: "device"),
            session: server.session, securityPolicy: server.policy
        )
        try await check(scenario, server: server) {
            switch route {
            case .publicUsers: _ = try await auth.publicUsers(at: server.address)
            case .password: _ = try await auth.signIn(at: server.address, username: "listener", password: "password")
            case .enabled: _ = try await auth.isQuickConnectEnabled(at: server.address)
            case .initiate: _ = try await auth.startQuickConnect(at: server.address)
            case .poll: _ = try await auth.isQuickConnectApproved(at: server.address, secret: "secret")
            case .finish: _ = try await auth.finishQuickConnect(at: server.address, secret: "secret")
            }
        }
    }

    @Test(arguments: RequestSecurityScenario.allCases)
    func approvingAnotherDeviceUsesTheAccountPolicy(scenario: RequestSecurityScenario) async throws {
        let server = RequestSecuritySession(scenario: scenario) { _ in .json("true") }
        defer { server.close() }
        let approval = QuickConnectApproval(connection: server.connection, session: server.session)
        try await check(scenario, server: server) { try await approval.approve("123456") }
        let asked = server.requestCount
        try await check(scenario, server: server) { _ = try await approval.isEnabled() }
        #expect(server.requestCount == (scenario.isAllowed ? asked + 1 : 0))
    }

    @Test(arguments: RequestSecurityScenario.allCases, GeneratedRequest.allCases)
    func generatedClientsUseTheGuardedSession(scenario: RequestSecurityScenario, route: GeneratedRequest) async throws {
        let server = RequestSecuritySession(scenario: scenario) { request in
            let path = request.url?.path(percentEncoded: false) ?? ""
            if path.hasSuffix("Users/Public") { return .json("[]") }
            if path.hasSuffix("mixes") { return .json(#"{"mixes":[]}"#) }
            if path.contains("providers") {
                return .init(status: 200, data: Data([1, 2, 3]), contentType: "image/png")
            }
            return .init(status: 404, data: Data(), contentType: "application/json")
        }
        defer { server.close() }
        let connection = server.connection
        let transport = URLSessionTransport(configuration: .init(session: server.session))
        let service = AllstarrService(
            connection: connection,
            capabilities: AllstarrCapabilities(
                serverVersion: "2", apiVersion: 2, features: ["mixes": true, "mixRows": true, "providerIcons": true]
            ),
            transport: transport, iconCacheDirectory: server.directory, session: server.session
        )
        try await check(scenario, server: server) {
            switch route {
            case .publicImages: _ = try await UserImage(connection: connection).publicTags(transport: transport)
            case .mixes: _ = try await service.mixes()
            case .providerIcon: _ = try await service.providerIcon(id: "provider")
            case .lyrics:
                _ = try await JellyfinLibrary(connection: connection, transport: transport)
                    .lyrics(itemId: "song", allstarrRich: true, richTransport: transport)
            }
        }
    }

    @Test(arguments: RequestSecurityScenario.allCases)
    func queuedReportsUseTheAccountPolicy(scenario: RequestSecurityScenario) async throws {
        let server = RequestSecuritySession(scenario: scenario) { _ in .json("{}") }
        defer { server.close() }
        let report = PendingReportRecord(
            accountId: UUID(), sessionId: "session", itemId: "song", kind: "started",
            position: 10, isPaused: false, method: "DirectPlay"
        )
        try await check(scenario, server: server) {
            try await URLSessionReportTransport(session: server.session).send(report, connection: server.connection)
        }
    }

    @Test(arguments: RequestSecurityScenario.allCases)
    func detectionUsesTheAccountPolicy(scenario: RequestSecurityScenario) async throws {
        let server = RequestSecuritySession(scenario: scenario) { _ in
            .init(status: 404, data: Data(), contentType: "application/json")
        }
        defer { server.close() }
        try await check(scenario, server: server) {
            _ = try await AllstarrDetector(session: server.session).capabilities(
                at: server.address, authorization: "authorization", securityPolicy: server.policy
            )
        }
    }

    @Test(arguments: RequestSecurityScenario.allCases)
    func eventBytesUseTheSamePolicy(scenario: RequestSecurityScenario) async throws {
        let server = RequestSecuritySession(scenario: scenario) { _ in
            .init(status: 200, data: Data("event: ready\ndata: {}\n\n".utf8), contentType: "text/event-stream")
        }
        defer { server.close() }
        try await check(scenario, server: server) {
            let (bytes, _) = try await server.policy.bytes(
                for: URLRequest(url: server.address), session: server.session)
            defer { bytes.task.cancel() }
            for try await _ in bytes {}
        }
    }

    @Test(arguments: RequestSecurityScenario.allCases)
    func resourceMappingChecksIconsAndCovers(scenario: RequestSecurityScenario) async throws {
        let server = RequestSecuritySession(scenario: scenario) { _ in .json("[]") }
        defer { server.close() }
        let service = AllstarrService(connection: server.connection, capabilities: nil)
        for path in ["allstarr/v1/providers/provider/icon", "allstarr/v1/mixes/mix/cover", "releases/cover.png"] {
            let url = await service.resourceURL(path)
            #expect((url != nil) == scenario.isAllowed)
        }
        #expect(await service.resourceURL("http://other.example.com/cover") == nil)
        #expect(server.requestCount == 0)
    }

    @Test func anUnownedResponseCannotHideAnInsecureFinalURL() async throws {
        let server = RequestSecuritySession(scenario: .https) { _ in
            .init(
                status: 200, data: Data("[]".utf8), contentType: "application/json",
                finalURL: URL(string: "http://unapproved.example.com/Users/Public")!)
        }
        defer { server.close() }
        await #expect(throws: TransportSecurityError.insecureHTTP(host: "unapproved.example.com")) {
            try await server.policy.data(for: URLRequest(url: server.address), session: server.session)
        }
    }

    @Test func redirectRefusalIsReportedAsAPolicyFailure() async throws {
        let url = try #require(URL(string: "https://music.example.com"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil))
        let delegate = TransportSecurityRedirectDelegate(policy: TransportSecurityPolicy())
        let target = URLRequest(url: try #require(URL(string: "http://music.example.com/stream")))
        #expect(
            await delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: target)
                == nil)
        #expect(throws: TransportSecurityError.insecureHTTP(host: "music.example.com")) {
            try delegate.validateRedirects()
        }
    }

    private func check(
        _ scenario: RequestSecurityScenario, server: RequestSecuritySession,
        operation: () async throws -> Void
    ) async throws {
        if scenario.isAllowed {
            try await operation()
            #expect(server.requestCount > 0)
        } else {
            do {
                try await operation()
                Issue.record("An unapproved request reached its transport")
            } catch {
                var underlying = error
                while let wrapped = underlying as? OpenAPIRuntime.ClientError { underlying = wrapped.underlyingError }
                #expect(underlying is TransportSecurityError)
            }
            #expect(server.requestCount == 0)
        }
    }
}

enum RequestSecurityScenario: CaseIterable, Sendable {
    case remote, approved, wrongHost, local, https
    var isAllowed: Bool { self == .approved || self == .local || self == .https }
}

enum AuthenticationRequest: CaseIterable, Sendable { case publicUsers, password, enabled, initiate, poll, finish }
enum GeneratedRequest: CaseIterable, Sendable { case publicImages, mixes, providerIcon, lyrics }

private final class RequestSecuritySession: Sendable {
    struct Reply: Sendable {
        var status: Int
        var data: Data
        var contentType: String
        var finalURL: URL? = nil
        static func json(_ text: String) -> Self {
            .init(status: 200, data: Data(text.utf8), contentType: "application/json")
        }
    }

    let address: URL
    let session: URLSession
    let policy: TransportSecurityPolicy
    let directory = FileManager.default.temporaryDirectory.appending(path: "request security \(UUID().uuidString)")
    private let requests: RequestSecurityCounter

    var requestCount: Int { requests.value.withLock { $0 } }
    var connection: JellyfinConnection {
        JellyfinConnection(
            baseURL: address, authorization: "authorization", deviceId: "device", userId: "user", isAllstarr: true,
            securityPolicy: policy)
    }

    init(scenario: RequestSecurityScenario, reply: @escaping @Sendable (URLRequest) throws -> Reply) {
        let host = UUID().uuidString.lowercased() + (scenario == .local ? ".local" : ".test")
        address = URL(string: "\(scenario == .https ? "https" : "http")://\(host)/mount")!
        policy = TransportSecurityPolicy(
            approvedInsecureHTTPHosts: scenario == .approved
                ? [host] : scenario == .wrongHost ? ["other.example.com"] : [])
        let requests = RequestSecurityCounter()
        self.requests = requests
        RequestSecurityProtocol.handlers.withLock { handlers in
            handlers[host] = { request in
                requests.value.withLock { $0 += 1 }
                return try reply(request)
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RequestSecurityProtocol.self]
        session = URLSession(configuration: configuration)
    }

    func close() {
        session.invalidateAndCancel()
        _ = RequestSecurityProtocol.handlers.withLock { $0.removeValue(forKey: address.host(percentEncoded: false)!) }
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class RequestSecurityCounter: Sendable {
    let value = Mutex(0)
}

// The handlers Mutex guards the registry; URLSession owns each protocol's request and client.
private final class RequestSecurityProtocol: URLProtocol, @unchecked Sendable {
    static let handlers = Mutex<[String: @Sendable (URLRequest) throws -> RequestSecuritySession.Reply]>([:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let url = request.url, let host = url.host(percentEncoded: false),
                let handler = Self.handlers.withLock({ $0[host] })
            else { throw URLError(.badURL) }
            let reply = try handler(request)
            guard
                let response = HTTPURLResponse(
                    url: reply.finalURL ?? url, statusCode: reply.status, httpVersion: nil,
                    headerFields: ["Content-Type": reply.contentType])
            else { throw URLError(.badServerResponse) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
