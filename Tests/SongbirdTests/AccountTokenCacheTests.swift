import Foundation
import Persistence
import SongbirdModels
import Synchronization
import Testing

@testable import ServerKit

@Suite(.patientLimit)
@MainActor
struct AccountTokenCacheTests {
    @Test(arguments: [nil, "saved-token"] as [String?])
    func connectionSnapshotsReadCredentialsOnceAwayFromTheMainThread(token: String?) async throws {
        let fixture = try tokenCacheFixture(token: token)
        defer { withExtendedLifetime(fixture.server) {} }
        #expect(!fixture.manager.authorization(for: fixture.account.id).contains("saved-token"))
        #expect(fixture.tokens.reads == 0)

        await fixture.manager.load()
        for _ in 0..<1_000 {
            let connection = try #require(fixture.manager.currentConnection)
            #expect(connection.authorization == fixture.manager.authorization(for: fixture.account.id))
            #expect(fixture.manager.connection(for: fixture.account.id)?.baseURL == fixture.server.address)
            // Exercised for its keychain reads only: without a saved token there is no avatar URL.
            _ = fixture.manager.userImageURL(for: fixture.account.id)
        }
        await fixture.manager.refresh(fixture.account)
        await fixture.manager.refresh(fixture.account)

        #expect(fixture.tokens.reads == 1)
        #expect(fixture.tokens.mainThreadReads == 0)
        #expect(fixture.manager.authorization(for: fixture.account.id).contains("saved-token") == (token != nil))
    }

    @Test func signingInAgainReplacesTheSnapshotAndSigningOutRemovesIt() async throws {
        let fixture = try tokenCacheFixture(token: "saved-token")
        defer { withExtendedLifetime(fixture.server) {} }
        await fixture.manager.load()
        let previous = try #require(fixture.manager.currentConnection)
        let summary = ServerSummary(id: "server", name: "Music", version: nil, address: fixture.server.address)
        let updated = try await fixture.manager.addAccount(
            server: summary,
            result: SignInResult(
                serverId: "server", userId: "listener", userName: "Listener", accessToken: "refreshed-token")
        )
        #expect(updated.id == fixture.account.id)
        let current = try #require(fixture.manager.currentConnection)
        #expect(current.authorization.contains("refreshed-token"))
        #expect(!current.authorization.contains("saved-token"))
        #expect(current.credentialGeneration != previous.credentialGeneration)
        #expect(fixture.tokens.reads == 1)

        let signedOut = await fixture.manager.signOut(fixture.account.id)
        #expect(signedOut)
        #expect(fixture.manager.currentConnection == nil)
        #expect(!fixture.manager.authorization(for: fixture.account.id).contains("refreshed-token"))
        #expect(fixture.tokens.reads == 1)
    }

    @Test func concurrentMissesShareOneReadAndTokenChangesReplaceCachedValues() async throws {
        let accountId = UUID()
        let stored = TokenCacheCountingStore(accountId: accountId, token: "first-token")
        let cached = CachedTokenStore(stored)
        try await withThrowingTaskGroup(of: String?.self) { group in
            for _ in 0..<32 {
                group.addTask { try cached.token(for: accountId) }
            }
            for try await token in group { #expect(token == "first-token") }
        }
        #expect(stored.reads == 1)
        try await Task.detached { try cached.setToken("replacement-token", for: accountId) }.value
        #expect(cached.cachedToken(for: accountId) == "replacement-token")
        let replacement = try await Task.detached { try cached.token(for: accountId) }.value
        #expect(replacement == "replacement-token")
        try await Task.detached { try cached.removeToken(for: accountId) }.value
        let removed = try await Task.detached { try cached.token(for: accountId) }.value
        #expect(removed == nil)
        #expect(cached.cachedToken(for: accountId) == nil)
        #expect(stored.reads == 1)
        #expect(stored.mainThreadReads == 0)
    }
}

@MainActor
private func tokenCacheFixture(
    token: String?
) throws -> (
    manager: AccountManager, account: Account, tokens: TokenCacheCountingStore, server: ServerTestSession
) {
    let server = ServerTestSession { request in
        let url = try #require(request.url)
        let body =
            url.path(percentEncoded: false) == "/System/Info/Public"
            ? #"{"Id":"server"}"# : #"{"serverVersion":"1","features":{"tracksFacts":true}}"#
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
            ))
        return (response, Data(body.utf8))
    }
    let database = try AppDatabase.makeInMemory()
    let account = try database.save(
        Account(
            serverId: "server", serverName: "Music", userId: "listener", userName: "Listener",
            addresses: [server.address]
        ))
    let tokens = TokenCacheCountingStore(accountId: account.id, token: token)
    let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
    let manager = AccountManager(
        database: database, tokens: tokens, identity: identity,
        auth: JellyfinAuthClient(identity: identity, session: server.session),
        probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
    )
    return (manager, account, tokens, server)
}

private final class TokenCacheCountingStore: TokenStore, Sendable {
    private struct State: Sendable {
        var tokens: [UUID: String] = [:]
        var reads = 0
        var mainThreadReads = 0
    }

    private let state: Mutex<State>

    init(accountId: UUID, token: String?) {
        var initial = State()
        initial.tokens[accountId] = token
        state = Mutex(initial)
    }

    var reads: Int { state.withLock { $0.reads } }
    var mainThreadReads: Int { state.withLock { $0.mainThreadReads } }

    func token(for accountId: UUID) throws -> String? {
        state.withLock {
            $0.reads += 1
            if Thread.isMainThread { $0.mainThreadReads += 1 }
            return $0.tokens[accountId]
        }
    }

    func setToken(_ token: String, for accountId: UUID) throws {
        state.withLock { $0.tokens[accountId] = token }
    }

    func removeToken(for accountId: UUID) throws {
        state.withLock { $0.tokens[accountId] = nil }
    }
}
