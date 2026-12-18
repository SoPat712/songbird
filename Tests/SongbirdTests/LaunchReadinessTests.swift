import Foundation
import Persistence
import ServerKit
import SongbirdModels
import Testing

@testable import Player

@MainActor
@Suite(.patientLimit)
struct LaunchReadinessTests {
    @Test func savedAccountsStayBehindTheGateUntilTheAddressIsResolved() async throws {
        let started = LaunchReadinessSignal()
        let release = LaunchReadinessSignal()
        let server = ServerTestSession { request in
            if request.url?.lastPathComponent == "Public" {
                await started.open()
                await release.wait()
                return try launchReadinessResponse(request, body: #"{"Id":"server","ServerName":"Home"}"#)
            }
            return try launchReadinessResponse(request, status: 404)
        }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(launchReadinessAccount(at: server.address))
        let manager = launchReadinessManager(database: database, server: server)
        #expect(manager.currentReachability == .unknown)
        let loading = Task { await manager.load(waitForCapabilityRefresh: false) }
        await started.wait()
        #expect(manager.isLoaded)
        #expect(manager.currentAccountId == account.id)
        #expect(manager.currentReachability == .checking)
        #expect(launchReadinessDestination(manager) == .waiting)
        await release.open()
        await loading.value
        #expect(manager.currentReachability == .reachable)
        #expect(manager.currentCapabilitiesKnown)
        #expect(launchReadinessDestination(manager) == .main)
    }

    @Test(arguments: [false, true])
    func cachedCapabilityDecisionsDoNotWaitForRevalidation(hasFeatures: Bool) async throws {
        let started = LaunchReadinessSignal()
        let release = LaunchReadinessSignal()
        let server = ServerTestSession { request in
            if request.url?.lastPathComponent == "Public" {
                return try launchReadinessResponse(request, body: #"{"Id":"server","ServerName":"Home"}"#)
            }
            await started.open()
            await release.wait()
            return try launchReadinessResponse(request, status: 404)
        }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(launchReadinessAccount(at: server.address))
        let cached =
            hasFeatures
            ? AllstarrCapabilities(
                serverVersion: "1", apiVersion: 1, features: ["mixes": true, "releases": true]
            ) : nil
        try database.setSetting(cached, forKey: "allstarrCapabilities.\(account.id.uuidString)")
        try database.setSetting(true, forKey: "allstarrCapabilitiesKnown.\(account.id.uuidString)")
        let manager = launchReadinessManager(database: database, server: server)
        await manager.load(waitForCapabilityRefresh: false)
        await started.wait()
        #expect(manager.currentCapabilitiesKnown)
        #expect(manager.currentCapabilities == cached)
        #expect(manager.launchCapabilities[account.id] == cached)
        #expect(launchReadinessDestination(manager) == .main)
        await release.open()
        await manager.refresh(account)
        #expect(manager.currentCapabilities == nil)
        #expect(manager.launchCapabilities[account.id] == cached)
    }

    @Test func failedProbeSettlesSignedInWithoutShowingOnboarding() async throws {
        let server = ServerTestSession { _ in throw URLError(.cannotConnectToHost) }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let account = try database.save(launchReadinessAccount(at: server.address))
        let manager = launchReadinessManager(database: database, server: server)
        await manager.load(waitForCapabilityRefresh: false)
        #expect(manager.currentAccountId == account.id)
        #expect(manager.currentConnection == nil)
        #expect(manager.currentReachability == .unreachable)
        #expect(launchReadinessDestination(manager) == .main)
    }

    @Test func anUnansweredProbeReleasesTheGateAtItsDeadline() async throws {
        let started = LaunchReadinessSignal()
        let release = LaunchReadinessSignal()
        let server = ServerTestSession { request in
            #expect(request.timeoutInterval == 4)
            await started.open()
            await release.wait()
            return try launchReadinessResponse(request, body: #"{"Id":"server","ServerName":"Home"}"#)
        }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        _ = try database.save(launchReadinessAccount(at: server.address))
        let manager = launchReadinessManager(database: database, server: server)
        let loading = Task { await manager.load(waitForCapabilityRefresh: false) }
        await started.wait()
        #expect(launchReadinessDestination(manager) == .waiting)
        await loading.value
        #expect(manager.currentReachability == .unreachable)
        #expect(manager.currentConnection == nil)
        #expect(launchReadinessDestination(manager) == .main)
        await release.open()
    }

    @Test func missingDownloadConnectionDoesNotPublishOffline() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "Launch Downloads \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try AppDatabase.makeInMemory()
        let manager = DownloadManager(
            directory: directory, database: { database }, transport: LaunchDownloadTransport(), observesNetwork: false
        )
        let accountID = UUID()
        #expect(manager.reachability.phase == .unknown)
        #expect(!manager.isOffline)
        await manager.activate(accountId: accountID, connection: nil)
        #expect(manager.reachability.phase == .unknown)
        #expect(!manager.isOffline)
        manager.useReachability(.unreachable, accountId: accountID)
        #expect(manager.isOffline)
        manager.useReachability(.reachable, accountId: accountID)
        #expect(!manager.isOffline)
        var settings = manager.settings
        settings.offlineMode = true
        await manager.update(settings: settings)
        #expect(manager.isOffline)
        await manager.activate(accountId: UUID(), connection: nil)
        #expect(manager.reachability.phase == .unknown)
        #expect(!manager.isOffline)
    }
}

@MainActor
private func launchReadinessDestination(_ manager: AccountManager) -> AppLaunchGate.Destination {
    AppLaunchGate.destination(
        databaseReady: true, accountsLoaded: manager.isLoaded, hasAccounts: !manager.accounts.isEmpty,
        reachability: manager.currentReachability, capabilitiesKnown: manager.currentCapabilitiesKnown
    )
}

@MainActor
private func launchReadinessManager(database: AppDatabase, server: ServerTestSession) -> AccountManager {
    let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "device")
    return AccountManager(
        database: database, tokens: InMemoryTokenStore(), identity: identity,
        auth: JellyfinAuthClient(identity: identity, session: server.session),
        probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
    )
}

private func launchReadinessAccount(at address: URL) -> Account {
    Account(serverId: "server", serverName: "Home", userId: "listener", userName: "Listener", addresses: [address])
}

private func launchReadinessResponse(
    _ request: URLRequest, status: Int = 200, body: String = ""
) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    return (response, Data(body.utf8))
}

private actor LaunchReadinessSignal {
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

private actor LaunchDownloadTransport: DownloadTransport {
    func setHandler(_ handler: @escaping @Sendable (DownloadTransportEvent) async -> Void) async {}
    func restore() async -> [DownloadTaskID] { [] }
    func start(_ request: URLRequest, id: DownloadTaskID, resumeData: Data?) async {}
    func cancel(_ id: DownloadTaskID) async -> Data? { nil }
    func setSuspended(_ suspended: Bool) async {}
}
