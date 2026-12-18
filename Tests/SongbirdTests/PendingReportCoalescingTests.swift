import Foundation
import GRDB
import Persistence
import ServerKit
import Testing

@testable import Player

@Suite(.patientLimit)
struct PendingReportCoalescingTests {
    @Test func offlineProgressKeepsOnlyTheLatestPositionAndAllSessionBoundaries() async throws {
        let fixture = try PendingReportFixture()
        let transport = CoalescingReportTransport()
        let queue = fixture.queue(transport: transport)
        await queue.configure(accountId: fixture.accountId, connection: fixture.connection, online: false)
        let started = fixture.report("started")
        let updates = (1...500).map { index in
            var report = fixture.report("progress", position: index == 500 ? 12 : Double(index))
            report.isPaused = index == 500
            report.method = index == 500 ? "Transcode" : "DirectPlay"
            return report
        }
        let latest = try #require(updates.last)
        let stopped = fixture.report("stopped", position: 12)
        for report in [started] + updates + [stopped] {
            try await queue.enqueue(report, connection: fixture.connection)
        }

        let pending = try fixture.database.pendingReports(accountId: fixture.accountId)
        #expect(pending.map(\.id) == [started.id, latest.id, stopped.id])
        let progress = try #require(pending.first { $0.kind == "progress" })
        #expect(progress.position == 12)
        #expect(progress.isPaused)
        #expect(progress.method == "Transcode")
        #expect(await transport.sent.isEmpty)

        await queue.setOnline(true)

        #expect(await transport.sent.map(\.id) == [started.id, latest.id, stopped.id])
        #expect(try fixture.database.pendingReports(accountId: fixture.accountId).isEmpty)
    }

    @Test func coalescingKeepsAccountsSessionsAndItemsSeparate() async throws {
        let fixture = try PendingReportFixture()
        let otherAccountId = UUID()
        let transport = CoalescingReportTransport()
        let queue = fixture.queue(transport: transport)
        await queue.configure(accountId: fixture.accountId, connection: fixture.connection, online: false)
        let originals = [
            fixture.report("progress", position: 1),
            fixture.report("progress", sessionId: "other-session", position: 2),
            fixture.report("progress", itemId: "other-song", position: 3),
            fixture.report("progress", accountId: otherAccountId, position: 4),
        ]
        let latest = originals.reversed().map { original in
            var report = original
            report.id = UUID()
            report.position += 10
            return report
        }
        for report in originals + latest {
            try await queue.enqueue(report, connection: fixture.connection)
        }
        let expected = latest.filter { $0.accountId == fixture.accountId }
        let other = try #require(latest.first { $0.accountId == otherAccountId })
        #expect(try fixture.database.pendingReports(accountId: fixture.accountId).map(\.id) == expected.map(\.id))
        #expect(try fixture.database.pendingReports(accountId: otherAccountId).map(\.id) == [other.id])

        await queue.setOnline(true)

        #expect(await transport.sent.map(\.id) == expected.map(\.id))
        #expect(try fixture.database.pendingReports(accountId: otherAccountId).map(\.id) == [other.id])
        await queue.configure(accountId: otherAccountId, connection: fixture.connection, online: true)
        #expect(await transport.sent.map(\.id) == expected.map(\.id) + [other.id])
        #expect(try fixture.database.pendingReports(accountId: otherAccountId).isEmpty)
    }

    @Test func relaunchCompactsLegacyBacklogBeforeRetryingInOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "pending report relaunch \(UUID().uuidString)", directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appending(path: "playback reports.sqlite")
        let database = try AppDatabase(DatabaseQueue(path: databaseURL.path(percentEncoded: false)))
        let fixture = try PendingReportFixture(database: database)
        let started = fixture.report("started")
        let updates = (1...120).map { fixture.report("progress", position: Double($0)) }
        let latest = try #require(updates.last)
        let stopped = fixture.report("stopped", position: 120)
        let other = fixture.report("progress", accountId: UUID(), position: 40)
        for report in [started] + updates + [stopped, other] {
            try database.enqueueReport(report)
        }
        let transport = CoalescingReportTransport()
        await transport.failNext()
        let restored = PendingReportQueue(
            database: {
                try AppDatabase(DatabaseQueue(path: databaseURL.path(percentEncoded: false)))
            }, transport: transport)

        await restored.configure(accountId: fixture.accountId, connection: fixture.connection, online: true)

        let reopened = try AppDatabase(DatabaseQueue(path: databaseURL.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: databaseURL.path(percentEncoded: false)))
        #expect(
            try reopened.pendingReports(accountId: fixture.accountId).map(\.id) == [started.id, latest.id, stopped.id])
        #expect(try reopened.pendingReports(accountId: other.accountId).map(\.id) == [other.id])
        #expect(await transport.sent.isEmpty)
        let retry = PendingReportQueue(database: { reopened }, transport: transport)

        await retry.configure(accountId: fixture.accountId, connection: fixture.connection, online: true)

        #expect(await transport.sent.map(\.id) == [started.id, latest.id, stopped.id])
        #expect(try reopened.pendingReports(accountId: fixture.accountId).isEmpty)
        #expect(try reopened.pendingReports(accountId: other.accountId).map(\.id) == [other.id])
    }

    @Test func progressReplacedDuringStartedDeliveryDoesNotReplayTheOldSnapshot() async throws {
        let fixture = try PendingReportFixture()
        let transport = CoalescingReportTransport()
        let queue = fixture.queue(transport: transport)
        await queue.configure(accountId: fixture.accountId, connection: fixture.connection, online: false)
        let started = fixture.report("started")
        let original = fixture.report("progress", position: 1)
        for report in [started, original] {
            try fixture.database.enqueueReport(report)
        }
        await transport.suspendNextSend()
        let flushing = Task { await queue.setOnline(true) }
        await transport.waitUntilSuspended()
        let updates = (2...80).map { fixture.report("progress", position: Double($0)) }
        let latest = try #require(updates.last)
        let stopped = fixture.report("stopped", position: 80)
        for report in updates + [stopped] {
            try await queue.enqueue(report, connection: fixture.connection)
        }

        await transport.resumeSend()
        await flushing.value

        #expect(await transport.sent.map(\.id) == [started.id, latest.id, stopped.id])
        #expect(try fixture.database.pendingReports(accountId: fixture.accountId).isEmpty)
    }

    @Test(arguments: [false, true])
    func inFlightProgressKeepsItsNewerReplacementAfterSuccessOrFailure(failing: Bool) async throws {
        let fixture = try PendingReportFixture()
        let transport = CoalescingReportTransport()
        let queue = fixture.queue(transport: transport)
        await queue.configure(accountId: fixture.accountId, connection: fixture.connection, online: false)
        let original = fixture.report("progress", position: 1)
        try fixture.database.enqueueReport(original)
        await transport.suspendNextSend(failing: failing)
        let flushing = Task { await queue.setOnline(true) }
        await transport.waitUntilSuspended()
        let updates = (2...40).map { fixture.report("progress", position: Double($0)) }
        let latest = try #require(updates.last)
        for report in updates {
            try await queue.enqueue(report, connection: fixture.connection)
        }
        await queue.setOnline(false)

        await transport.resumeSend()
        await flushing.value

        #expect(try fixture.database.pendingReports(accountId: fixture.accountId).map(\.id) == [latest.id])
        #expect(await transport.sent.map(\.id) == (failing ? [] : [original.id]))
        await queue.setOnline(true)
        #expect(await transport.sent.map(\.id) == (failing ? [latest.id] : [original.id, latest.id]))
        #expect(try fixture.database.pendingReports(accountId: fixture.accountId).isEmpty)
    }

    @Test func failedInsertionKeepsThePreviousDurableProgress() async throws {
        let fixture = try PendingReportFixture()
        let transport = CoalescingReportTransport()
        let queue = fixture.queue(transport: transport)
        await queue.configure(accountId: fixture.accountId, connection: fixture.connection, online: false)
        let started = fixture.report("started")
        let original = fixture.report("progress", position: 10)
        for report in [started, original] {
            try await queue.enqueue(report, connection: fixture.connection)
        }
        var replacement = fixture.report("progress", position: 20)
        replacement.id = started.id

        await #expect(throws: DatabaseError.self) {
            try await queue.enqueue(replacement, connection: fixture.connection)
        }

        let pending = try fixture.database.pendingReports(accountId: fixture.accountId)
        #expect(pending.map(\.id) == [started.id, original.id])
        #expect(pending.last?.position == 10)
    }
}

private struct PendingReportFixture: Sendable {
    let database: AppDatabase
    let accountId = UUID()
    let connection = JellyfinConnection(
        baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
        deviceId: "device", userId: "user", isAllstarr: false
    )

    init(database: AppDatabase? = nil) throws {
        if let database { self.database = database } else { self.database = try AppDatabase.makeInMemory() }
        try self.database.migrateDownloads()
    }

    func queue(transport: any PendingReportTransport) -> PendingReportQueue {
        PendingReportQueue(database: { database }, transport: transport)
    }

    func report(
        _ kind: String, accountId: UUID? = nil, sessionId: String = "session", itemId: String = "song",
        position: Double = 0
    ) -> PendingReportRecord {
        PendingReportRecord(
            accountId: accountId ?? self.accountId, sessionId: sessionId, itemId: itemId, kind: kind,
            position: position, isPaused: false, method: "DirectPlay"
        )
    }
}

private actor CoalescingReportTransport: PendingReportTransport {
    var sent: [PendingReportRecord] = []
    private var shouldFail = false
    private var shouldSuspend = false
    private var suspendedSend: CheckedContinuation<Void, Never>?
    private var suspensionWaiters: [CheckedContinuation<Void, Never>] = []

    func failNext() { shouldFail = true }

    func suspendNextSend(failing: Bool = false) {
        shouldSuspend = true
        shouldFail = failing
    }

    func waitUntilSuspended() async {
        if suspendedSend != nil { return }
        await withCheckedContinuation { suspensionWaiters.append($0) }
    }

    func resumeSend() {
        let continuation = suspendedSend
        suspendedSend = nil
        continuation?.resume()
    }

    func send(_ report: PendingReportRecord, connection: JellyfinConnection) async throws {
        if shouldSuspend {
            shouldSuspend = false
            await withCheckedContinuation { continuation in
                suspendedSend = continuation
                let waiters = suspensionWaiters
                suspensionWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
        }
        if shouldFail {
            shouldFail = false
            throw URLError(.notConnectedToInternet)
        }
        sent.append(report)
    }
}
