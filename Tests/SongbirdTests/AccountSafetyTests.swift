import Foundation
import GRDB
import Persistence
import ServerKit
import SongbirdModels
import Synchronization
import Testing

@MainActor
struct AccountSafetyTests {
    @Test func aFasterDifferentServerCannotPublishAConnectionOrReceiveTheToken() async throws {
        let wrongResponded = AccountSafetyGate()
        let release = AccountSafetyGate()
        defer { Task { await release.open() } }
        let requests = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            requests.withLock { $0.append(request) }
            let path = request.url?.path(percentEncoded: false)
            if path == "/other/System/Info/Public" {
                await wrongResponded.open()
                return try accountSafetyResponse(request, body: #"{"Id":"different-server"}"#)
            }
            if path == "/System/Info/Public" {
                await release.wait()
                return try accountSafetyResponse(request, body: #"{"Id":"server"}"#)
            }
            #expect(path == "/allstarr/v1/session")
            return try accountSafetyResponse(request, body: accountSafetyCapabilities)
        }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let wrongAddress = server.address.appending(path: "other")
        let account = try database.save(accountSafetyAccount(addresses: [wrongAddress, server.address]))
        try database.setSetting(
            AllstarrCapabilities(serverVersion: "1", apiVersion: 1, features: ["itemDetails": true]),
            forKey: "allstarrCapabilities.\(account.id.uuidString)"
        )
        let tokens = InMemoryTokenStore()
        try tokens.setToken("saved-token", for: account.id)
        let manager = accountSafetyManager(database: database, tokens: tokens, server: server)
        let loading = Task { await manager.load() }
        await wrongResponded.wait()

        #expect(manager.currentCapabilities != nil)
        #expect(manager.currentConnection == nil)
        #expect(requests.withLock { $0.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil } })
        await release.open()
        await loading.value

        #expect(manager.currentConnection?.baseURL == server.address)
        let authenticated = requests.withLock { $0.filter { $0.value(forHTTPHeaderField: "Authorization") != nil } }
        #expect(authenticated.count == 1)
        #expect(authenticated.first?.url?.path(percentEncoded: false) == "/allstarr/v1/session")
        #expect(authenticated.first?.value(forHTTPHeaderField: "Authorization")?.contains("saved-token") == true)
    }

    @Test func aReassignedAddressClearsThePreviouslyVerifiedConnection() async throws {
        let serverId = Mutex("server")
        let authenticated = Mutex<[URLRequest]>([])
        let server = ServerTestSession { request in
            if request.url?.path(percentEncoded: false) == "/System/Info/Public" {
                return try accountSafetyResponse(request, body: "{\"Id\":\"\(serverId.withLock { $0 })\"}")
            }
            authenticated.withLock { $0.append(request) }
            return try accountSafetyResponse(request, body: accountSafetyCapabilities)
        }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(accountSafetyAccount(addresses: [server.address]))
        let tokens = InMemoryTokenStore()
        try tokens.setToken("saved-token", for: account.id)
        let manager = accountSafetyManager(database: database, tokens: tokens, server: server)
        await manager.load()
        #expect(manager.currentConnection != nil)
        let count = authenticated.withLock { $0.count }

        serverId.withLock { $0 = "different-server" }
        await manager.refresh(account)
        await manager.loadUserImage(for: account.id)

        #expect(manager.activeAddress[account.id] == nil)
        #expect(manager.currentConnection == nil)
        #expect(authenticated.withLock { $0.count } == count)
    }

    @Test(arguments: [false, true])
    func failedCredentialStorageDoesNotInsertOrUpdateAnAccount(existing: Bool) async throws {
        let server = accountSafetyServer()
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let tokens = AccountSafetyTokens()
        if existing {
            let saved = try database.save(accountSafetyAccount(addresses: [server.address]))
            try tokens.setToken("original-token", for: saved.id)
            try database.setCurrentAccountId(saved.id)
        }
        let manager = accountSafetyManager(database: database, tokens: tokens, server: server)
        await manager.load()
        let original = try database.accounts()
        let selected = try database.currentAccountId
        tokens.failWrites(true)
        var address = try #require(URLComponents(url: server.address, resolvingAgainstBaseURL: false))
        address.scheme = "http"

        await #expect(throws: AccountSafetyTokenError.write) {
            try await manager.addAccount(
                server: ServerSummary(id: "server", name: "Changed", version: nil, address: #require(address.url)),
                result: SignInResult(
                    serverId: "server", userId: "listener", userName: "Changed", accessToken: "replacement"),
                allowsInsecureHTTP: true
            )
        }

        #expect(try database.accounts() == original)
        #expect(try database.currentAccountId == selected)
        #expect(manager.accounts == original)
        if let saved = original.first {
            #expect(try tokens.token(for: saved.id) == "original-token")
        }
    }

    @Test(arguments: [false, true])
    func failedAccountSaveRestoresThePreviousCredentials(existing: Bool) async throws {
        let writer = try DatabaseQueue()
        let database = try AppDatabase(writer)
        let server = accountSafetyServer()
        defer { withExtendedLifetime(server) {} }
        let tokens = AccountSafetyTokens()
        let original: Account? =
            if existing {
                try database.save(accountSafetyAccount(addresses: [server.address]))
            } else { nil }
        if let original { try tokens.setToken("original-token", for: original.id) }
        let storedBefore = try database.accounts()
        try await writer.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER reject_account_insert BEFORE INSERT ON account
                    BEGIN SELECT RAISE(ABORT, 'account save unavailable'); END;
                    CREATE TRIGGER reject_account_update BEFORE UPDATE ON account
                    BEGIN SELECT RAISE(ABORT, 'account save unavailable'); END;
                    """)
        }
        let manager = accountSafetyManager(database: database, tokens: tokens, server: server)
        await #expect(throws: DatabaseError.self) {
            try await manager.addAccount(
                server: ServerSummary(id: "server", name: "Music", version: nil, address: server.address),
                result: SignInResult(
                    serverId: "server", userId: "listener", userName: "Changed", accessToken: "replacement")
            )
        }
        // Compare stored rows: the database keeps createdAt at lower precision than the in-memory copy.
        #expect(try database.accounts() == storedBefore)
        #expect(tokens.values == (original.map { [$0.id: "original-token"] } ?? [:]))
    }

    @Test(arguments: [false, true])
    func reauthenticationChangesTheNonsecretFactsIdentity(evenWithTheSameToken: Bool) async throws {
        let server = accountSafetyServer()
        defer { withExtendedLifetime(server) {} }
        let manager = accountSafetyManager(database: try .makeInMemory(), tokens: InMemoryTokenStore(), server: server)
        let summary = ServerSummary(id: "server", name: "Music", version: nil, address: server.address)
        let account = try await manager.addAccount(
            server: summary,
            result: SignInResult(
                serverId: "server", userId: "listener", userName: "Listener", accessToken: "first-token")
        )
        let connection = try #require(manager.currentConnection)
        let original = ItemFactsConnectionID(
            accountId: account.id, connection: connection, capabilities: manager.currentCapabilities)
        let store = ItemFactsStore()
        store.use(accountId: account.id, connection: connection, capabilities: manager.currentCapabilities)
        let generation = store.generation

        let replacement = try await manager.addAccount(
            server: summary,
            result: SignInResult(
                serverId: "server", userId: "listener", userName: "Listener",
                accessToken: evenWithTheSameToken ? "first-token" : "replacement-token"
            )
        )
        let updated = ItemFactsConnectionID(
            accountId: replacement.id, connection: manager.currentConnection, capabilities: manager.currentCapabilities
        )
        #expect(replacement.id == account.id)
        #expect(original != updated)
        #expect(original.credentialGeneration != updated.credentialGeneration)
        #expect(!String(reflecting: updated).contains("first-token"))
        #expect(!String(reflecting: updated).contains("replacement-token"))
        store.use(
            accountId: account.id, connection: manager.currentConnection, capabilities: manager.currentCapabilities)
        #expect(store.generation != generation)
    }

    @Test(arguments: [false, true])
    func incompleteSignOutStaysBlockedAcrossRestartAndCanBeRetried(tokenRemovalFails: Bool) async throws {
        let writer = try DatabaseQueue()
        let database = try AppDatabase(writer)
        let server = accountSafetyServer()
        defer { withExtendedLifetime(server) {} }
        let account = try database.save(accountSafetyAccount(addresses: [server.address]))
        let tokens = AccountSafetyTokens()
        try tokens.setToken("saved-token", for: account.id)
        let manager = accountSafetyManager(database: database, tokens: tokens, server: server)
        await manager.load()
        tokens.failRemovals(tokenRemovalFails)
        if !tokenRemovalFails {
            try await writer.write { db in
                try db.execute(
                    sql: """
                        CREATE TRIGGER reject_account_delete BEFORE DELETE ON account
                        BEGIN SELECT RAISE(ABORT, 'account cleanup unavailable'); END;
                        """)
            }
        }

        #expect(await manager.signOut(account.id) == false)
        #expect(manager.signOutFailures[account.id] != nil)
        #expect(manager.pendingSignOuts == [account.id])
        #expect(manager.connection(for: account.id) == nil)
        #expect(!manager.authorization(for: account.id).contains("saved-token"))
        #expect(try database.accounts().map(\.id) == [account.id])
        #expect(try tokens.token(for: account.id) == (tokenRemovalFails ? "saved-token" : nil))

        let restored = accountSafetyManager(database: database, tokens: tokens, server: server)
        await restored.load()
        #expect(restored.currentAccountId == nil)
        #expect(restored.pendingSignOuts == [account.id])
        #expect(restored.signOutFailures[account.id] != nil)
        await restored.switchTo(account.id)
        #expect(restored.currentAccountId == nil)

        tokens.failRemovals(false)
        if !tokenRemovalFails {
            try await writer.write { db in try db.execute(sql: "DROP TRIGGER reject_account_delete") }
        }
        #expect(await restored.signOut(account.id))
        #expect(restored.pendingSignOuts.isEmpty)
        #expect(restored.signOutFailures.isEmpty)
        #expect(restored.accounts.isEmpty)
        #expect(try database.accounts().isEmpty)
        #expect(try database.currentAccountId == nil)
        #expect(try tokens.token(for: account.id) == nil)
        let reopened = accountSafetyManager(database: database, tokens: tokens, server: server)
        await reopened.load()
        #expect(reopened.accounts.isEmpty)
        #expect(reopened.pendingSignOuts.isEmpty)
    }
}

private let accountSafetyCapabilities =
    #"{"serverVersion":"1","features":{"tracksFacts":true},"library":null,"libraryAdditions":null}"#

private func accountSafetyAccount(addresses: [URL]) -> Account {
    Account(serverId: "server", serverName: "Music", userId: "listener", userName: "Listener", addresses: addresses)
}

private func accountSafetyServer() -> ServerTestSession {
    ServerTestSession { request in
        try accountSafetyResponse(
            request,
            body: request.url?.path(percentEncoded: false) == "/System/Info/Public"
                ? #"{"Id":"server"}"# : accountSafetyCapabilities
        )
    }
}

private func accountSafetyResponse(_ request: URLRequest, body: String) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}

@MainActor
private func accountSafetyManager(
    database: AppDatabase, tokens: any TokenStore, server: ServerTestSession
) -> AccountManager {
    let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
    return AccountManager(
        database: database, tokens: tokens, identity: identity,
        auth: JellyfinAuthClient(identity: identity, session: server.session),
        probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
    )
}

private enum AccountSafetyTokenError: Error, Equatable {
    case write, remove
}

private final class AccountSafetyTokens: TokenStore, Sendable {
    private struct State {
        var tokens: [UUID: String] = [:]
        var failWrites = false
        var failRemovals = false
    }

    private let state = Mutex(State())
    var values: [UUID: String] { state.withLock { $0.tokens } }

    func failWrites(_ value: Bool) { state.withLock { $0.failWrites = value } }
    func failRemovals(_ value: Bool) { state.withLock { $0.failRemovals = value } }
    func token(for accountId: UUID) throws -> String? { state.withLock { $0.tokens[accountId] } }

    func setToken(_ token: String, for accountId: UUID) throws {
        try state.withLock {
            if $0.failWrites { throw AccountSafetyTokenError.write }
            $0.tokens[accountId] = token
        }
    }

    func removeToken(for accountId: UUID) throws {
        try state.withLock {
            if $0.failRemovals { throw AccountSafetyTokenError.remove }
            $0.tokens[accountId] = nil
        }
    }
}

private actor AccountSafetyGate {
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
