import Foundation
import Observation
import Persistence
import ServerKit
import SongbirdModels
import Synchronization
import Testing

struct AllstarrDetectorTests {
    @Test func notFoundConfirmsPlainJellyfin() async throws {
        let server = ServerTestSession { request in
            // The session is the only request: a server without one is plain Jellyfin.
            #expect(request.url?.path == "/allstarr/v1/session")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "test-authorization")
            return try accountRefreshResponse(request, status: 404)
        }
        defer { withExtendedLifetime(server) {} }
        let detector = AllstarrDetector(session: server.session)
        #expect(try await detector.capabilities(at: server.address, authorization: "test-authorization") == nil)
    }

    @Test(arguments: [401, 403, 500, 503])
    func otherHTTPFailuresThrow(status: Int) async {
        let server = ServerTestSession { request in
            try accountRefreshResponse(request, status: status)
        }
        defer { withExtendedLifetime(server) {} }
        let detector = AllstarrDetector(session: server.session)
        await #expect(throws: AllstarrServiceError.self) {
            try await detector.capabilities(at: server.address, authorization: "test-authorization")
        }
    }

    @Test(arguments: [URLError.Code.timedOut, .cancelled])
    func transportFailuresThrow(code: URLError.Code) async {
        let server = ServerTestSession { _ in throw URLError(code) }
        defer { withExtendedLifetime(server) {} }
        let detector = AllstarrDetector(session: server.session)
        do {
            _ = try await detector.capabilities(at: server.address, authorization: "test-authorization")
            Issue.record("Expected the transport failure to be thrown")
        } catch {
            #expect((error as? URLError)?.code == code)
        }
    }

    @Test func malformedCapabilitiesThrow() async {
        let server = ServerTestSession { request in
            try accountRefreshResponse(request, body: "{invalid-json")
        }
        defer { withExtendedLifetime(server) {} }
        let detector = AllstarrDetector(session: server.session)
        await #expect(throws: DecodingError.self) {
            try await detector.capabilities(at: server.address, authorization: "test-authorization")
        }
    }

    @Test func cancellingDetectionDoesNotConfirmPlainJellyfin() async {
        let started = AccountRefreshGate()
        let release = AccountRefreshGate()
        let server = ServerTestSession { request in
            await started.open()
            await release.wait()
            return try accountRefreshResponse(request, status: 404)
        }
        defer { withExtendedLifetime(server) {} }
        let detector = AllstarrDetector(session: server.session)
        let detection = Task {
            try await detector.capabilities(at: server.address, authorization: "test-authorization")
        }
        await started.wait()
        detection.cancel()
        await release.open()
        do {
            _ = try await detection.value
            Issue.record("Expected cancellation to be thrown")
        } catch {
            #expect(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
    }
}

@MainActor
struct AccountRefreshTests {
    @Test(arguments: [AccountRefreshReply.serverFailure, .unavailable, .timedOut, .cancelled, .malformed])
    func transientFailuresPreserveCapabilitiesAndIdentity(reply: AccountRefreshReply) async throws {
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()
        let capabilities = try #require(manager.capabilities[account.id])
        #expect(manager.currentAccount?.isAllstarr == true)

        await replies.setReply(reply)
        await manager.refresh(account)

        #expect(manager.capabilities[account.id] == capabilities)
        #expect(manager.currentAccount?.isAllstarr == true)
        #expect(try database.accounts().first?.isAllstarr == true)
        #expect(manager.connection(for: account.id)?.isAllstarr == true)
    }

    @Test func transientFailureAfterRestartPreservesSavedAllstarrIdentity() async throws {
        let replies = AccountRefreshReplies(reply: .unavailable)
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address, isAllstarr: true))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()

        #expect(manager.capabilities[account.id] == nil)
        #expect(manager.currentAccount?.isAllstarr == true)
        #expect(try database.accounts().first?.isAllstarr == true)
        #expect(manager.connection(for: account.id)?.isAllstarr == true)
    }

    @Test func confirmedNotFoundClearsCapabilitiesAndSavedIdentity() async throws {
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()
        #expect(manager.capabilities[account.id] != nil)

        await replies.setReply(.notFound)
        // The caller's original account is stale; refresh must use the latest persisted identity.
        await manager.refresh(account)

        #expect(manager.capabilities[account.id] == nil)
        #expect(manager.currentAccount?.isAllstarr == false)
        #expect(try database.accounts().first?.isAllstarr == false)
        #expect(manager.connection(for: account.id)?.isAllstarr == false)
    }

    @Test(arguments: [AccountRefreshPhase.probe, .capabilities])
    func signOutWhileRefreshIsSuspendedCannotRestoreAccount(phase: AccountRefreshPhase) async throws {
        let started = AccountRefreshGate()
        let release = AccountRefreshGate()
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { request in
            let isProbe = request.url?.path == "/System/Info/Public"
            if isProbe == (phase == .probe) {
                await started.open()
                await release.wait()
            }
            return try await replies.response(to: request)
        }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let tokens = InMemoryTokenStore()
        try tokens.setToken("test-token", for: account.id)
        let manager = accountRefreshManager(database: database, server: server, tokens: tokens)
        // Opened at the latest when the work ends: the CPU guard can stop the test process for so long that the server
        // check runs out of time, and the request this waits for never comes. The test then waited for ever.
        let loading = Task {
            await manager.load()
            await started.open()
        }
        await started.wait()

        await manager.signOut(account.id)
        await release.open()
        await loading.value

        #expect(try database.accounts().isEmpty)
        #expect(try database.currentAccountId == nil)
        #expect(try tokens.token(for: account.id) == nil)
        #expect(manager.accounts.isEmpty)
        #expect(manager.currentAccountId == nil)
        #expect(manager.activeAddress[account.id] == nil)
        #expect(manager.capabilities[account.id] == nil)
        #expect(manager.connection(for: account.id) == nil)
    }

    /// Looking again after a network change can only move to an address that answers: when none does it keeps
    /// the one in use and shows no check, while a normal check still reports the server unreachable.
    @Test func aQuietLookKeepsTheAddressInUseWhenNothingAnswers() async throws {
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()
        let address = try #require(manager.activeAddress[account.id])
        #expect(manager.currentReachability == .reachable)

        await replies.setProbeFails(true)
        // A failed quiet look says so, though the account still reads reachable: the offline page must stay.
        #expect(await manager.refresh(account, waitForCapabilityRefresh: false, quietly: true) == false)
        #expect(manager.activeAddress[account.id] == address)
        #expect(manager.currentReachability == .reachable)

        await manager.refresh(account, waitForCapabilityRefresh: false)
        #expect(manager.activeAddress[account.id] == nil)
        #expect(manager.currentReachability == .unreachable)
    }

    @Test func aQuietLookFindsTheServerAgainAfterNothingAnswered() async throws {
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()
        await replies.setProbeFails(true)
        await manager.refresh(account, waitForCapabilityRefresh: false)
        #expect(manager.connection(for: account.id) == nil)

        await replies.setProbeFails(false)
        // Waits for allstarr's capabilities too, so nothing outlives the test's server.
        #expect(await manager.refresh(account, quietly: true))
        #expect(manager.connection(for: account.id) != nil)
        #expect(manager.currentReachability == .reachable)
    }

    /// Nearly every page reads the server's features, so a check that found the same ones redrew the whole app.
    @Test func aCheckThatFindsNothingNewTellsNoOne() async throws {
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()
        #expect(await manager.refresh(account))
        let told = Mutex(false)
        withObservationTracking {
            _ = manager.musicCapabilities(for: account.id)
            _ = manager.capabilities[account.id]
            _ = manager.musicConnection(for: account.id)
            _ = manager.reachability[account.id]
            _ = manager.issues[account.id]
        } onChange: {
            told.withLock { $0 = true }
        }
        #expect(await manager.refresh(account, quietly: true))
        #expect(!told.withLock { $0 })
    }

    @Test func supersededRefreshCannotReplaceNewerDetection() async throws {
        let started = AccountRefreshGate()
        let release = AccountRefreshGate()
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()
        await replies.pauseNextDetection(started: started, until: release)
        let olderRefresh = Task {
            await manager.refresh(account)
            await started.open()
        }
        await started.wait()

        await replies.setReply(.notFound)
        await manager.refresh(account)
        await release.open()
        await olderRefresh.value

        #expect(manager.capabilities[account.id] == nil)
        #expect(manager.currentAccount?.isAllstarr == false)
        #expect(try database.accounts().first?.isAllstarr == false)
    }

    /// A second address that answers as the same server, with allstarr in front, joins the account.
    @Test func anAddressOfTheSameServerJoinsTheAccount() async throws {
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        let home = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime((server, home)) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()

        try await manager.addAddress(home.address.absoluteString, to: account.id)

        #expect(manager.currentAccount?.addresses == [server.address, home.address])
        #expect(try database.accounts().first?.addresses == [server.address, home.address])
        await #expect(throws: AccountManager.AddressError.alreadyAdded) {
            try await manager.addAddress(home.address.absoluteString + "/", to: account.id)
        }
    }

    @Test func anAddressOfAnotherServerIsRefused() async throws {
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        let other = ServerTestSession { request in
            try accountRefreshResponse(request, body: #"{"Id":"server-2","ServerName":"Elsewhere"}"#)
        }
        defer { withExtendedLifetime((server, other)) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()

        await #expect(throws: AccountManager.AddressError.differentServer) {
            try await manager.addAddress(other.address.absoluteString, to: account.id)
        }
        #expect(manager.currentAccount?.addresses == [server.address])
    }

    /// An allstarr account's new address must reach allstarr, not Jellyfin behind it.
    @Test func anAllstarrAccountRefusesAnAddressWithoutAllstarr() async throws {
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        let jellyfinOnly = ServerTestSession { request in
            if request.url?.path == "/System/Info/Public" {
                return try accountRefreshResponse(request, body: #"{"Id":"server-1","ServerName":"Home"}"#)
            }
            return try accountRefreshResponse(request, status: 404)
        }
        defer { withExtendedLifetime((server, jellyfinOnly)) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()
        #expect(manager.currentAccount?.isAllstarr == true)

        await #expect(throws: AccountManager.AddressError.noAllstarr) {
            try await manager.addAddress(jellyfinOnly.address.absoluteString, to: account.id)
        }
        #expect(manager.currentAccount?.addresses == [server.address])
    }

    @Test func removingAnAddressKeepsTheLastOne() async throws {
        let replies = AccountRefreshReplies()
        let server = ServerTestSession { try await replies.response(to: $0) }
        let home = ServerTestSession { try await replies.response(to: $0) }
        defer { withExtendedLifetime((server, home)) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountRefreshAccount(at: server.address))
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()
        try await manager.addAddress(home.address.absoluteString, to: account.id)

        try await manager.removeAddress(server.address, from: account.id)
        #expect(manager.currentAccount?.addresses == [home.address])
        try await manager.removeAddress(home.address, from: account.id)
        #expect(manager.currentAccount?.addresses == [home.address])
        #expect(try database.accounts().first?.addresses == [home.address])
    }

    @Test func removingAnInactiveAddressSupersedesItsPendingProbe() async throws {
        let started = AccountRefreshGate()
        let release = AccountRefreshGate()
        let replies = AccountRefreshReplies()
        let homeReplies = AccountRefreshReplies()
        await homeReplies.setProbeFails(true)
        let server = ServerTestSession { try await replies.response(to: $0) }
        let home = ServerTestSession { try await homeReplies.response(to: $0) }
        defer { withExtendedLifetime((server, home)) {} }
        let database = try AppDatabase.makeInMemory()
        var draft = accountRefreshAccount(at: server.address)
        draft.addresses.append(home.address)
        let account = try database.save(draft)
        let manager = accountRefreshManager(database: database, server: server)
        await manager.load()
        #expect(manager.activeAddress[account.id] == server.address)

        await replies.setProbeFails(true)
        await homeReplies.setProbeFails(false)
        await homeReplies.pauseNextProbe(started: started, until: release)
        let refresh = Task { await manager.refresh(account) }
        await started.wait()

        try await manager.removeAddress(home.address, from: account.id)
        await release.open()
        let refreshed = await refresh.value

        #expect(!refreshed)
        #expect(manager.currentAccount?.addresses == [server.address])
        #expect(try database.accounts().first?.addresses == [server.address])
        #expect(manager.activeAddress[account.id] == server.address)
        #expect(manager.currentReachability == .reachable)
    }
}

enum AccountRefreshReply: Sendable, Equatable {
    case capabilities
    case notFound
    case serverFailure
    case unavailable
    case timedOut
    case cancelled
    case malformed
}

enum AccountRefreshPhase: Sendable, Equatable {
    case probe
    case capabilities
}

private actor AccountRefreshReplies {
    private var reply: AccountRefreshReply
    private var pause: (started: AccountRefreshGate, release: AccountRefreshGate)?
    private var probePause: (started: AccountRefreshGate, release: AccountRefreshGate)?
    /// The server stops answering its address check, as when the phone is on a network that can't reach it.
    private var probeFails = false

    func setProbeFails(_ fails: Bool) {
        probeFails = fails
    }

    init(reply: AccountRefreshReply = .capabilities) {
        self.reply = reply
    }

    func setReply(_ reply: AccountRefreshReply) {
        self.reply = reply
    }

    func pauseNextDetection(started: AccountRefreshGate, until release: AccountRefreshGate) {
        pause = (started, release)
    }

    func pauseNextProbe(started: AccountRefreshGate, until release: AccountRefreshGate) {
        probePause = (started, release)
    }

    func response(to request: URLRequest) async throws -> (HTTPURLResponse, Data) {
        if request.url?.path == "/System/Info/Public" {
            if probeFails { throw URLError(.cannotConnectToHost) }
            let pause = probePause
            probePause = nil
            if let pause {
                await pause.started.open()
                await pause.release.wait()
            }
            return try accountRefreshResponse(request, body: #"{"Id":"server-1","ServerName":"Home"}"#)
        }
        #expect(request.url?.path == "/allstarr/v1/session")
        let reply = self.reply
        let pause = self.pause
        self.pause = nil
        if let pause {
            await pause.started.open()
            await pause.release.wait()
        }
        switch reply {
        case .capabilities:
            return try accountRefreshResponse(
                request,
                body: #"{"serverVersion":"1.9.0","features":{"tracks":true},"library":null,"libraryAdditions":null}"#
            )
        case .notFound:
            return try accountRefreshResponse(request, status: 404)
        case .serverFailure:
            return try accountRefreshResponse(request, status: 500)
        case .unavailable:
            return try accountRefreshResponse(request, status: 503)
        case .timedOut:
            throw URLError(.timedOut)
        case .cancelled:
            throw URLError(.cancelled)
        case .malformed:
            return try accountRefreshResponse(request, body: "{invalid-json")
        }
    }
}

private actor AccountRefreshGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private func accountRefreshResponse(
    _ request: URLRequest,
    status: Int = 200,
    body: String = ""
) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}

private func accountRefreshAccount(at address: URL, isAllstarr: Bool = false) -> Account {
    Account(
        serverId: "server-1", serverName: "Home", userId: "user-1", userName: "Listener",
        addresses: [address], isAllstarr: isAllstarr
    )
}

@MainActor
private func accountRefreshManager(
    database: AppDatabase,
    server: ServerTestSession,
    tokens: InMemoryTokenStore = InMemoryTokenStore()
) -> AccountManager {
    let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "test-device")
    return AccountManager(
        database: database, tokens: tokens, identity: identity,
        auth: JellyfinAuthClient(identity: identity, session: server.session),
        probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
    )
}
