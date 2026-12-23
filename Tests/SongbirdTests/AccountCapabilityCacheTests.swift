import Foundation
import SongbirdModels
import Testing

@testable import Persistence
@testable import ServerKit

@MainActor
struct AccountCapabilityCacheTests {
    @Test func reloadPublishesCapabilitiesBeforeVerifyingTheConnection() async throws {
        let replies = CapabilityCacheReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "Capability Cache \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase.makeShared(in: directory)
        let account = try database.save(capabilityCacheAccount(at: server.address))
        try database.setCurrentAccountId(account.id)
        let manager = capabilityCacheManager(database: database, server: server)
        await manager.load()
        let detected = try #require(manager.currentCapabilities)

        let started = CapabilityCacheGate()
        let release = CapabilityCacheGate()
        await replies.setReply(.httpFailure(503))
        await replies.pauseNextRequest(at: "/System/Info/Public", started: started, until: release)
        let reopened = try AppDatabase.makeShared(in: directory)
        let restored = capabilityCacheManager(database: reopened, server: server)
        let loading = Task { await restored.load() }
        await started.wait()

        #expect(restored.isLoaded)
        #expect(restored.currentAccountId == account.id)
        #expect(restored.currentCapabilities == detected)
        #expect(restored.currentCapabilities?.supports(.mixes) == true)
        #expect(restored.currentCapabilities?.supports(.releases) == true)
        #expect(restored.currentConnection == nil)

        await release.open()
        await loading.value
        #expect(restored.currentCapabilities == detected)
        #expect(restored.currentConnection?.isAllstarr == true)
        #expect(restored.currentConnection?.baseURL == server.address)
    }

    @Test func successfulDetectionReplacesSavedCapabilities() async throws {
        let replies = CapabilityCacheReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(capabilityCacheAccount(at: server.address))
        let manager = capabilityCacheManager(database: database, server: server)
        await manager.load()
        let reply = CapabilityCacheReply.session(
            version: "2.0.0", features: ["mixes": false, "releases": true, "futureFeature": true]
        )
        let updated = try reply.capabilities()

        await replies.setReply(reply)
        await manager.refresh(account)
        #expect(manager.currentCapabilities == updated)
        #expect(
            try database.setting(
                AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(account.id.uuidString)"
            ) == updated)

        await replies.setReply(.httpFailure(503))
        let restored = capabilityCacheManager(database: database, server: server)
        await restored.load()
        #expect(restored.currentCapabilities == updated)
    }

    @Test(arguments: [
        CapabilityCacheReply.httpFailure(401), .httpFailure(403), .httpFailure(500), .httpFailure(503),
        .transportFailure(.timedOut), .transportFailure(.cancelled), .malformed,
    ])
    func transientDetectionFailureKeepsSavedCapabilities(reply: CapabilityCacheReply) async throws {
        let replies = CapabilityCacheReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(capabilityCacheAccount(at: server.address))
        let manager = capabilityCacheManager(database: database, server: server)
        await manager.load()
        let detected = try #require(manager.currentCapabilities)

        await replies.setReply(reply)
        let restored = capabilityCacheManager(database: database, server: server)
        await restored.load()

        #expect(restored.currentCapabilities == detected)
        #expect(restored.currentAccount?.isAllstarr == true)
        #expect(
            try database.setting(
                AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(account.id.uuidString)"
            ) == detected)
    }

    @Test func confirmedNotFoundClearsSavedCapabilities() async throws {
        let replies = CapabilityCacheReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(capabilityCacheAccount(at: server.address))
        let manager = capabilityCacheManager(database: database, server: server)
        await manager.load()
        #expect(manager.currentCapabilities != nil)

        await replies.setReply(.notFound)
        let restored = capabilityCacheManager(database: database, server: server)
        await restored.load()

        #expect(restored.currentCapabilities == nil)
        #expect(restored.currentAccount?.isAllstarr == false)
        #expect(
            try database.setting(
                AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(account.id.uuidString)"
            ) == nil)
        await replies.setReply(.httpFailure(503))
        let reloaded = capabilityCacheManager(database: database, server: server)
        await reloaded.load()
        #expect(reloaded.currentCapabilities == nil)
    }

    @Test func reloadRestoresEveryAccountsOwnCapabilities() async throws {
        let replies = CapabilityCacheReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let first = try database.save(capabilityCacheAccount(at: server.address))
        let second = try database.save(capabilityCacheAccount(at: server.address, userId: "second"))
        try database.setCurrentAccountId(first.id)
        let manager = capabilityCacheManager(database: database, server: server)
        await manager.load()
        let firstCapabilities = try #require(manager.currentCapabilities)
        let secondReply = CapabilityCacheReply.session(version: "1.8.0", features: ["lyricsSources": true])
        let secondCapabilities = try secondReply.capabilities()
        await replies.setReply(secondReply)
        await manager.switchTo(second.id)

        await replies.setReply(.httpFailure(503))
        let restored = capabilityCacheManager(database: database, server: server)
        await restored.load()

        #expect(restored.currentAccountId == second.id)
        #expect(restored.currentCapabilities == secondCapabilities)
        #expect(restored.capabilities[first.id] == firstCapabilities)
        await restored.switchTo(first.id)
        #expect(restored.currentCapabilities == firstCapabilities)

        await restored.signOut(second.id)
        #expect(restored.currentCapabilities == firstCapabilities)
        #expect(
            try database.setting(
                AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(second.id.uuidString)"
            ) == nil)
        #expect(
            try database.setting(
                AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(first.id.uuidString)"
            ) == firstCapabilities)
    }

    @Test(arguments: ["/System/Info/Public", "/allstarr/v1/session"])
    func signOutDeletesSavedCapabilitiesAndRejectsLateRefresh(path: String) async throws {
        let replies = CapabilityCacheReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(capabilityCacheAccount(at: server.address))
        let manager = capabilityCacheManager(database: database, server: server)
        await manager.load()
        #expect(
            try database.setting(
                AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(account.id.uuidString)"
            ) != nil)
        let started = CapabilityCacheGate()
        let release = CapabilityCacheGate()
        await replies.pauseNextRequest(at: path, started: started, until: release)
        // Opened at the latest when the work ends: the CPU guard can stop the test process for so long that the server
        // check runs out of time, and the request this waits for never comes. The test then waited for ever.
        let refreshing = Task {
            await manager.refresh(account)
            await started.open()
        }
        await started.wait()

        await manager.signOut(account.id)
        #expect(
            try database.setting(
                AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(account.id.uuidString)"
            ) == nil)
        await release.open()
        await refreshing.value

        #expect(manager.capabilities[account.id] == nil)
        #expect(
            try database.setting(
                AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(account.id.uuidString)"
            ) == nil)
        let restored = capabilityCacheManager(database: database, server: server)
        await restored.load()
        #expect(restored.accounts.isEmpty)
        #expect(restored.capabilities.isEmpty)
    }
}

enum CapabilityCacheReply: Sendable {
    /// A session announcing `features`.
    case session(version: String, features: [String: Bool])
    case notFound
    case httpFailure(Int)
    case transportFailure(URLError.Code)
    case malformed
}

private actor CapabilityCacheReplies {
    private var reply = CapabilityCacheReply.session(version: "1.9.0", features: ["mixes": true, "releases": true])
    private var pause: (path: String, started: CapabilityCacheGate, release: CapabilityCacheGate)?

    func setReply(_ reply: CapabilityCacheReply) { self.reply = reply }

    func pauseNextRequest(at path: String, started: CapabilityCacheGate, until release: CapabilityCacheGate) {
        pause = (path, started, release)
    }

    func response(to request: URLRequest) async throws -> (HTTPURLResponse, Data) {
        let reply = self.reply
        if let pause, request.url?.path == pause.path {
            self.pause = nil
            await pause.started.open()
            await pause.release.wait()
        }
        if request.url?.path == "/System/Info/Public" {
            return try capabilityCacheResponse(request, body: Data(#"{"Id":"server","ServerName":"Home"}"#.utf8))
        }
        #expect(request.url?.path == "/allstarr/v1/session")
        switch reply {
        case .session:
            return try capabilityCacheResponse(request, body: reply.body())
        case .notFound:
            return try capabilityCacheResponse(request, status: 404)
        case .httpFailure(let status):
            return try capabilityCacheResponse(request, status: status)
        case .transportFailure(let code):
            throw URLError(code)
        case .malformed:
            return try capabilityCacheResponse(request, body: Data("{invalid-json".utf8))
        }
    }
}

private actor CapabilityCacheGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private func capabilityCacheResponse(
    _ request: URLRequest, status: Int = 200, body: Data = Data()
) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
    return (response, body)
}

private func capabilityCacheAccount(at address: URL, userId: String = "listener") -> Account {
    Account(serverId: "server", serverName: "Home", userId: userId, userName: userId, addresses: [address])
}

@MainActor
private func capabilityCacheManager(database: AppDatabase, server: ServerTestSession) -> AccountManager {
    let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
    return AccountManager(
        database: database, tokens: InMemoryTokenStore(), identity: identity,
        auth: JellyfinAuthClient(identity: identity, session: server.session),
        probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
    )
}

extension CapabilityCacheReply {
    func body() throws -> Data {
        guard case .session(let version, let features) = self else { return Data() }
        let session: [String: Any] = [
            "serverVersion": version, "features": features, "library": NSNull(), "libraryAdditions": NSNull(),
        ]
        return try JSONSerialization.data(withJSONObject: session)
    }

    /// What the app reads from the session.
    func capabilities() throws -> AllstarrCapabilities {
        try JSONDecoder().decode(AllstarrSession.self, from: body()).capabilities
    }
}
