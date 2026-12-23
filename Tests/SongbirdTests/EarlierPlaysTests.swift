import Foundation
import Persistence
import ServerKit
import SongbirdModels
import Testing

@testable import Player

@Suite(.patientLimit)
struct EarlierPlaysTests {
    private let accountId = UUID()
    private let now = Date(timeIntervalSince1970: 1_795_600_000)

    @Test func aPlayThatEndedAWhileAgoIsOneDatedPlay() {
        let reports = [
            report("started", at: -3_600), report("progress", position: 180, at: -3_420),
            report("stopped", position: 200, at: -3_400),
        ]
        let split = EarlierPlays.split(reports, now: now)
        #expect(split.live.isEmpty)
        #expect(split.plays.count == 1)
        let play = split.plays[0]
        #expect(
            play.play
                == DatedPlay(
                    trackId: "song", startedAt: now.addingTimeInterval(-3_600), playedSeconds: 200,
                    durationSeconds: 210,
                    playSessionId: "session"
                ))
        #expect(play.reports == reports.map(\.id))
    }

    @Test func thePlayGoingOnNowIsStillReportedLive() {
        // Its start went out when it began; the stop a moment ago and the song after it are the present.
        let finishing = [report("progress", position: 90, at: -8), report("stopped", position: 95, at: -5)]
        let playing = [report("started", session: "now", at: -4)]
        let split = EarlierPlays.split(finishing + playing, now: now)
        #expect(split.plays.isEmpty)
        #expect(split.live.map(\.id) == (finishing + playing).map(\.id))
        #expect(split.live.map(\.position) == [90, 95, 0])
        #expect(split.standsFor.isEmpty)
    }

    @Test func aPlayThatEndedWithItsStartUnsentIsDatedWhateverItsAge() {
        // Replayed live, its start and stop would reach the server a moment apart and read as a skip.
        let reports = [
            report("started", at: -100), report("progress", position: 90, at: -10),
            report("stopped", position: 95, at: -5),
        ]
        let split = EarlierPlays.split(reports, now: now)
        #expect(split.live.isEmpty)
        #expect(split.plays.first?.play.startedAt == now.addingTimeInterval(-100))
        #expect(split.plays.first?.play.playedSeconds == 95)
        #expect(split.plays.first?.reports == reports.map(\.id))
    }

    /// What is sent is how much was heard, which the last position alone doesn't say.
    @Test func aPlayTakenUpAgainOrDraggedForwardSaysHowMuchWasHeard() {
        // Paused at 2:30 when iOS closed the app, and heard to its end an hour later.
        let resumed = [report("started", position: 150, at: -3_600), report("stopped", position: 210, at: -3_540)]
        #expect(EarlierPlays.split(resumed, now: now).plays.first?.play.playedSeconds == 60)
        // Twenty seconds of listening on the way from the beginning to the end.
        let dragged = [report("started", at: -3_600), report("stopped", position: 205, at: -3_580)]
        #expect(EarlierPlays.split(dragged, now: now).plays.first?.play.playedSeconds == 25)
    }

    /// The server turns a request down whole for one play it won't take. The others went with it.
    @Test func onePlayTheServerRefusesDoesNotTakeTheOthersWithIt() async throws {
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: true
        )
        try database.setSetting(
            AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["datedPlays": true]),
            forKey: "allstarrCapabilities.\(accountId.uuidString)"
        )
        let transport = DatedPlayTransport()
        await transport.refuse("play-5")
        let queue = PendingReportQueue(database: { database }, transport: transport)
        await queue.configure(accountId: accountId, connection: connection, online: false)
        for index in 0..<9 {
            let start = -90_000 + TimeInterval(index) * 300
            for (kind, position) in [("started", 0.0), ("stopped", 200.0)] {
                try database.enqueueReport(
                    report(
                        kind, session: "play-\(index)", item: "song-\(index)", position: position,
                        at: start + position, from: .now))
            }
        }

        await queue.setOnline(true)

        let sent = await transport.plays.map(\.playSessionId)
        #expect(sent == (0..<9).filter { $0 != 5 }.map { "play-\($0)" })
        #expect(try database.pendingReports(accountId: accountId).isEmpty)
    }

    @Test func aStartSentLateSaysWhereTheSongIsByNow() throws {
        // Begun with no server two and a half minutes ago and still playing: last heard from at 140 s, 8 s ago.
        let reports = [report("started", at: -150), report("progress", position: 140, at: -8)]
        let split = EarlierPlays.split(reports, now: now)
        #expect(split.plays.isEmpty)
        let start = try #require(split.live.first)
        #expect(split.live.count == 1)
        #expect(start.id == reports[0].id)
        #expect(start.kind == "started")
        #expect(start.position == 148)
        // The progress it overtook leaves the queue with it.
        #expect(split.standsFor[start.id] == [reports[1].id])
    }

    @Test func aLateStartOfAPausedSongStaysWhereItWasPaused() throws {
        var paused = report("progress", position: 60, at: -20)
        paused.isPaused = true
        let split = EarlierPlays.split([report("started", at: -90), paused], now: now)
        let start = try #require(split.live.first)
        #expect(start.position == 60)
        #expect(start.isPaused)
    }

    @Test func aLateStartNeverPassesTheEndOfTheSong() throws {
        let split = EarlierPlays.split(
            [report("started", at: -230), report("progress", position: 205, at: -9)], now: now)
        #expect(try #require(split.live.first).position == 210)
    }

    @Test func aPlayGoneQuietWithItsStartUnsentWaits() {
        // Paused twenty minutes ago, or the app was closed mid-song: not announced as playing now, not yet counted.
        let quiet = [report("started", at: -1_800), report("progress", position: 60, at: -1_200)]
        let current = [report("started", session: "now", item: "other", at: -2)]
        let split = EarlierPlays.split(quiet + current, now: now)
        #expect(split.plays.isEmpty)
        #expect(split.live.map(\.id) == current.map(\.id))
        #expect(split.standsFor.isEmpty)
    }

    @Test func theSongPlayingWhenTheServerCameBackIsDatedFromItsUnsentStart() {
        // Begun offline three minutes ago, ended a second ago: its start is still on the phone.
        let reports = [
            report("started", at: -180), report("progress", position: 170, at: -10),
            report("stopped", position: 179, at: -1),
        ]
        let split = EarlierPlays.split(reports, now: now)
        #expect(split.live.isEmpty)
        #expect(split.plays.first?.play.startedAt == now.addingTimeInterval(-180))
        #expect(split.plays.first?.play.playedSeconds == 179)
        // An ordinary play online: its start went out long ago, so only the fresh stop is here, and it goes live.
        let online = [report("stopped", position: 179, at: -1)]
        #expect(EarlierPlays.split(online, now: now).plays.isEmpty)
    }

    @Test func aStartThePhoneNoLongerHasIsCountedBackFromTheStop() {
        let stop = report("stopped", position: 150, at: -1_000)
        let split = EarlierPlays.split([stop], now: now)
        #expect(split.plays.first?.play.startedAt == now.addingTimeInterval(-1_150))
    }

    @Test func aSessionThatNeverStoppedCountsOnceItHasBeenSilentForHours() {
        let recent = [report("started", at: -1_800), report("progress", position: 60, at: -1_740)]
        #expect(EarlierPlays.split(recent, now: now).plays.isEmpty)
        let old = [report("started", at: -30_000), report("progress", position: 60, at: -29_940)]
        let split = EarlierPlays.split(old, now: now)
        #expect(split.live.isEmpty)
        #expect(split.plays.first?.play.playedSeconds == 60)
        #expect(split.plays.first?.play.startedAt == now.addingTimeInterval(-30_000))
    }

    @Test func earlierPlaysKeepTheirOrderAndLeaveOtherSessionsAlone() {
        let first = [
            report("started", session: "a", item: "one", at: -900),
            report("stopped", session: "a", item: "one", position: 100, at: -800),
        ]
        let second = [
            report("started", session: "b", item: "two", at: -800),
            report("stopped", session: "b", item: "two", position: 90, at: -700),
        ]
        let current = [report("started", session: "c", item: "three", at: -20)]
        let split = EarlierPlays.split(first + second + current, now: now)
        #expect(split.plays.map(\.play.trackId) == ["one", "two"])
        #expect(split.live.map(\.id) == current.map(\.id))
    }

    @Test func aServerWithDatedPlaysGetsOfflineListeningAsPlaysAndTheRestLive() async throws {
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: true
        )
        try database.setSetting(
            AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["datedPlays": true]),
            forKey: "allstarrCapabilities.\(accountId.uuidString)"
        )
        let transport = DatedPlayTransport()
        let queue = PendingReportQueue(database: { database }, transport: transport)
        await queue.configure(accountId: accountId, connection: connection, online: false)
        let earlier = [
            report("started", at: -3_600, from: .now), report("stopped", position: 200, at: -3_400, from: .now),
        ]
        let current = report("started", session: "now", item: "playing", at: -3, from: .now)
        for report in earlier + [current] { try database.enqueueReport(report) }

        await queue.setOnline(true)

        #expect(await transport.plays.map(\.playSessionId) == ["session"])
        #expect(await transport.plays.first?.playedSeconds == 200)
        #expect(await transport.live.map(\.id) == [current.id])
        #expect(try database.pendingReports(accountId: accountId).isEmpty)
    }

    @Test func theSongStillPlayingWhenTheServerIsFoundStartsWhereItIsAndAQuietOneWaits() async throws {
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: true
        )
        try database.setSetting(
            AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["datedPlays": true]),
            forKey: "allstarrCapabilities.\(accountId.uuidString)"
        )
        let transport = DatedPlayTransport()
        let queue = PendingReportQueue(database: { database }, transport: transport)
        await queue.configure(accountId: accountId, connection: connection, online: false)
        let quiet = [
            report("started", session: "paused", item: "left", at: -1_800, from: .now),
            report("progress", session: "paused", item: "left", position: 60, at: -1_200, from: .now),
        ]
        let playing = [report("started", at: -150, from: .now), report("progress", position: 140, at: -5, from: .now)]
        for report in quiet + playing { try database.enqueueReport(report) }

        await queue.setOnline(true)

        #expect(await transport.plays.isEmpty)
        let live = await transport.live
        #expect(live.map(\.id) == [playing[0].id])
        #expect(live.first.map { (145...147).contains($0.position) } == true)
        // The quiet play is all that stays, for when it goes on or ends.
        #expect(try database.pendingReports(accountId: accountId).map(\.id) == quiet.map(\.id))
    }

    /// Sending the earlier plays takes time. The song playing when the server came back says where it is after
    /// that, not where it was before: its start is placed by the clock once the uploads are done.
    @Test func aLateStartIsPlacedAfterTheEarlierPlaysWereSent() async throws {
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: true
        )
        try database.setSetting(
            AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["datedPlays": true]),
            forKey: "allstarrCapabilities.\(accountId.uuidString)"
        )
        let transport = DatedPlayTransport()
        await transport.slowPlays(by: .milliseconds(1_500))
        let queue = PendingReportQueue(database: { database }, transport: transport)
        await queue.configure(accountId: accountId, connection: connection, online: false)
        let earlier = [
            report("started", session: "flight", item: "heard", at: -3_600, from: .now),
            report("stopped", session: "flight", item: "heard", position: 200, at: -3_400, from: .now),
        ]
        let playing = [report("started", at: -150, from: .now), report("progress", position: 140, at: -5, from: .now)]
        for report in earlier + playing { try database.enqueueReport(report) }

        await queue.setOnline(true)

        #expect(await transport.plays.map(\.playSessionId) == ["flight"])
        let live = await transport.live
        #expect(live.map(\.id) == [playing[0].id])
        // 140 five seconds ago, and a second and a half for the upload: 146.5. Placed before the upload it was 145.
        #expect(live.first.map { $0.position >= 146.3 && $0.position < 149 } == true)
        #expect(try database.pendingReports(accountId: accountId).isEmpty)
    }

    @Test func playsMadeWithNoServerKnownAreKeptAndSentOnceItIs() async throws {
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: true
        )
        try database.setSetting(
            AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["datedPlays": true]),
            forKey: "allstarrCapabilities.\(accountId.uuidString)"
        )
        let transport = DatedPlayTransport()
        let queue = PendingReportQueue(database: { database }, transport: transport)
        // The app was opened with no connection: the reporter has no server to name.
        let reporter = DownloadPlaybackReporter(accountId: accountId, musicConnection: nil, queue: queue)
        let song = PlayableTrack(id: "song", title: "Two Moons Over Ohio", artist: "Juno Reyes", duration: 210)
        await reporter.started(
            track: song, playSessionId: "flight", positionSeconds: 0, isPaused: false, method: .directPlay)
        await reporter.stopped(track: song, playSessionId: "flight", positionSeconds: 200)
        let kept = try database.pendingReports(accountId: accountId)
        #expect(kept.map(\.kind) == ["started", "stopped"])
        #expect(await transport.plays.isEmpty)
        // Hours later the server is found; the reports are by then older than the live window.
        for var report in kept {
            try database.deletePendingReport(id: report.id)
            report.createdAt = report.createdAt.addingTimeInterval(-3_600)
            try database.enqueueReport(report)
        }

        await queue.configure(accountId: accountId, connection: connection, online: true)

        #expect(await transport.plays.map(\.playSessionId) == ["flight"])
        #expect(await transport.live.isEmpty)
        #expect(try database.pendingReports(accountId: accountId).isEmpty)
    }

    @Test func aServerWithoutDatedPlaysGetsEveryReportLiveAsBefore() async throws {
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: true
        )
        let transport = DatedPlayTransport()
        let queue = PendingReportQueue(database: { database }, transport: transport)
        await queue.configure(accountId: accountId, connection: connection, online: false)
        let earlier = [
            report("started", at: -3_600, from: .now), report("stopped", position: 200, at: -3_400, from: .now),
        ]
        for report in earlier { try database.enqueueReport(report) }

        await queue.setOnline(true)

        #expect(await transport.plays.isEmpty)
        #expect(await transport.live.map(\.id) == earlier.map(\.id))
    }

    @Test func playsStayOnThePhoneWhenTheServerCannotBeReached() async throws {
        let database = try AppDatabase.makeInMemory()
        try database.migrateDownloads()
        let connection = JellyfinConnection(
            baseURL: URL(string: "https://music.example.test")!, authorization: "test-authorization",
            deviceId: "device", userId: "user", isAllstarr: true
        )
        try database.setSetting(
            AllstarrCapabilities(serverVersion: "2", apiVersion: 2, features: ["datedPlays": true]),
            forKey: "allstarrCapabilities.\(accountId.uuidString)"
        )
        let transport = DatedPlayTransport()
        await transport.failPlays()
        let queue = PendingReportQueue(database: { database }, transport: transport)
        await queue.configure(accountId: accountId, connection: connection, online: false)
        let earlier = [
            report("started", at: -3_600, from: .now), report("stopped", position: 200, at: -3_400, from: .now),
        ]
        for report in earlier { try database.enqueueReport(report) }

        await queue.setOnline(true)

        #expect(await transport.plays.isEmpty)
        #expect(try database.pendingReports(accountId: accountId).map(\.id) == earlier.map(\.id))
    }

    private func report(
        _ kind: String, session: String = "session", item: String = "song", position: Double = 0,
        at offset: TimeInterval,
        from base: Date? = nil
    ) -> PendingReportRecord {
        PendingReportRecord(
            accountId: accountId, sessionId: session, itemId: item, kind: kind, position: position, isPaused: false,
            method: "DirectPlay", createdAt: (base ?? now).addingTimeInterval(offset), duration: 210
        )
    }
}

private actor DatedPlayTransport: PendingReportTransport {
    var live: [PendingReportRecord] = []
    var plays: [DatedPlay] = []
    private var playsFail = false
    private var playsDelay: Duration?
    private var refused: String?

    func failPlays() { playsFail = true }
    func refuse(_ session: String) { refused = session }
    func slowPlays(by delay: Duration) { playsDelay = delay }

    func send(_ report: PendingReportRecord, connection: JellyfinConnection) async throws {
        live.append(report)
    }

    func send(_ plays: [DatedPlay], connection: JellyfinConnection) async throws {
        if playsFail { throw URLError(.notConnectedToInternet) }
        if plays.contains(where: { $0.playSessionId == refused }), let refusal = PlaybackReportRefusal(status: 400) {
            throw refusal
        }
        if let playsDelay { try await Task.sleep(for: playsDelay) }
        self.plays.append(contentsOf: plays)
    }
}
