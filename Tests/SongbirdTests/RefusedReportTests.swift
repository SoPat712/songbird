import Foundation
import Persistence
import ServerKit
import Testing

@testable import Player

@Suite(.patientLimit)
struct RefusedReportTests {
    @Test func aRefusedPlayDoesNotHoldUpTheOnesAfterIt() async throws {
        let fixture = try RefusedReportFixture()
        let transport = RefusingReportTransport(refused: "gone")
        let queue = fixture.queue(transport: transport, refusalWait: 3_600)
        try fixture.save(["gone", "gone", "kept"])
        await queue.configure(accountId: fixture.accountId, connection: fixture.connection, online: true)

        #expect(await transport.sent == ["kept"])
        // Asked once: the rest of the refused play waits with it.
        #expect(await transport.refusals == 1)
        #expect(try fixture.waiting() == ["gone", "gone"])
    }

    @Test func aPlayRefusedEveryTimeIsDropped() async throws {
        let fixture = try RefusedReportFixture()
        let transport = RefusingReportTransport(refused: "gone")
        let queue = fixture.queue(transport: transport, refusalWait: 0)
        try fixture.save(["gone", "gone", "kept"])
        await queue.configure(accountId: fixture.accountId, connection: fixture.connection, online: true)
        await queue.flush()

        #expect(await transport.refusals == 3)
        #expect(try fixture.waiting().isEmpty)
        #expect(await transport.sent == ["kept"])
    }

    @Test func aServerInTroubleKeepsEveryPlay() async throws {
        let fixture = try RefusedReportFixture()
        let queue = fixture.queue(transport: FailingReportTransport(), refusalWait: 0)
        try fixture.save(["one", "two"])
        await queue.configure(accountId: fixture.accountId, connection: fixture.connection, online: true)
        for _ in 0..<5 { await queue.flush() }
        #expect(try fixture.waiting() == ["one", "two"])
    }

    @Test(arguments: [(400, true), (404, true), (401, false), (403, false), (429, false), (500, false), (503, false)])
    func onlyAFinalAnswerIsARefusal(status: Int, isRefusal: Bool) {
        #expect((PlaybackReportRefusal(status: status) != nil) == isRefusal)
    }
}

private struct RefusedReportFixture: Sendable {
    let database: AppDatabase
    let accountId = UUID()
    let connection: JellyfinConnection

    init() throws {
        database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        connection = JellyfinConnection(
            baseURL: try #require(URL(string: "https://music.example.test")), authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: false
        )
    }

    func queue(transport: any PendingReportTransport, refusalWait: TimeInterval) -> PendingReportQueue {
        PendingReportQueue(database: { database }, transport: transport, refusalWait: refusalWait)
    }

    /// Reports waiting from earlier, one a song in this order; a song named twice has a start and a stop.
    func save(_ songs: [String]) throws {
        var seen: Set<String> = []
        for song in songs {
            try database.enqueueReport(
                PendingReportRecord(
                    accountId: accountId, sessionId: "session-\(song)", itemId: song,
                    kind: seen.insert(song).inserted ? "started" : "stopped", position: 0, isPaused: false,
                    method: "DirectPlay"
                ))
        }
    }

    func waiting() throws -> [String] { try database.pendingReports(accountId: accountId).map(\.itemId) }
}

private actor RefusingReportTransport: PendingReportTransport {
    let refused: String
    var sent: [String] = []
    var refusals = 0

    init(refused: String) { self.refused = refused }

    func send(_ report: PendingReportRecord, connection: JellyfinConnection) async throws {
        if report.itemId == refused, let refusal = PlaybackReportRefusal(status: 404) {
            refusals += 1
            throw refusal
        }
        sent.append(report.itemId)
    }
}

private struct FailingReportTransport: PendingReportTransport {
    func send(_ report: PendingReportRecord, connection: JellyfinConnection) async throws {
        throw URLError(.badServerResponse)
    }
}
