import Foundation
import Persistence
import ServerKit
import SongbirdModels

protocol PendingReportTransport: Sendable {
    func send(_ report: PendingReportRecord, connection: JellyfinConnection) async throws
    func send(_ report: PendingReportRecord, musicConnection: MusicAccountConnection) async throws
    /// Sends plays heard earlier, each as one play dated when it was heard. Returning means the server has
    /// answered for every one of them, counted or not; only a failure to reach it throws.
    func send(_ plays: [DatedPlay], connection: JellyfinConnection) async throws
    /// Ends the plays that were cut off with the app while their star had just changed, and sends the stars again.
    /// `stopping` names the sessions whose own stop is still waiting to be sent.
    func settleFavorites(accountId: UUID, connection: JellyfinConnection, stopping: Set<String>) async throws
}

extension PendingReportTransport {
    func settleFavorites(accountId: UUID, connection: JellyfinConnection, stopping: Set<String>) async throws {}

    func send(_ report: PendingReportRecord, musicConnection: MusicAccountConnection) async throws {
        guard let connection = musicConnection.jellyfin else { throw URLError(.unsupportedURL) }
        try await send(report, connection: connection)
    }

    func send(_ plays: [DatedPlay], connection: JellyfinConnection) async throws {
        throw URLError(.unsupportedURL)
    }
}

/// The server read a report and turned it down for good, as for a song it no longer has. Sending the next one still
/// makes sense, unlike after a dropped line or a server in trouble.
struct PlaybackReportRefusal: Error, Equatable {
    let status: Int

    /// Nil for an answer that may change by itself: signing in again, a protected address, a busy server.
    init?(status: Int) {
        guard (400..<500).contains(status), ![401, 403, 407, 408, 425, 429].contains(status) else { return nil }
        self.status = status
    }
}

/// A play heard earlier, as allstarr takes it (`POST /allstarr/v1/me/plays`).
struct DatedPlay: Equatable, Sendable, Encodable {
    var trackId: String
    var startedAt: Date
    var playedSeconds: Double
    var durationSeconds: Double?
    var playSessionId: String
}

/// Which of the reports waiting on the phone are plays heard earlier.
///
/// Replayed as they are, a start and its stop reach the server within a second and are dated then: a week of
/// listening offline landed in the minute of reconnecting, as plays cut short that shape no mix.
/// A session that ended more than `liveWindow` ago goes out as one play dated when it began, and so
/// does one whose last word is `deadAfter` old with no stop, as when the app was closed mid-song. Everything else
/// is the play going on now, held up for a moment, and is reported live as before.
///
/// A start that never reached the server is not replayed as it was either. allstarr counts what was heard by the
/// time since a play's first report, so a start sent minutes late with a position far along right behind it reads
/// as a jump to the end (allstarr). A play that ended with its start still here goes out dated,
/// whatever its age. One still going on sends its start saying where the song is by now, which the server dates
/// back by that much. One that has gone quiet, paused or cut off, waits until it speaks again or ends.
enum EarlierPlays {
    /// A stop older than this was heard earlier; a younger one is the play going on now.
    static let liveWindow: TimeInterval = 120
    /// A session that said nothing for this long and never stopped has ended without saying so.
    static let deadAfter: TimeInterval = 6 * 3_600
    /// allstarr takes this many plays in one request.
    static let batchSize = 50

    /// When and where in the song a play began.
    struct Start: Sendable {
        let at: Date
        let position: TimeInterval

        /// From the play's first report, or counted back from a later one when the first is gone.
        init(_ report: PendingReportRecord) {
            let position = report.position.isFinite ? max(0, report.position) : 0
            let isFirst = report.kind == "started"
            at = isFirst ? report.createdAt : report.createdAt.addingTimeInterval(-position)
            self.position = isFirst ? position : 0
        }

        /// How much was heard by a later report. Where the song stood isn't that: one taken up again halfway began
        /// there, and one dragged forward got there in less time than it takes to play.
        func heard(until report: PendingReportRecord) -> TimeInterval {
            let position = report.position.isFinite ? max(0, report.position) : 0
            return max(0, min(position - self.position, report.createdAt.timeIntervalSince(at) + EarlierPlays.slack))
        }
    }

    struct Play: Equatable, Sendable {
        var play: DatedPlay
        /// The reports the play stands for, which leave the queue with it.
        var reports: [UUID]
    }

    /// A start sent later than this after its moment says where the song is by then.
    static let lateStart: TimeInterval = 10
    /// A session heard from within this long is still going on: a playing song reports every ten seconds.
    static let aliveWithin: TimeInterval = 30
    /// A play's own clock and the phone's may differ by this much.
    static let slack: TimeInterval = 5

    /// `reports` in their order, split into the plays heard earlier and the reports that are still sent live.
    /// `standsFor` names, for a start sent late, the session's other waiting reports, which leave the queue with it.
    static func split(
        _ reports: [PendingReportRecord], now: Date = .now
    ) -> (plays: [Play], live: [PendingReportRecord], standsFor: [UUID: [UUID]]) {
        var sessions: [String: [PendingReportRecord]] = [:]
        var order: [String] = []
        for report in reports {
            let key = report.sessionId + "\u{1F}" + report.itemId
            if sessions[key] == nil { order.append(key) }
            sessions[key, default: []].append(report)
        }
        var plays: [Play] = []
        var notLive: Set<UUID> = []
        var lateStarts: [UUID: PendingReportRecord] = [:]
        var standsFor: [UUID: [UUID]] = [:]
        for key in order {
            guard let session = sessions[key], let last = session.last else { continue }
            let age = now.timeIntervalSince(last.createdAt)
            let start = session.first { $0.kind == "started" }
            let duration = session.compactMap(\.duration).last
            // A play that has ended with its start still on the phone was heard without the server, like the song
            // that was playing when the connection came back.
            guard last.kind == "stopped" ? age > liveWindow || start != nil : age > deadAfter else {
                guard let start, now.timeIntervalSince(start.createdAt) > lateStart else { continue }
                let others = session.map(\.id).filter { $0 != start.id }
                notLive.formUnion(others)
                guard age <= aliveWithin else {
                    notLive.insert(start.id)
                    continue
                }
                var late = start
                late.position = min(last.position + (last.isPaused ? 0 : max(0, age)), duration ?? .infinity)
                late.isPaused = last.isPaused
                late.method = last.method
                lateStarts[start.id] = late
                standsFor[start.id] = others
                continue
            }
            let position = last.position.isFinite ? max(0, last.position) : 0
            // Its start, when the phone still has it; else counted back from where it stopped.
            let began = start?.createdAt ?? last.createdAt.addingTimeInterval(-position)
            let played = start.map { Start($0).heard(until: last) } ?? position
            plays.append(
                Play(
                    play: DatedPlay(
                        trackId: last.itemId, startedAt: began, playedSeconds: played,
                        durationSeconds: duration, playSessionId: last.sessionId
                    ),
                    reports: session.map(\.id)
                ))
            notLive.formUnion(session.map(\.id))
        }
        return (plays, reports.filter { !notLive.contains($0.id) }.map { lateStarts[$0.id] ?? $0 }, standsFor)
    }
}

struct URLSessionReportTransport: PendingReportTransport {
    typealias SetFavorite = @Sendable (Bool, String, JellyfinConnection) async throws -> Void

    /// Jellyfin ends a play by itself when it has heard nothing of it for this long.
    private static let endsByItself: TimeInterval = 300

    private let session: URLSession
    private let favorites: JellyfinPlayingFavorites
    private let setFavorite: SetFavorite
    private let nativeDelivery = NativeReportDelivery()

    init(
        session: URLSession = .shared, favorites: JellyfinPlayingFavorites = .shared,
        setFavorite: @escaping SetFavorite = { isFavorite, itemId, connection in
            try await connection.musicLibrary.setFavorite(isFavorite, itemId: itemId, kind: .song)
        }
    ) {
        self.session = session
        self.favorites = favorites
        self.setFavorite = setFavorite
    }

    func send(_ report: PendingReportRecord, musicConnection: MusicAccountConnection) async throws {
        if let connection = musicConnection.jellyfin {
            try await send(report, connection: connection)
        } else {
            // Throws when the server never got the report, which then stays in the queue.
            try await nativeDelivery.send(report, connection: musicConnection)
        }
    }

    private struct DatedPlays: Encodable {
        let plays: [DatedPlay]
    }

    func send(_ plays: [DatedPlay], connection: JellyfinConnection) async throws {
        var request = URLRequest(url: connection.baseURL.appending(path: "allstarr/v1/me/plays"))
        request.httpMethod = "POST"
        request.allHTTPHeaderFields = connection.headers
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        request.httpBody = try encoder.encode(DatedPlays(plays: plays))
        let (_, response) = try await connection.securityPolicy.data(for: request, session: session)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        // The server answers for each play (counted, too short, a duplicate, a song it doesn't know) and every
        // such answer is final. A request it refuses whole (400: a date in the future or older than it keeps) would
        // be refused again.
        if status == 400, let refusal = PlaybackReportRefusal(status: status) { throw refusal }
        guard (200..<300).contains(status) else { throw URLError(.badServerResponse) }
    }

    private struct Payload: Encodable {
        let itemId: String
        let playSessionId: String
        let positionTicks: Int64
        let isPaused: Bool?
        let canSeek: Bool?
        let playMethod: String?

        enum CodingKeys: String, CodingKey {
            case itemId = "ItemId"
            case playSessionId = "PlaySessionId"
            case positionTicks = "PositionTicks"
            case isPaused = "IsPaused"
            case canSeek = "CanSeek"
            case playMethod = "PlayMethod"
        }
    }

    func send(_ report: PendingReportRecord, connection: JellyfinConnection) async throws {
        // allstarr sends such stars again itself.
        guard !connection.isAllstarr else { return try await post(report, connection: connection) }
        let song = JellyfinPlayingFavorites.Key(userId: connection.userId, itemId: report.itemId)
        guard report.kind == "stopped" else {
            await favorites.reported(song, session: report.sessionId, position: report.position)
            return try await post(report, connection: connection)
        }
        try await post(report, connection: connection)
        // Jellyfin has now saved the play, with the star as it was when the song started.
        guard let change = await favorites.stopped(song, session: report.sessionId) else { return }
        await sendAgain(change.isFavorite, itemId: report.itemId, accountId: report.accountId, connection: connection)
    }

    func settleFavorites(accountId: UUID, connection: JellyfinConnection, stopping: Set<String>) async throws {
        for song in await favorites.interrupted(userId: connection.userId, stopping: stopping) {
            // Until Jellyfin has ended the play, it would undo the star once more.
            for play in song.plays where Date.now.timeIntervalSince(play.heardAt) < Self.endsByItself {
                let stop = PendingReportRecord(
                    accountId: accountId, sessionId: play.session, itemId: song.itemId, kind: "stopped",
                    position: play.position, isPaused: true, method: "DirectPlay")
                do { try await post(stop, connection: connection) } catch is PlaybackReportRefusal {}
            }
            await sendAgain(song.change.isFavorite, itemId: song.itemId, accountId: accountId, connection: connection)
            await favorites.settled(song.key)
        }
    }

    /// A star the server can't be asked for now waits with the others made without a server.
    private func sendAgain(
        _ isFavorite: Bool, itemId: String, accountId: UUID, connection: JellyfinConnection
    ) async {
        do {
            try await setFavorite(isFavorite, itemId, connection)
        } catch {
            guard case .kept = KeptLibraryWrites.outcome(of: error) else { return }
            let kept = await KeptLibraryWrites.shared.kept(.song, itemId: itemId, accountId: accountId)
            guard kept == nil else { return }
            await KeptLibraryWrites.shared.keep(.song, itemId: itemId, isOn: isFavorite, accountId: accountId)
        }
    }

    private func post(_ report: PendingReportRecord, connection: JellyfinConnection) async throws {
        let suffix: String =
            switch report.kind {
            case "started": "Sessions/Playing"
            case "progress": "Sessions/Playing/Progress"
            case "stopped": "Sessions/Playing/Stopped"
            default: throw URLError(.cannotParseResponse)
            }
        var request = URLRequest(url: connection.baseURL.appending(path: suffix))
        request.httpMethod = "POST"
        request.allHTTPHeaderFields = connection.headers
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        let seconds = report.position.isFinite ? max(0, report.position) : 0
        let ticks = min(seconds * 10_000_000, Double(Int64.max).nextDown)
        let stopped = report.kind == "stopped"
        request.httpBody = try JSONEncoder().encode(
            Payload(
                itemId: report.itemId, playSessionId: report.sessionId, positionTicks: Int64(ticks),
                isPaused: stopped ? nil : report.isPaused, canSeek: stopped ? nil : true,
                playMethod: stopped ? nil : report.method
            ))
        let sending = RequestSending()
        let response: URLResponse
        do {
            response = try await connection.securityPolicy.data(for: request, session: session, sending: sending).1
        } catch let error as URLError
            where report.kind == "started" && !connection.isAllstarr && sending.isSent
            && [.timedOut, .networkConnectionLost].contains(error.code)
        {
            // Jellyfin adds a play with every start it is told of. This one went out and only its answer was lost, so
            // it isn't sent again: on a weak line one listen became several.
            return
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(status) else {
            if let refusal = PlaybackReportRefusal(status: status) { throw refusal }
            throw URLError(.badServerResponse)
        }
    }
}

/// The plays a Subsonic server has counted that haven't stopped yet, kept for the next start of the app: iOS may close
/// it before the last reports go out, and the same play must not count again with them.
private struct CountedPlays: Sendable {
    private static let key = "countedPlays"
    /// Plays that never stop stay in the list until newer ones push them out.
    private static let limit = 50

    private func name(_ report: PendingReportRecord) -> String { "\(report.accountId.uuidString) \(report.sessionId)" }
    private var names: [String] { UserDefaults.standard.stringArray(forKey: Self.key) ?? [] }

    func contains(_ report: PendingReportRecord) -> Bool { names.contains(name(report)) }

    func insert(_ report: PendingReportRecord) {
        guard !contains(report) else { return }
        UserDefaults.standard.set(Array((names + [name(report)]).suffix(Self.limit)), forKey: Self.key)
    }

    func remove(_ report: PendingReportRecord) {
        let left = names.filter { $0 != name(report) }
        if left.count != names.count { UserDefaults.standard.set(left, forKey: Self.key) }
    }
}

private actor NativeReportDelivery {
    private struct AccountReporter {
        let scope: MusicLibraryScope
        let reporter: any MusicPlaybackReporting
        var sessions: Set<String> = []
        /// Where plays heard earlier began, until their stop arrives.
        var earlierStarts: [String: EarlierPlays.Start] = [:]
    }

    /// An event older than this was heard offline (or before a long outage) and is delivered after the fact; a
    /// younger one is the play going on now, held up for a moment.
    static let liveWindow: TimeInterval = 120

    private var reporters: [UUID: AccountReporter] = [:]
    private let counted = CountedPlays()

    func send(_ report: PendingReportRecord, connection: MusicAccountConnection) async throws {
        guard ["started", "progress", "stopped"].contains(report.kind) else {
            throw URLError(.cannotParseResponse)
        }
        if let subsonic = connection.subsonic { try await subsonic.loadCapabilities() }
        if reporters[report.accountId]?.scope != connection.scope {
            reporters[report.accountId] = AccountReporter(
                scope: connection.scope, reporter: connection.musicPlaybackReporter())
        }
        guard var account = reporters[report.accountId] else { return }
        let reporter = account.reporter
        let track = PlayableTrack(id: report.itemId, title: "", artist: "", duration: report.duration)
        // A play heard earlier reaches the server as one play dated when it was heard, at its stop: announcing it as
        // playing now would be untrue, and dating it now put offline listening at the moment of reconnecting.
        if !account.sessions.contains(report.sessionId),
            Date.now.timeIntervalSince(report.createdAt) > Self.liveWindow
        {
            let start = account.earlierStarts[report.sessionId] ?? EarlierPlays.Start(report)
            let heard = start.heard(until: report)
            // Enough of it was heard. It may never say that it stopped: iOS closes a paused app without a word. A stop
            // that does come is the same play, which has counted by then.
            let countsAlready =
                report.kind == "progress" && connection.subsonic != nil
                && SubsonicPlaybackReporter.counts(heard, of: report.duration)
            guard report.kind == "stopped" || countsAlready else {
                // A session that never stops must not pile up here.
                if account.earlierStarts.count > 512 { account.earlierStarts.removeAll() }
                account.earlierStarts[report.sessionId] = start
                reporters[report.accountId] = account
                return
            }
            if !counted.contains(report) {
                try await deliver(
                    .heardEarlier(positionSeconds: heard, startedAt: start.at), track, report, to: reporter)
            }
            if countsAlready { counted.insert(report) } else { counted.remove(report) }
            if reporters[report.accountId]?.scope == connection.scope {
                reporters[report.accountId]?.earlierStarts[report.sessionId] = countsAlready ? start : nil
            }
            return
        }
        let startsSession = account.sessions.insert(report.sessionId).inserted
        if report.kind == "stopped" { account.sessions.remove(report.sessionId) }
        reporters[report.accountId] = account
        do {
            // A start delivered before termination may already be gone from the durable queue.
            if startsSession {
                try await deliver(
                    .started(positionSeconds: report.position, isPaused: report.isPaused), track, report, to: reporter)
                if report.kind != "started" {
                    let start = account.earlierStarts[report.sessionId] ?? EarlierPlays.Start(report)
                    await (reporter as? SubsonicPlaybackReporter)?
                        .takeUp(
                            report.sessionId, startedAt: start.at, from: start.position,
                            isCounted: counted.contains(report))
                }
            }
            switch report.kind {
            case "progress":
                try await deliver(
                    .progress(positionSeconds: report.position, isPaused: report.isPaused), track, report, to: reporter)
                if await (reporter as? SubsonicPlaybackReporter)?.hasCounted(report.sessionId) == true {
                    counted.insert(report)
                }
            case "stopped":
                try await deliver(.stopped(positionSeconds: report.position), track, report, to: reporter)
                counted.remove(report)
            default: break
            }
        } catch {
            // The same report comes again, so the session goes back to what it was before this one.
            if reporters[report.accountId]?.scope == connection.scope {
                if startsSession {
                    reporters[report.accountId]?.sessions.remove(report.sessionId)
                } else if report.kind == "stopped" {
                    reporters[report.accountId]?.sessions.insert(report.sessionId)
                }
            }
            throw error
        }
    }

    /// Throws only when the report didn't reach the server and may be sent again. One the server turned down, or may
    /// already have, is done with: sending it again could count a play twice.
    private func deliver(
        _ event: PlaybackReportEvent, _ track: PlayableTrack, _ report: PendingReportRecord,
        to reporter: any MusicPlaybackReporting
    ) async throws {
        if let subsonic = reporter as? SubsonicPlaybackReporter {
            let delivery = await subsonic.deliver(event, track: track, playSessionId: report.sessionId)
            if delivery == .notSent { throw URLError(.cannotConnectToHost) }
            return
        }
        let method: MusicPlaybackMethod = report.method == "Transcode" ? .transcode : .directPlay
        switch event {
        case .started(let position, let isPaused):
            await reporter.started(
                track: track, playSessionId: report.sessionId, positionSeconds: position, isPaused: isPaused,
                method: method)
        case .progress(let position, let isPaused):
            await reporter.progress(
                track: track, playSessionId: report.sessionId, positionSeconds: position, isPaused: isPaused,
                method: method)
        case .stopped(let position):
            await reporter.stopped(track: track, playSessionId: report.sessionId, positionSeconds: position)
        case .heardEarlier(let position, let startedAt):
            await reporter.heardEarlier(
                track: track, playSessionId: report.sessionId, positionSeconds: position, startedAt: startedAt)
        }
    }
}

actor PendingReportQueue {
    private let makeDatabase: @Sendable () throws -> AppDatabase
    private let transport: any PendingReportTransport
    private var database: AppDatabase?
    private var connections: [UUID: MusicAccountConnection] = [:]
    private var currentAccountId: UUID?
    private var online = false
    private var flushing = false
    private var pendingGeneration: UInt64 = 0

    private struct PlayKey: Hashable {
        let accountId: UUID
        let sessionId: String
        let itemId: String

        init(_ report: PendingReportRecord) {
            accountId = report.accountId
            sessionId = report.sessionId
            itemId = report.itemId
        }
    }

    private struct Refusals {
        var count = 0
        var retryAt = Date.distantPast
    }

    /// A play refused this many times is given up on.
    private static let refusalLimit = 3
    /// Plays the server turned down, which wait while the others go out.
    private var refusals: [PlayKey: Refusals] = [:]
    private let refusalWait: TimeInterval
    /// Accounts whose stars from before this launch are on the server.
    private var settledFavorites: Set<UUID> = []

    init(
        database: @escaping @Sendable () throws -> AppDatabase,
        transport: any PendingReportTransport = URLSessionReportTransport(), refusalWait: TimeInterval = 300
    ) {
        makeDatabase = database
        self.refusalWait = refusalWait
        self.transport = transport
    }

    func configure(accountId: UUID, connection: JellyfinConnection, online: Bool) async {
        await configure(accountId: accountId, musicConnection: MusicAccountConnection(connection), online: online)
    }

    func configure(accountId: UUID, musicConnection connection: MusicAccountConnection, online: Bool) async {
        connections[accountId] = connection
        currentAccountId = accountId
        self.online = online
        await flush()
    }

    func setOnline(_ online: Bool) async {
        self.online = online
        if online { await flush() }
    }

    func enqueue(_ report: PendingReportRecord, connection: JellyfinConnection) async throws {
        try await enqueue(report, musicConnection: MusicAccountConnection(connection))
    }

    func enqueue(_ report: PendingReportRecord, musicConnection connection: MusicAccountConnection) async throws {
        // A song that was playing when the server's address changed still reports with the one it began with.
        if connections[report.accountId] == nil { connections[report.accountId] = connection }
        try await enqueue(report)
    }

    /// Keeps a report made while the account has no server to send it to, as when the app was opened with no
    /// connection. It goes out once the account's server is known again (`configure`).
    func enqueue(_ report: PendingReportRecord) async throws {
        let database = try openDatabase()
        // Commit the replacement before removing the last durable position.
        try database.enqueueReport(report)
        pendingGeneration &+= 1
        if report.kind == "progress" {
            // A cleanup failure leaves both events durable for the next flush.
            _ = try? coalescedReports(accountId: report.accountId, database: database)
        }
        Task { await flush() }
    }

    func flush() async {
        guard !flushing, online else { return }
        flushing = true
        defer { flushing = false }
        do {
            let database = try openDatabase()
            while online, let accountId = currentAccountId, let connection = connections[accountId] {
                var pending = try coalescedReports(accountId: accountId, database: database)
                let generation = pendingGeneration
                if let server = connection.jellyfin, !server.isAllstarr, !settledFavorites.contains(accountId) {
                    // Before any new play is announced, which would end the cut off one with its old star.
                    let stopping = Set(pending.filter { $0.kind == "stopped" }.map(\.sessionId))
                    if (try? await transport.settleFavorites(
                        accountId: accountId, connection: server, stopping: stopping)) != nil
                    {
                        settledFavorites.insert(accountId)
                    }
                    if generation != pendingGeneration { continue }
                }
                guard !pending.isEmpty else { return }
                var standsFor: [UUID: [UUID]] = [:]
                if let server = connection.jellyfin, datesEarlierPlays(server, accountId: accountId, database: database)
                {
                    let split = EarlierPlays.split(pending)
                    var start = 0
                    while start < split.plays.count {
                        guard online, currentAccountId == accountId else { return }
                        let batch = Array(split.plays[start..<min(start + EarlierPlays.batchSize, split.plays.count)])
                        try await send(batch, to: server, database: database)
                        start += batch.count
                    }
                    pending = split.live
                    standsFor = split.standsFor
                    // Reports that arrived meanwhile are looked at together with these on the next pass. So is
                    // everything left after an upload: it took time, and a start sent late says where its song
                    // is by the clock (`EarlierPlays.split`), which must be the clock after the upload, not before.
                    if generation != pendingGeneration || !split.plays.isEmpty { continue }
                }
                // What is left waits for its session to speak again or end, or for its next try after a refusal.
                pending.removeAll(where: isWaitingAfterRefusal)
                guard !pending.isEmpty else { return }
                var dropped: Set<PlayKey> = []
                for report in pending {
                    guard online else { return }
                    // An enqueue can supersede this snapshot while delivery is suspended.
                    if currentAccountId != accountId || generation != pendingGeneration { break }
                    // Refused earlier in this pass.
                    if isWaitingAfterRefusal(report) || dropped.contains(PlayKey(report)) { continue }
                    do {
                        try await transport.send(report, musicConnection: connection)
                    } catch is PlaybackReportRefusal {
                        if try dropsAfterRefusal(report, database: database) { dropped.insert(PlayKey(report)) }
                        continue
                    }
                    refusals[PlayKey(report)] = nil
                    try database.deletePendingReport(id: report.id)
                    for id in standsFor[report.id] ?? [] { try database.deletePendingReport(id: id) }
                }
            }
        } catch {
            // Leave undelivered events durable for the next connection.
        }
    }

    /// Sends plays heard earlier, which then leave the queue. The server refuses a request whole for one play it won't
    /// take, so the others go again without it: only that play is lost, not up to fifty.
    private func send(_ plays: [EarlierPlays.Play], to server: JellyfinConnection, database: AppDatabase) async throws {
        do {
            try await transport.send(plays.map(\.play), connection: server)
        } catch is PlaybackReportRefusal where plays.count > 1 {
            let half = plays.count / 2
            try await send(Array(plays[..<half]), to: server, database: database)
            try await send(Array(plays[half...]), to: server, database: database)
            return
        } catch is PlaybackReportRefusal {
            // Asked again it would be refused again, and would hold up every later report.
        }
        for id in plays.flatMap(\.reports) { try database.deletePendingReport(id: id) }
    }

    private func isWaitingAfterRefusal(_ report: PendingReportRecord) -> Bool {
        (refusals[PlayKey(report)]?.retryAt ?? .distantPast) > .now
    }

    /// Sets a refused play aside so it doesn't hold up the ones after it, and drops it once it has had its tries.
    /// Returns whether it was dropped.
    private func dropsAfterRefusal(_ report: PendingReportRecord, database: AppDatabase) throws -> Bool {
        let key = PlayKey(report)
        var refused = refusals[key] ?? Refusals()
        refused.count += 1
        guard refused.count >= Self.refusalLimit else {
            refused.retryAt = .now.addingTimeInterval(refusalWait)
            refusals[key] = refused
            return false
        }
        for waiting in try database.pendingReports(accountId: report.accountId) where PlayKey(waiting) == key {
            try database.deletePendingReport(id: waiting.id)
        }
        refusals[key] = nil
        return true
    }

    /// Whether the account's server takes a play heard earlier as one dated play: allstarr with `datedPlays`, by
    /// the features the account manager last saved for it.
    private func datesEarlierPlays(_ connection: JellyfinConnection, accountId: UUID, database: AppDatabase) -> Bool {
        guard connection.isAllstarr else { return false }
        let capabilities = try? database.setting(
            AllstarrCapabilities.self, forKey: "allstarrCapabilities.\(accountId.uuidString)"
        )
        return capabilities?.supports(.datedPlays) == true
    }

    private func coalescedReports(accountId: UUID, database: AppDatabase) throws -> [PendingReportRecord] {
        let pending = try database.pendingReports(accountId: accountId)
        var latestProgress: Set<PlayKey> = []
        var retained: [PendingReportRecord] = []
        for report in pending.reversed() {
            if report.kind == "progress" {
                guard latestProgress.insert(PlayKey(report)).inserted else {
                    try database.deletePendingReport(id: report.id)
                    continue
                }
            }
            retained.append(report)
        }
        return Array(retained.reversed())
    }

    private func openDatabase() throws -> AppDatabase {
        if let database { return database }
        let database = try makeDatabase()
        try database.migrateDownloads()
        self.database = database
        return database
    }
}

/// A playback reporter that persists events before attempting server delivery.
public actor DownloadPlaybackReporter: PlaybackReporting {
    private let accountId: UUID
    /// Nil while the account's server isn't known: the plays are kept and sent when it is.
    private let connection: MusicAccountConnection?
    private let queue: PendingReportQueue

    init(accountId: UUID, connection: JellyfinConnection, queue: PendingReportQueue) {
        self.init(accountId: accountId, musicConnection: MusicAccountConnection(connection), queue: queue)
    }

    init(accountId: UUID, musicConnection connection: MusicAccountConnection?, queue: PendingReportQueue) {
        self.accountId = accountId
        self.connection = connection
        self.queue = queue
    }

    /// Records the start of a play, including when the server is unavailable.
    public func started(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, isPaused: Bool,
        method: MusicPlaybackMethod
    ) async {
        await record(
            "started", track: track, sessionId: playSessionId, position: positionSeconds, paused: isPaused,
            method: method)
    }

    /// Persists the latest position and pause state for delivery in session order.
    public func progress(
        track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval, isPaused: Bool,
        method: MusicPlaybackMethod
    ) async {
        await record(
            "progress", track: track, sessionId: playSessionId, position: positionSeconds, paused: isPaused,
            method: method)
    }

    /// Records a completed or interrupted play for delivery when online.
    public func stopped(track: PlayableTrack, playSessionId: String, positionSeconds: TimeInterval) async {
        await record(
            "stopped", track: track, sessionId: playSessionId, position: positionSeconds, paused: true,
            method: .directPlay)
    }

    private func record(
        _ kind: String, track: PlayableTrack, sessionId: String, position: TimeInterval, paused: Bool,
        method: MusicPlaybackMethod
    ) async {
        let playMethod: String =
            switch method {
            case .directPlay: "DirectPlay"
            case .transcode: "Transcode"
            }
        let record = PendingReportRecord(
            accountId: accountId, sessionId: sessionId, itemId: track.id, kind: kind,
            position: position.isFinite ? max(0, position) : 0,
            isPaused: paused, method: playMethod, duration: track.duration
        )
        if let connection {
            try? await queue.enqueue(record, musicConnection: connection)
        } else {
            try? await queue.enqueue(record)
        }
    }
}
