import Foundation
import Persistence
import ServerKit
import SongbirdModels
import Testing

struct ResponseCacheTests {
    @Test func codableRoundTripRestoresFromDiskUnderAFolderWithSpaces() async throws {
        let directory = responseCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountID = UUID()
        let expected = responseCacheValue(revision: 1)
        let first = ResponseCache(directory: directory)
        #expect(await first.load(ResponseCacheSnapshot.self, accountID: accountID, key: "home") == nil)

        try await first.save(expected, accountID: accountID, key: "home")
        #expect(await first.load(ResponseCacheSnapshot.self, accountID: accountID, key: "home") == expected)
        let reopened = ResponseCache(directory: directory)
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: accountID, key: "home") == expected)
        #expect(directory.path(percentEncoded: false).contains("Response Cache "))
        #expect(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @Test func accountsAndRequestParametersHaveSeparateSnapshots() async throws {
        let directory = responseCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstID = UUID()
        let secondID = UUID()
        let entries = [
            (firstID, "home", responseCacheValue(revision: 1)),
            (secondID, "home", responseCacheValue(revision: 2)),
            (firstID, "albums?sort=DateCreated&order=Descending&page=0", responseCacheValue(revision: 3)),
            (firstID, "albums?sort=DateCreated&order=Descending&page=1", responseCacheValue(revision: 4)),
            (firstID, "albums?sort=SortName&order=Ascending&page=0", responseCacheValue(revision: 5)),
        ]
        let cache = ResponseCache(directory: directory)
        for (accountID, key, value) in entries {
            try await cache.save(value, accountID: accountID, key: key)
        }

        let reopened = ResponseCache(directory: directory)
        for (accountID, key, value) in entries {
            #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: accountID, key: key) == value)
        }
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: UUID(), key: "home") == nil)
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: secondID, key: entries[2].1) == nil)
    }

    @Test func clearRejectsLateWritesAndPreservesOtherAccounts() async throws {
        let directory = responseCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let removedID = UUID()
        let remainingID = UUID()
        let newID = UUID()
        let cache = ResponseCache(directory: directory)
        let kept = responseCacheValue(revision: 2)
        let added = responseCacheValue(revision: 3)
        try await cache.save(responseCacheValue(revision: 1), accountID: removedID, key: "home")
        try await cache.save(kept, accountID: remainingID, key: "home")

        let release = ResponseCacheGate()
        let lateWrite = Task {
            await release.wait()
            try await cache.save(responseCacheValue(revision: 99), accountID: removedID, key: "home")
        }
        try await cache.clear(accountID: removedID)
        await release.open()
        try await lateWrite.value
        try await cache.save(added, accountID: newID, key: "home")

        #expect(await cache.load(ResponseCacheSnapshot.self, accountID: removedID, key: "home") == nil)
        #expect(await cache.load(ResponseCacheSnapshot.self, accountID: remainingID, key: "home") == kept)
        #expect(await cache.load(ResponseCacheSnapshot.self, accountID: newID, key: "home") == added)
        let reopened = ResponseCache(directory: directory)
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: removedID, key: "home") == nil)
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: remainingID, key: "home") == kept)
        #expect(
            !FileManager.default.fileExists(
                atPath: responseCacheAccountFolder(directory, removedID).path(percentEncoded: false)))
    }

    @Test func retainingAccountsRemovesOldSnapshotsAndPermitsCurrentAccounts() async throws {
        let directory = responseCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let removedID = UUID()
        let remainingID = UUID()
        let newID = UUID()
        let first = ResponseCache(directory: directory)
        let kept = responseCacheValue(revision: 2)
        let added = responseCacheValue(revision: 3)
        try await first.save(responseCacheValue(revision: 1), accountID: removedID, key: "home")
        try await first.save(kept, accountID: remainingID, key: "home")

        let reopened = ResponseCache(directory: directory)
        try await reopened.retainAccounts([remainingID, newID])
        try await reopened.save(responseCacheValue(revision: 99), accountID: removedID, key: "home")
        try await reopened.save(added, accountID: newID, key: "home")
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: removedID, key: "home") == nil)
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: remainingID, key: "home") == kept)
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: newID, key: "home") == added)
        #expect(
            !FileManager.default.fileExists(
                atPath: responseCacheAccountFolder(directory, removedID).path(percentEncoded: false)))

        try await reopened.clear(accountID: remainingID)
        try await reopened.retainAccounts([remainingID, newID])
        try await reopened.save(kept, accountID: remainingID, key: "home")
        let restored = ResponseCache(directory: directory)
        #expect(await restored.load(ResponseCacheSnapshot.self, accountID: remainingID, key: "home") == kept)
        #expect(await restored.load(ResponseCacheSnapshot.self, accountID: newID, key: "home") == added)
        #expect(await restored.load(ResponseCacheSnapshot.self, accountID: removedID, key: "home") == nil)
    }

    @Test(arguments: ["{invalid-json", #"{"revision":"incompatible","titles":[]}"#])
    func corruptAndIncompatibleSnapshotsAreMisses(contents: String) async throws {
        let directory = responseCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountID = UUID()
        let cache = ResponseCache(directory: directory)
        let expected = responseCacheValue(revision: 1)
        try await cache.save(expected, accountID: accountID, key: "home")
        let files = try FileManager.default.contentsOfDirectory(
            at: responseCacheAccountFolder(directory, accountID), includingPropertiesForKeys: nil
        )
        let file = try #require(files.first { $0.pathExtension == "json" })
        try Data(contents.utf8).write(to: file, options: .atomic)

        let reopened = ResponseCache(directory: directory)
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: accountID, key: "home") == nil)
        try await reopened.save(expected, accountID: accountID, key: "home")
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: accountID, key: "home") == expected)
    }

    @Test func concurrentOverwritesAlwaysDecodeOneWholeSnapshot() async throws {
        let directory = responseCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountID = UUID()
        let old = responseCacheValue(
            revision: 1, titles: Array(repeating: String(repeating: "a", count: 128), count: 512))
        let new = responseCacheValue(
            revision: 2, titles: Array(repeating: String(repeating: "b", count: 192), count: 512))
        // Separate actors allow disk reads to overlap writes to the same snapshot.
        let firstWriter = ResponseCache(directory: directory)
        let secondWriter = ResponseCache(directory: directory)
        let reader = ResponseCache(directory: directory)
        try await firstWriter.save(old, accountID: accountID, key: "home")

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for _ in 0..<20 {
                    try await firstWriter.save(old, accountID: accountID, key: "home")
                    await Task.yield()
                }
            }
            group.addTask {
                for _ in 0..<20 {
                    try await secondWriter.save(new, accountID: accountID, key: "home")
                    await Task.yield()
                }
            }
            group.addTask {
                for _ in 0..<100 {
                    let snapshot = await reader.load(ResponseCacheSnapshot.self, accountID: accountID, key: "home")
                    #expect(snapshot == old || snapshot == new)
                    await Task.yield()
                }
            }
            try await group.waitForAll()
        }
        let final = await reader.load(ResponseCacheSnapshot.self, accountID: accountID, key: "home")
        #expect(final == old || final == new)
    }

    @MainActor
    @Test func accountSignOutRemovesItsSnapshotsAndRejectsLateResults() async throws {
        let directory = responseCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = ServerTestSession { request in
            switch request.url?.path(percentEncoded: false) {
            case "/System/Info/Public":
                return try responseCacheHTTPResponse(
                    request, status: 200, body: #"{"Id":"server","ServerName":"Home"}"#)
            case "/allstarr/v1/session":
                return try responseCacheHTTPResponse(request, status: 404)
            default:
                Issue.record("Unexpected account request")
                throw URLError(.badURL)
            }
        }
        defer { withExtendedLifetime(server) {} }
        let database = try AppDatabase.makeInMemory()
        let kept = try database.save(
            Account(
                serverId: "server", serverName: "Home", userId: "first", userName: "First", addresses: [server.address]
            ))
        let removed = try database.save(
            Account(
                serverId: "server", serverName: "Home", userId: "second", userName: "Second",
                addresses: [server.address]
            ))
        try database.setCurrentAccountId(kept.id)
        let tokens = InMemoryTokenStore()
        try tokens.setToken("first-token", for: kept.id)
        try tokens.setToken("second-token", for: removed.id)
        let identity = ClientIdentity(version: "test", deviceName: "Tests", deviceId: "cache-test-device")
        let manager = AccountManager(
            database: database, tokens: tokens, identity: identity, auth: ResponseCacheAuth(),
            probe: ServerProbe(session: server.session), detector: AllstarrDetector(session: server.session)
        )
        let cache = ResponseCache(directory: directory)
        let observer = AccountResponseCache(cache: cache)
        let expected = responseCacheValue(revision: 1)
        try await cache.save(expected, accountID: kept.id, key: "home")
        try await cache.save(expected, accountID: removed.id, key: "home")
        await observer.use(manager)
        #expect(await cache.load(ResponseCacheSnapshot.self, accountID: removed.id, key: "home") == expected)
        await manager.load()
        await observer.use(manager)
        #expect(manager.currentAccountId == kept.id)

        // Signing out a noncurrent account has no refresh suspension before the next use.
        await manager.signOut(removed.id)
        await observer.use(manager)
        try await cache.save(responseCacheValue(revision: 99), accountID: removed.id, key: "home")

        #expect(manager.accounts.map(\.id) == [kept.id])
        #expect(try database.accounts().map(\.id) == [kept.id])
        #expect(try tokens.token(for: removed.id) == nil)
        #expect(try tokens.token(for: kept.id) == "first-token")
        #expect(await cache.load(ResponseCacheSnapshot.self, accountID: removed.id, key: "home") == nil)
        #expect(await cache.load(ResponseCacheSnapshot.self, accountID: kept.id, key: "home") == expected)
        let reopened = ResponseCache(directory: directory)
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: removed.id, key: "home") == nil)
        #expect(await reopened.load(ResponseCacheSnapshot.self, accountID: kept.id, key: "home") == expected)
    }
}

private struct ResponseCacheSnapshot: Codable, Equatable, Sendable {
    let revision: Int
    let titles: [String]
    let receivedAt: Date
    let artworkURL: URL?
}

private func responseCacheValue(revision: Int, titles: [String] = ["Song", "Été"]) -> ResponseCacheSnapshot {
    ResponseCacheSnapshot(
        revision: revision, titles: titles, receivedAt: Date(timeIntervalSince1970: 1_700_000_000.5),
        artworkURL: URL(string: "https://music.example/Items/album/Images/Primary?tag=cover")
    )
}

private func responseCacheDirectory() -> URL {
    FileManager.default.temporaryDirectory
        .appending(path: "Response Cache \(UUID().uuidString)", directoryHint: .isDirectory)
}

private func responseCacheAccountFolder(_ directory: URL, _ accountID: UUID) -> URL {
    directory.appending(path: accountID.uuidString, directoryHint: .isDirectory)
}

private actor ResponseCacheGate {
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

private struct ResponseCacheAuth: ServerAuthenticating {
    func publicUsers(at address: URL) async throws -> [PublicUser] {
        throw ResponseCacheTestError.unexpectedAuthentication
    }
    func signIn(at address: URL, username: String, password: String) async throws -> SignInResult {
        throw ResponseCacheTestError.unexpectedAuthentication
    }
    func isQuickConnectEnabled(at address: URL) async throws -> Bool {
        throw ResponseCacheTestError.unexpectedAuthentication
    }
    func startQuickConnect(at address: URL) async throws -> QuickConnectSession {
        throw ResponseCacheTestError.unexpectedAuthentication
    }
    func isQuickConnectApproved(at address: URL, secret: String) async throws -> Bool {
        throw ResponseCacheTestError.unexpectedAuthentication
    }
    func finishQuickConnect(at address: URL, secret: String) async throws -> SignInResult {
        throw ResponseCacheTestError.unexpectedAuthentication
    }
}

private enum ResponseCacheTestError: Error {
    case unexpectedAuthentication
}

private func responseCacheHTTPResponse(
    _ request: URLRequest, status: Int, body: String = ""
) throws -> (HTTPURLResponse, Data) {
    let url = try #require(request.url)
    let response = try #require(
        HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        ))
    return (response, Data(body.utf8))
}
