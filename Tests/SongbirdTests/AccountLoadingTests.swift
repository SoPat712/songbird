import Foundation
import Persistence
import ServerKit
import SongbirdModels
import Testing

@MainActor
struct AccountLoadingTests {
    @Test func emptyAccountsAreSignedOutOnlyAfterLoading() async throws {
        let database = try AppDatabase.makeInMemory()
        let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
        let manager = AccountManager(
            database: database, tokens: InMemoryTokenStore(), identity: identity,
            auth: JellyfinAuthClient(identity: identity)
        )
        #expect(!manager.isLoaded)
        await manager.load()
        #expect(manager.isLoaded)
        #expect(!manager.loadFailed)
        #expect(manager.accounts.isEmpty)
    }

    @Test func savedAccountsArePublishedBeforeServerRefreshFinishes() async throws {
        let started = AccountLoadingGate()
        let release = AccountLoadingGate()
        let requests = AccountLoadingRequests()
        let server = ServerTestSession { request in
            await requests.record()
            if request.url?.path == "/System/Info/Public" {
                await started.open()
                await release.wait()
                return try accountLoadingResponse(request, status: 200, body: #"{"Id":"server","ServerName":"Home"}"#)
            }
            return try accountLoadingResponse(request, status: 404, body: "")
        }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let saved = try database.save(
            Account(
                serverId: "server", serverName: "Home", userId: "listener", userName: "Listener",
                addresses: [server.address]
            ))
        // A stale selection must still restore the remaining saved account.
        try database.setCurrentAccountId(UUID())
        let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
        let manager = AccountManager(
            database: database, tokens: InMemoryTokenStore(), identity: identity,
            auth: JellyfinAuthClient(identity: identity, session: server.session),
            probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
        )
        let first = Task { await manager.load() }
        let second = Task { await manager.load() }
        await started.wait()
        #expect(manager.isLoaded)
        #expect(manager.currentAccount?.id == saved.id)
        #expect(manager.accounts.map(\.id) == [saved.id])
        await release.open()
        await first.value
        await second.value
        // The probe, and the session that says the server has no allstarr.
        #expect(await requests.count == 2)
        await manager.load()
        #expect(await requests.count == 2)
    }
}

private actor AccountLoadingRequests {
    private(set) var count = 0
    func record() { count += 1 }
}

private actor AccountLoadingGate {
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

private func accountLoadingResponse(_ request: URLRequest, status: Int, body: String) throws -> (HTTPURLResponse, Data)
{
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}
