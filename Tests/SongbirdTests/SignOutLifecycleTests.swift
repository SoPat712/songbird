import Foundation
import GRDB
import Persistence
import ServerKit
import SongbirdModels
import Testing

@MainActor
struct SignOutLifecycleTests {
    @Test func signOutWaitsForSnapshotCleanupBeforeRemovingCredentialsOrReturning() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(signOutLifecycleAccount(userID: "listener"))
        try database.setCurrentAccountId(account.id)
        let tokens = InMemoryTokenStore()
        try tokens.setToken("saved-token", for: account.id)
        let manager = signOutLifecycleManager(database: database, tokens: tokens)
        await manager.load()
        let clearer = SignOutSnapshotClearer(accountID: account.id, blocks: true)
        manager.prepareForSignOut = { try await clearer.clear($0) }
        var finished = false

        let signingOut = Task {
            let result = await manager.signOut(account.id)
            finished = true
            return result
        }
        await clearer.started.wait()

        #expect(!finished)
        #expect(clearer.accountID == account.id)
        #expect(manager.pendingSignOuts == [account.id])
        #expect(try database.setting([UUID].self, forKey: "pendingSignOuts") == [account.id])
        #expect(manager.currentAccountId == account.id)
        #expect(try database.accounts().map(\.id) == [account.id])
        #expect(try tokens.token(for: account.id) == "saved-token")
        #expect(!manager.authorization(for: account.id).contains("saved-token"))

        clearer.release.open()
        #expect(await signingOut.value)
        #expect(finished)
        #expect(clearer.accountID == nil)
        #expect(manager.currentAccountId == nil)
        #expect(manager.pendingSignOuts.isEmpty)
        #expect(try database.accounts().isEmpty)
        #expect(try tokens.token(for: account.id) == nil)
    }

    @Test func failedSnapshotCleanupKeepsSignOutBlockedAndCanBeRetried() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(signOutLifecycleAccount(userID: "listener"))
        let tokens = InMemoryTokenStore()
        try tokens.setToken("saved-token", for: account.id)
        let manager = signOutLifecycleManager(database: database, tokens: tokens)
        await manager.load()
        let clearer = SignOutSnapshotClearer(accountID: account.id)
        clearer.fails = true
        manager.prepareForSignOut = { try await clearer.clear($0) }

        #expect(await manager.signOut(account.id) == false)
        #expect(clearer.accountID == account.id)
        #expect(manager.signOutFailures[account.id] != nil)
        #expect(manager.pendingSignOuts == [account.id])
        #expect(try database.accounts().map(\.id) == [account.id])
        #expect(try tokens.token(for: account.id) == "saved-token")
        #expect(!manager.authorization(for: account.id).contains("saved-token"))

        clearer.fails = false
        #expect(await manager.signOut(account.id))
        #expect(clearer.accountID == nil)
        #expect(clearer.calls == [account.id, account.id])
        #expect(manager.signOutFailures.isEmpty)
        #expect(manager.pendingSignOuts.isEmpty)
        #expect(try database.accounts().isEmpty)
        #expect(try tokens.token(for: account.id) == nil)
    }

    @Test func concurrentLoadsAwaitRestoredSignOutCleanupEvenAfterAccountsArePublished() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(signOutLifecycleAccount(userID: "listener"))
        try database.setCurrentAccountId(account.id)
        try database.setSetting([account.id], forKey: "pendingSignOuts")
        let manager = signOutLifecycleManager(database: database, tokens: InMemoryTokenStore())
        let clearer = SignOutSnapshotClearer(accountID: account.id, blocks: true)
        manager.prepareForSignOut = { try await clearer.clear($0) }
        var firstFinished = false
        var secondFinished = false
        let first = Task {
            await manager.load()
            firstFinished = true
        }
        await clearer.started.wait()
        #expect(manager.isLoaded)
        #expect(manager.currentAccountId == nil)
        #expect(!firstFinished)

        let secondStarted = SignOutLifecycleGate()
        let second = Task {
            secondStarted.open()
            await manager.load()
            secondFinished = true
        }
        await secondStarted.wait()
        #expect(!secondFinished)
        #expect(clearer.accountID == account.id)

        clearer.release.open()
        await first.value
        await second.value
        #expect(firstFinished && secondFinished)
        #expect(clearer.calls == [account.id])
        #expect(clearer.accountID == nil)
        #expect(manager.accounts.isEmpty)
        #expect(manager.pendingSignOuts.isEmpty)
    }

    @Test func accountReadinessWaitsForDatabaseAccessWithoutBlockingTheMainActor() async throws {
        let writer = try DatabaseQueue()
        let database = try AppDatabase(writer)
        let account = try database.save(signOutLifecycleAccount(userID: "listener"))
        let manager = signOutLifecycleManager(database: database, tokens: InMemoryTokenStore())
        let databaseBusy = SignOutLifecycleGate()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let holdingDatabase = Task.detached {
            try await writer.write { _ in
                Task { @MainActor in databaseBusy.open() }
                // Hold only GRDB's background queue while the main actor checks readiness.
                release.wait()
            }
        }
        await databaseBusy.wait()

        let loadingStarted = SignOutLifecycleGate()
        var finished = false
        let loading = Task {
            loadingStarted.open()
            await manager.load()
            finished = true
        }
        await loadingStarted.wait()
        #expect(!finished)
        #expect(!manager.isLoaded)
        #expect(manager.accounts.isEmpty)

        release.signal()
        try await holdingDatabase.value
        await loading.value
        #expect(finished)
        #expect(manager.isLoaded)
        #expect(manager.currentAccountId == account.id)
        #expect(manager.accounts.map(\.id) == [account.id])
    }

    @Test func accountSelectionDuringSnapshotCleanupIsPreserved() async throws {
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(signOutLifecycleAccount(userID: "first"))
        _ = try database.save(signOutLifecycleAccount(userID: "second"))
        let selected = try database.save(signOutLifecycleAccount(userID: "third"))
        try database.setCurrentAccountId(account.id)
        let manager = signOutLifecycleManager(database: database, tokens: InMemoryTokenStore())
        await manager.load()
        let clearer = SignOutSnapshotClearer(accountID: account.id, blocks: true)
        manager.prepareForSignOut = { try await clearer.clear($0) }
        let signingOut = Task { await manager.signOut(account.id) }
        await clearer.started.wait()

        await manager.switchTo(selected.id)
        await manager.switchTo(account.id)
        #expect(manager.currentAccountId == selected.id)
        clearer.release.open()
        #expect(await signingOut.value)
        #expect(manager.currentAccountId == selected.id)
        #expect(try database.currentAccountId == selected.id)
    }
}

private func signOutLifecycleAccount(userID: String) -> Account {
    Account(serverId: "server", serverName: "Home", userId: userID, userName: userID, addresses: [])
}

@MainActor
private func signOutLifecycleManager(database: AppDatabase, tokens: any TokenStore) -> AccountManager {
    let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
    return AccountManager(
        database: database, tokens: tokens, identity: identity, auth: JellyfinAuthClient(identity: identity))
}

@MainActor
private final class SignOutSnapshotClearer {
    private(set) var accountID: UUID?
    private(set) var calls: [UUID] = []
    var fails = false
    let started = SignOutLifecycleGate()
    let release = SignOutLifecycleGate()

    init(accountID: UUID, blocks: Bool = false) {
        self.accountID = accountID
        if !blocks { release.open() }
    }

    func clear(_ accountID: UUID) async throws {
        calls.append(accountID)
        started.open()
        await release.wait()
        if fails { throw SignOutSnapshotError.unavailable }
        if self.accountID == accountID { self.accountID = nil }
    }
}

private enum SignOutSnapshotError: Error {
    case unavailable
}

@MainActor
private final class SignOutLifecycleGate {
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
